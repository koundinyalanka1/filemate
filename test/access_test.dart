import 'dart:io';

import 'package:filemate/access.dart';
import 'package:filemate/browser.dart';
import 'package:filemate/library.dart';
import 'package:filemate/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('filemate/storage');
  setUpAll(() async {
    final loader = FontLoader('Inter')
      ..addFont(rootBundle.load('assets/Inter.ttf'));
    await loader.load();
  });
  late Directory temp;
  late Library fs;
  late SharedPreferences prefs;
  late String docs;

  void chmod(String mode, String path) =>
      expect(Process.runSync('chmod', [mode, path]).exitCode, 0);
  void system(Future<Object?> Function(MethodCall call) answer) =>
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, answer);

  // An administrator can read a locked folder, and Windows has no modes.
  final modes =
      !Platform.isWindows &&
      Process.runSync('id', ['-u']).stdout.toString().trim() != '0';
  final skipModes = modes ? null : 'Needs a regular account on Linux or macOS';

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    temp = Directory.systemTemp.createTempSync('filemate-access-');
    fs = Library(temp.path);
    docs = fs.create(fs.root, 'Documents', isFolder: true);
    File(fs.create(docs, 'notes.txt')).writeAsStringSync('kept');
  });
  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    if (!Platform.isWindows) chmod('700', docs);
    temp.deleteSync(recursive: true);
  });

  group('allowed folder', () {
    test('opens again without asking', () async {
      system((call) async {
        expect(call.method, 'restoreAccess');
        return docs;
      });
      expect((await allowedLibrary(prefs))!.root, docs);
      expect(prefs.getBool('access.granted'), isTrue);
    });

    test('is asked for again after it was withdrawn or removed', () async {
      for (final answer in [null, p.join(fs.root, 'gone')]) {
        await prefs.setBool('access.granted', true);
        await prefs.setBool('access.asked', true);
        system((_) async => answer);
        expect(await allowedLibrary(prefs), isNull);
        expect(prefs.getBool('access.asked'), isNull);
      }
    });

    test('is not needed where the system has no such permission', () async {
      expect(await allowedLibrary(prefs), isNull);
    });

    test('keeps stars and labels apart from Filemate’s own folder', () async {
      final own = Browser(fs, prefs);
      final granted = Browser(Library(docs), prefs, own: fs.root);
      addTearDown(own.dispose);
      addTearDown(granted.dispose);
      expect(own.allowed, isNull);
      expect(granted.allowed, docs);
      expect(granted.initialRoot, fs.root);
      expect(granted.starsKey, isNot(own.starsKey));
      expect(granted.labels.key, isNot(own.labels.key));
    });
  });

  group('locked items', () {
    test('a scan names the folders it could not open', () {
      final locked = fs.create(docs, 'locked', isFolder: true);
      final names = fs.create(docs, 'names only', isFolder: true);
      fs.create(names, 'inside.txt');
      chmod('000', locked);
      chmod('600', names);
      addTearDown(() => chmod('700', locked));
      addTearDown(() => chmod('700', names));
      final all = fs.list(fs.root, recursive: true);
      expect(all.items.map((e) => e.name), contains('notes.txt'));
      expect(all.refused, unorderedEquals([locked, names]));
      expect(all.skipped, 2);
      for (final path in [locked, names]) {
        expect(() => fs.list(path), throwsA(isA<PathAccessException>()));
      }
    }, skip: skipModes);

    test('the owner can unlock a folder and a file', () async {
      final note = p.join(docs, 'notes.txt');
      chmod('000', note);
      expect(await readable(note), isFalse);
      expect(lockOn(note), Lock.owner);
      expect(await openLock(Lock.owner, note), isTrue);
      expect(FileStat.statSync(note).modeString(), 'r--------');
      chmod('050', docs);
      expect(await readable(docs), isFalse);
      expect(lockOn(docs), Lock.owner);
      expect(await openLock(Lock.owner, docs), isTrue);
      // Nobody else gains or loses anything.
      expect(FileStat.statSync(docs).modeString(), 'r-xr-x---');
      expect(fs.list(docs).items.single.name, 'notes.txt');
    }, skip: skipModes);

    test('a scan stays out of private app data on a Mac', () {
      final photos = fs.create(
        fs.root,
        'Photos Library.photoslibrary',
        isFolder: true,
      );
      fs.create(photos, 'thumbnail.jpg');
      final names = fs.list(fs.root, recursive: true).items.map((e) => e.name);
      expect(names, contains('Photos Library.photoslibrary'));
      expect(names.contains('thumbnail.jpg'), !Platform.isMacOS);
      expect(fs.list(photos).items.single.name, 'thumbnail.jpg');
      expect(concealed('/Users/someone/Library'), Platform.isMacOS);
      expect(appData('/Users/someone/Library'), Platform.isMacOS);
      expect(concealed('/Users/someone/Documents/Library'), isFalse);
      expect(concealed('/Users/someone/.cache'), isTrue);
    });
  });

  group('window', () {
    late Browser model;
    Future<void> settle(WidgetTester tester) async {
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

    /// File checks run outside the test's own clock.
    Future<void> tap(WidgetTester tester, Finder target) async {
      await tester.ensureVisible(target);
      await tester.tap(target);
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await settle(tester);
    }

    for (final size in [const Size(340, 700), const Size(1240, 820)]) {
      testWidgets('asks once and then shows the allowed folder at '
          '${size.width}', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);
        final own = Library(fs.create(fs.root, 'own folder', isFolder: true));
        final calls = <String>[];
        String? answer;
        system((call) async {
          calls.add(call.method);
          return call.method == 'requestAccess' ? answer : null;
        });

        model = Browser(own, prefs);
        await tester.pumpWidget(Filemate(model, askAccess: true));
        await settle(tester);
        expect(find.text('Show your files in Filemate?'), findsOneWidget);
        await tap(tester, find.text('Not now'));
        expect(calls, isNot(contains('requestAccess')));
        expect(find.text('Your own files aren’t shown yet'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        model.dispose();

        // The next launch leaves the choice on Home instead of asking again.
        model = Browser(own, prefs);
        addTearDown(() => model.dispose());
        await tester.pumpWidget(Filemate(model, askAccess: true));
        await settle(tester);
        expect(find.text('Show your files in Filemate?'), findsNothing);

        await tap(tester, find.text('Allow access'));
        expect(calls.last, 'requestAccess');
        expect(model.root, own.root);

        answer = docs;
        await tap(tester, find.text('Allow access'));
        expect(model.root, docs);
        expect(model.allowed, docs);
        expect(find.text('notes.txt'), findsOneWidget);
        expect(find.text('Your own files aren’t shown yet'), findsNothing);
        expect(prefs.getBool('access.granted'), isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('offers to unlock a refused folder, scan and file', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1240, 820);
      addTearDown(tester.view.reset);
      model = Browser(fs, prefs);
      addTearDown(() => model.dispose());

      // From Home, where a scan had to leave the folder out.
      chmod('000', docs);
      await tester.pumpWidget(Filemate(model));
      await settle(tester);
      expect(find.text('notes.txt'), findsNothing);
      await tap(tester, find.text('1 locked folder · Allow access'));
      expect(find.text('Unlock “Documents”?'), findsOneWidget);
      await tap(tester, find.text('Unlock'));
      expect(find.text('notes.txt'), findsOneWidget);

      // From inside the folder.
      chmod('000', docs);
      model.go(Place.files, docs);
      await settle(tester);
      expect(model.denied, docs);
      expect(
        find.text('Filemate isn’t allowed to open this folder'),
        findsOneWidget,
      );
      await tap(tester, find.text('Allow access'));
      await tap(tester, find.text('Cancel'));
      expect(model.denied, docs);
      await tap(tester, find.text('Allow access'));
      await tap(tester, find.text('Unlock'));
      expect(model.denied, isNull);
      expect(find.text('notes.txt'), findsOneWidget);

      // From a file inside it.
      chmod('000', p.join(docs, 'notes.txt'));
      await tap(tester, find.text('notes.txt'));
      expect(find.text('Unlock “notes.txt”?'), findsOneWidget);
      await tap(tester, find.text('Unlock'));
      await tap(tester, find.byType(Editor));
      expect(find.text('kept'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !modes);
  });
}
