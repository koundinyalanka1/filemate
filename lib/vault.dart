import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;

import 'library.dart';

final _aes = AesGcm.with256bits();
List<int> _random(int n) {
  final random = Random.secure();
  return List.generate(n, (_) => random.nextInt(256));
}

Future<List<int>> _derive(String password, List<int> salt) =>
    Isolate.run(() async {
      final kdf = Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: 600000,
        bits: 256,
      );
      final key = await kdf.deriveKeyFromPassword(
        password: password,
        nonce: salt,
      );
      return key.extractBytes();
    });
Future<List<int>> _seal(SecretKey key, List<int> data, String id) async =>
    (await _aes.encrypt(
      data,
      secretKey: key,
      aad: utf8.encode(id),
    )).concatenation();
Future<List<int>> _open(SecretKey key, List<int> data, String id) async {
  try {
    return await _aes.decrypt(
      SecretBox.fromConcatenation(data, nonceLength: 12, macLength: 16),
      secretKey: key,
      aad: utf8.encode(id),
    );
  } on SecretBoxAuthenticationError {
    throw const Problem('Wrong password or damaged vault.');
  }
}

class Vault {
  final Directory folder;
  Vault(this.folder);
  File get header => File(p.join(folder.path, 'key.v1'));
  Future<VaultSession> unlock(String password, {bool create = false}) async {
    if (create) {
      if (password.length < 12) {
        throw const Problem('Use at least 12 characters.');
      }
      await folder.create(recursive: true);
      final salt = _random(16);
      final key = await _derive(password, salt);
      final box = await _seal(SecretKey(key), _random(32), 'Filemate 1');
      await header.create(exclusive: true);
      await header.writeAsBytes([...salt, ...box], flush: true);
      return withKey(key);
    }
    final data = await header.readAsBytes();
    if (data.length != 76) throw const Problem('Damaged vault header.');
    return withKey(await _derive(password, data.sublist(0, 16)));
  }

  Future<VaultSession> withKey(List<int> key) async {
    final data = await header.readAsBytes();
    final secret = await _open(SecretKey(key), data.sublist(16), 'Filemate 1');
    return VaultSession._(folder, SecretKey(secret), key);
  }
}

typedef VaultEntry = ({String id, String name, int size});
const _block = 1024 * 1024;

class VaultSession {
  final Directory _folder;
  final SecretKey _key;
  final List<int> wrappingKey;
  VaultSession._(this._folder, this._key, this.wrappingKey);

  Future<void> store(Library disk, String path) async {
    final file = disk.entity(path) as File;
    final before = await file.stat();
    validateName(p.basename(path));
    final id = base64UrlEncode(_random(18));
    final temp = File(p.join(_folder.path, '$id.part'));
    await temp.create(exclusive: true);
    try {
      final output = await temp.open(mode: FileMode.write);
      try {
        final meta = await _seal(
          _key,
          utf8.encode(jsonEncode([p.basename(path), before.size])),
          id,
        );
        await output.writeFrom(
          (ByteData(4)..setUint32(0, meta.length)).buffer.asUint8List(),
        );
        await output.writeFrom(meta);
        final input = await file.open();
        try {
          for (var offset = 0; offset < before.size; offset += _block) {
            final bytes = await input.read(min(_block, before.size - offset));
            if (bytes.length != min(_block, before.size - offset)) {
              throw const Problem('Source changed.');
            }
            await output.writeFrom(await _seal(_key, bytes, '$id/$offset'));
          }
        } finally {
          await input.close();
        }
        final after = await file.stat();
        if (before.size != after.size || before.modified != after.modified) {
          throw const Problem('Source changed.');
        }
        await output.flush();
      } finally {
        await output.close();
      }
      await temp.rename(p.join(_folder.path, '$id.box'));
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      rethrow;
    }
  }

  File _file(String id) {
    if (!RegExp(r'^[\w-]{24}$').hasMatch(id)) {
      throw const Problem('Invalid entry.');
    }
    final file = File(p.join(_folder.path, '$id.box'));
    if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const Problem('Entry unavailable.');
    }
    return file;
  }

  Future<VaultEntry> _metadata(String id, RandomAccessFile input) async {
    final n = ByteData.sublistView(await input.read(4)).getUint32(0);
    if (n < 28 || n > 4096) throw const Problem('Invalid header.');
    final meta = jsonDecode(
      utf8.decode(await _open(_key, await input.read(n), id)),
    );
    validateName(meta[0]);
    return (id: id, name: meta[0] as String, size: meta[1] as int);
  }

  Future<List<VaultEntry>> entries() async {
    final items = <VaultEntry>[];
    await for (final item in _folder.list(followLinks: false)) {
      if (item is! File || !item.path.endsWith('.box')) continue;
      final input = await item.open();
      try {
        items.add(
          await _metadata(p.basenameWithoutExtension(item.path), input),
        );
      } finally {
        await input.close();
      }
    }
    return items;
  }

  Future<void> remove(String id) => _file(id).delete();
  Future<String> export(String id, Library disk, String destination) async {
    disk.folder(destination);
    final input = await _file(id).open();
    try {
      final info = await _metadata(id, input);
      final stage = await Directory(destination)
          .createTemp('.filemate-export-');
      try {
        final temp = File(p.join(stage.path, 'data'));
        final output = await temp.open(mode: FileMode.write);
        try {
          for (var offset = 0; offset < info.size; offset += _block) {
            final n = min(_block, info.size - offset) + 28;
            final data = await input.read(n);
            if (data.length != n) throw const Problem('Truncated vault entry.');
            await output.writeFrom(await _open(_key, data, '$id/$offset'));
          }
          if (await input.position() != await input.length()) {
            throw const Problem('Unexpected vault data.');
          }
        } finally {
          await output.close();
        }
        disk.folder(destination);
        final out = uniquePath(p.join(destination, info.name));
        await temp.rename(out);
        return out;
      } finally {
        await stage.delete(recursive: true);
      }
    } finally {
      await input.close();
    }
  }
}
