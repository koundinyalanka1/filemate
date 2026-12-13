import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../browser.dart';
import '../library.dart';
import 'devices.dart';

String _available(String name, Set<String> used) {
  validateName(name);
  var result = name;
  for (var i = 2; !used.add(result.toLowerCase()); i++) {
    result = '${p.withoutExtension(name)} ($i)${p.extension(name)}';
  }
  validateName(result);
  return result;
}

Future<void> _compare(String a, String b) =>
    Isolate.run(() => verifyCopy(a, b));

/// Shared by both Android transports and network folders. Keep reads and
/// writes sequential on a single device. Each completed top-level item can
/// be removed from a cut clipboard independently of later failures.
class RemoteTransfer {
  final PhoneFiles source;
  final Device device;
  final TransferProgress progress;
  int _bytes = 0;
  int _done = 0;
  RemoteTransfer(this.source, this.device, this.progress);

  PhoneWriter get writer {
    if (source is! PhoneWriter) {
      throw const Problem('This location is read-only.');
    }
    return source as PhoneWriter;
  }

  void tick(String name, [int size = 0]) {
    progress.check();
    _bytes += size;
    progress.update(_done, _bytes, name);
  }

  Future<Batch> _batch<T>(
    Iterable<T> items,
    String Function(T) key,
    Future<String> Function(T) operation,
  ) async {
    final batch = Batch();
    for (final item in items.toList()) {
      try {
        await progress.waitForResume();
        final result = await operation(item);
        batch.done[key(item)] = result;
        _done++;
        progress.update(_done, _bytes, progress.name);
      } catch (e) {
        batch.failure = explain(e);
        break;
      }
    }
    return batch;
  }

  Future<void> _pull(Entry item, String target, [int depth = 0]) async {
    await progress.waitForResume();
    if (depth > 128) throw const Problem('Folder nesting is too deep.');
    tick(item.name);
    if (item.folder) {
      await Directory(target).create();
      for (final child in await source.list(device, item)) {
        validateName(child.name);
        final next = p.join(target, child.name);
        if (FileSystemEntity.typeSync(next, followLinks: false) !=
            FileSystemEntityType.notFound) {
          throw const Problem('Duplicate name in the source folder.');
        }
        await _pull(child, next, depth + 1);
      }
    } else {
      await source.receive(device, item, target);
      final size = await File(target).length();
      if (size != item.size && item.size >= 0) {
        throw const Problem('Source size changed. Retry the copy.');
      }
      tick(item.name, size);
    }
  }

  Future<Entry> _push(
    Library library,
    String path,
    Entry? parent,
    String name,
  ) async {
    await progress.waitForResume();
    tick(name);
    validateName(name);
    final item = library.entity(path);
    if (item is File) {
      final size = await item.length();
      final saved = await writer.upload(device, parent, name, item);
      if (saved.size != size) {
        throw const Problem('Upload size changed. The original was kept.');
      }
      tick(name, size);
      return saved;
    }
    final folder = await writer.mkdir(device, parent, name);
    await for (final child in (item as Directory).list(followLinks: false)) {
      await _push(library, child.path, folder, p.basename(child.path));
    }
    return folder;
  }

  // A cut requires an independent read-back, including nested and hidden
  // files. Build a post-order deletion plan only after all checks succeed.
  Future<void> _verify(
    Entry remote,
    String local,
    Directory scratch,
    List<Entry> plan,
  ) async {
    tick('Verifying ${remote.name}');
    if (remote.folder) {
      final children = await source.list(device, remote);
      final names = (await Directory(local).list(followLinks: false).toList())
          .map((child) => p.basename(child.path))
          .toSet();
      for (final child in children) {
        validateName(child.name);
        if (!names.remove(child.name)) {
          throw const Problem('The folder changed. Both copies remain.');
        }
        await _verify(child, p.join(local, child.name), scratch, plan);
      }
      if (names.isNotEmpty) {
        throw const Problem('Some files were missing. Both copies remain.');
      }
    } else {
      final file = File(p.join(scratch.path, 'check'));
      await source.receive(device, remote, file.path);
      await _compare(file.path, local);
      await file.delete();
    }
    plan.add(remote);
  }

  Future<List<Entry>> _checked(Entry remote, String local) async {
    final scratch = await Directory.systemTemp.createTemp('filemate-verify-');
    final plan = <Entry>[];
    try {
      await _verify(remote, local, scratch, plan);
      progress.check();
      return plan;
    } finally {
      await scratch.delete(recursive: true);
    }
  }

  Future<Batch> upload(
    Library library,
    List<String> paths,
    Entry? parent,
  ) async {
    final used = (await source.list(
      device,
      parent,
    )).map((e) => e.name.toLowerCase()).toSet();
    return _batch(paths, (path) => path, (path) async {
      final name = _available(p.basename(path), used);
      final remote = await _push(library, path, parent, name);
      if (progress.move) {
        await _checked(remote, path);
        library.trash(path);
      }
      return remote.id;
    });
  }

  /// An MTP session may have been closed while choosing a local folder.
  /// Rebind each breadcrumb by name before using any object handle.
  Future<List<Entry>> _resolve(PhoneClip clip, {required bool reopen}) async {
    if (clip.device != device || clip.source != source) {
      throw const Problem('Choose the original connection.');
    }
    Entry? parent = clip.parents.lastOrNull;
    if (reopen && clip.mode == Connection.mtp) {
      parent = null;
      for (final crumb in clip.parents) {
        final level = await source.list(device, parent);
        parent = level.singleWhere(
          (item) => item.name == crumb.name && item.folder,
          orElse: () =>
              throw const Problem('The source folder is unavailable.'),
        );
      }
    }
    final contents = await source.list(device, parent);
    return [
      for (final original in clip.entries)
        contents.singleWhere(
          (e) =>
              e.name == original.name &&
              e.folder == original.folder &&
              e.size == original.size &&
              e.modified == original.modified &&
              (e.id == original.id || (reopen && clip.mode == Connection.mtp)),
          orElse: () => throw const Problem(
            'The source changed. Copy or cut the item again.',
          ),
        ),
    ];
  }

  Future<Batch> download(
    PhoneClip clip,
    Library library,
    String folder, {
    bool reopen = false,
  }) async {
    library.folder(folder);
    final items = await _resolve(clip, reopen: reopen);
    return _batch(items, (item) => item.name, (item) async {
      validateName(item.name);
      final scratch = await Directory(folder).createTemp('.filemate-paste-');
      try {
        final part = p.join(scratch.path, 'content');
        await _pull(item, part);
        final plan = clip.cut ? await _checked(item, part) : <Entry>[];
        progress.check();
        library.folder(folder);
        final target = uniquePath(p.join(folder, item.name));
        await library.entity(part).rename(target);
        for (final original in plan) {
          progress.check();
          await writer.remove(device, original);
        }
        return target;
      } finally {
        await scratch.delete(recursive: true);
      }
    });
  }

  Future<Batch> within(PhoneClip clip, List<Entry> trail) async {
    final items = await _resolve(clip, reopen: false);
    final parent = trail.lastOrNull;
    final used = (await source.list(
      device,
      parent,
    )).map((e) => e.name.toLowerCase()).toSet();
    return _batch(items, (item) => item.name, (item) async {
      if (trail.any((e) => e.id == item.id)) {
        throw const Problem('A folder cannot go inside itself.');
      }
      tick(item.name);
      if (clip.cut) {
        if (clip.parents.lastOrNull?.id == parent?.id) return item.id;
        if (!used.add(item.name.toLowerCase())) {
          throw const Problem('An item with this name already exists.');
        }
        await writer.move(device, item, parent);
        return item.id;
      }
      final name = _available(item.name, used);
      final temp = await Directory.systemTemp.createTemp('filemate-relay-');
      try {
        final disk = Library(temp.path);
        final local = p.join(disk.root, name);
        await _pull(item, local);
        return (await _push(disk, local, parent, name)).id;
      } finally {
        await temp.delete(recursive: true);
      }
    });
  }
}
