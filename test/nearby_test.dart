import 'dart:convert';
import 'dart:io';

import 'package:filemate/library.dart';
import 'package:filemate/nearby.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  late Library fs;
  late String path;
  late HttpClient client;
  setUp(() {
    root = Directory.systemTemp.createTempSync('filemate-share');
    fs = Library(root.path);
    path = fs.create(fs.root, 'a & b.txt');
    File(path).writeAsStringSync('selected bytes');
    File(fs.create(fs.root, 'private.txt')).writeAsStringSync('private bytes');
    client = HttpClient()..findProxy = (_) => 'DIRECT';
  });
  tearDown(() {
    client.close(force: true);
    root.deleteSync(recursive: true);
  });
  test(
    'a QR link serves only its snapshot and rejects arbitrary file requests',
    () async {
      final session = await NearbyShare.start(fs, [
        path,
      ], InternetAddress.loopbackIPv4);
      addTearDown(session.close);
      Future<(int, String)> fetch(Uri uri, {String method = 'GET'}) async {
        final response = await (await client.openUrl(method, uri)).close();
        return (response.statusCode, await utf8.decodeStream(response));
      }

      final base = session.url;
      final index = await fetch(base);
      expect(index.$1, 200);
      expect(index.$2, contains('a &amp; b.txt'));
      expect(index.$2, isNot(contains('private.txt')));
      expect(await fetch(base.resolve('0')), (200, 'selected bytes'));
      for (final suffix in [
        '1',
        'private.txt',
        '../0',
        '/0',
        '%2Fprivate.txt',
        '0?other',
      ]) {
        expect((await fetch(base.resolve(suffix))).$1, 404);
      }
      expect((await fetch(base.resolve('0'), method: 'POST')).$1, 404);
      File(path).writeAsStringSync('edited');
      expect((await fetch(base.resolve('0'))).$1, 410);
      await session.close();
      expect(session.closed, isTrue);
    },
  );
  test(
    'expiry closes the listener and public network addresses are refused',
    () async {
      await expectLater(
        NearbyShare.start(fs, [path], InternetAddress('203.0.113.42')),
        throwsA(isA<Problem>()),
      );
      final session = await NearbyShare.start(
        fs,
        [path],
        InternetAddress.loopbackIPv4,
        duration: const Duration(milliseconds: 30),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(session.closed, isTrue);
      await expectLater(
        client.getUrl(session.url),
        throwsA(isA<SocketException>()),
      );
    },
  );
}
