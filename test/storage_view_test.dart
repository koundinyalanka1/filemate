import 'dart:io';

import 'package:filemate/browser.dart';
import 'package:filemate/library.dart';
import 'package:filemate/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader('Inter')
      ..addFont(rootBundle.load('assets/Inter.ttf'));
    await loader.load();
  });

  for (final size in [const Size(320, 640), const Size(1180, 820)]) {
    testWidgets('storage review, cancel, trash and recovery at ${size.width}', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final temp = Directory.systemTemp.createTempSync('filemate-store');
      addTearDown(() => temp.deleteSync(recursive: true));
      final disk = Library(temp.path);
      final old = File(disk.create(disk.root, 'older.tmp'))
        ..writeAsStringSync('1234');
      old.setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 10)),
      );
      final fresh = File(disk.create(disk.root, 'recent.part'))
        ..writeAsStringSync('more');
      File(disk.create(disk.root, 'report.pdf')).writeAsStringSync('docs');
      File(disk.create(disk.root, 'copy.pdf')).writeAsStringSync('docs');
      SharedPreferences.setMockInitialValues({});
      final model = Browser(disk, await SharedPreferences.getInstance());
      addTearDown(model.dispose);
      const channel = MethodChannel('filemate/storage');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'capacity');
        expect(call.arguments, disk.root);
        return [1024 * 1024 * 100, 1024 * 1024 * 50];
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      Future<void> settle() async {
        await tester.pump();
        for (var i = 0; i < 160; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 30));
          if (!model.loading &&
              find.byType(CircularProgressIndicator).evaluate().isEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await settle();
      }

      await tester.pumpWidget(Filemate(model));
      await settle();
      await tap(
        size.width < 600
            ? find.byTooltip('Storage & cleanup')
            : find.text('Storage & cleanup'),
      );
      expect(find.textContaining('50 MB free of 100 MB'), findsOneWidget);
      expect(find.text('16 B'), findsOneWidget);
      await tap(find.text('Temporary files'));
      expect(find.text('Recent · protected'), findsOneWidget);
      await tap(find.byTooltip('Storage overview'));
      await tap(find.text('Duplicate files'));
      expect(find.textContaining('Keeping '), findsOneWidget);
      await tap(find.byTooltip('Storage overview'));
      await tap(find.text('Old temp files'));
      expect(find.text('older.tmp').hitTestable(), findsOneWidget);
      expect(find.text('recent.part').hitTestable(), findsNothing);
      await tap(find.text('Select all'));
      await tap(find.text('Move to Trash'));
      await tap(find.text('Cancel'));
      expect(old.existsSync(), true);
      await tap(find.text('Move to Trash'));
      await tap(find.text('Move to Trash').last);
      expect(find.textContaining('Moved 1 file to Trash'), findsOneWidget);
      expect(find.text('16 B'), findsOneWidget);
      expect(fresh.existsSync(), true);
      expect(old.existsSync(), false);
      await tap(find.text('Review Trash'));
      expect(model.place, Place.trash);
      expect(model.items.single.name, 'older.tmp');
      final result = await tester.runAsync(
        () => disk.restoreItems([model.items.single.path]),
      );
      expect(result!.failure, isNull);
      expect(old.readAsStringSync(), '1234');
      await tester.pumpWidget(const SizedBox());
    });
  }
}
