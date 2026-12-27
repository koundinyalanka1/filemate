import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

enum Kind { folder, image, video, audio, document, pdf, sheet, archive, other }

final _text = '.txt .md .csv .tsv .json .xml .log .yaml .yml .html .css .js .ts .dart .py .toml .ini .sh .c .cpp .rs .java .kt .swift .sql .svg .go .rb .tsx .jsx .mjs .vue .gradle .cs .fs .h .hpp .cc .pl .r .php .lua .conf .cfg .bash .zsh .sass .scss .properties .tex .srt .vtt .graphql .ps1 .bat'
    .split(' ')
    .toSet();

/// Looked up for every file in a library. A later row wins, so .csv is a sheet.
final _kinds = {
  for (final name in _text) name: Kind.document,
  for (final (kind, names) in [
    (Kind.document, '.doc .docx .odt .rtf .ppt .pptx .epub'),
    (Kind.image, '.jpg .jpeg .png .gif .webp .bmp .avif .heic .tif .tiff'),
    (Kind.video, '.mp4 .m4v .mov .avi .mkv .webm .wmv'),
    (Kind.audio, '.mp3 .wav .aac .flac .ogg .m4a .aiff'),
    (Kind.pdf, '.pdf'),
    (Kind.sheet, '.csv .xlsx .xls .ods .tsv'),
    (Kind.archive, '.zip .7z .gz .rar .tar .bz2 .xz'),
  ])
    for (final name in names.split(' ')) name: kind,
};

Kind kindOf(String path) =>
    _kinds[p.extension(path).toLowerCase()] ?? Kind.other;

bool isText(String path) => _text.contains(p.extension(path).toLowerCase());

class Item {
  final String path;
  final DateTime modified;
  final int size;
  final bool folder;
  final String? original;
  final String name;
  Item(this.path, this.modified, this.size, this.folder, {this.original})
    : name = p.basename(original ?? path);
  Kind get kind => folder ? Kind.folder : kindOf(name);
  bool get trashed => original != null;
}

typedef Tally = ({int files, int bytes});

class Listing {
  final List<Item> items;

  /// There is more than [items] shows.
  final bool more;
  final int skipped;

  /// Folders among the [skipped] ones that need the user's permission.
  final List<String> refused;

  /// Entries read to make this, and whether they were all there are.
  final int scanned;
  final bool whole;

  /// For Home, the library's own folders and its files counted by kind.
  final List<Item> folders;
  final Map<Kind, Tally> tally;

  final int? _total;
  const Listing(
    this.items, {
    this.more = false,
    this.skipped = 0,
    this.refused = const [],
    this.scanned = 0,
    this.whole = true,
    this.folders = const [],
    this.tally = const {},
    this._total,
  });

  /// Every match, whether or not [items] had room for it.
  int get total => _total ?? items.length;
}

class Problem implements Exception {
  final String message;
  const Problem(this.message);
  @override
  String toString() => message;
}

const binName = '.filemate-trash';
const maxText = 1024 * 1024;

final _appLibrary = RegExp(r'^/Users/[^/]+/Library$');

/// Finder hides the user's Library folder along with dotfiles.
bool concealed(String path) =>
    p.basename(path).startsWith('.') ||
    Platform.isMacOS && _appLibrary.hasMatch(path);

/// Places on a Mac that hold one app's private data. macOS asks about each of
/// them, so a scan from above lists them without going inside.
bool appData(String path) =>
    Platform.isMacOS &&
    (_appLibrary.hasMatch(path) ||
        const {
          '.photoslibrary',
          '.musiclibrary',
          '.tvlibrary',
        }.contains(p.extension(path).toLowerCase()));

final _reserved = RegExp(
  r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)',
  caseSensitive: false,
);

void validateName(String name) {
  if (name.trim().isEmpty ||
      name == '.' ||
      name == '..' ||
      name.toLowerCase() == binName ||
      name.endsWith('.') ||
      name.trim() != name ||
      utf8.encode(name).length > 255 ||
      RegExp(r'[<>:"/\\|?*\x00-\x1f]').hasMatch(name) ||
      _reserved.hasMatch(name)) {
    throw const Problem('Choose a valid file name without special characters.');
  }
}

final _unsafe = RegExp(
  r'[<>:"/\\|?*\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]|^\s+|[\s.]+$',
);

/// The closest name to [name] that [validateName] accepts, with `_` for each
/// part it refuses and for characters that hide or reorder the others.
String safeName(String name) {
  var safe = name.replaceAll(_unsafe, '_');
  if (_reserved.hasMatch(safe) || safe.toLowerCase() == binName) {
    safe = '_$safe';
  }
  if (utf8.encode(safe).length <= 255) return safe;
  // Keep the extension, and leave room to number names that now match.
  final ext = p.extension(safe);
  final end = ext.length > 16 ? '_' : '_$ext';
  final start = StringBuffer();
  var size = utf8.encode(end).length;
  for (final rune in safe.runes) {
    final character = String.fromCharCode(rune);
    size += utf8.encode(character).length;
    if (size > 240) break;
    start.write(character);
  }
  return '$start$end';
}

String uniquePath(String dest) {
  if (FileSystemEntity.typeSync(dest, followLinks: false) ==
      FileSystemEntityType.notFound) {
    return dest;
  }
  final ext = p.extension(dest);
  final base = p.withoutExtension(dest);
  for (var i = 2; ; i++) {
    final next = '$base ($i)$ext';
    if (FileSystemEntity.typeSync(next, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return next;
    }
  }
}

/// All blocking I/O is called from a worker isolate. Paths crossing the UI
/// boundary are rechecked before use, including parent directories.
class Library {
  final String root;
  Library(String folder) : root = Directory(folder).resolveSymbolicLinksSync();
  String get bin => p.join(root, binName);
  FileSystemEntityType type(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false);

  void check(String path, {bool trash = false}) {
    if (!p.isAbsolute(path) ||
        p.normalize(path) != path ||
        (!p.equals(path, root) && !p.isWithin(root, path))) {
      throw const Problem('This location is outside the current library.');
    }
    var cursor = root;
    if (type(cursor) != FileSystemEntityType.directory) {
      throw const Problem('Library unavailable. Check folder access.');
    }
    if (p.equals(root, path)) return;
    for (final part in p.split(p.relative(path, from: root))) {
      cursor = p.join(cursor, part);
      if ((!trash && part.toLowerCase() == binName) ||
          type(cursor) == FileSystemEntityType.link) {
        throw const Problem(
          'Links and private trash folders cannot be opened.',
        );
      }
    }
  }

  void folder(String path) {
    check(path);
    if (type(path) != FileSystemEntityType.directory) {
      throw const Problem('Folder unavailable.');
    }
  }

  FileSystemEntity entity(String path, {bool trash = false}) {
    check(path, trash: trash);
    if (p.equals(root, path)) {
      throw const Problem('Cannot modify the library itself.');
    }
    return switch (type(path)) {
      FileSystemEntityType.file => File(path),
      FileSystemEntityType.directory => Directory(path),
      _ => throw const Problem('Item unavailable. Try refreshing.'),
    };
  }

  Listing list(
    String location, {
    bool hidden = false,
    bool recursive = false,
    String query = '',
    int limit = 5000,
    bool filesOnly = false,
  }) {
    final result = <Item>[];
    final refused = <String>[];
    var skipped = 0;
    var scanned = 0;
    final term = query.trim().toLowerCase();
    walk(
      location,
      (item) {
        if (recursive && ++scanned > limit) return false;
        if (item != null) result.add(item);
        return true;
      },
      hidden: hidden,
      recursive: recursive,
      wants: (name, folder, _) =>
          !(filesOnly && folder) && name.toLowerCase().contains(term),
      skip: (folder, denied) {
        skipped++;
        if (denied) refused.add(folder);
      },
    );
    return Listing(
      result,
      more: scanned > limit,
      skipped: skipped,
      refused: refused,
    );
  }

  /// Shows [visit] each visible entry, nearest folders first, until it returns
  /// false. An entry that [wants] turns down by name comes as null, without
  /// reading its details.
  void walk(
    String location,
    bool Function(Item? item) visit, {
    required bool Function(String name, bool folder, String parent) wants,
    required void Function(String folder, bool denied) skip,
    bool hidden = false,
    bool recursive = false,
  }) {
    folder(location);
    final pending = Queue<String>()..add(location);
    while (pending.isNotEmpty) {
      final current = pending.removeFirst();
      try {
        for (final entry in Directory(current).listSync(followLinks: false)) {
          final name = p.basename(entry.path);
          if (entry is Link ||
              name.toLowerCase() == binName ||
              (!hidden && concealed(entry.path))) {
            continue;
          }
          final dir = entry is Directory;
          if (dir && recursive && !appData(entry.path)) pending.add(entry.path);
          if (!wants(name, dir, current)) {
            if (visit(null)) continue;
            return;
          }
          final stat = entry.statSync();
          // A folder can give out names yet refuse everything behind them.
          if (stat.type == FileSystemEntityType.notFound &&
              type(p.join(current, '.')) == FileSystemEntityType.notFound) {
            throw PathAccessException(
              current,
              const OSError('Permission denied', 13),
            );
          }
          final shown =
              stat.type == FileSystemEntityType.directory ||
              stat.type == FileSystemEntityType.file;
          if (!visit(
            shown
                ? Item(entry.path, stat.modified, dir ? 0 : stat.size, dir)
                : null,
          )) {
            return;
          }
        }
      } on FileSystemException catch (e) {
        if (current == location) rethrow;
        skip(current, e is PathAccessException);
      }
    }
  }

  String create(String directory, String name, {bool isFolder = false}) {
    folder(directory);
    validateName(name);
    final path = p.join(directory, name);
    vacant(path);
    if (isFolder) {
      Directory(path).createSync();
    } else {
      File(path).createSync(exclusive: true);
    }
    return path;
  }

  void vacant(String dest) {
    if (type(dest) != FileSystemEntityType.notFound) {
      throw const Problem('That name is already in use.');
    }
  }

  String rename(String path, String name) {
    final item = entity(path);
    validateName(name);
    final dest = p.join(p.dirname(path), name);
    if (path == dest) return path;
    vacant(dest);
    return item.renameSync(dest).path;
  }

  // Native picker paths can be outside the current library.
  String importFile(String source, String directory) {
    folder(directory);
    if (type(source) != FileSystemEntityType.file) {
      throw const Problem('Select a regular file.');
    }
    validateName(p.basename(source));
    final dest = uniquePath(p.join(directory, p.basename(source)));
    _stageCopy(File(source), dest);
    return dest;
  }

  // Build the entire copy in a fresh staging directory. On error only
  // clean up that directory, never a destination another app may have filled.
  void _stageCopy(FileSystemEntity source, String destination) {
    final stage = Directory(p.dirname(destination))
        .createTempSync('.filemate-copy-');
    try {
      final part = p.join(stage.path, 'payload');
      _copy(source, part);
      vacant(destination);
      entity(part).renameSync(destination);
    } finally {
      if (stage.existsSync()) stage.deleteSync(recursive: true);
    }
  }

  void _copy(FileSystemEntity src, String dest) {
    vacant(dest);
    if (src is File) {
      src.copySync(dest);
    } else if (src is Directory) {
      Directory(dest).createSync();
      for (final child in src.listSync(followLinks: false)) {
        if (p.basename(child.path).toLowerCase() == binName) continue;
        if (child is Link ||
            (child is File && type(child.path) != FileSystemEntityType.file)) {
          throw const Problem('A special file or link cannot be copied.');
        }
        _copy(child, p.join(dest, p.basename(child.path)));
      }
    } else {
      throw const Problem('Unsupported file type.');
    }
  }

  String transfer(
    String source,
    String directory, {
    bool move = false,
    Library? from,
  }) {
    final src = (from ?? this).entity(source);
    folder(directory);
    if (src is Directory &&
        (p.equals(source, directory) || p.isWithin(source, directory))) {
      throw const Problem('A folder cannot go inside itself.');
    }
    if (move && p.equals(p.dirname(source), directory)) return source;
    final dest = uniquePath(p.join(directory, p.basename(source)));
    if (move) return src.renameSync(dest).path;
    _stageCopy(src, dest);
    return dest;
  }

  String readText(String path) {
    final file = entity(path) as File;
    if (file.lengthSync() > maxText) {
      throw const Problem('Open files over 1 MB in another app.');
    }
    return file.readAsStringSync();
  }

  void saveText(String path, String previous, String content) {
    if (utf8.encode(content).length > maxText) {
      throw const Problem('Text must be under 1 MB.');
    }
    if (readText(path) != previous) {
      throw const Problem(
        'This file changed on disk. Reopen it before saving.',
      );
    }
    final temp = File(
      uniquePath(p.join(p.dirname(path), '.filemate-${_id()}.tmp')),
    );
    temp.createSync(exclusive: true);
    try {
      temp.writeAsStringSync(content, flush: true);
      if (readText(path) != previous) {
        throw const Problem('File changed on disk.');
      }
      temp.renameSync(path);
    } finally {
      if (temp.existsSync()) temp.deleteSync();
    }
  }

  String _id() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  String trash(String path) {
    final source = entity(path);
    check(bin, trash: true);
    Directory(bin).createSync();
    final slot = Directory(p.join(bin, _id()));
    vacant(slot.path);
    slot.createSync();
    final dest = p.join(slot.path, 'item');
    try {
      File(p.join(slot.path, 'record.json')).writeAsStringSync(
        jsonEncode({
          'path': p.relative(path, from: root),
          'time': DateTime.now().millisecondsSinceEpoch,
        }),
        flush: true,
      );
      source.renameSync(dest);
    } catch (_) {
      if (type(dest) == FileSystemEntityType.notFound) {
        slot.deleteSync(recursive: true);
      }
      rethrow;
    }
    return dest;
  }

  Item _record(String path) {
    if (p.dirname(p.dirname(path)) != bin ||
        p.basename(path) != 'item' ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(p.basename(p.dirname(path)))) {
      throw const Problem('Invalid trash entry.');
    }
    final item = entity(path, trash: true);
    final record = File(p.join(p.dirname(path), 'record.json'));
    check(record.path, trash: true);
    if (type(record.path) != FileSystemEntityType.file ||
        record.lengthSync() > 32768) {
      throw const Problem('Invalid record.');
    }
    final data = jsonDecode(record.readAsStringSync()) as Map;
    final rel = data['path'] as String;
    if (p.isAbsolute(rel) ||
        p.split(rel).contains('..') ||
        p.normalize(rel) == '.') {
      throw const Problem('Invalid location.');
    }
    final original = p.join(root, rel);
    check(original);
    return Item(
      path,
      DateTime.fromMillisecondsSinceEpoch(data['time'] as int),
      item is File ? item.lengthSync() : 0,
      item is Directory,
      original: original,
    );
  }

  Listing trashList() {
    check(bin, trash: true);
    if (!Directory(bin).existsSync()) return const Listing([]);
    final result = <Item>[];
    var skipped = 0;
    for (final slot in Directory(
      bin,
    ).listSync(followLinks: false).whereType<Directory>()) {
      try {
        result.add(_record(p.join(slot.path, 'item')));
      } catch (_) {
        skipped++;
      }
    }
    return Listing(result, skipped: skipped);
  }

  String? removeFromTrash(String path, {bool permanently = false}) {
    final record = _record(path);
    final item = entity(path, trash: true);
    String? dest;
    if (permanently) {
      item.deleteSync(recursive: true);
    } else {
      dest = uniquePath(record.original!);
      Directory(p.dirname(dest)).createSync(recursive: true);
      item.renameSync(dest);
    }
    File(p.join(p.dirname(path), 'record.json')).deleteSync();
    if (Directory(p.dirname(path)).listSync().isEmpty) {
      Directory(p.dirname(path)).deleteSync();
    }
    return dest;
  }
}
