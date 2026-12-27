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

  test('copy across libraries keeps the selection and avoids copying children twice', () async {
    final dest = Directory.systemTemp.createTempSync('target-');
    addTearDown(() => dest.deleteSync(recursive: true));
    await model.refresh();
    model.clipboard([model.folders.first, model.items.first], false);
    model.switchTo(Library(dest.path));
    expect(model.clip.length, 1);
    final batch = await model.fs.pasteItems(
      model.clip,
      model.root,
      false,
      from: model.clipSource,
    );
    expect(batch.failure, isNull);
    expect(
      model.fs
          .list(model.root, recursive: true, filesOnly: true)
          .items
          .single
          .name,
      'notes.txt',
    );
    expect(
      fs.list(fs.root, recursive: true, filesOnly: true).items.single.name,
      'notes.txt',
    );
    expect(model.fs.list(model.root, hidden: true).items.length, 1);
  });
  test(
    'worker requests can edit, rename, archive, restore and delete',
    () async {
      final created = await fs.newItem(fs.root, 'Résumé.txt', false);
      await fs.writeText(created, '', 'hello');
      final renamed = await fs.renameItem(created, 'Notes.md');
      final zip = await fs.zipItems(fs.root, [renamed], 'Package.zip');
      final out = await fs.unzipItem(zip);
      expect(await fs.loadText(fs.list(out).items.single.path), 'hello');
      final batch = await fs.removeItems([renamed], false);
      expect(batch.failure, isNull);
      final restored = await fs.restoreItems([batch.done[renamed]!]);
      expect(restored.failure, isNull);
      expect(await fs.loadText(renamed), 'hello');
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
      if (size.width == 1240) {
        Future<void> command(LogicalKeyboardKey key) async {
          final modifier = Platform.isMacOS
              ? LogicalKeyboardKey.metaLeft
              : LogicalKeyboardKey.controlLeft;
          await tester.sendKeyDownEvent(modifier);
          await tester.sendKeyEvent(key);
          await tester.sendKeyUpEvent(modifier);
          await settle();
        }

        await command(LogicalKeyboardKey.keyK);
        await tester.enterText(find.byType(TextField), 'notes');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await settle();
        expect(model.query, 'notes');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settle();
        expect(model.home, true);
        await command(LogicalKeyboardKey.keyA);
        expect(model.selected.length, 1);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settle();
        expect(model.selected, isEmpty);
      }
      await tester.tap(
        find.byKey(ValueKey('tile-${model.folders.first.path}')),
      );
      await settle();
      expect(model.place, Place.files);
      await tester.longPress(find.text('notes.txt'));
      await settle();
      expect(find.text('1 selected'), findsOneWidget);
      if (size.width == 1240) {
        if (Platform.isMacOS) {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('filemate/bluetooth'),
            (call) async {
              expect(call.method, 'available');
              return true;
            },
          );
        }
        await tester.tap(find.byTooltip('Quick share'));
        await settle();
        if (Platform.isMacOS) {
          expect(find.text('AirDrop and apps'), findsOneWidget);
          expect(find.text('Bluetooth transfer'), findsOneWidget);
        }
        expect(find.text('Share by QR code'), findsOneWidget);
        await tester.tap(find.byTooltip('Close'));
        await settle();
      }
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
      if (size.width == 390) {
        await tester.tap(find.text('notes.txt'));
        await settle();
        await tester.enterText(
          find.byType(TextField).last,
          'Saved from Filemate',
        );
        await tester.pump();
        await tester.tap(find.text('Save'));
        for (
          var i = 0;
          i < 120 && find.byType(Editor).evaluate().isNotEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 30));
        }
        await settle();
        expect(
          fs.readText(
            model.items.firstWhere((i) => i.name == 'notes.txt').path,
          ),
          'Saved from Filemate',
        );
        await tester.longPress(find.text('notes (2).txt'));
        await settle();
        await tester.tap(find.byTooltip('Delete'));
        await settle();
        await tester.tap(find.text('Move to Trash'));
        await settle();
        expect(fs.trashList().items.length, 1);
        await tester.tap(find.text('Undo'));
        await settle();
        expect(fs.trashList().items, isEmpty);
        expect(find.text('notes (2).txt'), findsOneWidget);
      }
      await tester.tap(find.byTooltip('Grid'));
      await settle();
      expect(model.grid, true);
      await tester.tap(find.byTooltip('Switch theme'));
      await settle();
      expect(model.dark, true);
      if (size.width == 1240) {
        await tester.tap(find.text('Network locations'));
        await settle();
        expect(find.text('Connect with WebDAV'), findsOneWidget);
        await tester.enterText(
          find
              .descendant(
                of: find.byType(AlertDialog),
                matching: find.byType(TextField),
              )
              .first,
          'http://alice:secret@example.org/',
        );
        await tester.tap(find.text('Connect'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.textContaining('without credentials'), findsOneWidget);
        expect(model.preferences.getStringList('webdav.locations'), isNull);
        await tester.tap(find.text('Cancel'));
        await settle();
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
