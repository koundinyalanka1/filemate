import 'dart:io';

import 'package:filemate/browser.dart';
import 'package:filemate/library.dart';
import 'package:filemate/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader('Inter')
      ..addFont(rootBundle.load('assets/Inter.ttf'));
    await loader.load();
  });
  late Directory temp;
  late Library fs;
  late Browser model;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = Directory.systemTemp.createTempSync('filemate-scan-');
    fs = Library(temp.path);
    model = Browser(fs, await SharedPreferences.getInstance());
  });
  tearDown(() {
    model.dispose();
    temp.deleteSync(recursive: true);
  });

  /// Files of 0, 1, 2… bytes, each a minute older than the one before.
  List<String> fill(String folder, int count, {String type = 'jpg'}) {
    Directory(p.join(fs.root, folder)).createSync(recursive: true);
    final now = DateTime(2026, 6);
    return [
      for (var i = 0; i < count; i++)
        (File(p.join(fs.root, folder, '${'$i'.padLeft(4, '0')}.$type'))
              ..writeAsBytesSync(List.filled(i, 0))
              ..setLastModifiedSync(now.subtract(Duration(minutes: i))))
            .path,
    ];
  }

  Future<void> finish() async {
    while (model.reading) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  List<String> names(Listing data) => [
    for (final item in data.items) item.name,
  ];

  /// Everything a scan shows along the way. The last one is complete.
  List<Listing> run(
    Place view, {
    int cap = 100,
    Order sort = Order.name,
    bool ascending = true,
    List<String> known = const [],
    int total = 0,
    bool quick = false,
  }) {
    final shown = <Listing>[];
    scan(
      (
        disk: fs,
        view: view,
        path: fs.root,
        show: false,
        term: '',
        sort: sort,
        ascending: ascending,
        cap: cap,
        stars: const [],
        known: known,
        total: total,
        quick: quick,
      ),
      (found, last) {
        shown.add(found);
        expect(last, found.whole || quick);
      },
      first: 4,
    );
    return shown;
  }

  test('a file past the first results is found in every view', () async {
    fill('many', 1);
    for (var i = 0; i < 5200; i++) {
      File(p.join(fs.root, 'many', '$i.log')).createSync();
    }
    Directory(p.join(fs.root, 'many', 'a', 'b')).createSync(recursive: true);
    final photo = File(p.join(fs.root, 'many', 'a', 'b', 'photo.png'))
      ..writeAsStringSync('12345')
      ..setLastModifiedSync(DateTime.now().add(const Duration(hours: 1)));

    await model.refresh();
    expect(model.partial, isTrue);
    expect(model.loading, isFalse);
    await finish();
    expect(model.partial, isFalse);
    expect(model.items.first.path, photo.path);
    expect(model.count().files, 5202);
    expect(model.count(Place.images), (files: 2, bytes: 5));

    for (final view in [Place.images, Place.recent]) {
      model.go(view);
      await finish();
      expect(model.items.map((item) => item.path), contains(photo.path));
      expect(model.listing.total, view == Place.images ? 2 : 5202);
    }
    model.search('PHOTO');
    await finish();
    expect(model.items.single.path, photo.path);

    // Coming back to the window looks near the top and keeps the full count.
    model.go(Place.home);
    await finish();
    final note = fs.create(fs.root, 'note.txt');
    File(note).setLastModifiedSync(DateTime.now().add(const Duration(days: 1)));
    model.wake();
    await finish();
    expect(model.items.take(2).map((item) => item.path), [note, photo.path]);
    expect(model.count().files, 5202);
    await model.refresh();
    await finish();
    expect(model.count().files, 5203);

    // Leaving a view stops it, and nothing arrives late.
    model.go(Place.recent);
    model.go(Place.files);
    await finish();
    expect(names(model.listing), ['many', 'note.txt']);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(names(model.listing), ['many', 'note.txt']);
  });

  test('a long list shows the right rows in any order and counts the rest', () {
    fill('a', 30);
    fill('a/b', 30, type: 'txt');
    for (final (sort, ascending, expected) in [
      (Order.name, true, [for (var i = 0; i < 5; i++) '000$i.jpg']),
      (Order.size, false, [for (var i = 29; i > 24; i--) '00$i.jpg']),
      (Order.modified, true, [for (var i = 29; i > 24; i--) '00$i.jpg']),
      (Order.modified, false, [for (var i = 0; i < 5; i++) '000$i.jpg']),
    ]) {
      final shown = run(Place.images, cap: 5, sort: sort, ascending: ascending);
      expect(shown.length, greaterThan(3));
      expect(names(shown.last), expected);
      expect(shown.last.total, 30);
      expect(shown.last.more, isTrue);
    }
    final home = run(Place.home).last;
    expect(home.tally, {
      Kind.image: (files: 30, bytes: 435),
      Kind.document: (files: 30, bytes: 435),
    });
    expect(home.folders.single.name, 'a');
    expect(home.items.length, 8);
    expect(home.more, isFalse);
  });

  test('a refresh keeps rows, drops deleted ones and finds new ones', () {
    final paths = fill('a/b', 20);
    fill('a', 9, type: 'txt');
    File(paths[3]).deleteSync();
    final added = File(p.join(fs.root, 'a', 'b', 'new.jpg'))..createSync();
    final hidden = fill('.private', 1, type: 'png');
    final shown = run(Place.images, known: [...paths, ...hidden], total: 21);
    final kept = [for (final path in paths..removeAt(3)) p.basename(path)];
    expect(names(shown.first), ['0000.jpg', '0000.png', ...kept.skip(1)]);
    expect(shown.first.total, 20);
    expect(names(shown.last), [...kept, 'new.jpg']);
    expect(shown.last.total, 20);

    final quick = run(
      Place.images,
      known: [added.path],
      total: 20,
      quick: true,
    );
    expect(names(quick.single), ['new.jpg']);
    expect(quick.single.total, 20);
    expect(quick.single.whole, isFalse);
  });

  testWidgets('offers the rest of a long list', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1240, 820);
    addTearDown(tester.view.reset);
    Future<void> settle() async {
      await tester.pump();
      for (var i = 0; i < 200 && model.reading; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    fill('pictures', 5);
    await tester.pumpWidget(Filemate(model));
    model.go(Place.images);
    model.limit = 2;
    model.refresh();
    await settle();
    expect(find.text('5 items'), findsOneWidget);
    expect(find.text('0002.jpg'), findsNothing);
    await tester.tap(find.text('Showing 2 of 5 · Show more'));
    await settle();
    expect(find.text('0003.jpg'), findsOneWidget);
    await tester.tap(find.text('Showing 4 of 5 · Show more'));
    await settle();
    expect(find.text('0004.jpg'), findsOneWidget);
    expect(find.textContaining('Show more'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
