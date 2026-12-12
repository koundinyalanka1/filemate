import 'dart:ffi';
import 'dart:io';

import 'package:filemate/library.dart';
import 'package:filemate/usb/devices.dart';
import 'package:filemate/usb/mtp.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Dart and C agree on USB, MTP handles, transfers and unplug', () async {
    final library = DynamicLibrary.open(
      const String.fromEnvironment('USB_TEST_LIBRARY'),
    );
    final sessions = library.lookupFunction<Int Function(), int Function()>(
      'sessions',
    );
    final unplug = library.lookupFunction<Void Function(), void Function()>(
      'unplug',
    );
    final mtp = Mtp(library);
    final phone = (await mtp.discover()).single;
    expect(sessions(), 0);
    final storage = (await mtp.list(phone, null)).single;
    expect(sessions(), 1);
    expect(storage.size, 128000000000);
    final folder = (await mtp.list(phone, storage)).single;
    expect(folder.folder, isTrue);
    final file = (await mtp.list(phone, folder)).single;
    expect(file.name, 'café.txt');
    final temp = await Directory.systemTemp.createTemp('filemate-mtp');
    addTearDown(() => temp.delete(recursive: true));
    final fs = Library(temp.path);
    final target = await importFromPhone(mtp, phone, file, fs, fs.root);
    expect(await File(target).readAsString(), 'hello');
    final uploaded = await mtp.upload(phone, folder, 'copy.txt', File(target));
    expect(uploaded.id, '65537/999');
    final created = await mtp.mkdir(phone, storage, 'Destination');
    await mtp.move(phone, uploaded, created);
    await mtp.remove(phone, uploaded);
    await expectLater(mtp.remove(phone, folder), throwsA(isA<Problem>()));
    expect((await mtp.discover()).single, phone);
    expect(sessions(), 1);
    unplug();
    expect(await mtp.discover(), isEmpty);
    expect(sessions(), 0);
    await expectLater(mtp.list(phone, folder), throwsA(isA<Problem>()));
    await mtp.release();
    expect(sessions(), 0);
  });
}
