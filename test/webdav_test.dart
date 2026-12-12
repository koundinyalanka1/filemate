import 'dart:convert';
import 'dart:io';

import 'package:filemate/browser.dart';
import 'package:filemate/library.dart';
import 'package:filemate/usb/devices.dart';
import 'package:filemate/usb/transfer.dart';
import 'package:filemate/webdav.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer server;
  late WebDav dav;
  late Library disk;
  late Directory folder;
  late Map<String, String> files;
  late List<String> methods;
  var corrupt = false;

  setUp(() async {
    corrupt = false;
    folder = await Directory.systemTemp.createTemp('fm-webdav');
    disk = Library(folder.path);
    files = {'note.txt': 'hello'};
    methods = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    dav = WebDav('http://127.0.0.1:${server.port}/home/');
    server.listen((request) async {
      methods.add(request.method);
      final name = request.uri.pathSegments.last;
      final out = request.response;
      switch (request.method) {
        case 'PROPFIND':
          expect(request.headers.value('depth'), '1');
          await request.drain<void>();
          out.statusCode = 207;
          out.write('<d:multistatus xmlns:d="DAV:">');
          for (final path in [
            '/home/',
            '/outside',
            '/home/a%2Fb',
            'http://elsewhere.invalid/home/other',
            for (final n in files.keys) '/home/${Uri.encodeComponent(n)}',
          ]) {
            out.write(
              '<d:response><d:href>$path</d:href><d:propstat><d:prop>'
              '<d:resourcetype/><d:getcontentlength>5</d:getcontentlength>'
              '<d:getlastmodified>Sun, 06 Nov 1994 08:49:37 GMT</d:getlastmodified>'
              '</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>',
            );
          }
          out.write('</d:multistatus>');
        case 'GET':
          out.write(corrupt ? 'wrong' : files[name]);
        case 'PUT':
          expect(request.headers.value('if-none-match'), '*');
          files[name] = await utf8.decodeStream(request);
          out.statusCode = 201;
        case 'MOVE':
          expect(request.headers.value('overwrite'), 'F');
          final target = Uri.parse(request.headers.value('destination')!);
          files[target.path] = files.remove(name)!;
          out.statusCode = 201;
        case 'DELETE':
          files.remove(name);
          out.statusCode = 204;
        default:
          out.statusCode = 405;
      }
      await out.close();
    });
  });
  tearDown(() async {
    await dav.release();
    await server.close(force: true);
    await folder.delete(recursive: true);
  });
  test(
    'lists only direct children and transfers both ways without overwriting',
    () async {
      final device = dav.device;
      final item = (await dav.list(device, null)).single;
      expect(item.name, 'note.txt');
      final clip = PhoneClip(dav, device, Connection.webdav, [], [item], false);
      final transfer = RemoteTransfer(dav, device, TransferProgress(1, false));
      final copied = await transfer.download(clip, disk, disk.root);
      expect(copied.failure, isNull);
      final path = copied.done['note.txt']!;
      expect(disk.readText(path), 'hello');
      final upload = await RemoteTransfer(
        dav,
        device,
        TransferProgress(1, false),
      ).upload(disk, [path], null);
      expect(upload.failure, isNull);
      expect(files, {'note.txt': 'hello', 'note (2).txt': 'hello'});
      final dest = (
        id: '${dav.root}archive/',
        folder: true,
        modified: 0,
        size: 0,
        name: 'archive',
      );
      await dav.move(device, item, dest);
      expect(files['/home/archive/note.txt'], 'hello');
    },
  );
  test('a corrupt read-back leaves the local source intact', () async {
    final path = disk.create(disk.root, 'draft.txt');
    await File(path).writeAsString('hello');
    corrupt = true;
    final batch = await RemoteTransfer(
      dav,
      dav.device,
      TransferProgress(1, true),
    ).upload(disk, [path], null);
    expect(batch.failure, isNotNull);
    expect(disk.readText(path), 'hello');
    expect(disk.trashList().items, isEmpty);
  });
  test('cut verifies the downloaded file before remote removal', () async {
    final item = (await dav.list(dav.device, null)).single;
    final clip = PhoneClip(dav, dav.device, Connection.webdav, [], [
      item,
    ], true);
    final batch = await RemoteTransfer(
      dav,
      dav.device,
      TransferProgress(1, true),
    ).download(clip, disk, disk.root);
    expect(batch.failure, isNull);
    expect(files, isEmpty);
    expect(methods, containsAllInOrder(['GET', 'GET', 'DELETE']));
    expect(disk.readText(batch.done['note.txt']!), 'hello');
  });
  test(
    'reject credentials in URLs, plaintext logins and untrusted paths',
    () async {
      expect(
        () => WebDav('https://user:password@example.org/'),
        throwsA(isA<Problem>()),
      );
      expect(
        () => WebDav('http://example.org', user: 'me', password: 'test'),
        throwsA(isA<Problem>()),
      );
      final other = (
        id: 'http://elsewhere.invalid/home/file',
        name: 'file',
        folder: false,
        size: 0,
        modified: 0,
      );
      await expectLater(
        dav.receive(dav.device, other, '${disk.root}/out'),
        throwsA(isA<Problem>()),
      );
      expect(methods, isEmpty);
    },
  );
}
