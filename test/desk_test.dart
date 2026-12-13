import 'dart:io';

import 'package:filemate/desk.dart';
import 'package:filemate/library.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'queue holds jobs, retries unfinished items only and pins the destination',
    () async {
      final temp = Directory.systemTemp.createTempSync('filemate-queue');
      addTearDown(() => temp.deleteSync(recursive: true));
      final disk = Library(temp.path);
      final a = disk.create(disk.root, 'a');
      final b = disk.create(disk.root, 'b');
      final from = Endpoint.local(disk);
      final files = await from.list(false);
      final to = Endpoint.local(
        disk,
        disk.create(disk.root, 'out', isFolder: true),
      );
      final task = CopyTask(from, to, files)..held = true;
      final queue = CopyQueue()..enqueue(task);
      expect(queue.active, isNull);
      File(b).deleteSync();
      queue.pause(task);
      Future<void> wait() async {
        for (var i = 0; i < 300 && queue.active != null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(queue.active, isNull);
      }

      await wait();
      expect(task.failure, isNotNull);
      expect(task.pending.single.id, b);
      File(b).createSync();
      queue.retry(task);
      await wait();
      expect(task.complete, true);
      expect((await to.list(false)).map((e) => e.name), ['a', 'b']);
      expect(File(a).existsSync(), true);
      queue.dispose();
    },
  );
}
