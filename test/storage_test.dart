import 'dart:io';

import 'package:filemate/library.dart';
import 'package:filemate/storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temp;
  late Library disk;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('filemate-storage-');
    disk = Library(temp.path);
  });
  tearDown(() => temp.deleteSync(recursive: true));
  File add(String name, String text, {int days = 0, String? parent}) {
    final file = File(disk.create(parent ?? disk.root, name));
    file.writeAsStringSync(text);
    if (days > 0) {
      file.setLastModifiedSync(DateTime.now().subtract(Duration(days: days)));
    }
    return file;
  }

  test(
    'totals include nested and trashed files exactly once, ignoring metadata',
    () {
      final docs = disk.create(disk.root, 'Papers', isFolder: true);
      add('report.PDF', '123', parent: docs);
      add('words.txt', '456');
      add('data.xlsx', '789');
      add('pending.TMP', 'foo', days: 8);
      add('new.crdownload', 'bar');
      add('.memo', 'secret');
      add('a.mp4', '1');
      add('a.flac', '22');
      add('a.png', '333');
      add('a.zip', '4444');
      add('a.bin', '55555');
      final folder = disk.create(disk.root, 'Old', isFolder: true);
      add('old.pdf', '1234', parent: folder);
      add('.hidden', '12', parent: folder);
      disk.trash(folder);
      disk.trash(add('x.tmp', '14').path);
      final report = scanStorage(disk, hidden: false);
      expect(report.sizes.values, [9, 3, 1, 2, 4, 6, 5, 8]);
      expect(report.total, 38);
      expect(report.count, 13);
      expect(report.stale.single.name, 'pending.TMP');
      expect(report.active.length, 10);
      expect(scanStorage(disk, hidden: true).total, 44);
      expect(scanStorage(disk, hidden: true, limit: 1).partial, true);
      expect(report.skipped, 0);
    },
  );

  test('large files are sorted, distinct from temp files and scans are cancellable', () async {
    final folder = disk.root;
    final a = add('x.bin', '');
    a.openSync(mode: FileMode.write)
      ..truncateSync(largeFileSize)
      ..closeSync();
    add('working.tmp', '').openSync(mode: FileMode.write)
      ..truncateSync(largeFileSize)
      ..closeSync();
    final job = StorageJob<StorageReport>();
    final result = await job.start(
      (progress) =>
          scanStorage(Library(folder), hidden: true, progress: progress),
      (_) {},
    );
    expect(result!.large.single.path, a.path);
    expect(result.total, largeFileSize * 2);
    expect(result.stale, isEmpty);
    final cancelled = StorageJob<StorageReport>();
    final future = cancelled.start(
      (progress) => scanStorage(Library(folder), hidden: true),
      (_) {},
    );
    cancelled.cancel();
    expect(await future, isNull);
  });

  test('stale, recent, changed and restored cleanup entries', () async {
    final old = add('gone.part', 'old', days: 8);
    final changed = add('growing.tmp', 'wait', days: 9);
    final fresh = add('new.tmp', 'new');
    final report = scanStorage(disk, hidden: true);
    changed.writeAsStringSync('new changes');
    final batch = await cleanFiles(disk, report.groups[FileGroup.temporary]!);
    expect(batch.done.keys, [old.path]);
    expect(batch.failure, contains('2'));
    expect(fresh.existsSync(), true);
    expect(changed.existsSync(), true);
    expect(scanStorage(disk, hidden: true).sizes[FileGroup.trash], 3);
    disk.removeFromTrash(batch.done.values.single!);
    expect(old.readAsStringSync(), 'old');
  });
  test(
    'matching names or sizes alone never qualify, one copy is always kept',
    () async {
      final first = add('original.pdf', 'abc', days: 4);
      final copy = add('copy.txt', 'abc', days: 3);
      add('other.pdf', 'def');
      add('unused.tmp', 'abc', days: 10);
      final report = scanStorage(disk, hidden: false);
      final dup = findDuplicates(disk, report.active.toList());
      expect(dup.copies.single.path, copy.path);
      expect(dup.keep[copy.path]!.path, first.path);
      final batch = await cleanFiles(disk, [
        ...dup.copies,
        ...dup.keep.values,
      ], keep: dup.keep);
      expect(batch.done.keys, [copy.path]);
      expect(first.readAsStringSync(), 'abc');
    },
  );
  test(
    'rechecks the keeper byte for byte, even with matching size and date',
    () async {
      final first = add('original.pdf', 'abc', days: 4);
      final second = add('another.pdf', 'abc', days: 3);
      final dup = findDuplicates(
        disk,
        scanStorage(disk, hidden: false).active.toList(),
      );
      final time = first.lastModifiedSync();
      first.writeAsStringSync('xyz');
      first.setLastModifiedSync(time);
      final batch = await cleanFiles(disk, dup.copies, keep: dup.keep);
      expect(batch.done, isEmpty);
      expect(batch.failure, isNotNull);
      expect(second.readAsStringSync(), 'abc');
    },
  );
  test('links and stale parent paths cannot redirect cleanup', () async {
    final original = disk.create(disk.root, 'Folder', isFolder: true);
    final file = add('private.tmp', 'old', parent: original, days: 8);
    final stale = scanStorage(disk, hidden: true).stale;
    final moved = disk.rename(original, 'Moved');
    Link(original).createSync(moved);
    expect(scanStorage(disk, hidden: true).total, 3);
    expect((await cleanFiles(disk, stale)).done, isEmpty);
    expect(file.readAsStringSync(), 'old');
  }, skip: Platform.isWindows);
}
