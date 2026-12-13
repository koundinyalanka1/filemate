import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dart_smb2/dart_smb2.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:path/path.dart' as p;

import 'library.dart';
import 'usb/devices.dart';

/// Keep the remote namespace independent of the desktop's path separator.
/// A verified fingerprint is required before the SSH password is sent.
class FileServer implements PhoneWriter {
  final Uri url;
  final String user, password, pin;
  final bool encrypt;
  FileServer(
    String address,
    this.user,
    this.password, {
    this.pin = '',
    this.encrypt = true,
  }) : url = location(address) {
    if (!smb &&
        (user.isEmpty ||
            !RegExp(r'^SHA256:[a-zA-Z0-9+/]{43}$').hasMatch(pin))) {
      throw const Problem(
        'Enter a username and the server’s SHA256 host key fingerprint.',
      );
    }
  }
  bool get smb => url.scheme == 'smb';
  static Uri location(String address) {
    final uri = Uri.tryParse(address);
    if (uri == null ||
        !['smb', 'sftp'].contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri.hasQuery ||
        uri.port > 65535 ||
        uri.scheme == 'smb' &&
            (uri.hasPort ||
                uri.pathSegments.where((s) => s.isNotEmpty).isEmpty)) {
      throw const Problem(
        'Enter an smb://host/share or sftp://host/folder URL without credentials.',
      );
    }
    for (final segment in uri.pathSegments.where((e) => e.isNotEmpty)) {
      validateName(segment);
    }
    return uri;
  }

  String get root => smb
      ? url.pathSegments.skip(1).where((e) => e.isNotEmpty).join('/')
      : '/${url.pathSegments.where((s) => s.isNotEmpty).join('/')}';
  Device get device =>
      (id: url.toString(), name: url.host, state: DeviceState.ready);
  @override
  Future<List<Device>> discover() async => [device];
  SSHClient? _ssh;
  SftpClient? _sftp;
  Smb2Pool? _pool;
  Future<void>? _opening;
  Future<void> _open() async {
    if (smb) {
      _pool = await Smb2Pool.connect(
        host: url.host,
        share: url.pathSegments.first,
        user: user,
        password: password,
        workers: 2,
        signing: true,
        seal: encrypt,
      );
    } else {
      final socket = await SSHSocket.connect(
        url.host,
        url.hasPort ? url.port : 22,
        timeout: const Duration(seconds: 12),
      );
      final client = _ssh = SSHClient(
        socket,
        username: user,
        onPasswordRequest: () => password,
        onVerifyHostKeyBlob: (_, _, key) =>
            'SHA256:${base64.encode(sha256.convert(key).bytes).replaceAll('=', '')}' ==
            pin,
      );
      _sftp = await client.sftp().timeout(const Duration(seconds: 25));
    }
  }

  Future<void> _ensure() async {
    try {
      await (_opening ??= _open());
    } catch (_) {
      await release();
      throw Problem(
        smb
            ? 'Check the server, share, SMB security and account.'
            : 'Check the address, SSH host fingerprint and login.',
      );
    }
  }

  @override
  Future<void> release() async {
    _opening = null;
    _ssh?.close();
    _ssh = null;
    _sftp = null;
    final pool = _pool;
    _pool = null;
    await pool?.disconnect();
  }

  String _path(Entry? item) {
    if (item == null) return root;
    final path = item.id;
    final relative = p.posix.relative(path, from: root.isEmpty ? '.' : root);
    if (path != p.posix.join(root, relative) ||
        relative.startsWith('/') ||
        relative.split('/').any((s) => !visibleName(s) || s.contains(r'\'))) {
      throw const Problem('Invalid server path.');
    }
    return path;
  }

  String _child(Entry? parent, String name) {
    validateName(name);
    return p.posix.join(_path(parent), name);
  }

  @override
  Future<List<Entry>> list(Device device, Entry? parent) async {
    await _ensure();
    final dir = _path(parent);
    final files = <Entry>[];
    void add(String name, bool folder, int size, int stamp) {
      if (!visibleName(name) || name.contains(r'\')) return;
      files.add((
        name: name,
        id: p.posix.join(dir, name),
        folder: folder,
        size: folder ? 0 : size,
        modified: stamp,
      ));
    }

    if (smb) {
      for (final f in await _pool!.listDirectory(dir)) {
        if (f.isFile || f.isDirectory) {
          add(
            f.name,
            f.isDirectory,
            f.size,
            f.stat.modified.millisecondsSinceEpoch ~/ 1000,
          );
        }
      }
    } else {
      for (final f in await _sftp!.listdir(dir)) {
        if (f.attr.isDirectory || f.attr.isFile) {
          add(
            f.filename,
            f.attr.isDirectory,
            f.attr.size ?? -1,
            f.attr.modifyTime ?? 0,
          );
        }
      }
    }
    return files;
  }

  @override
  Future<void> receive(Device device, Entry file, String target) async {
    await _ensure();
    if (smb) {
      await _pool!.downloadToFile(_path(file), target);
    } else {
      final out = File(target).openWrite();
      try {
        await _sftp!.download(_path(file), out);
      } finally {
        await out.close();
      }
    }
    if (file.size >= 0 && await File(target).length() != file.size) {
      throw const Problem('Incomplete download.');
    }
  }

  @override
  Future<Entry> upload(
    Device device,
    Entry? parent,
    String name,
    File source,
  ) async {
    await _ensure();
    final dest = _child(parent, name);
    final tmp = _child(
      parent,
      '.filemate-${base64Url.encode(List.generate(18, (_) => Random.secure().nextInt(256)))}',
    );
    if (smb) {
      await _pool!.uploadFile(source.path, tmp);
      try {
        await _pool!.rename(tmp, dest);
      } catch (_) {
        await _pool!.deleteFile(tmp);
        rethrow;
      }
    } else {
      final file = await _sftp!.open(
        tmp,
        mode:
            SftpFileOpenMode.write |
            SftpFileOpenMode.create |
            SftpFileOpenMode.exclusive,
      );
      try {
        try {
          await file.write(source.openRead().map(Uint8List.fromList)).done;
        } finally {
          await file.close();
        }
        await _sftp!.rename(tmp, dest);
      } catch (_) {
        await _sftp!.remove(tmp);
        rethrow;
      }
    }
    return (await list(device, parent)).singleWhere((f) => f.name == name);
  }

  @override
  Future<Entry> mkdir(Device device, Entry? parent, String name) async {
    await _ensure();
    final dest = _child(parent, name);
    if (smb) {
      await _pool!.mkdir(dest);
    } else {
      await _sftp!.mkdir(dest);
    }
    return (id: dest, name: name, folder: true, size: 0, modified: 0);
  }

  @override
  Future<void> remove(Device device, Entry entry) async {
    await _ensure();
    final id = _path(entry);
    if (smb) {
      await (entry.folder ? _pool!.rmdir(id) : _pool!.deleteFile(id));
    } else {
      await (entry.folder ? _sftp!.rmdir(id) : _sftp!.remove(id));
    }
  }

  @override
  Future<void> move(Device device, Entry entry, Entry? parent) async {
    await _ensure();
    final dest = _child(parent, entry.name);
    if (smb) {
      await _pool!.rename(_path(entry), dest);
    } else {
      await _sftp!.rename(_path(entry), dest);
    }
  }
}
