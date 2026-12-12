import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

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
  PeerFiles._(this._origin, this.device, this._token);

  static Future<PeerFiles> connect(Uri server, String name, String code) async {
    final ip = InternetAddress.tryParse(server.host);
    if (server.scheme != 'http' ||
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
    );
    if (reply is! Map) throw _invalid;
    final token = reply['token'];
    if (token is! String || !RegExp(r'^[a-zA-Z0-9_-]{32}$').hasMatch(token)) {
      throw _invalid;
    }
    final device = (id: server.origin, name: name, state: DeviceState.ready);
    return PeerFiles._(server, device, token);
  }

  static Future<T> _request<T>(
    Uri url,
    Future<T> Function(HttpClientResponse) read, {
    String? code,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = _timeout
      ..autoUncompress = false
      ..findProxy = (_) => 'DIRECT';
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

  @override
  Future<List<Device>> discover() async => [device];

  @override
  Future<List<Entry>> list(Device device, Entry? parent) async {
    if (device != this.device || parent != null) throw _invalid;
    final data = await _request(_origin.resolve('/$_token/files'), _json);
    if (data is! List || data.length > 10000) throw _invalid;
    final entries = <Entry>[];
    final used = <String>{};
    final suffixes = <String, int>{};
    for (final value in data) {
      if (value is! Map) throw _invalid;
      final name = value['name'],
          size = value['size'],
          modified = value['modified'];
      if (name is! String ||
          size is! int ||
          size < 0 ||
          modified is! int ||
          modified.abs() > 8640000000000 ||
          RegExp(r'[\u202a-\u202e\u2066-\u2069]').hasMatch(name)) {
        throw _invalid;
      }
      validateName(name);
      var display = name;
      final key = name.toLowerCase();
      while (!used.add(display.toLowerCase())) {
        final n = suffixes.update(key, (i) => i + 1, ifAbsent: () => 2);
        display = '${p.withoutExtension(name)} ($n)${p.extension(name)}';
      }
      entries.add((
        id: entries.length.toString(),
        name: display,
        folder: false,
        size: size,
        modified: modified,
      ));
    }
    return entries;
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
    });
  }

  @override
  Future<void> release() async {}
}
