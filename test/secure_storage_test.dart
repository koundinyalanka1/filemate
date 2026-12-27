import 'dart:io';

import 'package:filemate/secure_storage.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('filemate/storage');

  test(
    'only ad hoc Mac builds use the Filemate login keychain service',
    () async {
      var adHoc = true;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        expect(Platform.isMacOS, isTrue);
        expect(call.method, 'isAdHocSigned');
        return adHoc;
      });
      addTearDown(() {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      });

      final local = await openSecureStorage();
      if (Platform.isMacOS) {
        final options = local.mOptions as MacOsOptions;
        expect(options.usesDataProtectionKeychain, isFalse);
        expect(options.accountName, 'com.koundinyalanka.filemate');
      } else {
        expect(local, const FlutterSecureStorage());
      }

      adHoc = false;
      expect(await openSecureStorage(), const FlutterSecureStorage());
    },
  );
}
