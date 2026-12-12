import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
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
  final List<Item> large = [];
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
      for (final entry in Directory(
        current.path,
      ).listSync(followLinks: false)) {
        final name = p.basename(entry.path);
        if (name.toLowerCase() == binName ||
            entry is Link ||
            (!current.trash && !hidden && name.startsWith('.'))) {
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
      if (groupOf(file) == FileGroup.temporary &&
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
