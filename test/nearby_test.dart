import 'dart:convert';
import 'dart:io';

import 'package:filemate/browser.dart';
import 'package:filemate/identity.dart';
import 'package:filemate/library.dart';
import 'package:filemate/nearby.dart';
import 'package:filemate/peer.dart';
import 'package:filemate/usb/devices.dart';
import 'package:filemate/usb/transfer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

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
  test('pairing is opt-in, single-use and limited to selected files', () async {
    final session = await NearbyShare.start(fs, [
      path,
    ], InternetAddress.loopbackIPv4);
    addTearDown(session.close);
    final server = session.url.resolve('/');
    Future<PeerFiles> pair(String code) =>
        PeerFiles.connect(server, 'Studio', code);
    await expectLater(pair('12345678'), throwsA(isA<Problem>()));
    final code = session.beginPairing();
    expect(code, matches(r'^[0-9]{8}$'));
    final wrong = code == '00000000' ? '00000001' : '00000000';
    await expectLater(pair(wrong), throwsA(isA<Problem>()));
    final peer = await pair(code);
    expect(session.paired, isTrue);
    await expectLater(pair(code), throwsA(isA<Problem>()));
    final list = await peer.list(peer.device, null);
    expect(list.single.name, 'a & b.txt');
    expect(peer, isNot(isA<PhoneWriter>()));
    final saved = await importFromPhone(
      peer,
      peer.device,
      list.single,
      fs,
      fs.root,
    );
    expect(saved, isNot(path));
    expect(File(saved).readAsStringSync(), 'selected bytes');
    File(path).writeAsStringSync('changed');
    await expectLater(
      importFromPhone(peer, peer.device, list.single, fs, fs.root),
      throwsA(isA<Problem>()),
    );
    await session.close();
    await expectLater(peer.list(peer.device, null), throwsA(isA<Problem>()));
  });
  test('five incorrect codes close pairing for this session', () async {
    final session = await NearbyShare.start(fs, [
      path,
    ], InternetAddress.loopbackIPv4);
    addTearDown(session.close);
    final code = session.beginPairing();
    final wrong = code == '00000000' ? '00000001' : '00000000';
    for (var i = 0; i < 5; i++) {
      final request = await client.postUrl(
        session.url.resolve('/filemate/pair'),
      );
      request.headers.set('X-Filemate-Code', wrong);
      final response = await request.close();
      expect(response.statusCode, i == 4 ? 429 : 403);
      await response.drain();
    }
    expect(session.locked, isTrue);
    expect(session.beginPairing, throwsA(isA<Problem>()));
    await expectLater(
      PeerFiles.connect(session.url.resolve('/'), 'Studio', code),
      throwsA(isA<Problem>()),
    );
    expect(session.paired, isFalse);
  });
  test('receivers refuse redirects and unsafe filenames', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = Uri.parse('http://127.0.0.1:${server.port}/');
    var redirected = false;
    var visits = 0;
    Object? files;
    server.listen((request) async {
      visits++;
      if (!redirected) {
        await request.response.redirect(base.resolve('wrong'));
        return;
      }
      request.response.write(
        jsonEncode(request.method == 'POST' ? {'token': 'a' * 32} : files),
      );
      await request.response.close();
    });
    await expectLater(
      PeerFiles.connect(base, 'Studio', '12345678'),
      throwsA(isA<Problem>()),
    );
    expect(visits, 1);
    redirected = true;
    final peer = await PeerFiles.connect(base, 'Studio', '12345678');
    for (final trick in ['../outside', '/tmp/outside', 'a/b', '..', '.', '']) {
      for (final (dirs, name) in [
        (<String>[], trick),
        ([trick], 'notes.txt'),
      ]) {
        files = [
          {'name': 'fine.txt', 'size': 1, 'modified': 20},
          {'name': name, 'dirs': dirs, 'size': 300, 'modified': 20},
        ];
        await expectLater(
          peer.list(peer.device, null),
          throwsA(isA<Problem>()),
          reason: '$dirs $name',
        );
      }
    }
  });
  test('lists every name and saves it under one any system accepts', () async {
    // What the sender has, and what the receiver should see and save.
    const names = {
      'plain.txt': 'plain.txt',
      'a:b.txt': 'a_b (2).txt',
      'a_b.txt': 'a_b.txt',
      'q?.txt': 'q_.txt',
      'star*.txt': 'star_.txt',
      'pipe|.txt': 'pipe_.txt',
      'quote"s.txt': 'quote_s.txt',
      '<angle>.txt': '_angle_.txt',
      r'back\slash.txt': 'back_slash.txt',
      'line\nbreak.txt': 'line_break.txt',
      'tab\there.txt': 'tab_here.txt',
      ' leading.txt': '_leading.txt',
      'noext ': 'noext_',
      'trailing-dot.': 'trailing-dot_',
      '...': '_',
      'CON': '_CON',
      'aux.txt': '_aux.txt',
      'nul.jpg': '_nul.jpg',
      'com1.txt': '_com1.txt',
      'photo\u202egpj.exe': 'photo_gpj.exe',
    };
    final shared = fs.create(fs.root, 'shared', isFolder: true);
    final odd = Directory(p.join(shared, 'Trip: day 1 '))..createSync();
    for (final folder in [shared, odd.path]) {
      for (final name in names.keys) {
        File(p.join(folder, name)).writeAsStringSync('$folder has $name');
      }
    }
    final identity = Identity.generate();
    final session = await NearbyShare.start(
      fs,
      [
        for (final folder in [shared, odd.path])
          for (final name in names.keys) p.join(folder, name),
      ],
      InternetAddress.loopbackIPv4,
      identity: identity,
      folder: shared,
    );
    addTearDown(session.close);
    final peer = await PeerFiles.connect(
      session.url.resolve('/'),
      'Studio',
      session.beginPairing(),
      pin: identity.fingerprint,
    );
    final top = await peer.list(peer.device, null);
    final folder = top.singleWhere((entry) => entry.folder);
    expect(folder.name, 'Trip_ day 1_');
    final files = top.where((entry) => !entry.folder).toList();
    expect([for (final file in files) file.name], names.values);
    final inside = await peer.list(peer.device, folder);
    expect([for (final file in inside) file.name], names.values);

    // One at a time.
    final saved = fs.create(fs.root, 'saved', isFolder: true);
    for (final (i, file) in files.indexed) {
      final path = await importFromPhone(peer, peer.device, file, fs, saved);
      expect(p.basename(path), names.values.elementAt(i));
      expect(
        File(path).readAsStringSync(),
        '$shared has ${names.keys.elementAt(i)}',
      );
    }
    // The whole folder at once.
    final job = TransferProgress(1, false);
    addTearDown(job.dispose);
    final result = await RemoteTransfer(peer, peer.device, job).download(
      PhoneClip(peer, peer.device, Connection.webdav, [], [folder], false),
      fs,
      saved,
    );
    expect(result.failure, isNull);
    for (final MapEntry(key: name, value: label) in names.entries) {
      expect(
        File(p.join(saved, folder.name, label)).readAsStringSync(),
        '${odd.path} has $name',
      );
    }
  }, skip: Platform.isWindows ? 'Windows cannot create these files' : false);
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
