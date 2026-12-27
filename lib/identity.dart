import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'library.dart';
import 'nearby.dart';
import 'secure_storage.dart';

class Identity {
  final String key, cert;
  Identity(this.key, this.cert);
  static Identity generate() {
    final pair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
    final private = pair.privateKey as RSAPrivateKey;
    final csr = X509Utils.generateRsaCsrPem(
      {'CN': 'Filemate'},
      private,
      pair.publicKey as RSAPublicKey,
    );
    return Identity(
      CryptoUtils.encodeRSAPrivateKeyToPem(private),
      X509Utils.generateSelfSignedCertificate(private, csr, 3650),
    );
  }

  static Future<Identity> load() async {
    final FlutterSecureStorage store;
    const id = 'filemate.sender.v2';
    try {
      store = await openSecureStorage();
      final raw = await store.read(key: id);
      if (raw != null) {
        final stored = jsonDecode(raw);
        return Identity(stored[0], stored[1]);
      }
    } catch (_) {
      return Isolate.run(generate);
    }
    final fresh = await Isolate.run(generate);
    try {
      await store.write(key: id, value: jsonEncode([fresh.key, fresh.cert]));
    } catch (_) {
      /* Ephemeral identity when the keychain is unavailable. */
    }
    return fresh;
  }

  String get fingerprint =>
      sha256.convert(CryptoUtils.getBytesFromPEMString(cert)).toString();
  SecurityContext context() => SecurityContext()
    ..useCertificateChainBytes(utf8.encode(cert))
    ..usePrivateKeyBytes(utf8.encode(key));
}

String shortKey(String pin) =>
    [for (var i = 0; i < 16; i += 4) pin.substring(i, i + 4).toUpperCase()]
        .join(' ');

typedef Invitation = ({Uri origin, String pin, String code});
String invitation(Uri url, String pin, String code) => Uri(
  scheme: 'filemate',
  host: 'pair',
  queryParameters: {
    'ip': url.host,
    'port': url.port.toString(),
    'key': pin,
    'code': code,
  },
).toString();
Invitation parseInvitation(String text) {
  const bad = Problem('Choose a Filemate pairing QR code.');
  final uri = Uri.tryParse(text.trim());
  if (uri == null || uri.scheme != 'filemate' || uri.host != 'pair') throw bad;
  final q = uri.queryParameters;
  final pin = q['key'] ?? '', code = q['code'] ?? '';
  final ip = InternetAddress.tryParse(q['ip'] ?? '');
  final port = int.tryParse(q['port'] ?? '') ?? 0;
  if (ip == null ||
      !privateAddress(ip) ||
      port < 1 ||
      port > 65535 ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(pin) ||
      !RegExp(r'^\d{8}$').hasMatch(code)) {
    throw bad;
  }
  return (
    origin: Uri(scheme: 'https', host: ip.address, port: port, path: '/'),
    pin: pin,
    code: code,
  );
}
