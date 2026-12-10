import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:dkl_core/dkl_core.dart';
import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

import 'keystore.dart';

typedef _CredEnumerateNative = Int32 Function(
  Pointer<Utf16> filter,
  Uint32 flags,
  Pointer<Uint32> count,
  Pointer<Pointer<Pointer<CREDENTIAL>>> credentials,
);
typedef _CredEnumerateDart = int Function(
  Pointer<Utf16> filter,
  int flags,
  Pointer<Uint32> count,
  Pointer<Pointer<Pointer<CREDENTIAL>>> credentials,
);

/// Stores secrets natively in the Windows Credential Manager via `advapi32.dll`
/// (`CredWriteW`, `CredReadW`, `CredEnumerateW`, `CredDeleteW`).
///
/// TargetName format: `dev-keys-locker/<project>/<environment>/<KEY>`.
class WindowsCredManStore extends KeyStore {
  static const String _targetPrefix = 'dev-keys-locker/';
  static const int _errorNotFound = 1168;

  late final _CredEnumerateDart _credEnumerate = DynamicLibrary.open(
    'advapi32.dll',
  ).lookupFunction<_CredEnumerateNative, _CredEnumerateDart>(
    'CredEnumerateW',
  );

  @override
  String get backendName => 'Windows Credential Manager';

  String _targetName(SecretRef ref) =>
      '$_targetPrefix${ref.project}/${ref.environment}/${ref.key}';

  @override
  Future<void> setSecret(SecretRef ref, String value) async {
    final targetPtr = _targetName(ref).toNativeUtf16();
    final userPtr = ref.key.toNativeUtf16();
    final commentPtr = 'Dev Keys Locker (${ref.project}/${ref.environment})'.toNativeUtf16();
    final secretBytes = Uint8List.fromList(utf8.encode(value));
    final blobPtr = calloc<Uint8>(secretBytes.length);

    try {
      blobPtr.asTypedList(secretBytes.length).setAll(0, secretBytes);

      final cred = calloc<CREDENTIAL>();
      try {
        cred.ref.Flags = 0;
        cred.ref.Type = CRED_TYPE_GENERIC;
        cred.ref.TargetName = targetPtr;
        cred.ref.Comment = commentPtr;
        cred.ref.CredentialBlobSize = secretBytes.length;
        cred.ref.CredentialBlob = blobPtr;
        cred.ref.Persist = CRED_PERSIST_LOCAL_MACHINE;
        cred.ref.AttributeCount = 0;
        cred.ref.Attributes = nullptr;
        cred.ref.TargetAlias = nullptr;
        cred.ref.UserName = userPtr;

        final ok = CredWrite(cred, 0);
        if (ok == 0) {
          throw KeyStoreException(
            'Failed to write ${ref.toUri()} to Windows Credential Manager',
            cause: 'Win32 error ${GetLastError()}',
          );
        }
      } finally {
        calloc.free(cred);
      }
    } finally {
      calloc.free(targetPtr);
      calloc.free(userPtr);
      calloc.free(commentPtr);
      calloc.free(blobPtr);
    }
  }

  @override
  Future<String?> getSecret(SecretRef ref) async {
    final targetPtr = _targetName(ref).toNativeUtf16();
    final pCred = calloc<Pointer<CREDENTIAL>>();
    try {
      final ok = CredRead(targetPtr, CRED_TYPE_GENERIC, 0, pCred);
      if (ok == 0) {
        final err = GetLastError();
        if (err == _errorNotFound) return null;
        throw KeyStoreException(
          'Failed to read ${ref.toUri()} from Windows Credential Manager',
          cause: 'Win32 error $err',
        );
      }

      final cred = pCred.value;
      try {
        final size = cred.ref.CredentialBlobSize;
        if (size == 0 || cred.ref.CredentialBlob == nullptr) return '';
        final bytes = cred.ref.CredentialBlob.asTypedList(size);
        return utf8.decode(bytes);
      } finally {
        CredFree(cred);
      }
    } finally {
      calloc.free(targetPtr);
      calloc.free(pCred);
    }
  }

  @override
  Future<bool> deleteSecret(SecretRef ref) async {
    final targetPtr = _targetName(ref).toNativeUtf16();
    try {
      final ok = CredDelete(targetPtr, CRED_TYPE_GENERIC, 0);
      if (ok != 0) return true;
      final err = GetLastError();
      if (err == _errorNotFound) return false;
      throw KeyStoreException(
        'Failed to delete ${ref.toUri()} from Windows Credential Manager',
        cause: 'Win32 error $err',
      );
    } finally {
      calloc.free(targetPtr);
    }
  }

  @override
  Future<List<SecretMetadata>> listSecrets({
    String? project,
    String? environment,
  }) async {
    final filterStr = switch ((project, environment)) {
      (final String proj, final String env) => '$_targetPrefix$proj/$env/*',
      (final String proj, null) => '$_targetPrefix$proj/*',
      _ => '$_targetPrefix*',
    };
    final filterPtr = filterStr.toNativeUtf16();
    final countPtr = calloc<Uint32>();
    final credsPtr = calloc<Pointer<Pointer<CREDENTIAL>>>();

    try {
      final ok = _credEnumerate(filterPtr, 0, countPtr, credsPtr);
      if (ok == 0) {
        final err = GetLastError();
        if (err == _errorNotFound) return [];
        throw KeyStoreException(
          'Failed to enumerate Windows Credential Manager entries',
          cause: 'Win32 error $err',
        );
      }

      final count = countPtr.value;
      final listPtr = credsPtr.value;
      try {
        final results = <SecretMetadata>[];
        for (var i = 0; i < count; i++) {
          final cred = listPtr[i];
          final target = cred.ref.TargetName.toDartString();
          final parsed = parseTargetName(target);
          if (parsed == null) continue;
          if (project != null && parsed.project != project) continue;
          if (environment != null && parsed.environment != environment) continue;
          results.add(
            SecretMetadata(
              project: parsed.project,
              environment: parsed.environment,
              key: parsed.key,
              isSet: true,
            ),
          );
        }
        results.sort((a, b) => a.key.compareTo(b.key));
        return results;
      } finally {
        CredFree(listPtr);
      }
    } finally {
      calloc.free(filterPtr);
      calloc.free(countPtr);
      calloc.free(credsPtr);
    }
  }

  /// Parses `dev-keys-locker/<project>/<env>/<KEY>` into a [SecretRef].
  static SecretRef? parseTargetName(String target) {
    if (!target.startsWith(_targetPrefix)) return null;
    final rest = target.substring(_targetPrefix.length);
    final parts = rest.split('/');
    if (parts.length != 3) return null;
    if (parts.any((part) => part.isEmpty)) return null;
    return SecretRef(
      project: parts[0],
      environment: parts[1],
      key: parts[2],
    );
  }
}
