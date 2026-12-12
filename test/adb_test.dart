import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:filemate/library.dart';
import 'package:filemate/usb/adb.dart';
import 'package:filemate/usb/devices.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

List<int> word(int n) =>
    (ByteData(4)..setUint32(0, n, Endian.little)).buffer.asUint8List();
List<int> service(String value) => utf8.encode(
  '${utf8.encode(value).length.toRadixString(16).padLeft(4, '0')}$value',
);
List<int> sync(String code, String data) => [
  ...ascii.encode(code),
  ...word(utf8.encode(data).length),
  ...utf8.encode(data),
];
List<int> dent(String name, int mode, {bool modern = false}) {
  final data = ByteData(modern ? 72 : 16)
    ..setUint32(modern ? 20 : 0, mode, Endian.little)
    ..setUint32(modern ? 36 : 4, 5, Endian.little)
    ..setUint32(modern ? 52 : 8, 1712000000, Endian.little)
    ..setUint32(modern ? 68 : 12, utf8.encode(name).length, Endian.little);
  return [
    ...ascii.encode(modern ? 'DNT2' : 'DENT'),
    ...data.buffer.asUint8List(),
    ...utf8.encode(name),
  ];
}

const ready = (
  id: 'transport-id:15',
  name: 'Pixel 8',
  state: DeviceState.ready,
);
const sample = (
  id: '/sdcard/music 🎵',
  name: 'music 🎵',
  folder: false,
  size: 5,
  modified: 1712000000,
);

/// Exercise the real client over a loopback socket. Split every response
/// across writes and check the exact service and byte length of every request.
Future<Adb> server(List<List<(List<int>, List<int>)>> scripts) async {
  final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  var index = 0;
  final tasks = <Future<void>>[];
  Future<void> serve(Socket socket, List<(List<int>, List<int>)> script) async {
    final reader = StreamIterator(socket.expand((x) => x));
    try {
      for (final (request, reply) in script) {
        for (final byte in request) {
          expect(await reader.moveNext(), isTrue);
          expect(reader.current, byte);
        }
        socket.add(reply.take(2).toList());
        await socket.flush();
        await Future<void>.delayed(const Duration(milliseconds: 1));
        socket.add(reply.skip(2).toList());
        await socket.flush();
      }
    } finally {
      socket.destroy();
    }
  }

  listener.listen((s) => tasks.add(serve(s, scripts[index++])));
  addTearDown(() async {
    await listener.close();
    await Future.wait(tasks);
    expect(index, scripts.length);
  });
  return Adb(port: listener.port);
}

void main() {
  final ok = ascii.encode('OKAY');
  final start = [(service('host:transport-id:15'), ok), (service('sync:'), ok)];
  test(
    'enumerate hardware, preserving offline and authorization states',
    () async {
      final adb = await server([
        [
          (
            service('host:devices-l'),
            [
              ...ok,
              ...service(
                'xyz device usb:1-2 model:Pixel_8 transport_id:15\n'
                'emulator-5554 device model:virtual\n'
                '10.0.0.1:5555 device\n'
                'adb-test._adb-tls-connect._tcp device\n'
                'def unauthorized transport_id:18\nabc offline\n',
              ),
            ],
          ),
        ],
      ]);
      final found = await adb.discover();
      expect(found, hasLength(3));
      expect(found.first, ready);
      expect(found[1].state, DeviceState.unauthorized);
      expect(found.last.state, DeviceState.offline);
    },
  );

  test('ADB writes use quoted shared paths and check command status', () async {
    final exit = [...ok, 3, ...word(1), 0];
    final adb = await server([
      [
        start.first,
        (service(r"shell,v2,raw:mkdir '/sdcard/Bob'\''s files'"), exit),
      ],
      [start.first, (service("shell,v2,raw:unlink '/sdcard/music 🎵'"), exit)],
    ]);
    expect((await adb.mkdir(ready, null, "Bob's files")).folder, isTrue);
    await adb.remove(ready, sample);
    expect(
      () => adb.remove(ready, (
        id: '/sdcard/../escape',
        name: 'escape',
        folder: false,
        size: 1,
        modified: 0,
      )),
      throwsA(isA<Problem>()),
    );
  });
  test('ADB uploads use bounded binary frames and publish after the device acknowledges', () async {
    final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final dir = await Directory.systemTemp.createTemp('fm-send');
    addTearDown(() async {
      await listener.close();
      await dir.delete(recursive: true);
    });
    final input = Uint8List.fromList(List.generate(142301, (i) => i % 251));
    final source = await File(p.join(dir.path, 'data.bin')).writeAsBytes(input);
    final client = Adb(port: listener.port);
    final upload = client.upload(ready, null, 'data.bin', source);
    final sockets = StreamIterator(listener);
    var temp = '';
    for (final sending in [true, false]) {
      expect(await sockets.moveNext(), isTrue);
      final socket = sockets.current;
      final bytes = StreamIterator(socket.expand((e) => e));
      Future<Uint8List> take(int count) async {
        final data = Uint8List(count);
        for (int i = 0; i < count; i++) {
          if (!await bytes.moveNext()) throw StateError('Unexpected end');
          data[i] = bytes.current;
        }
        return data;
      }

      Future<String> message() async => utf8.decode(
        await take(int.parse(ascii.decode(await take(4)), radix: 16)),
      );
      Future<int> length() async =>
          ByteData.sublistView(await take(4)).getUint32(0, Endian.little);
      expect(await message(), 'host:transport-id:15');
      socket.add(ok);
      if (sending) {
        expect(await message(), 'sync:');
        socket.add(ok);
        expect(ascii.decode(await take(4)), 'SEND');
        final path = utf8.decode(await take(await length()));
        expect(path, matches(r'^/sdcard/\.filemate-[0-9a-f]+\.part,33188$'));
        temp = path.split(',').first;
        final received = BytesBuilder();
        while (true) {
          final type = ascii.decode(await take(4));
          final n = await length();
          if (type == 'DONE') break;
          expect(type, 'DATA');
          expect(n, lessThanOrEqualTo(65536));
          received.add(await take(n));
        }
        expect(received.takeBytes(), input);
        socket.add([...ok, ...word(0)]);
      } else {
        expect(
          await message(),
          "shell,v2,raw:test ! -e '/sdcard/data.bin' && mv -n '$temp' '/sdcard/data.bin' && test ! -e '$temp'",
        );
        socket.add([...ok, 3, ...word(1), 0]);
      }
      await socket.flush();
      socket.destroy();
    }
    expect((await upload).size, input.length);
    await sockets.cancel();
  });
  for (final modern in [false, true]) {
    test(
      'list shared storage via ${modern ? "LIS2" : "LIST"} and copy to Mac',
      () async {
        final adb = await server([
          [
            (
              service('host-transport-id:15:features'),
              [...ok, ...service(modern ? 'ls_v2,stat_v2' : '')],
            ),
          ],
          [
            ...start,
            (
              sync(modern ? 'LIS2' : 'LIST', '/sdcard'),
              [
                ...dent('..', 0x4000, modern: modern),
                ...dent('../escape', 0x8000, modern: modern),
                ...dent('symlink', 0xa000, modern: modern),
                ...dent('DCIM', 0x4000, modern: modern),
                ...dent(sample.name, 0x8000, modern: modern),
                ...ascii.encode('DONE'),
                ...List.filled(modern ? 72 : 16, 0),
              ],
            ),
          ],
          [
            ...start,
            (
              sync('RECV', sample.id),
              [
                ...sync('DATA', 'he'),
                ...sync('DATA', 'llo'),
                ...sync('DONE', ''),
              ],
            ),
          ],
        ]);
        final items = await adb.list(ready, null);
        expect(items, hasLength(2));
        expect(items.first.folder, isTrue);
        expect(items.last, sample);
        final dir = await Directory.systemTemp.createTemp('filemate-usb');
        addTearDown(() => dir.delete(recursive: true));
        final fs = Library(dir.path);
        File(p.join(fs.root, sample.name)).writeAsStringSync('original');
        final dest = await importFromPhone(adb, ready, sample, fs, fs.root);
        expect(p.basename(dest), '${sample.name} (2)');
        expect(File(dest).readAsStringSync(), 'hello');
        expect(
          File(p.join(fs.root, sample.name)).readAsStringSync(),
          'original',
        );
        expect(dir.listSync(), hasLength(2));
      },
    );
  }

  test('discard partial transfers when the phone refuses a read', () async {
    final adb = await server([
      [
        ...start,
        (
          sync('RECV', sample.id),
          [...sync('DATA', 'he'), ...sync('FAIL', 'Permission denied')],
        ),
      ],
    ]);
    final dir = await Directory.systemTemp.createTemp('filemate-usb');
    addTearDown(() => dir.delete(recursive: true));
    final fs = Library(dir.path);
    await expectLater(
      importFromPhone(adb, ready, sample, fs, fs.root),
      throwsA(isA<Problem>()),
    );
    expect(dir.listSync(), isEmpty);
  });
}
