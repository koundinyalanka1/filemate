import 'dart:io';

import 'package:filemate/organize.dart';
import 'package:filemate/library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory dir;
  late Library fs;
  setUp(() {
    dir = Directory.systemTemp.createTempSync();
    fs = Library(dir.path);
    File(fs.create(fs.root, 'sample.txt')).writeAsStringSync('abc');
    File(fs.create(fs.root, 'copy.txt')).writeAsStringSync('other');
  });
  tearDown(() => dir.deleteSync(recursive: true));
  test('bulk rename round trip, tags migrate, stale undo rejected', () async {
    final files = fs.list(fs.root).items;
    final names = renderNames(files, '{n}-{name}{ext}', 'copy', 'copy 2');
    expect(names.values.any((path) => path.endsWith('copy 2.txt')), isTrue);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final labels = Labels(fs.root, prefs)..assign(files, 'blue', 42);
    final inverse = await renameAll(fs, makePlan(files, names));
    labels.rewrite(names);
    expect(Labels(fs.root, prefs).tags(inverse.keys.first), 'blue');
    final redo = await renameAll(fs, inverse);
    File(redo.keys.first).writeAsStringSync('a new longer value');
    await expectLater(renameAll(fs, redo), throwsA(isA<Problem>()));
    expect(() => renderNames(files, 'same', '', ''), throwsA(isA<Problem>()));
  });
  test('advanced filters, checksum', () async {
    final path = p.join(fs.root, 'sample.txt');
    final result = await SearchFilter([
      'sample',
      'txt',
      '0',
      '2',
      '2000-01-01',
      '',
      'Abc',
      'work',
    ]).run(fs, fs.root, false, {path: 'Work'});
    expect(result.items.single.path, path);
    expect(
      await checksum(fs, path),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
  });
}
