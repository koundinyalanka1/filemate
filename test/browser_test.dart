import 'dart:io';

import 'package:filemate/browser.dart';
import 'package:filemate/library.dart';
import 'package:filemate/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader('Inter')
      ..addFont(rootBundle.load('assets/Inter.ttf'));
    await loader.load();
  });
  late Directory temp;
  late Browser model;
  late Library fs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = Directory.systemTemp.createTempSync('filemate-ui-');
    fs = Library(temp.path);
    final dir = fs.create(fs.root, 'Documents', isFolder: true);
    fs.create(fs.root, 'Pictures', isFolder: true);
    fs.create(dir, 'notes.txt');
    model = Browser(fs, await SharedPreferences.getInstance());
  });
  tearDown(() {
    model.dispose();
    temp.deleteSync(recursive: true);
  });
  test(
    'navigates categories, remembers stars and handles a partial batch',
    () async {
      await model.refresh();
      expect(model.folders.length, 2);
      final notes = model.items.single;
      model.toggleStar([notes]);
      final reopened = Browser(fs, model.preferences);
      expect(reopened.stars.contains(notes.path), isTrue);
      reopened.dispose();
      model.go(Place.documents);
      await model.refresh();
      expect(model.items.single.name, 'notes.txt');
      model.search('missing');
      await model.refresh();
      expect(model.items, isEmpty);
      model.back();
      model.back();
      await model.refresh();
      expect(model.home, true);
      final batch = await runBatch(fs, [
        notes.path,
        notes.path,
      ], (disk, path) => disk.trash(path));
      expect(batch.done.length, 1);
      expect(batch.failure, isNotNull);
    },
  );

  for (final size in [
    const Size(320, 650),
    const Size(390, 844),
    const Size(720, 920),
    const Size(1240, 820),
  ]) {
    testWidgets('browse, select and switch layouts at ${size.width}', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Future<void> settle() async {
        await tester.pump();
        for (var i = 0; i < 120 && (model.loading || model.busy); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 10));
        }
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      await tester.pumpWidget(Filemate(model));
      await settle();
      expect(find.text('notes.txt'), findsOneWidget);
      await tester.tap(
        find.byKey(ValueKey('tile-${model.folders.first.path}')),
      );
      await settle();
      expect(model.place, Place.files);
      await tester.longPress(find.text('notes.txt'));
      await settle();
      expect(find.text('1 selected'), findsOneWidget);
      await tester.tap(find.byTooltip('Copy'));
      await settle();
      expect(model.clip.length, 1);
      await tester.tap(find.text('Paste here'));
      await settle();
      expect(
        find.text('notes (2).txt'),
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((e) => e.data)
            .join(' | '),
      );
      await tester.tap(find.byTooltip('Grid'));
      await settle();
      expect(model.grid, true);
      await tester.tap(find.byTooltip('Switch theme'));
      await settle();
      expect(model.dark, true);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
