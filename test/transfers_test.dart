import 'dart:io';

import 'package:filemate/browser.dart';
import 'package:filemate/library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late Library disk;
  late String dest;
  setUp(() {
    root = Directory.systemTemp.createTempSync('fast-paste');
    disk = Library(root.path);
    dest = disk.create(disk.root, 'out', isFolder: true);
  });
  tearDown(() => root.deleteSync(recursive: true));
  test(
    'batch keeps duplicate basenames, hidden files and empty folders',
    () async {
      final paths = <String>[];
      for (var i = 0; i < 20; i++) {
        final folder = disk.create(disk.root, 'd$i', isFolder: true);
        final file = disk.create(folder, 'note.txt');
        File(file).writeAsStringSync('item $i');
        paths.add(file);
      }
      disk.create(dest, 'note.txt');
      final tree = disk.create(disk.root, 'folder', isFolder: true);
      disk.create(tree, 'empty', isFolder: true);
      disk.create(tree, '.hidden');
      paths.add(tree);
      final job = TransferProgress(paths.length, false);
      var updates = 0;
      job.addListener(() => updates++);
      final batch = await disk.pasteItems(paths, dest, false, progress: job);
      expect(batch.failure, isNull);
      expect(batch.done.length, paths.length);
      expect(updates, greaterThan(0));
      for (final file in paths.take(20)) {
        expect(disk.readText(batch.done[file]!), disk.readText(file));
      }
      expect(disk.readText(p.join(dest, 'note.txt')), isEmpty);
      expect(Directory(p.join(dest, 'folder', 'empty')).existsSync(), isTrue);
      expect(File(p.join(dest, 'folder', '.hidden')).existsSync(), isTrue);
      expect(Directory(dest).listSync().length, paths.length + 1);
    },
  );
  test(
    'cut renames without overwriting or stashing a same-volume file',
    () async {
      final file = disk.create(disk.root, 'note.txt');
      disk.create(dest, 'note.txt');
      final batch = await disk.pasteItems([file], dest, true);
      expect(batch.done[file], p.join(dest, 'note (2).txt'));
      expect(File(file).existsSync(), isFalse);
      expect(disk.trashList().items, isEmpty);
    },
  );
  test(
    'cancel before transfer and reject a recursive paste or a link',
    () async {
      final file = disk.create(disk.root, 'keep');
      final control = TransferProgress(1, true)..stop();
      await expectLater(
        disk.pasteItems([file], dest, true, progress: control),
        throwsA(isA<Problem>()),
      );
      expect(File(file).existsSync(), isTrue);
      expect((await disk.pasteItems([dest], dest, false)).failure, isNotNull);
      if (Platform.isWindows) return;
      final folder = disk.create(disk.root, 'source', isFolder: true);
      Link(p.join(folder, 'jump')).createSync(file);
      expect((await disk.pasteItems([folder], dest, false)).failure, isNotNull);
      expect(Directory(dest).listSync(), isEmpty);
    },
  );
  test('byte verification catches changes even when sizes match', () {
    final a = disk.create(disk.root, 'a');
    final b = disk.create(disk.root, 'b');
    File(a).writeAsStringSync('abc');
    File(b).writeAsStringSync('abc');
    verifyCopy(a, b);
    File(b).writeAsStringSync('xyz');
    expect(() => verifyCopy(a, b), throwsA(isA<Problem>()));
  });
}
