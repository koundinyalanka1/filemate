import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../library.dart';
import 'devices.dart';

// ABI shared with macos/usb/bridge.c. Each call completes synchronously on
// its worker isolate. The bridge serializes access to libmtp.
enum _Op {
  scan,
  storage,
  list,
  receive,
  release,
  upload,
  mkdir,
  removeFile,
  removeFolder,
  move,
}

enum _Kind { mtp, adbOnly, storage, folder, file }

typedef _Emit = Void Function(Int, Uint64, Uint64, Int64, Pointer<Utf8>);
typedef _Request = Int Function(
  Int,
  Uint64,
  Uint32,
  Uint32,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Uint32,
  Pointer<NativeFunction<_Emit>>,
);
typedef _Call = int Function(
  int,
  int,
  int,
  int,
  Pointer<Utf8>,
  Pointer<Utf8>,
  int,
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
  String? name,
  int source,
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
  final filename = name?.toNativeUtf8() ?? nullptr;
  try {
    final code = call(
      op.index,
      device,
      storage,
      object,
      target,
      filename,
      source,
      callback.nativeFunction,
    );
    if (code != 0) {
      throw Problem(switch (code) {
        1 => 'USB discovery is unavailable. Check macOS accessory permissions.',
        2 => 'Cannot open this device. Unlock it, choose File transfer and close other MTP apps.',
        3 => 'No storage is shared. Unlock your phone and allow file access.',
        4 => 'This folder is unavailable. Reconnect your phone and try again.',
        6 => 'The phone refused the upload. Check write access and free space.',
        7 => 'This device could not move the item. Try copying it instead.',
        8 => 'The phone kept the original. The item changed or is protected.',
        _ =>
          'The MTP transfer stopped. Check the connection and available space.',
      });
    }
    return rows;
  } finally {
    callback.close();
    if (target != nullptr) malloc.free(target);
    if (filename != nullptr) malloc.free(filename);
  }
}

class Mtp implements PhoneWriter {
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
    String? name,
    int source = 0,
  }) {
    final address = _entry;
    final next = _tail.then(
      (_) => Isolate.run(
        () => _run(address, op, device, storage, object, path, name, source),
      ),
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

  Future<List<_Record>> _write(
    _Op op,
    Device device,
    Entry? target, {
    String? name,
    String? path,
    Entry? source,
  }) async {
    if (target == null) throw const Problem('Choose a storage volume first.');
    if (name != null) validateName(name);
    final parts = target.id.split('/');
    return _request(
      op,
      device: int.parse(device.id),
      storage: int.parse(parts.first),
      object: int.parse(parts.last),
      name: name,
      path: path,
      source: source == null ? 0 : int.parse(source.id.split('/').last),
    );
  }

  Future<Entry> _create(
    Device device,
    Entry? parent,
    String name,
    File? file,
  ) async {
    final record = (await _write(
      file == null ? _Op.mkdir : _Op.upload,
      device,
      parent,
      name: name,
      path: file?.path,
    )).single;
    return (
      id: '${parent!.id.split('/').first}/${record.id}',
      name: record.name,
      folder: file == null,
      size: record.size,
      modified: record.modified,
    );
  }

  @override
  Future<Entry> upload(
    Device device,
    Entry? parent,
    String name,
    File source,
  ) => _create(device, parent, name, source);

  @override
  Future<Entry> mkdir(Device device, Entry? parent, String name) =>
      _create(device, parent, name, null);

  @override
  Future<void> remove(Device device, Entry entry) async {
    await _write(
      entry.folder ? _Op.removeFolder : _Op.removeFile,
      device,
      entry,
      name: entry.name,
    );
  }

  @override
  Future<void> move(Device device, Entry entry, Entry? parent) async {
    await _write(_Op.move, device, parent, source: entry);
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
