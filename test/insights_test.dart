import 'dart:io';

import 'package:filemate/library.dart';
import 'package:filemate/storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

void main() {
  late Library fs;
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync();
    fs = Library(dir.path);
  });
  tearDown(() => dir.deleteSync(recursive: true));
  test(
    'empty means no files, even hidden ones, and is rechecked before moving',
    () async {
      final empty = fs.create(fs.root, 'Empty', isFolder: true);
      final hidden = fs.create(fs.root, 'Hidden', isFolder: true);
      fs.create(hidden, '.cache');
      final report = scanStorage(fs, hidden: false);
      expect(report.empty.single.path, empty);
      fs.create(empty, 'new');
      expect((await cleanFiles(fs, report.empty)).done, isEmpty);
    },
  );
  test('old screenshots, downloads and similar pictures are reviewable', () {
    final folder = fs.create(fs.root, 'Downloads', isFolder: true);
    for (final name in ['Screenshot1.png', 'Screenshot2.png', 'photo.png']) {
      final canvas = image.Image(width: 36, height: 32);
      image.fill(
        canvas,
        color: image.ColorRgb8(name.startsWith('S') ? 200 : 0, 0, 0),
      );
      File(fs.create(folder, name)).writeAsBytesSync(image.encodePng(canvas));
    }
    final report = scanStorage(
      fs,
      hidden: false,
      now: DateTime.now().add(const Duration(days: 31)),
    );
    expect(report.downloads.length, 3);
    expect(report.screenshots.length, 2);
    expect(similarPhotos(fs, report.active.toList()).copies.length, 1);
  });
  test('only configured retention periods purge expired entries', () async {
    fs.trash(fs.create(fs.root, 'test'));
    final future = DateTime.now().add(const Duration(days: 31));
    expect(await expireTrash(fs, 0, now: future), 0);
    expect(await expireTrash(fs, 90, now: future), 0);
    expect(await expireTrash(fs, 30, now: future), 1);
  });
}
