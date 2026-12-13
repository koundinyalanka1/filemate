import 'dart:typed_data';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:xml/xml.dart';

import 'library.dart';
import 'usb/devices.dart';

/// A single, explicitly selected WebDAV collection. Requests never follow
/// redirects or replay credentials to a server mentioned in a response.
class WebDav implements PhoneWriter {
  final Uri root;
  final String? _authorization;
  HttpClient? _client;
  static const _limit = Duration(seconds: 30);
  final _tags = <String, String>{};

  WebDav(String address, {String user = '', String password = ''})
    : root = location(address),
      _authorization = user.isEmpty
          ? null
          : 'Basic ${base64Encode(utf8.encode('$user:$password'))}' {
    if ((user.isNotEmpty || password.isNotEmpty) && root.scheme != 'https') {
      throw const Problem('Use HTTPS when signing in to a server.');
    }
    if (user.contains(':') || (user.isEmpty && password.isNotEmpty)) {
      throw const Problem('Enter a valid username.');
    }
  }

  static Uri location(String address) {
    final url = Uri.tryParse(address.trim());
    if (url == null ||
        !['https', 'http'].contains(url.scheme) ||
        url.host.isEmpty ||
        url.hasQuery ||
        url.hasFragment ||
        url.userInfo.isNotEmpty ||
        url.pathSegments.any(
          (s) => s.isNotEmpty && (!visibleName(s) || s.contains(r'\')),
        )) {
      throw const Problem(
        'Enter a WebDAV folder URL without credentials or query parameters.',
      );
    }
    return url.path.endsWith('/') ? url : url.replace(path: '${url.path}/');
  }

  Device get device =>
      (id: root.toString(), name: root.host, state: DeviceState.ready);

  Uri _checked(Uri url) {
    if (!url.hasAuthority ||
        url.userInfo.isNotEmpty ||
        url.origin != root.origin ||
        !url.path.startsWith(root.path) ||
        url.hasFragment ||
        url.hasQuery ||
        url.pathSegments.any(
          (s) => s.isNotEmpty && (!visibleName(s) || s.contains(r'\')),
        )) {
      throw const Problem('The server returned a path outside this location.');
    }
    return url;
  }

  Uri _folder(Entry? dir) => dir == null ? root : _checked(Uri.parse(dir.id));
  Uri _child(Entry? folder, String name, {bool directory = false}) {
    validateName(name);
    final base = _folder(folder);
    return _checked(
      base.replace(
        pathSegments: [
          ...base.pathSegments.where((s) => s.isNotEmpty),
          name,
          if (directory) '',
        ],
      ),
    );
  }

  Future<HttpClientResponse> _request(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    File? file,
    String? xml,
  }) async {
    final client = _client ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    final request = await client.openUrl(method, _checked(url)).timeout(_limit);
    request.followRedirects = false;
    if (_authorization != null) {
      request.headers.set(HttpHeaders.authorizationHeader, _authorization);
    }
    headers.forEach(request.headers.set);
    if (file != null) {
      request.contentLength = await file.length();
      request.headers.contentType = ContentType.binary;
      await request.addStream(file.openRead());
    }
    if (xml != null) {
      request.headers.contentType = ContentType(
        'application',
        'xml',
        charset: 'utf-8',
      );
      request.add(utf8.encode(xml));
    }
    final response = await request.close().timeout(_limit);
    final code = response.statusCode;
    if (method == 'PROPFIND'
        ? code != 207
        : method == 'GET'
        ? code != 200
        : ![200, 201, 204].contains(code)) {
      await response.drain<void>().timeout(_limit);
      throw Problem(switch (code) {
        401 || 403 => 'Access denied. Check your login and folder permissions.',
        404 => 'Network folder or file unavailable.',
        409 || 412 =>
          'The destination exists or the source changed. Refresh and retry.',
        301 ||
        302 ||
        307 ||
        308 => 'Use the final folder URL. Redirects are disabled.',
        _ => 'WebDAV request failed (HTTP $code).',
      });
    }
    return response;
  }

  @override
  Future<List<Device>> discover() async => [device];

  @override
  Future<List<Entry>> list(Device device, Entry? parent) async {
    final base = _folder(parent);
    final response = await _request(
      'PROPFIND',
      base,
      headers: {'Depth': '1'},
      xml:
          '<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/>'
          '<d:getlastmodified/><d:getetag/></d:prop></d:propfind>',
    );
    final body = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(_limit)) {
      body.add(chunk);
      if (body.length > 16 * 1024 * 1024) {
        throw const Problem('Network listing is too large.');
      }
    }
    final xml = utf8.decode(body.takeBytes());
    if (xml.contains('<!DOCTYPE')) {
      throw const Problem('Unsupported directory response.');
    }
    final doc = XmlDocument.parse(xml);
    if (doc.rootElement.name.local != 'multistatus') {
      throw const Problem('This URL is not a WebDAV folder.');
    }
    final results = <Entry>[];
    final prefix = base.pathSegments.where((s) => s.isNotEmpty).toList();
    for (final row in doc.findAllElements('response', namespaceUri: 'DAV:')) {
      final href = row.getElement('href', namespaceUri: 'DAV:')?.innerText;
      if (href == null) continue;
      final url = base.resolve(href);
      if (url.scheme != root.scheme ||
          url.host != root.host ||
          url.port != root.port ||
          url.userInfo.isNotEmpty ||
          !url.path.startsWith(base.path) ||
          url.hasQuery ||
          url.hasFragment) {
        continue;
      }
      final parts = url.pathSegments.where((s) => s.isNotEmpty).toList();
      if (parts.length != prefix.length + 1 ||
          !visibleName(parts.last) ||
          parts.last.contains(r'\')) {
        continue;
      }
      final props = row
          .findElements('propstat', namespaceUri: 'DAV:')
          .where(
            (e) =>
                e
                    .getElement('status', namespaceUri: 'DAV:')
                    ?.innerText
                    .contains(' 200 ') ==
                true,
          )
          .map((e) => e.getElement('prop', namespaceUri: 'DAV:'))
          .nonNulls;
      if (props.isEmpty) {
        throw const Problem('Some network items are inaccessible.');
      }
      XmlElement? prop(String key) => props
          .map((e) => e.getElement(key, namespaceUri: 'DAV:'))
          .nonNulls
          .firstOrNull;
      final folder =
          prop('resourcetype')
              ?.getElement('collection', namespaceUri: 'DAV:') !=
          null;
      final id = _checked(
        folder && !url.path.endsWith('/')
            ? url.replace(path: '${url.path}/')
            : url,
      ).toString();
      final tag = prop('getetag')?.innerText;
      _tags.remove(id);
      if (tag != null && !tag.startsWith('W/')) _tags[id] = tag;
      var modified = 0;
      final modifiedText = prop('getlastmodified')?.innerText;
      if (modifiedText != null && modifiedText.isNotEmpty) {
        try {
          modified =
              HttpDate.parse(modifiedText).millisecondsSinceEpoch ~/ 1000;
        } on HttpException {
          modified = 0;
        }
      }
      results.add((
        id: id,
        name: parts.last,
        folder: folder,
        size: folder
            ? 0
            : int.tryParse(prop('getcontentlength')?.innerText ?? '') ?? -1,
        modified: modified,
      ));
    }
    return results;
  }

  Map<String, String> _match(Entry entry) => {
    if (_tags[entry.id] != null) 'If-Match': _tags[entry.id]!,
  };

  @override
  Future<void> receive(Device device, Entry file, String target) async {
    final response = await _request(
      'GET',
      Uri.parse(file.id),
      headers: _match(file),
    );
    await response.timeout(_limit).pipe(File(target).openWrite());
    if (file.size >= 0 && await File(target).length() != file.size) {
      throw const Problem('The server returned an incomplete file.');
    }
  }

  @override
  Future<Entry> upload(
    Device device,
    Entry? parent,
    String name,
    File source,
  ) async {
    final url = _child(parent, name);
    final response = await _request(
      'PUT',
      url,
      headers: {'If-None-Match': '*'},
      file: source,
    );
    await response.drain<void>();
    return (
      id: url.toString(),
      name: name,
      folder: false,
      size: await source.length(),
      modified: 0,
    );
  }

  @override
  Future<Entry> mkdir(Device device, Entry? parent, String name) async {
    final url = _child(parent, name, directory: true);
    await (await _request(
      'MKCOL',
      url,
      headers: {'If-None-Match': '*'},
    )).drain<void>();
    return (id: url.toString(), name: name, folder: true, size: 0, modified: 0);
  }

  @override
  Future<void> move(Device device, Entry item, Entry? parent) async {
    final dest = _child(parent, item.name, directory: item.folder);
    await (await _request(
      'MOVE',
      Uri.parse(item.id),
      headers: {
        'Destination': dest.toString(),
        'Overwrite': 'F',
        ..._match(item),
      },
    )).drain<void>();
  }

  @override
  Future<void> remove(Device device, Entry item) async {
    final url = _checked(Uri.parse(item.id));
    if (url == root || item.folder && (await list(device, item)).isNotEmpty) {
      throw const Problem('The source folder is not empty.');
    }
    await (await _request('DELETE', url, headers: _match(item))).drain<void>();
  }

  @override
  Future<void> release() async {
    _client?.close(force: true);
    _client = null;
  }
}
