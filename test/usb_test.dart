import 'dart:async';
import 'dart:io';

import 'package:filemate/library.dart';
import 'package:filemate/usb/android_browser.dart';
import 'package:filemate/usb/devices.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const pixel = (id: '1', name: 'Pixel 9', state: DeviceState.ready);
const waiting = (id: '1', name: 'Pixel 9', state: DeviceState.unauthorized);
Entry folder(String name) =>
    (id: name, name: name, size: 0, folder: true, modified: 0);
Entry file(String name) =>
    (id: name, name: name, size: 29491, folder: false, modified: 0);

class FakePhone implements PhoneFiles {
  int scans = 0;
  int closed = 0;
  List<Device> connected = [];
  Completer<List<Device>>? scanning;
  Completer<List<Entry>>? pending;
  final folders = <String?, List<Entry>>{};
  @override
  Future<List<Device>> discover() async {
    scans++;
    if (scanning != null) return scanning!.future;
    return connected;
  }

  @override
  Future<List<Entry>> list(Device device, Entry? parent) async {
    if (pending != null) return pending!.future;
    return folders[parent?.id] ?? [];
  }

  @override
  Future<void> receive(Device device, Entry file, String target) async {
    File(target).writeAsStringSync('copied');
  }

  @override
  Future<void> release() async => closed++;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DeviceHub hub;
  late FakePhone mtp;
  late FakePhone adb;
  late Library fs;
  late Directory dir;
  setUpAll(() async {
    await (FontLoader(
      'Inter',
    )..addFont(rootBundle.load('assets/Inter.ttf'))).load();
  });
  setUp(() {
    dir = Directory.systemTemp.createTempSync('filemate-android');
    fs = Library(dir.path);
    mtp = FakePhone();
    adb = FakePhone();
    hub = DeviceHub(mtp, adb);
  });
  tearDown(() {
    hub.dispose();
    dir.deleteSync(recursive: true);
  });
  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(fontFamily: 'Inter'),
        home: Scaffold(
          body: AndroidBrowser(hub: hub, library: fs, destination: fs.root),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets(
    'detect at startup, attach and remove on the timer, dispose stops polling',
    (tester) async {
      mtp.connected = [pixel];
      hub.start();
      await tester.pump();
      expect(hub.hasMtp, isTrue);
      expect(mtp.scans, 1);
      mtp.connected = [];
      await tester.pump(const Duration(seconds: 2));
      expect(hub.attached, isFalse);
      adb.connected = [waiting];
      await tester.pump(const Duration(seconds: 2));
      expect(hub.attached, isTrue);
      expect(adb.scans, 3);
      hub.dispose();
      await tester.pump(const Duration(seconds: 6));
      expect(adb.scans, 3);
      hub = DeviceHub(mtp, adb);
    },
  );

  test('slow MTP polling never queues scans or delays ADB', () async {
    mtp.scanning = Completer();
    final first = hub.refresh();
    await Future<void>.delayed(
      Duration.zero,
    ); // ADB finishes while MTP is still scanning.
    adb.connected = [pixel];
    await hub.refresh();
    expect(hub.attached, isTrue);
    expect(mtp.scans, 1);
    expect(adb.scans, 2);
    mtp.scanning!.complete([]);
    await first;
  });

  testWidgets(
    'live attachment, MTP folder navigation, filter and ADB authorization',
    (tester) async {
      mtp.folders[null] = [folder('Internal storage')];
      mtp.folders['Internal storage'] = [
        folder('DCIM'),
        folder('Pictures'),
        file('.hidden'),
      ];
      mtp.folders['DCIM'] = [file('lake.jpg')];
      adb.folders[null] = [file('notes.md')];
      await show(tester);
      expect(find.text('Connect with MTP'), findsOneWidget);
      mtp.connected = [pixel];
      adb.connected = [waiting];
      await hub.refresh();
      await tester.pumpAndSettle();
      expect(find.text('.hidden'), findsNothing);
      expect(find.text('Pictures'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'dci');
      await tester.pump();
      expect(find.text('Pictures'), findsNothing);
      await tester.tap(find.text('DCIM'));
      await tester.pumpAndSettle();
      expect(find.text('lake.jpg'), findsOneWidget);
      await tester.tap(find.byTooltip('Parent folder'));
      await tester.pumpAndSettle();
      expect(find.text('Pictures'), findsOneWidget);
      await tester.tap(find.text('ADB'));
      await tester.pumpAndSettle();
      expect(mtp.closed, 1);
      expect(find.text('Approve this Mac'), findsOneWidget);
      adb.connected = [pixel];
      await hub.refresh();
      await tester.pumpAndSettle();
      expect(find.text('notes.md'), findsOneWidget);
      expect(find.text('Pictures'), findsNothing);
      adb.connected = [];
      await hub.refresh();
      await tester.pumpAndSettle();
      expect(find.text('notes.md'), findsNothing);
      expect(find.text('Connect with ADB'), findsOneWidget);
    },
  );

  testWidgets('ignore old listings after detach and handle narrow windows', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 610);
    addTearDown(tester.view.reset);
    mtp.pending = Completer();
    mtp.connected = [pixel];
    await hub.refresh();
    await show(tester);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    mtp.connected = [];
    await hub.refresh();
    mtp.pending!.complete([file('old.jpg')]);
    await tester.pumpAndSettle();
    expect(find.text('old.jpg'), findsNothing);
    expect(find.text('Connect with MTP'), findsOneWidget);
    expect(mtp.closed, 1);
  });

  test('reject remote path traversal and unsafe download names', () async {
    for (final name in [
      '../outside',
      '/tmp/untrusted',
      '..',
      '.filemate-trash',
      'a/b',
    ]) {
      await expectLater(
        importFromPhone(mtp, pixel, file(name), fs, fs.root),
        throwsA(isA<Problem>()),
      );
    }
    expect(dir.listSync(), isEmpty);
  });
}
