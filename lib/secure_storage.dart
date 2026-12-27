import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

Future<FlutterSecureStorage> openSecureStorage() async {
  // Ad hoc Mac builds lack a provisioned access group. Use a Filemate-specific
  // service in the login keychain only for these local builds.
  const storage = MethodChannel('filemate/storage');
  if (Platform.isMacOS &&
      await storage.invokeMethod<bool>('isAdHocSigned') == true) {
    return const FlutterSecureStorage(
      mOptions: MacOsOptions(
        accountName: 'com.koundinyalanka.filemate',
        usesDataProtectionKeychain: false,
      ),
    );
  }
  return const FlutterSecureStorage();
}
