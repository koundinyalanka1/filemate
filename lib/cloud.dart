import 'dart:typed_data';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'library.dart';
import 'usb/devices.dart';

enum Provider {
  drive('Google Drive', 'www.googleapis.com'),
  microsoft('OneDrive', 'graph.microsoft.com'),
  dropbox('Dropbox', 'api.dropboxapi.com');

  final String label, host;
  const Provider(this.label, this.host);
}

/// The user supplies a short-lived OAuth access token. Only the documented
/// API receives it. Redirected file URLs are used without authentication.
class CloudFiles implements CopyOnly {
  final Provider provider;
  final String _token;
  CloudFiles(this.provider, String token) : _token = token.trim() {
    if (!RegExp(r'^[\x21-\x7e]+$').hasMatch(_token)) {
      throw const Problem('Provide an OAuth access token.');
    }
  }
  Device get device =>
      (name: provider.label, id: provider.host, state: DeviceState.ready);
  @override
  Future<List<Device>> discover() async => [device];
  @override
  Future<void> release() async {}
  static const _timeout = Duration(seconds: 45);

  Future<Map> _call(
    String method,
    String path, {
    Map<String, String>? query,
    Map? body,
    File? upload,
    String? target,
    Map? argument,
    Map? metadata,
  }) async {
    final host = argument == null ? provider.host : 'content.dropboxapi.com';
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..autoUncompress = false;
    try {
      final request = await client
          .openUrl(method, Uri.https(host, path, query))
          .timeout(_timeout);
      request.followRedirects = false;
      request.headers.set('Authorization', 'Bearer $_token');
      if (argument != null) {
        final encoded = jsonEncode(argument).replaceAllMapped(
          RegExp(r'[^\x20-\x7e]'),
          (m) => r'\u' + m[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0'),
        );
        request.headers.set('Dropbox-API-Arg', encoded);
      }
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.add(utf8.encode(jsonEncode(body)));
      } else if (upload != null) {
        final boundary = 'filemate${Random.secure().nextInt(1 << 31)}';
        final head = metadata == null
            ? <int>[]
            : utf8.encode(
                '--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${jsonEncode(metadata)}\r\n--$boundary\r\nContent-Type: application/octet-stream\r\n\r\n',
              );
        final tail = metadata == null
            ? <int>[]
            : utf8.encode('\r\n--$boundary--\r\n');
        request.headers.set(
          'Content-Type',
          metadata == null
              ? 'application/octet-stream'
              : 'multipart/related; boundary=$boundary',
        );
        request.contentLength =
            head.length + await upload.length() + tail.length;
        if (head.isNotEmpty) request.add(head);
        await request.addStream(upload.openRead()).timeout(_timeout);
        if (tail.isNotEmpty) request.add(tail);
      }
      var response = await request.close().timeout(_timeout);
      if (provider == Provider.microsoft &&
          target != null &&
          response.isRedirect) {
        final redirect = Uri.parse(response.headers.value('location') ?? '');
        if (redirect.scheme != 'https' ||
            redirect.userInfo != '' ||
            ![
              '.sharepoint.com',
              '.1drv.com',
              '.onedrive.com',
              '.live.com',
              '.sharepoint-df.com',
            ].any(redirect.host.endsWith)) {
          throw const Problem('Unrecognized OneDrive download location.');
        }
        final next = await client.getUrl(redirect).timeout(_timeout);
        next.followRedirects = false;
        response = await next.close().timeout(_timeout);
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Problem(
          '${provider.label} returned ${response.statusCode}. Check your token, permissions and file size.',
        );
      }
      if (target != null) {
        await response.timeout(_timeout).pipe(File(target).openWrite());
        return {};
      }
      final data = BytesBuilder();
      await for (final bytes in response.timeout(_timeout)) {
        if (data.length + bytes.length > 16 * 1024 * 1024) {
          throw const Problem('Cloud listing too large.');
        }
        data.add(bytes);
      }
      return jsonDecode(utf8.decode(data.takeBytes())) as Map;
    } on Problem {
      rethrow;
    } catch (_) {
      throw Problem('Could not complete the ${provider.label} request.');
    } finally {
      client.close(force: true);
    }
  }

  String _id(String id) {
    if (!RegExp(r'^[a-zA-Z0-9!_:.\-]+$').hasMatch(id) ||
        id == '..' ||
        id == '.') {
      throw const Problem('Invalid file ID.');
    }
    return id;
  }

  @override
  Future<List<Entry>> list(Device device, Entry? parent) async {
    final result = <Entry>[];
    String? cursor;
    final seen = <String>{};
    do {
      final id = parent == null ? 'root' : _id(parent.id);
      final Map data;
      final List items;
      switch (provider) {
        case Provider.drive:
          data = await _call(
            'GET',
            '/drive/v3/files',
            query: {
              'q': "'$id' in parents and trashed=false",
              'pageSize': '500',
              'fields':
                  'nextPageToken,files(id,name,mimeType,size,modifiedTime)',
              'pageToken': ?cursor,
            },
          );
          items = data['files'];
          cursor = data['nextPageToken'];
        case Provider.microsoft:
          data = await _call(
            'GET',
            '/v1.0/me/drive/${parent == null ? 'root' : 'items/$id'}/children',
            query: {r'$skiptoken': ?cursor},
          );
          items = data['value'];
          final next = data['@odata.nextLink'];
          cursor = next == null
              ? null
              : Uri.parse(next).queryParameters[r'$skiptoken'];
          if (next != null && cursor == null) {
            throw const Problem('Unsupported OneDrive continuation.');
          }
        case Provider.dropbox:
          data = await _call(
            'POST',
            cursor == null
                ? '/2/files/list_folder'
                : '/2/files/list_folder/continue',
            body: cursor == null
                ? {'path': parent?.id ?? ''}
                : {'cursor': cursor},
          );
          items = data['entries'];
          cursor = data['has_more'] == true ? data['cursor'] : null;
      }
      for (final f in items) {
        final folder =
            f['.tag'] == 'folder' ||
            f['folder'] != null ||
            f['mimeType'] == 'application/vnd.google-apps.folder';
        final name = f['name'];
        if (name is! String ||
            !visibleName(name) ||
            f['id'] is! String ||
            !folder &&
                f['mimeType'].toString().startsWith(
                  'application/vnd.google-apps.',
                )) {
          continue;
        }
        final time = DateTime.tryParse(
          f['modifiedTime'] ??
              f['lastModifiedDateTime'] ??
              f['server_modified'] ??
              '',
        );
        result.add((
          name: name,
          id: _id(f['id']),
          folder: folder,
          size: folder ? 0 : int.tryParse(f['size'].toString()) ?? -1,
          modified: (time?.millisecondsSinceEpoch ?? 0) ~/ 1000,
        ));
      }
      if (cursor != null && !seen.add(cursor) || result.length > 100000) {
        throw const Problem('Cloud directory too large.');
      }
    } while (cursor != null);
    return result;
  }

  @override
  Future<void> receive(Device device, Entry file, String target) async {
    final id = _id(file.id);
    switch (provider) {
      case Provider.drive:
        await _call(
          'GET',
          '/drive/v3/files/$id',
          query: {'alt': 'media'},
          target: target,
        );
      case Provider.microsoft:
        await _call('GET', '/v1.0/me/drive/items/$id/content', target: target);
      case Provider.dropbox:
        await _call(
          'POST',
          '/2/files/download',
          argument: {'path': id},
          target: target,
        );
    }
    if (file.size >= 0 && await File(target).length() != file.size) {
      throw const Problem('Incomplete download.');
    }
  }

  Future<Entry> _create(Entry? parent, String name, File? file) async {
    validateName(name);
    final id = parent == null ? 'root' : _id(parent.id);
    final Map response;
    final size = await file?.length() ?? 0;
    switch (provider) {
      case Provider.drive:
        final meta = {
          'name': name,
          'parents': [id],
          if (file == null) 'mimeType': 'application/vnd.google-apps.folder',
        };
        response = file == null
            ? await _call('POST', '/drive/v3/files', body: meta)
            : await _call(
                'POST',
                '/upload/drive/v3/files',
                upload: file,
                metadata: meta,
                query: {'uploadType': 'multipart'},
              );
      case Provider.microsoft:
        if (size > 250000000) {
          throw const Problem('OneDrive uploads are limited to 250 MB.');
        }
        final base = '/v1.0/me/drive/${parent == null ? 'root' : 'items/$id'}';
        response = file == null
            ? await _call(
                'POST',
                '$base/children',
                body: {
                  'name': name,
                  'folder': {},
                  '@microsoft.graph.conflictBehavior': 'fail',
                },
              )
            : await _call(
                'PUT',
                '$base:/$name:/content',
                upload: file,
                query: {'@microsoft.graph.conflictBehavior': 'fail'},
              );
      case Provider.dropbox:
        if (size > 150000000) {
          throw const Problem('Dropbox uploads are limited to 150 MB.');
        }
        final folder = parent == null
            ? ''
            : (await _call(
                    'POST',
                    '/2/files/get_metadata',
                    body: {'path': id},
                  ))['path_display']
                  as String;
        final path = '$folder/$name';
        response = file == null
            ? (await _call(
                'POST',
                '/2/files/create_folder_v2',
                body: {'path': path},
              ))['metadata']
            : await _call(
                'POST',
                '/2/files/upload',
                upload: file,
                argument: {'path': path, 'mode': 'add', 'autorename': false},
              );
    }
    return (
      id: _id(response['id']),
      name: name,
      folder: file == null,
      size: int.tryParse(response['size'].toString()) ?? size,
      modified: 0,
    );
  }

  @override
  Future<Entry> mkdir(Device d, Entry? parent, String name) =>
      _create(parent, name, null);
  @override
  Future<Entry> upload(Device d, Entry? parent, String name, File source) =>
      _create(parent, name, source);
  @override
  Future<void> remove(Device d, Entry file) async =>
      throw const Problem('Use Copy with cloud accounts.');
  @override
  Future<void> move(Device d, Entry file, Entry? parent) async =>
      throw const Problem('Use Copy with cloud accounts.');
}
