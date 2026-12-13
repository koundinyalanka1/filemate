part of 'browser.dart';

/// Lives on the UI isolate. The I/O worker only gets a SendPort.
class TransferProgress extends ChangeNotifier {
  final int total;
  final bool move;
  int done = 0, bytes = 0;
  String name = '';
  bool stopping = false;
  bool paused = false;
  Completer<void>? _gate;
  Future<void> waitForResume() async {
    await _gate?.future;
    check();
  }

  void pause(bool value) {
    if (stopping || value == paused) return;
    paused = value;
    if (value) {
      _gate = Completer<void>();
    } else {
      _gate?.complete();
      _gate = null;
    }
    _stop?.send(value ? 'pause' : 'resume');
    notifyListeners();
  }

  SendPort? _stop;
  TransferProgress(this.total, this.move);

  void update(int completed, int transferred, String current) {
    done = completed;
    bytes = transferred;
    name = current;
    notifyListeners();
  }

  void stop() {
    pause(false);
    stopping = true;
    _stop?.send(true);
    notifyListeners();
  }

  void check() {
    if (stopping) throw const Problem('Transfer stopped.');
  }
}

Future<Batch> _paste(
  Library disk,
  Library from,
  List<String> paths,
  String directory,
  bool move,
  TransferProgress? progress,
) async {
  progress?.check();
  final messages = ReceivePort();
  messages.listen((message) {
    if (message is SendPort) {
      progress?._stop = message;
      if (progress?.paused == true) message.send('pause');
      if (progress?.stopping == true) message.send(true);
    } else if (message is (int, int, String)) {
      progress?.update(message.$1, message.$2, message.$3);
    }
  });
  try {
    return await _startPaste(
      disk,
      from,
      paths,
      directory,
      move,
      messages.sendPort,
    );
  } finally {
    messages.close();
    progress?._stop = null;
  }
}

Future<Batch> _startPaste(
  Library disk,
  Library from,
  List<String> paths,
  String directory,
  bool move,
  SendPort updates,
) => Isolate.run(
  () => _LocalPaste(disk, from, directory, move, updates).run(paths),
);

class _LocalPaste {
  final Library disk, from;
  final String directory;
  final bool move;
  final SendPort updates;
  final result = Batch();
  final active = <File>{};
  bool stopped = false;
  Completer<void>? gate;
  Future<void> ready() async {
    await gate?.future;
    check();
  }

  int transferred = 0;
  String current = '';
  Directory? stage;
  _LocalPaste(this.disk, this.from, this.directory, this.move, this.updates);

  void report() {
    var bytes = transferred;
    for (final file in active) {
      final length = file.statSync().size;
      if (length > 0) bytes += length;
    }
    updates.send((result.done.length, bytes, current));
  }

  void check() {
    if (stopped) throw const Problem('Transfer stopped.');
  }

  Future<Batch> run(List<String> paths) async {
    disk.folder(directory);
    final control = ReceivePort()
      ..listen((command) {
        if (command == 'pause') {
          gate ??= Completer<void>();
        } else {
          if (command == true) stopped = true;
          gate?.complete();
          gate = null;
        }
      });
    updates.send(control.sendPort);
    final timer = Timer.periodic(
      const Duration(milliseconds: 160),
      (_) => report(),
    );
    var index = 0;
    Future<void> next() async {
      while (index < paths.length && result.failure == null) {
        final i = index++;
        final path = paths[i];
        try {
          await ready();
          current = p.basename(path);
          if (i == 0) report();
          result.done[path] = await one(path, i, paths.length == 1 ? 3 : 1);
          if (i % 32 == 31) await Future<void>.delayed(Duration.zero);
        } catch (e) {
          result.failure ??= '${p.basename(path)} · ${explain(e)}';
        }
      }
    }

    try {
      // Serial renames avoid extra filesystem work. A copy uses up to three
      // native I/O requests, across selections or inside one folder.
      await Future.wait(List.generate(move ? 1 : 3, (_) => next()));
      return result;
    } finally {
      timer.cancel();
      control.close();
      report();
      if (stage?.existsSync() == true) stage!.deleteSync(recursive: true);
    }
  }

  Future<String> one(String path, int i, int width) async {
    final source = from.entity(path);
    if (source is Directory &&
        (p.equals(path, directory) || p.isWithin(path, directory))) {
      throw const Problem('A folder cannot go inside itself.');
    }
    final target = p.join(directory, p.basename(path));
    if (move) {
      if (p.equals(p.dirname(path), directory)) return path;
      try {
        return source.renameSync(uniquePath(target)).path;
      } on FileSystemException catch (e) {
        // Only fall back for EXDEV / ERROR_NOT_SAME_DEVICE.
        if (e.osError?.errorCode != (Platform.isWindows ? 17 : 18)) rethrow;
      }
    }
    // One private staging directory per batch, even for thousands of files.
    stage ??= Directory(directory).createTempSync('.filemate-copy-');
    final part = p.join(stage!.path, '$i');
    if (source is File) {
      await copyFile(source, part);
    } else {
      await copyTree(source as Directory, part, width);
    }
    await ready();
    if (move) verifyCopy(path, part);
    disk.folder(directory);
    final dest = uniquePath(target);
    disk.entity(part).renameSync(dest);
    if (move) {
      // Keep a recoverable original on the source volume for cross-drive cuts.
      try {
        from.trash(path);
      } on FileSystemException {
        throw const Problem(
          'Copied, but the source could not be moved to Trash. Both copies remain.',
        );
      }
    }
    return dest;
  }

  Future<void> copyFile(File source, String target) async {
    await ready();
    current = p.basename(source.path);
    final file = File(target);
    final size = source.lengthSync();
    active.add(file);
    try {
      final modified = source.lastModifiedSync();
      if (size < 8 * 1024 * 1024) {
        await source.copy(target);
      } else {
        final input = await source.open();
        try {
          final output = await file.open(mode: FileMode.writeOnly);
          try {
            final buffer = Uint8List(1024 * 1024);
            var offset = 0;
            while (offset < size) {
              await ready();
              final read = await input.readInto(
                buffer,
                0,
                (size - offset).clamp(0, buffer.length),
              );
              if (read == 0) throw const Problem('Source changed during copy.');
              await output.writeFrom(buffer, 0, read);
              offset += read;
            }
          } finally {
            await output.close();
          }
        } finally {
          await input.close();
        }
      }
      if (file.lengthSync() != size || source.lastModifiedSync() != modified) {
        throw const Problem('File size changed during copy.');
      }
      transferred += size;
    } finally {
      active.remove(file);
    }
  }

  Future<void> copyTree(Directory root, String target, int width) async {
    final pending = [(root, target)];
    while (pending.isNotEmpty) {
      check();
      final (directory, dest) = pending.removeLast();
      Directory(dest).createSync();
      final files = <(File, String)>[];
      for (final entry in directory.listSync(followLinks: false)) {
        final name = p.basename(entry.path);
        if (name.toLowerCase() == binName && !move) continue;
        final out = p.join(dest, name);
        if (entry is Directory && name.toLowerCase() != binName) {
          pending.add((entry, out));
        } else if (entry is File &&
            from.type(entry.path) == FileSystemEntityType.file) {
          files.add((entry, out));
        } else {
          throw const Problem(
            'A link, private folder or special file cannot be copied.',
          );
        }
      }
      var index = 0;
      Future<void> next() async {
        while (index < files.length) {
          final (file, out) = files[index++];
          await copyFile(file, out);
        }
      }

      await Future.wait(List.generate(width, (_) => next()));
    }
  }
}

/// Compare actual file contents with fixed-size buffers before retiring a
/// source. Never follow links or remove a tree containing unverified extras.
void verifyCopy(String source, String copy) {
  const changed = Problem('Verification failed. The original was kept.');
  final type = FileSystemEntity.typeSync(source, followLinks: false);
  if (type != FileSystemEntity.typeSync(copy, followLinks: false)) {
    throw changed;
  }
  if (type == FileSystemEntityType.directory) {
    final entries = Directory(source).listSync(followLinks: false);
    if (entries.length != Directory(copy).listSync(followLinks: false).length) {
      throw changed;
    }
    for (final child in entries) {
      verifyCopy(child.path, p.join(copy, p.basename(child.path)));
    }
    return;
  }
  if (type != FileSystemEntityType.file) throw changed;
  final a = File(source).openSync();
  RandomAccessFile? b;
  try {
    b = File(copy).openSync();
    final size = a.lengthSync();
    if (b.lengthSync() != size) throw changed;
    final left = Uint8List(size.clamp(0, 1024 * 1024));
    final right = Uint8List(left.length);
    for (int offset = 0; offset < size; offset += left.length) {
      final count = (size - offset).clamp(0, left.length);
      if (a.readIntoSync(left, 0, count) != count ||
          b.readIntoSync(right, 0, count) != count ||
          !listEquals(left, right)) {
        throw changed;
      }
    }
    if (a.lengthSync() != size || b.lengthSync() != size) throw changed;
  } finally {
    a.closeSync();
    b?.closeSync();
  }
}
