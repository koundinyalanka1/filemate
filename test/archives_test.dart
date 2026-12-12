import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:filemate/archives.dart';
import 'package:filemate/library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory sandbox;
  late Library fs;
  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('filemate-zip-');
    fs = Library(sandbox.path);
  });
  tearDown(() => sandbox.deleteSync(recursive: true));

  test('ZIP preserves nested files and empty folders, without replacing the source', () {
    final dir = fs.create(fs.root, 'Notes', isFolder: true);
    fs.create(dir, 'Empty', isFolder: true);
    final path = fs.create(dir, 'note.txt');
    fs.saveText(path, '', '📝');
    final zip = fs.compress(fs.root, [dir], 'Notes.zip');
    final out = fs.extract(zip);
    expect(p.basename(out), 'Notes (2)');
    expect(fs.readText(p.join(out, 'Notes', 'note.txt')), '📝');
    expect(Directory(p.join(out, 'Notes', 'Empty')).existsSync(), true);
    expect(fs.readText(path), '📝');
  });

  test('broken archive leaves no partial extraction', () {
    final file = File(fs.create(fs.root, 'broken.zip'))
      ..writeAsStringSync('oops');
    expect(() => fs.extract(file.path), throwsA(anything));
    expect(fs.list(fs.root).items.length, 1);
  });

  test('unsafe paths are refused even after a valid entry', () {
    final archive = Archive()
      ..addFile(ArchiveFile.string('ok.txt', 'test'))
      ..addFile(ArchiveFile.string('../outside.txt', 'must never escape'));
    final zip = File(fs.create(fs.root, 'unsafe.zip'))
      ..writeAsBytesSync(ZipEncoder().encode(archive));
    expect(() => fs.extract(zip.path), throwsA(anything));
    expect(fs.list(fs.root).items.single.name, 'unsafe.zip');
  });
}
