import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../library.dart';
import 'devices.dart';

// ABI shared with macos/usb/bridge.c. Each call completes synchronously on
// its worker isolate. The bridge serializes access to libmtp.
enum _Op { scan, storage, list, receive, release }

enum _Kind { mtp, adbOnly, storage, folder, file }

typedef _Emit = Void Function(Int, Uint64, Uint64, Int64, Pointer<Utf8>);
typedef _Request = Int Function(
  Int,
  Uint64,
  Uint32,
  Uint32,
  Pointer<Utf8>,
  Pointer<NativeFunction<_Emit>>,
);
typedef _Call = int Function(
  int,
  int,
  int,
  int,
  Pointer<Utf8>,
  Pointer<NativeFunction<_Emit>>,
);

typedef _Record = ({_Kind kind, int id, String name, int size, int modified});

List<_Record> _run(
  int address,
  _Op op,
  int device,
  int storage,
  int object,
  String? path,
) {
  final call = Pointer<NativeFunction<_Request>>.fromAddress(address)
      .asFunction<_Call>();
  final rows = <_Record>[];
  final callback = NativeCallable<_Emit>.isolateLocal((
    int kind,
    int id,
    int size,
    int modified,
    Pointer<Utf8> name,
  ) {
    try {
      rows.add((
        kind: _Kind.values[kind],
        id: id,
        name: name.toDartString(),
        size: size,
        modified: modified,
      ));
    } on FormatException {
      // Skip invalid UTF-8 without unwinding into native code.
    }
  });
  final target = path?.toNativeUtf8() ?? nullptr;
  try {
    final code = call(
      op.index,
      device,
      storage,
      object,
      target,
      callback.nativeFunction,
    );
    if (code != 0) {
      throw Problem(switch (code) {
        1 => 'USB discovery is unavailable. Check macOS accessory permissions.',
        2 => 'Cannot open this device. Unlock it, choose File transfer and close other MTP apps.',
        3 => 'No storage is shared. Unlock your phone and allow file access.',
        4 => 'This folder is unavailable. Reconnect your phone and try again.',
        _ =>
          'The MTP transfer stopped. Check the connection and available space.',
      });
    }
    return rows;
  } finally {
    callback.close();
    if (target != nullptr) malloc.free(target);
  }
}

class Mtp implements PhoneFiles {
  // Keep the bridge (and the session it owns) loaded for the lifetime of
  // the app. Send only the entry point address to the worker isolates.
  final DynamicLibrary? _library;
  Mtp([this._library]);

  late final int _entry =
      (_library ??
              DynamicLibrary.open(
                p.join(
                  p.dirname(Platform.resolvedExecutable),
                  '..',
                  'Frameworks',
                  'libfilemate_usb.dylib',
                ),
              ))
          .lookup<NativeFunction<_Request>>('fm_usb')
          .address;

  // Keep Dart invocation order too, even when closing and reopening the page
  // before a prior native call has completed.
  Future<void> _tail = Future.value();

  Future<List<_Record>> _request(
    _Op op, {
    int device = 0,
    int storage = 0,
    int object = 0,
    String? path,
  }) {
    final address = _entry;
    final next = _tail.then(
      (_) =>
          Isolate.run(() => _run(address, op, device, storage, object, path)),
    );
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  @override
  Future<List<Device>> discover() async => [
    for (final d in await _request(_Op.scan))
      (
        id: d.id.toString(),
        name: d.name,
        state: d.kind == _Kind.adbOnly
            ? DeviceState.debuggingOnly
            : DeviceState.ready,
      ),
  ];

  @override
  Future<List<Entry>> list(Device device, Entry? parent) async {
    final id = int.parse(device.id);
    final parts = parent?.id.split('/');
    final storage = parts == null ? 0 : int.parse(parts.first);
    final records = parts == null
        ? await _request(_Op.storage, device: id)
        : await _request(
            _Op.list,
            device: id,
            storage: storage,
            object: int.parse(parts.last),
          );
    return [
      for (final e in records)
        if (visibleName(e.name))
          (
            id: e.kind == _Kind.storage
                ? '${e.id}/4294967295'
                : '$storage/${e.id}',
            name: e.name,
            folder: e.kind != _Kind.file,
            size: e.size,
            modified: e.modified,
          ),
    ];
  }

  @override
  Future<void> receive(Device device, Entry file, String target) async {
    await _request(
      _Op.receive,
      device: int.parse(device.id),
      object: int.parse(file.id.split('/').last),
      path: target,
    );
    if (await File(target).length() != file.size) {
      throw const Problem(
        'File size changed during transfer. Refresh and retry.',
      );
    }
  }

  @override
  Future<void> release() async {
    try {
      await _request(_Op.release);
    } catch (_) {
      // A missing or unloadable bridge has no session to release.
    }
  }
}
