import 'dart:convert';
import 'dart:io';

import 'package:filemate/library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory sandbox;
  late Library fs;
  late String home;
  final rejected = throwsA(isA<Problem>());
  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('filemate-test-');
    fs = Library(
      (Directory(p.join(sandbox.path, 'library'))..createSync()).path,
    );
    home = fs.root;
  });
  tearDown(() => sandbox.deleteSync(recursive: true));

  test('creates, reads, edits and renames real files without overwriting', () {
    final file = fs.create(home, 'notes.txt');
    fs.saveText(file, '', '안녕 🌎');
    expect(fs.readText(file), '안녕 🌎');
    expect(() => fs.saveText(file, 'stale', 'new'), rejected);
    fs.create(home, 'taken');
    expect(() => fs.rename(file, 'taken'), rejected);
    expect(() => fs.create(home, 'taken'), rejected);
    expect(fs.readText(fs.rename(file, 'новый.md')), '안녕 🌎');
  });
  test('rejects traversal, illegal names and the internal trash namespace', () {
    for (final name in [
      '..',
      '.',
      '../x',
      'sub/file',
      r'a\b',
      'NUL.txt',
      'COM2',
      'bad:',
      '',
      binName,
      'file.',
    ]) {
      expect(() => fs.create(home, name), rejected, reason: name);
    }
    expect(() => fs.trash(home), rejected);
    expect(() => fs.list(sandbox.path), rejected);
  });
  test('copies recursive content without collisions and moves once', () {
    final src = fs.create(home, 'a', isFolder: true);
    final dst = fs.create(home, 'b', isFolder: true);
    File(fs.create(src, 'a.txt')).writeAsStringSync('content');
    expect(() => fs.transfer(src, src), rejected);
    final copy = fs.transfer(src, home);
    expect(p.basename(copy), 'a (2)');
    expect(fs.readText(p.join(copy, 'a.txt')), 'content');
    expect(fs.transfer(src, dst, move: true), p.join(dst, 'a'));
    expect(Directory(src).existsSync(), false);
    expect(() => fs.transfer(dst, p.join(dst, 'a'), move: true), rejected);
  });
  test('search respects visibility, recursive limits and excludes the bin', () {
    final dir = fs.create(home, 'dir', isFolder: true);
    fs.create(dir, 'Find.png');
    fs.create(home, '.find.png');
    fs.trash(fs.create(home, 'find.jpg'));
    expect(
      fs.list(home, recursive: true, query: 'FIND').items.single.kind,
      Kind.image,
    );
    expect(
      fs
          .list(home, recursive: true, hidden: true, filesOnly: true)
          .items
          .length,
      2,
    );
    expect(fs.list(home, recursive: true, limit: 1).more, isTrue);
  });
  test('restores after restart, leaving the replacement intact', () {
    final path = fs.create(home, 'example.txt');
    fs.saveText(path, '', 'first');
    final slot = fs.trash(path);
    fs.create(home, 'example.txt');
    final reopened = Library(home);
    expect(reopened.trashList().items.single.original, path);
    final restored = reopened.removeFromTrash(slot)!;
    expect(restored, p.join(home, 'example (2).txt'));
    expect(fs.readText(path), '');
    expect(fs.readText(restored), 'first');
    expect(fs.trashList().items, isEmpty);
  });
  test('rejects tampered records and direct deletion of regular files', () {
    final dir = fs.create(home, 'photos', isFolder: true);
    fs.create(dir, 'a.jpg');
    expect(() => fs.removeFromTrash(dir, permanently: true), rejected);
    final slot = fs.trash(dir);
    final record = File(p.join(p.dirname(slot), 'record.json'));
    final original = record.readAsStringSync();
    record.writeAsStringSync(jsonEncode({'time': 1, 'path': '../escape'}));
    expect(fs.trashList().skipped, 1);
    expect(() => fs.removeFromTrash(slot), rejected);
    record.writeAsStringSync(original);
    fs.removeFromTrash(slot, permanently: true);
    expect(Directory(slot).existsSync(), false);
  });
  test('ignores symlinks and blocks indirect writes', () {
    final dir = fs.create(home, 'source', isFolder: true);
    final link = Link(p.join(dir, 'elsewhere'))..createSync(sandbox.path);
    expect(fs.list(dir).items, isEmpty);
    expect(() => fs.create(link.path, 'escape'), rejected);
    expect(() => fs.transfer(dir, home), rejected);
    expect(fs.list(home).items.length, 1);
  }, skip: Platform.isWindows);
  test('imports a file and preserves both copies', () {
    final ext = File(p.join(sandbox.path, 'note.txt'))
      ..writeAsStringSync('from picker');
    fs.importFile(ext.path, home);
    expect(fs.readText(fs.importFile(ext.path, home)), 'from picker');
    expect(fs.list(home).items.length, 2);
    expect(ext.existsSync(), true);
  });
}
