import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:crypto/crypto.dart';

import 'library.dart';
import 'nearby.dart';
import 'usb/devices.dart';

/// Read-only adapter for one short-lived share. The sender never supplies
/// filesystem paths or URLs. Only numbered resources on this host are read.
class PeerFiles implements PhoneFiles {
  final Uri _origin;
  final Device device;
  final String _token;
  static const _timeout = Duration(seconds: 12);
  static const _invalid = Problem('The sender returned an invalid response.');
  final String? pin;
  final String? clipboard;
  PeerFiles._(this._origin, this.device, this._token, this.pin, this.clipboard);

  static Future<PeerFiles> connect(
    Uri server,
    String name,
    String code, {
    String? pin,
  }) async {
    final ip = InternetAddress.tryParse(server.host);
    if (!(server.scheme == 'https' &&
                pin != null &&
                RegExp(r'^[a-f0-9]{64}$').hasMatch(pin) ||
            server.scheme == 'http' && ip?.isLoopback == true && pin == null) ||
        server.userInfo.isNotEmpty ||
        ip == null ||
        !(ip.isLoopback || privateAddress(ip)) ||
        server.path != '/' ||
        server.hasQuery ||
        server.hasFragment ||
        !RegExp(r'^[0-9]{8}$').hasMatch(code)) {
      throw const Problem(
        'Select a nearby sender and enter its eight-digit code.',
      );
    }
    final reply = await _request(
      server.resolve('/filemate/pair'),
      _json,
      code: code,
      pin: pin,
    );
    if (reply is! Map) throw _invalid;
    final token = reply['token'];
    if (token is! String || !RegExp(r'^[a-zA-Z0-9_-]{32}$').hasMatch(token)) {
      throw _invalid;
    }
    final device = (id: server.origin, name: name, state: DeviceState.ready);
    final text = reply['clipboard'];
    if (text != null && (text is! String || text.length > 64000)) {
      throw _invalid;
    }
    return PeerFiles._(server, device, token, pin, text);
  }

  static Future<T> _request<T>(
    Uri url,
    Future<T> Function(HttpClientResponse) read, {
    String? code,
    String? pin,
  }) async {
    final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..connectionTimeout = _timeout
      ..autoUncompress = false
      ..findProxy = ((_) => "DIRECT")
      ..badCertificateCallback = (cert, host, port) =>
          pin != null &&
          host == url.host &&
          port == url.port &&
          sha256.convert(cert.der).toString() == pin;
    try {
      final request = await client
          .openUrl(code == null ? 'GET' : 'POST', url)
          .timeout(_timeout);
      request.followRedirects = false;
      if (code != null) request.headers.set('X-Filemate-Code', code);
      final response = await request.close().timeout(_timeout);
      if (response.statusCode != 200) {
        throw Problem(switch (response.statusCode) {
          403 => 'Incorrect code. Check the sender’s screen.',
          429 => 'Too many attempts. Start a new share on the sender.',
          _ => 'This share has ended or the file changed. Ask the sender to share again.',
        });
      }
      return await read(response);
    } on HandshakeException {
      throw const Problem('The sender’s certificate does not match.');
    } on SocketException {
      throw const Problem(
        'Cannot reach the sender. Check Wi-Fi and keep the share open.',
      );
    } on HttpException {
      throw const Problem('The connection to the sender closed.');
    } on TimeoutException {
      throw const Problem('The sender stopped responding.');
    } on FormatException {
      throw _invalid;
    } finally {
      client.close(force: true);
    }
  }

  static Future<Object?> _json(HttpClientResponse response) async {
    final data = BytesBuilder(copy: false);
    await for (final bytes in response.timeout(_timeout)) {
      if (data.length + bytes.length > 4 * 1024 * 1024) throw _invalid;
      data.add(bytes);
    }
    return jsonDecode(utf8.decode(data.takeBytes()));
  }

  /// Senders list single names. Anything that leads elsewhere is a trick.
  static bool _isPath(String name) =>
      name.isEmpty || name == '.' || name == '..' || name.contains('/');

  /// Files are fetched by number, so a name is only a label. Show the one the
  /// file will be saved under, whatever the sender's system allowed. Those that
  /// need no change keep their own, even next to one that would now match.
  static List<Entry> _labelled(List<Entry> entries) {
    final kept = {
      for (final entry in entries)
        if (safeName(entry.name) == entry.name) entry.name.toLowerCase(),
    };
    final used = <String>{};
    final suffixes = <String, int>{};
    String label(String name) {
      final safe = safeName(name), key = safe.toLowerCase();
      var label = safe;
      while (label != name && kept.contains(label.toLowerCase()) ||
          !used.add(label.toLowerCase())) {
        final n = suffixes.update(key, (i) => i + 1, ifAbsent: () => 2);
        label = '${p.withoutExtension(safe)} ($n)${p.extension(safe)}';
      }
      return label;
    }

    return [
      for (final (:id, :name, :folder, :size, :modified) in entries)
        (
          id: id,
          name: label(name),
          folder: folder,
          size: size,
          modified: modified,
        ),
    ];
  }

  @override
  Future<List<Device>> discover() async => [device];

  @override
  Future<List<Entry>> list(Device device, Entry? parent) async {
    if (device != this.device || parent != null && !parent.folder) {
      throw _invalid;
    }
    final data = await _request(
      _origin.resolve('/$_token/files'),
      _json,
      pin: pin,
    );
    if (data is! List || data.length > 10000) throw _invalid;
    final entries = <Entry>[];
    final prefix = parent?.id ?? '';
    final folders = <String>{};
    for (final (index, value) in data.indexed) {
      if (value is! Map) throw _invalid;
      final dirs = value['dirs'] ?? [];
      if (dirs is! List || dirs.length > 128) throw _invalid;
      var keyPath = '';
      for (final part in dirs) {
        if (part is! String || _isPath(part)) throw _invalid;
        final next = '$keyPath/$part';
        if (keyPath == prefix && folders.add(next)) {
          entries.add((
            id: next,
            name: part,
            folder: true,
            size: 0,
            modified: 0,
          ));
        }
        keyPath = next;
      }
      if (keyPath != prefix) continue;
      final name = value['name'],
          size = value['size'],
          modified = value['modified'];
      if (name is! String ||
          _isPath(name) ||
          size is! int ||
          size < 0 ||
          modified is! int ||
          modified.abs() > 8640000000000) {
        throw _invalid;
      }
      entries.add((
        id: index.toString(),
        name: name,
        folder: false,
        size: size,
        modified: modified,
      ));
    }
    return _labelled(entries);
  }

  @override
  Future<void> receive(Device device, Entry file, String target) async {
    if (device != this.device ||
        file.folder ||
        !RegExp(r'^[0-9]{1,5}$').hasMatch(file.id)) {
      throw _invalid;
    }
    await _request(_origin.resolve('/$_token/${file.id}'), (response) async {
      if (response.contentLength != file.size) throw _invalid;
      await response.timeout(_timeout).pipe(File(target).openWrite());
      if (await File(target).length() != file.size) throw _invalid;
    }, pin: pin);
  }

  @override
  Future<void> release() async {}
}
