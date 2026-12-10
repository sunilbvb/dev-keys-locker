import 'dart:io';

import 'keystore.dart';
import 'macos_keychain_store.dart';
import 'windows_credman_store.dart';

/// Creates the native [KeyStore] implementation for the host operating system.
KeyStore createPlatformKeyStore({String? macOsKeychainPath}) {
  if (Platform.isMacOS) {
    return MacOsKeychainStore(keychainPath: macOsKeychainPath);
  }
  if (Platform.isWindows) {
    return WindowsCredManStore();
  }
  throw UnsupportedError(
    'Unsupported platform "${Platform.operatingSystem}". '
    'Dev Keys Locker supports macOS Keychain and Windows Credential Manager.',
  );
}
