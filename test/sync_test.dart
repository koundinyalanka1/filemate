import 'dart:io';

import 'package:filemate/browser.dart';
import 'package:filemate/desk.dart';
import 'package:filemate/library.dart';
import 'package:filemate/sync.dart';
import 'package:filemate/usb/adb.dart';
import 'package:filemate/usb/devices.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'usb_test.dart' show FakePhone, folder, pixel;

void main() {
  late Directory dir;
  late Library fs;
  late Endpoint left, right;
  setUp(() {
    dir = Directory.systemTemp.createTempSync();
    fs = Library(dir.path);
    left = Endpoint.local(fs, fs.create(fs.root, 'left', isFolder: true));
    right = Endpoint.local(fs, fs.create(fs.root, 'right', isFolder: true));
  });
  tearDown(() => dir.deleteSync(recursive: true));
  test(
    'sync copies missing entries both ways, never replacing conflicts',
    () async {
      File(fs.create(left.path, 'conflict')).writeAsStringSync('aaaa');
      File(fs.create(right.path, 'conflict')).writeAsStringSync('bbbb');
      fs.create(left.path, 'local');
      fs.create(right.path, 'remote');
      final comparison = FolderComparison(left, right);
      await comparison.sync();
      expect(comparison.conflicts, ['conflict']);
      expect(comparison.tasks.length, 2);
      for (final task in comparison.tasks) {
        final progress = TransferProgress(task.pending.length, false);
        expect((await task.transfer(progress)).failure, isNull);
        progress.dispose();
      }
      expect(fs.readText(p.join(left.path, 'conflict')), 'aaaa');
      expect(fs.readText(p.join(right.path, 'conflict')), 'bbbb');
      final again = FolderComparison(left, right);
      await again.sync();
      expect(again.copies, isEmpty);
      await expectLater(
        FolderComparison(left, Endpoint.local(fs)).sync(),
        throwsA(isA<Problem>()),
      );
    },
  );
  test(
    'backup is additive and matching photos can be found across phones',
    () async {
      final phone = FakePhone();
      const photo = (
        id: 'x',
        name: 'photo.jpg',
        folder: false,
        size: 6,
        modified: 0,
      );
      phone.folders[null] = [folder('DCIM')];
      phone.folders['DCIM'] = [
        photo,
        (id: 'y', name: 'data.bin', folder: false, size: 6, modified: 0),
      ];
      expect(await backupCamera(phone, pixel, fs, left.path), 1);
      expect(await backupCamera(phone, pixel, fs, left.path), 0);
      final plan = FolderComparison(
        left,
        Endpoint.server(phone, pixel, mode: Connection.adb),
      );
      await plan.duplicates();
      // FakePhone returns the same bytes for both files, even with a different extension.
      expect(plan.matches, hasLength(2));
      expect(plan.matches, contains(contains('DCIM/photo.jpg')));
      expect(plan.matches, contains(contains('DCIM/data.bin')));
    },
  );
  test('wireless uses authorized server transport IDs, USB retains serial', () {
    final list = parseAdbDevices(
      'abc device model:Test transport_id:13\n192.168.1.5:37001 device model:Phone transport_id:15\n192.168.1.6:5555 device',
      wireless: true,
      stable: true,
    );
    expect(list.length, 2);
    expect(list.first.id, 'transport:abc');
    expect(list.last.id, 'transport-id:15');
    expect(list.last.state, DeviceState.ready);
  });
}
