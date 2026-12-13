import 'dart:io';
import 'dart:convert';

import 'package:archive/archive_io.dart';
import 'package:filemate/archives.dart';
import 'package:filemate/library.dart';
import 'package:filemate/preview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Library fs;
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync();
    fs = Library(dir.path);
  });
  tearDown(() => dir.deleteSync(recursive: true));
  test('encrypted ZIP rejects wrong keys then restores folder', () {
    final dir = fs.create(fs.root, 'Notes', isFolder: true);
    File(fs.create(dir, 'memo')).writeAsStringSync('secret');
    final zip = fs.compress(
      fs.root,
      [dir],
      'locked.zip',
      password: 'long passphrase',
    );
    expect(() => fs.extract(zip), throwsA(isA<ArchivePasswordException>()));
    expect(() => fs.extract(zip, password: 'wrong'), throwsA(anything));
    final out = fs.extract(zip, password: 'long passphrase');
    expect(fs.readText(p.join(out, 'Notes', 'memo')), 'secret');
  });
  if (Platform.isLinux) {
    test('7z reads native archive data into the checked library', () {
      const fixture =
          'N3q8ryccAAOFqT+iEAAAAAAAAABIAAAAAAAAAF4oc1wANBlJ7o3pysLf///dEgAAAQQGAAEJEAAHCwEAASMDAQEFXQAAgAAMBgAICgFgyYaaAAAFAREXAHIAZQBhAGQAbQBlAC4AdAB4AHQAAAAVBgEAIICkgQAA';
      final file = File(fs.create(fs.root, 'example.7z'))
        ..writeAsBytesSync(base64Decode(fixture));
      expect(
        fs.readText(p.join(fs.extract(file.path), 'readme.txt')),
        'hello!',
      );
    });
  }
  test('TAR extraction and word-processing text preview', () {
    final a = Archive()
      ..addFile(
        ArchiveFile.string(
          'word/document.xml',
          '<w:doc xmlns:w="word"><w:p><w:t>Preview</w:t></w:p></w:doc>',
        ),
      );
    final f = File(fs.create(fs.root, 'example.docx'))
      ..writeAsBytesSync(ZipEncoder().encode(a));
    expect(documentText(f.path).trim(), 'Preview');
    final t = File(fs.create(fs.root, 'example.tar'))
      ..writeAsBytesSync(TarEncoder().encode(a));
    expect(
      fs.readText(p.join(fs.extract(t.path), 'word', 'document.xml')),
      contains('Preview'),
    );
  });
}
