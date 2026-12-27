import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;

import 'browser.dart';
import 'library.dart';

enum FileGroup {
  documents('Documents'),
  images('Images'),
  videos('Videos'),
  audio('Audio'),
  archives('Archives'),
  temporary('Temporary files'),
  other('Other files'),
  trash('Trash');

  const FileGroup(this.label);
  final String label;
}

const largeFileSize = 100 * 1024 * 1024;
const tempAge = Duration(days: 7);

FileGroup groupOf(Item item) {
  if (item.trashed) return FileGroup.trash;
  const temporary = {'.tmp', '.temp', '.part', '.crdownload', '.download'};
  if (temporary.contains(p.extension(item.path).toLowerCase())) {
    return FileGroup.temporary;
  }
  return switch (item.kind) {
    Kind.image => FileGroup.images,
    Kind.video => FileGroup.videos,
    Kind.audio => FileGroup.audio,
    Kind.pdf || Kind.sheet || Kind.document => FileGroup.documents,
    Kind.archive => FileGroup.archives,
    _ => FileGroup.other,
  };
}

int fileBytes(Iterable<Item> files) =>
    files.fold<int>(0, (total, file) => total + file.size);

int _bySize(Item a, Item b) {
  final size = b.size.compareTo(a.size);
  return size == 0 ? a.path.compareTo(b.path) : size;
}

class StorageReport {
  final groups = {for (final g in FileGroup.values) g: <Item>[]};
  final sizes = {for (final g in FileGroup.values) g: 0};
  final List<Item> large = [], empty = [], downloads = [], screenshots = [];
  final List<Item> stale = [];
  final DateTime scanned;
  int total = 0, count = 0, skipped = 0;
  bool partial = false;
  StorageReport(this.scanned);

  Iterable<Item> get active => groups.entries
      .where((e) => e.key != FileGroup.trash)
      .expand((e) => e.value);

  void _add(Item file, FileGroup group) {
    groups[group]!.add(file);
    sizes[group] = sizes[group]! + file.size;
    count++;
    total += file.size;
    if (group == FileGroup.trash) return;
    if (scanned.difference(file.modified).inDays >= 30) {
      final parts = p.split(file.path.toLowerCase());
      if (parts.any((s) => s == 'downloads' || s == 'download')) {
        downloads.add(file);
      }
      if (group == FileGroup.images &&
          (parts.contains('screenshots') ||
              RegExp(r'^screen[ _-]?shot').hasMatch(parts.last))) {
        screenshots.add(file);
      }
    }
    if (group == FileGroup.temporary) {
      if (scanned.difference(file.modified) >= tempAge) stale.add(file);
    } else if (file.size >= largeFileSize) {
      large.add(file);
    }
  }
}

/// Counts logical lengths. Filemate's Trash contributes its payloads, including
/// contents of trashed folders, but never its own metadata or nested libraries.
StorageReport scanStorage(
  Library disk, {
  required bool hidden,
  DateTime? now,
  int limit = 250000,
  void Function(int)? progress,
}) {
  final report = StorageReport(now ?? DateTime.now());
  disk.folder(disk.root);
  final pending = <({String path, bool trash})>[
    (path: disk.root, trash: false),
  ];
  var visited = 0;

  void addFile(File file, bool trash) {
    final stat = file.statSync();
    if (stat.type != FileSystemEntityType.file) {
      report.skipped++;
      return;
    }
    final item = Item(file.path, stat.modified, stat.size, false);
    report._add(item, trash ? FileGroup.trash : groupOf(item));
    if (report.count % 512 == 0) progress?.call(report.count);
  }

  try {
    final bin = disk.trashList();
    report.skipped += bin.skipped;
    for (final item in bin.items) {
      if (++visited > limit) {
        report.partial = true;
        break;
      }
      if (item.folder) {
        pending.add((path: item.path, trash: true));
      } else {
        report._add(item, FileGroup.trash);
      }
    }
  } on FileSystemException {
    report.skipped++;
  } on Problem {
    report.skipped++;
  }

  while (pending.isNotEmpty && !report.partial) {
    final current = pending.removeLast();
    try {
      disk.check(current.path, trash: current.trash);
      var empty = true;
      for (final entry in Directory(
        current.path,
      ).listSync(followLinks: false)) {
        empty = false;
        final name = p.basename(entry.path);
        if (name.toLowerCase() == binName ||
            entry is Link ||
            (!current.trash && !hidden && concealed(entry.path))) {
          continue;
        }
        if (++visited > limit) {
          report.partial = true;
          break;
        }
        if (entry is Directory) {
          pending.add((path: entry.path, trash: current.trash));
        } else if (entry is File) {
          try {
            addFile(entry, current.trash);
          } on FileSystemException {
            report.skipped++;
          }
        }
      }
      if (empty && !current.trash && current.path != disk.root) {
        report.empty.add(
          Item(
            current.path,
            Directory(current.path).statSync().modified,
            0,
            true,
          ),
        );
      }
    } on FileSystemException {
      report.skipped++;
    } on Problem {
      report.skipped++;
    }
  }
  for (final list in [...report.groups.values, report.large, report.stale]) {
    list.sort(_bySize);
  }
  return report;
}

void _unchanged(Library disk, Item file) {
  final source = disk.entity(file.path);
  final stat = source.statSync();
  if (file.folder &&
      !file.trashed &&
      source is Directory &&
      stat.modified == file.modified &&
      source.listSync(followLinks: false).isEmpty) {
    return;
  }
  if (file.folder ||
      file.trashed ||
      source is! File ||
      stat.size != file.size ||
      stat.modified != file.modified) {
    throw const Problem('File changed since the scan.');
  }
}

class Duplicates {
  final copies = <Item>[];
  final keep = <String, Item>{};
  int skipped = 0;
}

/// Only read contents when explicitly asked, and only hash sizes occurring
/// more than once. A deterministic keeper is never offered for selection.
Duplicates findDuplicates(
  Library disk,
  List<Item> files, {
  void Function(int)? progress,
}) {
  final result = Duplicates();
  final bySize = <int, List<Item>>{};
  for (final file in files) {
    if (file.size > 0 &&
        !file.folder &&
        !file.trashed &&
        groupOf(file) != FileGroup.temporary) {
      (bySize[file.size] ??= []).add(file);
    }
  }
  var checked = 0;
  for (final group in bySize.values) {
    if (group.length < 2) continue;
    group.sort((a, b) {
      final diff = a.modified.compareTo(b.modified);
      return diff == 0 ? a.path.compareTo(b.path) : diff;
    });
    final first = <String, Item>{};
    for (final file in group) {
      try {
        _unchanged(disk, file);
        final out = _HashSink();
        final hash = sha256.startChunkedConversion(out);
        final input = File(file.path).openSync();
        try {
          while (true) {
            final chunk = input.readSync(256 * 1024);
            if (chunk.isEmpty) break;
            hash.add(chunk);
          }
          hash.close();
        } finally {
          input.closeSync();
        }
        _unchanged(disk, file);
        final keeper = first.putIfAbsent(out.digest.toString(), () => file);
        if (keeper.path != file.path) {
          result.copies.add(file);
          result.keep[file.path] = keeper;
        }
      } on FileSystemException {
        result.skipped++;
      } on Problem {
        result.skipped++;
      }
      if (++checked % 32 == 0) progress?.call(checked);
    }
  }
  result.copies.sort(_bySize);
  return result;
}

class _HashSink implements Sink<Digest> {
  late Digest digest;
  @override
  void add(Digest data) => digest = data;
  @override
  void close() {}
}

/// No permanent deletion here. Verify the live file immediately before moving
/// it, and compare duplicate pairs byte for byte even after matching hashes.
Future<Batch> cleanFiles(
  Library disk,
  List<Item> selected, {
  Map<String, Item>? keep,
}) => worker(disk, (fs) {
  final batch = Batch();
  final protected = keep?.values.map((e) => e.path).toSet() ?? <String>{};
  var failed = 0;
  for (final file in selected) {
    try {
      _unchanged(fs, file);
      if (!file.folder &&
          groupOf(file) == FileGroup.temporary &&
          DateTime.now().difference(file.modified) < tempAge) {
        throw const Problem('Recent temporary file.');
      }
      if (keep != null) {
        final keeper = keep[file.path];
        if (keeper == null || protected.contains(file.path)) {
          throw const Problem('Missing original.');
        }
        _unchanged(fs, keeper);
        verifyCopy(keeper.path, file.path);
        _unchanged(fs, keeper);
        _unchanged(fs, file);
      }
      batch.done[file.path] = fs.trash(file.path);
    } on FileSystemException {
      failed++;
    } on Problem {
      failed++;
    }
  }
  if (failed > 0) {
    batch.failure = 'Skipped $failed changed, protected or unavailable.';
  }
  return batch;
});

/// Read-only scans may be stopped on navigation. The destructive path above
/// runs separately so it cannot be interrupted mid-move.
class StorageJob<T> {
  final _events = ReceivePort();
  Isolate? _isolate;
  bool _closed = false;

  Future<T?> start(
    T Function(void Function(int)) read,
    void Function(int) update,
  ) async {
    try {
      _isolate = await Isolate.spawn(
        _run<T>,
        (read, _events.sendPort),
        onError: _events.sendPort,
        onExit: _events.sendPort,
        errorsAreFatal: true,
      );
      if (_closed) return null;
      await for (final event in _events) {
        if (event is int) {
          update(event);
        } else if (event is T) {
          return event;
        } else {
          throw const Problem(
            'Could not finish the scan. Check folder access and try again.',
          );
        }
      }
      return null;
    } finally {
      cancel();
    }
  }

  static void _run<T>((T Function(void Function(int)), SendPort) request) {
    final (read, port) = request;
    Isolate.exit(port, read(port.send));
  }

  void cancel() {
    _closed = true;
    _events.close();
    _isolate?.kill(priority: Isolate.immediate);
  }
}

Future<int> expireTrash(Library disk, int days, {DateTime? now}) =>
    worker(disk, (fs) {
      if (!{7, 30, 90}.contains(days)) return 0;
      final cutoff = (now ?? DateTime.now()).subtract(Duration(days: days));
      var count = 0;
      for (final item in fs.trashList().items) {
        if (item.modified.isBefore(cutoff)) {
          fs.removeFromTrash(item.path, permanently: true);
          count++;
        }
      }
      return count;
    });

typedef _Photo = ({Item item, int hash, int r, int g, int b});

/// Difference hash candidates must also be close in average RGB. These are
/// suggestions for human review, never treated as exact duplicates.
Duplicates similarPhotos(
  Library fs,
  List<Item> files, {
  void Function(int)? progress,
}) {
  final results = Duplicates();
  final seen = <_Photo>[];
  var checked = 0;
  for (final file in files) {
    if (file.kind != Kind.image) continue;
    if (++checked % 5 == 0) progress?.call(checked);
    if (file.size > 24 * 1024 * 1024 || checked > 2500) {
      results.skipped++;
      continue;
    }
    try {
      _unchanged(fs, file);
      final raw = File(file.path).readAsBytesSync();
      final decoder = image.findDecoderForData(raw);
      final info = decoder?.startDecode(raw);
      if (info == null ||
          info.width * info.height > 20000000 ||
          info.numFrames != 1) {
        results.skipped++;
        continue;
      }
      final thumb = image.copyResize(
        decoder!.decodeFrame(0)!,
        width: 9,
        height: 8,
        interpolation: image.Interpolation.average,
      );
      var hash = 0, r = 0, g = 0, b = 0;
      for (final pixel in thumb) {
        r += pixel.r.toInt();
        g += pixel.g.toInt();
        b += pixel.b.toInt();
        if (pixel.x < 8) {
          hash =
              hash << 1 |
              (pixel.luminance > thumb.getPixel(pixel.x + 1, pixel.y).luminance
                  ? 1
                  : 0);
        }
      }
      final stamp = (
        item: file,
        hash: hash,
        r: r ~/ 72,
        g: g ~/ 72,
        b: b ~/ 72,
      );
      final match = seen.where((s) {
        if ((stamp.r - s.r).abs() +
                (stamp.g - s.g).abs() +
                (stamp.b - s.b).abs() >
            40) {
          return false;
        }
        var bits = s.hash ^ hash;
        for (var i = 0; i < 6 && bits != 0; i++) {
          bits &= bits - 1;
        }
        return bits == 0;
      }).firstOrNull;
      if (match == null) {
        seen.add(stamp);
      } else {
        results.copies.add(file);
        results.keep[file.path] = match.item;
      }
    } catch (_) {
      results.skipped++;
    }
  }
  return results;
}
