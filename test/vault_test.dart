import 'dart:io';

import 'package:filemate/library.dart';
import 'package:filemate/vault.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('vault encrypts names and chunks, authenticates keys, rejects damaged exports', () async {
    final temp = Directory.systemTemp.createTempSync();
    addTearDown(() => temp.deleteSync(recursive: true));
    final fs = Library(temp.path);
    final path = fs.create(fs.root, 'secret.txt');
    final text = 'secret.txt' * 110000;
    File(path).writeAsStringSync(text);
    final vault = Vault(Directory(p.join(fs.root, 'locker')));
    final session = await vault.unlock('espresso day trip', create: true);
    await expectLater(
      vault.withKey(List.filled(32, 0)),
      throwsA(isA<Problem>()),
    );
    await session.store(fs, path);
    final reopened = await vault.withKey(session.wrappingKey);
    final entry = (await reopened.entries()).single;
    expect(entry.name, 'secret.txt');
    expect(
      File(await reopened.export(entry.id, fs, fs.root)).readAsStringSync(),
      text,
    );
    final raw = File(p.join(vault.folder.path, '${entry.id}.box'));
    final bytes = raw.readAsBytesSync();
    expect(String.fromCharCodes(bytes), isNot(contains('secret.txt')));
    bytes.last ^= 1;
    raw.writeAsBytesSync(bytes);
    await expectLater(
      reopened.export(entry.id, fs, fs.root),
      throwsA(isA<Problem>()),
    );
    expect(fs.list(fs.root).items.length, 3);
    await reopened.remove(entry.id);
    expect(await session.entries(), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
