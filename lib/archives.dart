import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import 'library.dart';

extension Archives on Library {
  String compress(String location, List<String> sources, String name) {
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
    final encoder = ZipFileEncoder();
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

  String extract(String path) {
    final file = entity(path) as File;
    if (p.extension(path).toLowerCase() != '.zip') {
      throw const Problem('Only ZIP files can be extracted.');
    }
    final name = p.basenameWithoutExtension(path);
    validateName(name);
    final dest = uniquePath(p.join(p.dirname(path), name));
    final input = InputFileStream(file.path);
    final dir = Directory(dest);
    dir.createSync();
    try {
      final archive = ZipDecoder().decodeStream(input, verify: true);
      var remaining = 2 * 1024 * 1024 * 1024;
      if (archive.length > 10000) {
        throw const Problem('Too many archive entries.');
      }
      for (final entry in archive) {
        remaining -= entry.size;
        if (remaining < 0 || entry.size < 0) {
          throw const Problem('ZIP expands beyond 2 GB.');
        }
        final parts = entry.name.replaceAll('\\', '/').split('/');
        if (parts.last.isEmpty) parts.removeLast();
        if (entry.isSymbolicLink || parts.isEmpty || parts.length > 128) {
          throw const Problem('Unsupported archive entry.');
        }
        for (final part in parts) {
          validateName(part);
        }
        final target = p.joinAll([dest, ...parts]);
        check(target);
        if (!p.isWithin(dest, target)) {
          throw const Problem('Invalid archive path.');
        }
        if (entry.isDirectory) {
          Directory(target).createSync(recursive: true);
        } else {
          File(target).createSync(recursive: true, exclusive: true);
          final output = OutputFileStream(target);
          try {
            entry.writeContent(output);
            if (output.length != entry.size) {
              throw const Problem('Incomplete ZIP entry.');
            }
          } finally {
            output.closeSync();
          }
        }
      }
    } catch (_) {
      dir.deleteSync(recursive: true);
      rethrow;
    } finally {
      input.closeSync();
    }
    return dest;
  }
}
