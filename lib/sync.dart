import 'dart:io';

import 'package:path/path.dart' as p;

import 'desk.dart';
import 'library.dart';
import 'organize.dart';
import 'usb/devices.dart';

typedef _Node = ({Endpoint location, Entry item, String path});

Future<String> _digest(_Node file) async {
  final endpoint = file.location;
  if (endpoint.disk != null) return checksum(endpoint.disk!, file.item.id);
  final temp = await Directory.systemTemp.createTemp('filemate-compare-');
  try {
    final disk = Library(temp.path);
    final path = p.join(disk.root, 'data');
    await endpoint.remote!.receive(endpoint.device!, file.item, path);
    if (file.item.size >= 0 && File(path).lengthSync() != file.item.size) {
      throw const Problem('File changed during comparison.');
    }
    return await checksum(disk, path);
  } finally {
    await temp.delete(recursive: true);
  }
}

/// A missing directory is queued only once, at the highest missing level.
/// Different versions at the same path always require a manual decision.
class FolderComparison {
  final Endpoint left, right;
  final tasks = <CopyTask>[];
  final conflicts = <String>[], copies = <String>[], matches = <String>[];
  bool cancelled = false;
  int seen = 0;
  FolderComparison(this.left, this.right);
  void _check() {
    if (cancelled) throw const Problem('Comparison stopped.');
    if (seen > 100000) {
      throw const Problem('Choose smaller folders to compare.');
    }
  }

  Future<Map<String, Entry>> _list(Endpoint dir) async {
    _check();
    final map = <String, Entry>{};
    for (final entry in await dir.list(true)) {
      if (entry.name.toLowerCase() == binName) continue;
      validateName(entry.name);
      final key = entry.name.toLowerCase();
      if (map.containsKey(key)) {
        throw const Problem(
          'Ambiguous names differing only by case. Rename before comparing.',
        );
      }
      map[key] = entry;
      seen++;
    }
    _check();
    return map;
  }

  Future<void> sync() async {
    if (!left.writable ||
        !right.writable ||
        left.disk == null && right.disk == null) {
      throw const Problem(
        'Use writable folders with at least one local location.',
      );
    }
    if (left.disk != null &&
        right.disk != null &&
        (p.equals(left.path, right.path) ||
            p.isWithin(left.path, right.path) ||
            p.isWithin(right.path, left.path))) {
      throw const Problem('Choose two separate folders.');
    }
    await _compare(left, right, '', 0);
  }

  Future<void> _compare(
    Endpoint a,
    Endpoint b,
    String prefix,
    int depth,
  ) async {
    if (depth > 96) throw const Problem('Folder nesting too deep.');
    final first = await _list(a), second = await _list(b);
    final send = <Entry>[], get = <Entry>[];
    for (final key in {...first.keys, ...second.keys}) {
      _check();
      final x = first[key], y = second[key];
      final path = '$prefix${(x ?? y!).name}';
      if (x == null) {
        get.add(y!);
        copies.add('←  $path');
      } else if (y == null) {
        send.add(x);
        copies.add('→  $path');
      } else if (x.name != y.name || x.folder != y.folder) {
        conflicts.add(path);
      } else if (x.folder) {
        await _compare(a.enter(x), b.enter(y), '$path/', depth + 1);
      } else if (x.size != y.size ||
          await _digest((location: a, item: x, path: path)) !=
              await _digest((location: b, item: y, path: path))) {
        conflicts.add(path);
      }
    }
    if (send.isNotEmpty) tasks.add(CopyTask(a, b, send));
    if (get.isNotEmpty) tasks.add(CopyTask(b, a, get));
  }

  Future<List<_Node>> _walk(Endpoint dir, String prefix, int depth) async {
    if (depth > 96) throw const Problem('Folder nesting too deep.');
    final out = <_Node>[];
    for (final item in (await _list(dir)).values) {
      final path = '$prefix${item.name}';
      if (item.folder) {
        out.addAll(await _walk(dir.enter(item), '$path/', depth + 1));
      } else if (item.size > 0) {
        out.add((location: dir, item: item, path: path));
      }
    }
    return out;
  }

  Future<void> duplicates() async {
    final a = await _walk(left, '', 0);
    final b = await _walk(right, '', 0);
    final sizes = b.map((f) => f.item.size).toSet();
    final candidates = <int>{};
    final keys = <String, String>{};
    for (final node in a) {
      _check();
      if (!sizes.contains(node.item.size)) continue;
      candidates.add(node.item.size);
      keys[await _digest(node)] = node.path;
    }
    for (final node in b) {
      _check();
      if (!candidates.contains(node.item.size)) continue;
      final match = keys[await _digest(node)];
      if (match != null) matches.add('$match  ↔  ${node.path}');
    }
  }
}

/// Pull only pictures and videos from an explicitly selected phone. Names and
/// directory components are checked again before each local filesystem write.
Future<int> backupCamera(
  PhoneFiles source,
  Device device,
  Library disk,
  String folder,
) async {
  if (device.state != DeviceState.ready) {
    throw const Problem('Unlock the selected device.');
  }
  disk.folder(folder);
  final dcim = (await source.list(
    device,
    null,
  )).where((e) => e.folder && e.name.toUpperCase() == 'DCIM').firstOrNull;
  if (dcim == null) {
    throw const Problem('No accessible DCIM folder on this phone.');
  }
  var count = 0;
  Future<void> copy(Entry parent, String dest, int depth) async {
    if (depth > 48) throw const Problem('Camera folder is nested too deeply.');
    for (final item in await source.list(device, parent)) {
      if (item.name.startsWith('.')) continue;
      validateName(item.name);
      final path = p.join(dest, item.name);
      disk.check(path);
      if (item.folder) {
        if (disk.type(path) == FileSystemEntityType.notFound) {
          disk.create(dest, item.name, isFolder: true);
        }
        disk.folder(path);
        await copy(item, path, depth + 1);
      } else if ({Kind.image, Kind.video}.contains(kindOf(item.name)) &&
          disk.type(path) == FileSystemEntityType.notFound) {
        await importFromPhone(source, device, item, disk, dest);
        count++;
      }
    }
  }

  await copy(dcim, folder, 0);
  return count;
}
