import 'dart:io';

import 'package:filemate/identity.dart';
import 'package:filemate/library.dart';
import 'package:filemate/nearby.dart';
import 'package:filemate/peer.dart';
import 'package:filemate/servers.dart';
import 'package:filemate/cloud.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('pinned TLS rejects changed certificates and shares only the selected subtree', () async {
    final temp = Directory.systemTemp.createTempSync('filemate-secure');
    addTearDown(() => temp.deleteSync(recursive: true));
    final disk = Library(temp.path);
    final dir = disk.create(disk.root, 'photos', isFolder: true);
    final path = disk.create(dir, 'notes.txt');
    File(path).writeAsStringSync('message');
    final identity = Identity.generate();
    final session = await NearbyShare.start(
      disk,
      [path],
      InternetAddress.loopbackIPv4,
      identity: identity,
      folder: disk.root,
    );
    addTearDown(session.close);
    final code = session.beginPairing();
    final uri = session.url.resolve('/');
    expect(uri.scheme, 'https');
    await expectLater(
      PeerFiles.connect(uri, 'bad', code, pin: '0' * 64),
      throwsA(isA<Problem>()),
    );
    final peer = await PeerFiles.connect(
      uri,
      'verified',
      code,
      pin: identity.fingerprint,
    );
    final folder = (await peer.list(peer.device, null)).single;
    expect(folder.name, 'photos');
    final entry = (await peer.list(peer.device, folder)).single;
    final out = disk.create(disk.root, 'out');
    await peer.receive(peer.device, entry, out);
    expect(File(out).readAsStringSync(), 'message');
    final text = await NearbyShare.start(
      disk,
      [],
      InternetAddress.loopbackIPv4,
      identity: identity,
      clipboard: 'hello',
    );
    addTearDown(text.close);
    final sender = await PeerFiles.connect(
      text.url.resolve('/'),
      'test',
      text.beginPairing(),
      pin: text.pin,
    );
    expect(sender.clipboard, 'hello');
  });
  test(
    'pairing invitations bind a private endpoint and complete fingerprint',
    () {
      final url = Uri.parse('https://192.168.1.5:4567/token');
      final ticket = parseInvitation(invitation(url, 'a' * 64, '00001111'));
      expect(ticket.origin, url.resolve('/'));
      expect(ticket.code, '00001111');
      expect(
        () => parseInvitation(
          invitation(url.replace(host: 'example.org'), 'a' * 64, '00001111'),
        ),
        throwsA(isA<Problem>()),
      );
    },
  );
  test(
    'server locations reject credentials, missing shares and unpinned SSH',
    () {
      for (final url in [
        'smb://host/',
        'smb://name@host/share',
        'sftp://host/folder',
        'http://host/dir',
      ]) {
        expect(() => FileServer(url, 'u', 'p'), throwsA(isA<Problem>()));
      }
      expect(FileServer('smb://host/Public/work', 'u', 'p').root, 'work');
      expect(
        FileServer(
          'sftp://host/home',
          'u',
          'p',
          pin: 'SHA256:${'a' * 43}',
        ).root,
        '/home',
      );
      for (final provider in Provider.values) {
        expect(
          () => CloudFiles(provider, 'token\nheader'),
          throwsA(isA<Problem>()),
        );
        expect(
          CloudFiles(provider, 'short.token').device.id,
          isNot(contains('token')),
        );
      }
    },
  );
}
