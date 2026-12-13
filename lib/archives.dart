import "native_archive.dart";

import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import 'library.dart';

extension Archives on Library {
  String compress(
    String location,
    List<String> sources,
    String name, {
    String? password,
  }) {
    folder(location);
    validateName(name);
    final out = uniquePath(p.join(location, name));
    final names = <String>{};
    for (final source in sources) {
      entity(source);
      if (p.isWithin(source, out) || !names.add(p.basename(source))) {
        throw const Problem('Choose separate items with unique names.');
      }
    }
    final encoder = ZipFileEncoder(password: password);
    void add(FileSystemEntity src, String key) {
      if (src is Directory) {
        encoder.addArchiveFile(ArchiveFile.directory('$key/'));
        for (final child in src.listSync(followLinks: false)) {
          final base = p.basename(child.path);
          if (base.toLowerCase() == binName) continue;
          add(entity(child.path), '$key/$base');
        }
      } else {
        encoder.addFileSync(src as File, key);
      }
    }

    File(out).createSync(exclusive: true);
    try {
      encoder.create(out);
      try {
        for (final path in sources) {
          add(entity(path), p.basename(path));
        }
      } finally {
        encoder.closeSync();
      }
    } catch (_) {
      File(out).deleteSync();
      rethrow;
    }
    return out;
  }

  String extract(String path, {String? password}) {
    final file = entity(path) as File;
    final ext = p.extension(path).toLowerCase();
    if (!canExtract(path)) throw const Problem('Unsupported archive.');
    final base = p.basenameWithoutExtension(path);
    validateName(base);
    final dest = uniquePath(p.join(p.dirname(path), base));
    final dir = Directory(dest)..createSync();
    var count = 0;
    String target(String name, bool folder) {
      if (++count > 10000) throw const Problem('Too many archive entries.');
      final parts = name.replaceAll('\\', '/').split('/');
      if (parts.last.isEmpty) parts.removeLast();
      if (parts.isEmpty || parts.length > 128) {
        throw const Problem('Unsupported archive entry.');
      }
      for (final part in parts) {
        validateName(part);
      }
      final out = p.joinAll([dest, ...parts]);
      check(out);
      if (!p.isWithin(dest, out)) throw const Problem('Invalid archive path.');
      if (folder) {
        Directory(out).createSync(recursive: true);
      } else {
        File(out).createSync(recursive: true, exclusive: true);
      }
      return out;
    }

    try {
      if (ext == '.rar' || ext == '.7z') {
        unpackNative(path, target);
        return dest;
      }
      final input = InputFileStream(file.path);
      try {
        final archive = ext == '.tar'
            ? TarDecoder().decodeStream(input)
            : ZipDecoder().decodeStream(
                input,
                verify: true,
                password: password,
              );
        var remaining = 2 * 1024 * 1024 * 1024;
        for (final entry in archive) {
          remaining -= entry.size;
          if (remaining < 0 || entry.size < 0) {
            throw const Problem('Archive expands beyond 2 GB.');
          }
          if (entry.isSymbolicLink) {
            throw const Problem('Archive links are not allowed.');
          }
          final out = target(entry.name, entry.isDirectory);
          if (!entry.isDirectory) {
            final output = OutputFileStream(out);
            try {
              entry.writeContent(output);
              if (output.length != entry.size) {
                throw const Problem('Incomplete archive entry.');
              }
            } finally {
              output.closeSync();
            }
          }
        }
      } finally {
        input.closeSync();
      }
    } catch (_) {
      dir.deleteSync(recursive: true);
      rethrow;
    }
    return dest;
  }
}

bool canExtract(String name) => const {
  '.zip',
  '.7z',
  '.rar',
  '.tar',
}.contains(p.extension(name).toLowerCase());
