import "package:flutter/services.dart";

import 'dart:io';

import 'package:filemate/browser.dart';
import 'package:filemate/library.dart';
import 'package:filemate/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader("Inter")
      ..addFont(rootBundle.load("assets/Inter.ttf"));
    await loader.load();
  });
  Future<Browser> launch(WidgetTester tester, {bool locked = false}) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({'appLock': locked});
    final model = Browser(
      Library(dir.path),
      await SharedPreferences.getInstance(),
    );
    addTearDown(model.dispose);
    await tester.pumpWidget(Filemate(model));
    for (var i = 0; i < 100 && model.loading; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    return model;
  }

  testWidgets('lock hides underlying navigator and accepts password input', (
    tester,
  ) async {
    await launch(tester, locked: true);
    expect(find.text('Filemate is locked'), findsOneWidget);
    expect(find.text('Storage & cleanup'), findsNothing);
    await tester.enterText(find.byType(TextField), 'example');
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('desktop tools, split view and compare dialog', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1120, 820);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await launch(tester);
    await tester.tap(find.text('File tools'));
    await tester.pumpAndSettle();
    expect(find.text('Advanced search'), findsOneWidget);
    await tester.tap(find.text('Accent color'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Teal'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Split view'));
    for (var i = 0; i < 50; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
      await tester.pump(const Duration(milliseconds: 30));
      if (find.byTooltip('Compare and sync').evaluate().isNotEmpty &&
          find.byType(CircularProgressIndicator).evaluate().isEmpty) {
        break;
      }
    }
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Compare and sync'));
    await tester.pumpAndSettle();
    expect(find.text('Two-way sync'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
