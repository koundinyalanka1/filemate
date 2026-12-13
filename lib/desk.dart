import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'browser.dart';
import 'library.dart';
import 'usb/devices.dart';
import 'usb/transfer.dart';

/// Every navigation produces a new location. A queued task keeps its original
/// endpoints even if the user switches tabs before the transfer starts.
class Endpoint {
  final Library? disk;
  final String path;
  final PhoneFiles? remote;
  final Device? device;
  final List<Entry> trail;
  final Connection mode;
  Endpoint.local(Library library, [String? folder])
    : disk = library,
      path = folder ?? library.root,
      remote = null,
      device = null,
      trail = const [],
      mode = Connection.webdav;
  Endpoint.server(
    PhoneFiles files,
    Device server, {
    this.trail = const [],
    this.mode = Connection.webdav,
  }) : remote = files,
       device = server,
       disk = null,
       path = '';
  bool get root => disk == null ? trail.isEmpty : path == disk!.root;
  bool get writable =>
      disk != null ||
      remote is PhoneWriter && (mode != Connection.mtp || !root);
  String get title =>
      disk != null ? p.basename(path) : trail.lastOrNull?.name ?? device!.name;
  String get label => disk != null
      ? path
      : [device!.name, ...trail.map((e) => e.name)].join(' / ');
  Endpoint enter(Entry file) => disk != null
      ? Endpoint.local(disk!, file.id)
      : Endpoint.server(remote!, device!, mode: mode, trail: [...trail, file]);
  Endpoint get up => root
      ? this
      : disk != null
      ? Endpoint.local(disk!, p.dirname(path))
      : Endpoint.server(
          remote!,
          device!,
          mode: mode,
          trail: trail.sublist(0, trail.length - 1),
        );
  Future<List<Entry>> list(bool hidden) async {
    final items = disk == null
        ? (await remote!.list(
            device!,
            trail.lastOrNull,
          )).where((item) => hidden || !item.name.startsWith('.')).toList()
        : await _local(disk!, path, hidden);
    return items..sort(
      (a, b) => a.folder == b.folder
          ? a.name.toLowerCase().compareTo(b.name.toLowerCase())
          : a.folder
          ? -1
          : 1,
    );
  }

  static Future<List<Entry>> _local(Library disk, String path, bool hidden) =>
      worker(
        disk,
        (fs) => [
          for (final f in fs.list(path, hidden: hidden).items)
            (
              id: f.path,
              name: f.name,
              folder: f.folder,
              size: f.size,
              modified: f.modified.millisecondsSinceEpoch ~/ 1000,
            ),
        ],
      );
}

class CopyTask {
  final Endpoint from, to;
  final List<Entry> pending;
  final int total;
  final int? size;
  final watch = Stopwatch();
  TransferProgress? progress;
  bool held = false, running = false;
  String? failure;
  int finished = 0, completedBytes = 0;
  CopyTask(this.from, this.to, List<Entry> files)
    : pending = files.toList(),
      total = files.length,
      size = files.any((e) => e.folder || e.size < 0)
          ? null
          : files.fold<int>(0, (n, f) => n + f.size);
  bool get complete => pending.isEmpty;
  int get bytes => completedBytes + (progress?.bytes ?? 0);
  int get rate => watch.elapsedMilliseconds < 200
      ? 0
      : (bytes * 1000 ~/ watch.elapsedMilliseconds);
  String get status => complete
      ? 'Completed'
      : failure != null
      ? failure!
      : held
      ? 'Paused'
      : running
      ? 'Copying'
      : 'Queued';
  Future<Batch> transfer(TransferProgress job) async {
    if (!to.writable) throw const Problem('Select a writable folder.');
    if (from.disk != null && to.disk != null) {
      return to.disk!.pasteItems(
        pending.map((e) => e.id).toList(),
        to.path,
        false,
        from: from.disk,
        progress: job,
      );
    }
    if (to.disk != null) {
      final clip = PhoneClip(
        from.remote!,
        from.device!,
        from.mode,
        from.trail,
        pending,
        false,
      );
      return RemoteTransfer(
        from.remote!,
        from.device!,
        job,
      ).download(clip, to.disk!, to.path, reopen: true);
    }
    if (from.disk != null) {
      return RemoteTransfer(to.remote!, to.device!, job).upload(
        from.disk!,
        pending.map((e) => e.id).toList(),
        to.trail.lastOrNull,
      );
    }
    throw const Problem('Use a local folder on one side.');
  }
}

class CopyQueue extends ChangeNotifier {
  final tasks = <CopyTask>[];
  CopyTask? active;
  void enqueue(CopyTask task) {
    if (task.pending.isEmpty) return;
    tasks.add(task);
    notifyListeners();
    _next();
  }

  void pause(CopyTask task) {
    task.held = !task.held;
    task.progress?.pause(task.held);
    if (task.running) {
      if (task.held) {
        task.watch.stop();
      } else {
        task.watch.start();
      }
    }
    notifyListeners();
    _next();
  }

  void cancel(CopyTask task) {
    if (task.running) {
      task.progress!.stop();
    } else {
      tasks.remove(task);
    }
    notifyListeners();
  }

  void retry(CopyTask task) {
    if (task.running || task.complete) return;
    task.failure = null;
    task.held = false;
    _next();
  }

  Future<void> _next() async {
    if (active != null) return;
    final task = tasks
        .where((e) => !e.complete && !e.held && e.failure == null)
        .firstOrNull;
    if (task == null) return;
    active = task;
    final job = TransferProgress(task.pending.length, false);
    task.progress = job;
    task.running = true;
    task.watch.start();
    job.addListener(notifyListeners);
    notifyListeners();
    try {
      final result = await task.transfer(job);
      task.pending.removeWhere(
        (item) => result.done.containsKey(
          task.from.disk == null ? item.name : item.id,
        ),
      );
      task.finished = task.total - task.pending.length;
      task.completedBytes += job.bytes;
      if (!task.complete) task.failure = result.failure ?? 'Copy incomplete';
    } catch (e) {
      task.failure = explain(e);
    } finally {
      task.watch.stop();
      task.running = false;
      task.progress = null;
      job.dispose();
      active = null;
      notifyListeners();
      _next();
    }
  }
}
