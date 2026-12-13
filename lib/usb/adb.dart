import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../library.dart';
import 'devices.dart';

const _timeout = Duration(seconds: 15);
const _protocol = Problem('Unexpected response from the ADB server.');
const _server = Problem(
  'Start the Android SDK Platform Tools server on your computer with “adb start-server”.',
);

// host:devices-l includes virtual and network transports. Newer USB backends
// may omit the usb: field, so accept plain hardware serials as well.
List<Device> parseAdbDevices(
  String response, {
  bool wireless = false,
  bool stable = false,
}) {
  final devices = <Device>[];
  for (final line in const LineSplitter().convert(response)) {
    final fields = line.trim().split(RegExp(r'\s+'));
    if (fields.length < 2) continue;
    final serial = fields.first;
    final wifi =
        serial.contains('_adb-tls-connect') ||
        serial.endsWith('._tcp') ||
        RegExp(r'^[a-zA-Z0-9._-]+:\d{1,5}$').hasMatch(serial);
    if (serial.startsWith('emulator-') ||
        (wifi ? !wireless : !RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(serial))) {
      continue;
    }
    String? property(String key) {
      for (final field in fields.skip(2)) {
        if (field.startsWith('$key:')) return field.substring(key.length + 1);
      }
      return null;
    }

    final model = property('model')?.replaceAll('_', ' ');
    final transport = int.tryParse(property('transport_id') ?? '');
    if (wifi && (transport == null || transport <= 0)) continue;
    final label = model == null || model.isEmpty ? serial : model;
    devices.add((
      id: transport == null || !wifi && stable
          ? 'transport:$serial'
          : 'transport-id:$transport',
      name: wifi ? '$label · Wi-Fi' : label,
      state: switch (fields[1]) {
        'device' => DeviceState.ready,
        'unauthorized' || 'authorizing' => DeviceState.unauthorized,
        _ => DeviceState.offline,
      },
    ));
  }
  return devices;
}

/// The Android daemon enforces USB authorization for each connection.
class Adb implements PhoneWriter {
  final int port;
  final bool wireless, stable;
  const Adb({this.port = 5037, this.wireless = false, this.stable = false});

  Future<T> _connect<T>(Future<T> Function(_Wire) run) async {
    final Socket socket;
    try {
      socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(seconds: 2),
      );
    } on IOException {
      throw _server;
    } on TimeoutException {
      throw _server;
    }
    try {
      return await run(_Wire(socket));
    } on TimeoutException {
      throw const Problem(
        'ADB stopped responding. Check your phone and try again.',
      );
    } on SocketException {
      throw const Problem(
        'The ADB connection closed. Check the cable and reconnect.',
      );
    } on FormatException {
      throw _protocol;
    } finally {
      socket.destroy();
    }
  }

  @override
  Future<List<Device>> discover() => _connect((wire) async {
    await wire.service('host:devices-l');
    return parseAdbDevices(
      await wire.message(),
      wireless: wireless,
      stable: stable,
    );
  });

  Future<void> _sync(
    _Wire wire,
    Device device,
    String command,
    String path,
  ) async {
    if (device.state != DeviceState.ready ||
        !RegExp(r'^transport(-id)?:[a-zA-Z0-9._-]+$').hasMatch(device.id) ||
        !(path == '/sdcard' ||
            (path.startsWith('/sdcard/') &&
                path.substring(8).split('/').every(visibleName)))) {
      throw const Problem('Invalid device or shared storage path.');
    }
    final data = utf8.encode(path);
    if (data.length > 1024) {
      throw const Problem('This path is too long for ADB.');
    }
    await _transport(wire, device);
    await wire.service('sync:');
    wire.socket.add([
      ...ascii.encode(command),
      ...(ByteData(
        4,
      )..setUint32(0, data.length, Endian.little)).buffer.asUint8List(),
      ...data,
    ]);
  }

  @override
  Future<List<Entry>> list(Device device, Entry? parent) async {
    final path = parent?.id ?? '/sdcard';
    // LIST v2 reports 64-bit file sizes. Retain support for older servers
    // and devices where the features service or ls_v2 is unavailable.
    var v2 = false;
    try {
      v2 = await _connect((wire) async {
        final selector = device.id.replaceFirst('transport:', 'serial:');
        await wire.service('host-$selector:features');
        return (await wire.message()).split(',').contains('ls_v2');
      });
    } on Problem {
      v2 = false;
    }
    return _connect((wire) async {
      await _sync(wire, device, v2 ? 'LIS2' : 'LIST', path);
      final entries = <Entry>[];
      while (true) {
        final type = await wire.type();
        if (type == 'DONE') return entries;
        if (type != (v2 ? 'DNT2' : 'DENT')) throw _protocol;
        final data = ByteData.sublistView(await wire.take(v2 ? 72 : 16));
        int word(int offset) => data.getUint32(offset, Endian.little);
        final length = word(v2 ? 68 : 12);
        if (length > 4096) throw _protocol;
        final bytes = await wire.take(length);
        if (v2 && word(0) != 0) continue;
        final mode = word(v2 ? 20 : 0) & 0xf000;
        if (mode != 0x4000 && mode != 0x8000) continue;
        final name = utf8.decode(bytes, allowMalformed: true);
        if (!visibleName(name) || name.contains('\uFFFD')) continue;
        entries.add((
          id: '$path/$name',
          name: name,
          folder: mode == 0x4000,
          size: v2 ? data.getUint64(36, Endian.little) : word(4),
          modified: v2 ? data.getInt64(52, Endian.little) : word(8),
        ));
      }
    });
  }

  @override
  Future<void> receive(Device device, Entry file, String target) => _connect((
    wire,
  ) async {
    await _sync(wire, device, 'RECV', file.id);
    final output = await File(target).open(mode: FileMode.writeOnly);
    var total = 0;
    try {
      while (true) {
        final type = await wire.type();
        final length = await wire.length();
        if (type == 'DONE') break;
        if (type != 'DATA' || length > 65536) throw _protocol;
        await output.writeFrom(await wire.take(length));
        total += length;
      }
      // Protocol v1 lists only the low 32 bits of the size.
      if (total != file.size && (total & 0xffffffff) != file.size) {
        throw const Problem('File size changed. Refresh the folder and retry.');
      }
    } finally {
      await output.close();
    }
  });

  Future<void> _transport(_Wire wire, Device device) async {
    if (device.state != DeviceState.ready ||
        !RegExp(r'^transport(-id)?:[a-zA-Z0-9._-]+$').hasMatch(device.id)) {
      throw const Problem('Select an authorized device.');
    }
    await wire.service('host:${device.id}');
  }

  // Sync has no rename or unlink service. Only allow fixed, single-item
  // operations on validated, quoted paths below primary shared storage.
  String _quoted(String path) {
    if (!path.startsWith('/sdcard/') ||
        !path.substring(8).split('/').every(visibleName)) {
      throw const Problem('Invalid shared storage path.');
    }
    return "'${path.replaceAll("'", r"'\''")}'";
  }

  Future<void> _action(Device device, String command) => _connect((wire) async {
    await _transport(wire, device);
    await wire.service('shell,v2,raw:$command');
    while (true) {
      final channel = (await wire.take(1)).single;
      final size = await wire.length();
      if (size > 65536) throw _protocol;
      final chunk = await wire.take(size);
      if (channel == 3) {
        if (size != 1 || chunk.first != 0) {
          throw const Problem(
            'Android refused the change. Check for duplicate names and write access.',
          );
        }
        return;
      }
      if (channel != 1 && channel != 2) throw _protocol;
    }
  });

  Future<void> _publish(Device device, String source, String target) {
    final a = _quoted(source), b = _quoted(target);
    return _action(device, 'test ! -e $b && mv -n $a $b && test ! -e $a');
  }

  @override
  Future<Entry> mkdir(Device device, Entry? parent, String name) async {
    validateName(name);
    final path = '${parent?.id ?? "/sdcard"}/$name';
    await _action(device, 'mkdir ${_quoted(path)}');
    return (id: path, name: name, folder: true, size: 0, modified: 0);
  }

  @override
  Future<void> remove(Device device, Entry entry) => _action(
    device,
    '${entry.folder ? "rmdir" : "unlink"} ${_quoted(entry.id)}',
  );

  @override
  Future<void> move(Device device, Entry entry, Entry? parent) {
    validateName(entry.name);
    return _publish(
      device,
      entry.id,
      '${parent?.id ?? "/sdcard"}/${entry.name}',
    );
  }

  @override
  Future<Entry> upload(
    Device device,
    Entry? parent,
    String name,
    File source,
  ) async {
    validateName(name);
    final dir = parent?.id ?? '/sdcard';
    final target = '$dir/$name';
    final random = Random.secure();
    final suffix = List.generate(
      4,
      (_) => random.nextInt(1 << 32).toRadixString(16),
    ).join();
    final stage = '$dir/.filemate-$suffix.part';
    final stat = await source.stat();
    final stamp = stat.modified.millisecondsSinceEpoch ~/ 1000;
    try {
      await _connect((wire) async {
        await _sync(wire, device, 'SEND', '$stage,33188');
        var sent = 0;
        await for (final chunk in source.openRead()) {
          final header = ByteData(8)
            ..setUint32(0, 0x44415441)
            ..setUint32(4, chunk.length, Endian.little);
          wire.socket.add(header.buffer.asUint8List());
          wire.socket.add(chunk);
          sent += chunk.length;
          if (sent % (1024 * 1024) < chunk.length) {
            await wire.socket.flush().timeout(_timeout);
          }
        }
        if (sent != stat.size) {
          throw const Problem('File changed during upload.');
        }
        wire.socket.add([
          ...ascii.encode('DONE'),
          ...(ByteData(
            4,
          )..setUint32(0, stamp, Endian.little)).buffer.asUint8List(),
        ]);
        if (await wire.type() != 'OKAY' || await wire.length() != 0) {
          throw _protocol;
        }
      });
      await _publish(device, stage, target);
      return (
        id: target,
        name: name,
        folder: false,
        size: stat.size,
        modified: stamp,
      );
    } catch (_) {
      try {
        await _action(device, 'unlink ${_quoted(stage)}');
      } catch (_) {
        // A disconnected phone can leave only the random staging file.
      }
      rethrow;
    }
  }

  @override
  Future<void> release() async {}
}

class _Wire {
  final Socket socket;
  final StreamIterator<Uint8List> _chunks;
  _Wire(this.socket) : _chunks = StreamIterator(socket);
  Uint8List _buffer = Uint8List(0);
  int _offset = 0;

  Future<Uint8List> take(int length) async {
    final data = Uint8List(length);
    var copied = 0;
    while (copied < length) {
      if (_offset == _buffer.length) {
        if (!await _chunks.moveNext().timeout(_timeout)) {
          throw const Problem(
            'Phone disconnected before the operation finished.',
          );
        }
        _buffer = _chunks.current;
        _offset = 0;
      }
      final count = (length - copied).clamp(0, _buffer.length - _offset);
      data.setRange(copied, copied + count, _buffer, _offset);
      _offset += count;
      copied += count;
    }
    return data;
  }

  Future<String> message() async {
    final size = int.parse(ascii.decode(await take(4)), radix: 16);
    if (size < 0) throw _protocol;
    return utf8.decode(await take(size), allowMalformed: true);
  }

  Future<void> service(String command) async {
    final bytes = utf8.encode(command);
    socket.add([
      ...ascii.encode(bytes.length.toRadixString(16).padLeft(4, '0')),
      ...bytes,
    ]);
    final result = ascii.decode(await take(4));
    if (result == 'FAIL') {
      throw Problem('ADB rejected the request. ${await message()}');
    }
    if (result != 'OKAY') throw _protocol;
  }

  Future<int> length() async =>
      ByteData.sublistView(await take(4)).getUint32(0, Endian.little);

  Future<String> type() async {
    final type = ascii.decode(await take(4));
    if (type == 'FAIL') {
      final size = await length();
      if (size > 65536) throw _protocol;
      throw Problem(
        'Android could not read this item. ${utf8.decode(await take(size), allowMalformed: true)}',
      );
    }
    return type;
  }
}
