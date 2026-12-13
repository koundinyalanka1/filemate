import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import 'library.dart';
import 'identity.dart';

bool privateAddress(InternetAddress address) {
  final ip = address.rawAddress;
  return ip.length == 4 &&
      (ip[0] == 10 ||
          ip[0] == 192 && ip[1] == 168 ||
          ip[0] == 172 && ip[1] >= 16 && ip[1] <= 31 ||
          ip[0] == 169 && ip[1] == 254);
}

Future<List<InternetAddress>> localAddresses() async {
  final result = <InternetAddress>[];
  for (final interface in await NetworkInterface.list(
    type: InternetAddressType.IPv4,
  )) {
    result.addAll(interface.addresses.where(privateAddress));
  }
  return result;
}

/// Short-lived, read-only capability link. Request paths select an index in
/// a fixed snapshot and are never interpreted as user filesystem paths.
class NearbyShare {
  final Library disk;
  final List<({String path, int size, DateTime modified})> _files;
  final HttpServer _server;
  final String _token;
  late final Timer _expiry;
  late final DateTime expires;
  bool closed = false;
  final Uri url;
  final String? pin;
  final String? folder;
  final String? clipboard;
  String? _code;
  int _tries = 5;
  bool paired = false;
  bool get locked => _tries == 0;

  /// QR-only sessions have no pairing endpoint. Never advertise this code
  /// or the longer download capability in a DNS record.
  String beginPairing() {
    if (closed || locked || paired) {
      throw const Problem('Start a new share to pair again.');
    }
    return _code ??= Random.secure()
        .nextInt(100000000)
        .toString()
        .padLeft(8, '0');
  }

  void endPairing() => _code = null;

  NearbyShare._(
    this.disk,
    this._files,
    this._server,
    this._token,
    Duration duration,
    this.pin,
    this.folder,
    this.clipboard,
  ) : url = Uri(
        scheme: pin == null ? 'http' : 'https',
        host: _server.address.address,
        port: _server.port,
        path: '/$_token/',
      ) {
    expires = DateTime.now().add(duration);
    _expiry = Timer(duration, close);
    _server.idleTimeout = const Duration(seconds: 20);
    _server.listen(_serve, onError: (Object _) => close());
  }

  static Future<NearbyShare> start(
    Library disk,
    List<String> paths,
    InternetAddress address, {
    Duration duration = const Duration(minutes: 10),
    Identity? identity,
    String? folder,
    String? clipboard,
  }) async {
    if (!address.isLoopback && !privateAddress(address)) {
      throw const Problem('Choose a private network.');
    }
    if (paths.isEmpty && clipboard == null) {
      throw const Problem('Select files first.');
    }
    if (clipboard != null && (identity == null || clipboard.length > 64000)) {
      throw const Problem('An encrypted session is required.');
    }
    final files = paths.map((path) {
      if (folder != null && (!p.isWithin(folder, path) || identity == null)) {
        throw const Problem('Invalid shared folder.');
      }
      final file = disk.entity(path);
      if (file is! File) {
        throw const Problem('Compress folders to ZIP before sharing.');
      }
      final stat = file.statSync();
      return (path: path, size: stat.size, modified: stat.modified);
    }).toList();
    final random = Random.secure();
    final token = base64Url.encode(
      List.generate(24, (_) => random.nextInt(256)),
    );
    final server = identity == null
        ? await HttpServer.bind(address, 0)
        : await HttpServer.bindSecure(address, 0, identity.context());
    return NearbyShare._(
      disk,
      files,
      server,
      token,
      duration,
      identity?.fingerprint,
      folder,
      clipboard,
    );
  }

  Future<void> close() async {
    if (closed) return;
    closed = true;
    endPairing();
    _expiry.cancel();
    await _server.close(force: true);
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    response.headers
      ..set('Cache-Control', 'no-store')
      ..set('X-Content-Type-Options', 'nosniff')
      ..set('Referrer-Policy', 'no-referrer')
      ..set(
        'Content-Security-Policy',
        "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'",
      );
    try {
      if (closed || !DateTime.now().isBefore(expires)) {
        response.statusCode = 410;
        return;
      }
      if (_code != null &&
          request.method == 'POST' &&
          request.uri.path == '/filemate/pair' &&
          !request.uri.hasQuery) {
        final code = request.headers['x-filemate-code']?.singleOrNull;
        if (code != _code) {
          if (--_tries == 0) endPairing();
          response.statusCode = locked ? 429 : 403;
          return;
        }
        endPairing();
        paired = true;
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode({'token': _token, 'clipboard': ?clipboard}));
        return;
      }
      final parts = request.uri.pathSegments;
      if (!['HEAD', 'GET'].contains(request.method) ||
          parts.length != 2 ||
          parts.first != _token ||
          request.uri.hasQuery) {
        response.statusCode = 404;
        return;
      }
      if (paired && parts.last == 'files') {
        response.headers.contentType = ContentType.json;
        response.write(
          jsonEncode([
            for (final entry in _files)
              {
                'name': p.basename(entry.path),
                if (folder != null)
                  'dirs': p.split(p.relative(entry.path, from: folder)).toList()
                    ..removeLast(),
                'size': entry.size,
                'modified': entry.modified.millisecondsSinceEpoch ~/ 1000,
              },
          ]),
        );
        return;
      }
      if (parts.last.isEmpty) {
        response.headers.contentType = ContentType.html;
        response.write(
          '<!doctype html><html lang="en"><meta charset="utf-8">'
          '<meta name="viewport" content="width=device-width,initial-scale=1">'
          '<title>Filemate • Shared files</title>'
          '<style>body{font:16px system-ui;background:#f1f2fb;color:#202338;margin:8vh auto;padding:20px;max-width:630px}'
          'strong{color:#5755e7}h1{letter-spacing:-1px}a{display:flex;justify-content:space-between;gap:15px;'
          'padding:18px;background:white;border-radius:14px;margin:10px 0;color:inherit;text-decoration:none;overflow-wrap:anywhere}'
          'a:hover{box-shadow:0 0 0 2px #5755e7}</style><strong>Filemate</strong><h1>Shared files</h1>'
          '<p>Choose a file to download while the sender has sharing open.</p>',
        );
        for (final (i, item) in _files.indexed) {
          final name = htmlEscape.convert(p.basename(item.path));
          response.write(
            '<a download href="./$i"><span>$name</span><strong>Download ↓</strong></a>',
          );
        }
        response.write('</html>');
        return;
      }
      final index = int.tryParse(parts.last);
      if (index == null ||
          index < 0 ||
          index >= _files.length ||
          index.toString() != parts.last) {
        response.statusCode = 404;
        return;
      }
      final item = _files[index];
      final file = disk.entity(item.path);
      final stat = file.statSync();
      if (file is! File ||
          stat.size != item.size ||
          stat.modified != item.modified) {
        response.statusCode = 410;
        return;
      }
      response.headers.contentType = ContentType.binary;
      response.headers.set(
        'Content-Disposition',
        "attachment; filename*=UTF-8''${Uri.encodeComponent(p.basename(item.path))}",
      );
      response.contentLength = item.size;
      if (request.method == 'GET') {
        await response.addStream(file.openRead(0, item.size));
      }
    } catch (_) {
      try {
        response.statusCode = 410;
      } on StateError {
        // The receiver may have disconnected after the headers were sent.
      }
    } finally {
      try {
        await response.close();
      } catch (_) {
        // Closing the share intentionally interrupts in-flight responses.
      }
    }
  }
}
