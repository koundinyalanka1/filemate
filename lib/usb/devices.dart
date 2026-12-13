import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../library.dart';

enum Connection { mtp, adb, webdav }

enum DeviceState { ready, debuggingOnly, unauthorized, offline }

typedef Device = ({String id, String name, DeviceState state});
typedef Entry = ({String id, String name, bool folder, int size, int modified});

bool visibleName(String name) =>
    name.isNotEmpty &&
    name != '.' &&
    name != '..' &&
    !RegExp(r'[/\x00-\x1f]').hasMatch(name);

abstract interface class PhoneFiles {
  Future<List<Device>> discover();
  Future<List<Entry>> list(Device device, Entry? parent);
  Future<void> receive(Device device, Entry file, String target);
  Future<void> release();
}

/// Poll each transport independently. A slow MTP operation must never cause
/// a queue of scans or prevent ADB authorization updates.
class DeviceHub extends ChangeNotifier {
  final bool adbOnly;
  DeviceHub(this.mtp, this.adb, {this.adbOnly = false}) : server = null;
  DeviceHub.network(PhoneFiles files, Device location)
    : adbOnly = false,
      server = location,
      mtp = files,
      adb = files {
    _devices[Connection.webdav] = [location];
  }
  final Device? server;
  final PhoneFiles mtp, adb;
  final _pending = <Connection>{};
  final _devices = <Connection, List<Device>>{};
  final _errors = <Connection, String>{};
  Timer? _timer;
  bool _disposed = false;

  PhoneFiles source(Connection mode) => mode == Connection.mtp ? mtp : adb;
  List<Device> devices(Connection mode) => _devices[mode] ?? const [];
  String? error(Connection mode) => _errors[mode];
  bool get attached => _devices.values.any((v) => v.isNotEmpty);
  bool get hasMtp =>
      devices(Connection.mtp).any((d) => d.state == DeviceState.ready);

  void start() {
    _timer ??= Timer.periodic(const Duration(seconds: 2), (_) => refresh());
    refresh();
  }

  Future<void> refresh() async {
    if (server == null) {
      await Future.wait([
        if (!adbOnly) _scan(Connection.mtp),
        _scan(Connection.adb),
      ]);
    }
  }

  Future<void> _scan(Connection mode) async {
    if (_disposed || !_pending.add(mode)) return;
    List<Device> found = const [];
    String? message;
    try {
      found = await source(mode).discover();
    } on Problem catch (e) {
      message = e.message;
    } catch (_) {
      message = 'Unable to scan. Check the USB connection and try again.';
    } finally {
      _pending.remove(mode);
    }
    if (_disposed) return;
    if (!listEquals(_devices[mode], found) || message != error(mode)) {
      _devices[mode] = found;
      if (message == null) {
        _errors.remove(mode);
      } else {
        _errors[mode] = message;
      }
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}

/// Never expose a partial transfer or let the phone specify a local path.
Future<String> importFromPhone(
  PhoneFiles source,
  Device device,
  Entry file,
  Library library,
  String folder,
) async {
  if (file.folder) throw const Problem('Select a file to copy.');
  validateName(file.name);
  library.folder(folder);
  final stage = await Directory(folder).createTemp('.filemate-');
  final partial = File(p.join(stage.path, 'incoming'));
  try {
    await source.receive(device, file, partial.path);
    library.folder(folder);
    if (library.type(partial.path) != FileSystemEntityType.file) {
      throw const Problem('No file received.');
    }
    final dest = File(uniquePath(p.join(folder, file.name)));
    await dest.create(exclusive: true);
    try {
      await partial.rename(dest.path);
    } catch (_) {
      await dest.delete();
      rethrow;
    }
    return dest.path;
  } finally {
    if (await stage.exists()) await stage.delete(recursive: true);
  }
}

/// All destinations are children of a browsed directory. A null directory
/// denotes shared storage on ADB. MTP requires a specific volume.
abstract interface class PhoneWriter implements PhoneFiles {
  Future<Entry> upload(Device device, Entry? parent, String name, File source);
  Future<Entry> mkdir(Device device, Entry? parent, String name);
  Future<void> remove(Device device, Entry entry);

  /// Perform the move on the phone without round-tripping the bytes over USB.
  Future<void> move(Device device, Entry entry, Entry? parent);
}

abstract interface class CopyOnly implements PhoneWriter {}

class PhoneClip {
  final PhoneFiles source;
  final Device device;
  final Connection mode;
  final List<Entry> parents, entries;
  final bool cut;
  PhoneClip(
    this.source,
    this.device,
    this.mode,
    List<Entry> trail,
    Iterable<Entry> files,
    this.cut,
  ) : parents = List.unmodifiable(trail),
      entries = files.toList();
}
