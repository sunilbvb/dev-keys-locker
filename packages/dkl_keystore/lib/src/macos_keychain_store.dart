import 'dart:convert';
import 'dart:io';

import 'package:dkl_core/dkl_core.dart';

import 'keystore.dart';

/// Stores secrets natively in the macOS Keychain via `/usr/bin/security`.
///
/// Uses `security -i` (stdin mode) with `-X <hex>` when writing so secret values
/// never appear in process command-line arguments (`ps`) and arbitrary UTF-8 /
/// multiline secrets round-trip cleanly.
class MacOsKeychainStore extends KeyStore {
  MacOsKeychainStore({this.keychainPath});

  /// Optional `.keychain-db` path (defaults to the user's login keychain).
  final String? keychainPath;

  static const String _servicePrefix = 'dev-keys-locker/';
  static const String _kind = 'Dev Keys Locker Secret';

  @override
  String get backendName => 'macOS Keychain';

  @override
  Future<void> setSecret(SecretRef ref, String value) async {
    final hexValue = _toHex(utf8.encode(value));
    final args = <String>[
      'add-generic-password',
      '-U',
      '-s',
      _quoteArg(ref.serviceName),
      '-a',
      _quoteArg(ref.key),
      '-D',
      _quoteArg(_kind),
      '-l',
      _quoteArg('${ref.project} (${ref.environment}): ${ref.key}'),
      '-X',
      hexValue,
      if (keychainPath != null) _quoteArg(keychainPath!),
    ];

    final result = await _runInteractive('${args.join(' ')}\n');
    if (result.exitCode != 0) {
      throw KeyStoreException(
        'Failed to store secret ${ref.toUri()} in macOS Keychain',
        cause: result.stderr.toString().trim(),
      );
    }
  }

  @override
  Future<String?> getSecret(SecretRef ref) async {
    final args = <String>[
      'find-generic-password',
      '-s',
      ref.serviceName,
      '-a',
      ref.key,
      '-g',
      if (keychainPath != null) keychainPath!,
    ];

    final result = await Process.run('/usr/bin/security', args);
    if (result.exitCode != 0) {
      final stderr = result.stderr.toString();
      if (stderr.contains('could not be found') || result.exitCode == 44) {
        return null;
      }
      throw KeyStoreException(
        'Failed to read secret ${ref.toUri()} from macOS Keychain',
        cause: stderr.trim(),
      );
    }

    // `security find-generic-password -g` prints `password: ...` on stderr.
    final combined = '${result.stderr}\n${result.stdout}';
    return _parseFindGenericPasswordOutput(combined);
  }

  @override
  Future<bool> deleteSecret(SecretRef ref) async {
    final args = <String>[
      'delete-generic-password',
      '-s',
      ref.serviceName,
      '-a',
      ref.key,
      if (keychainPath != null) keychainPath!,
    ];

    final result = await Process.run('/usr/bin/security', args);
    if (result.exitCode == 0) return true;
    final stderr = result.stderr.toString();
    if (stderr.contains('could not be found') || result.exitCode == 44) {
      return false;
    }
    throw KeyStoreException(
      'Failed to delete secret ${ref.toUri()} from macOS Keychain',
      cause: stderr.trim(),
    );
  }

  @override
  Future<List<SecretMetadata>> listSecrets({
    String? project,
    String? environment,
  }) async {
    final args = <String>[
      'dump-keychain',
      if (keychainPath != null) keychainPath!,
    ];
    final result = await Process.run('/usr/bin/security', args);
    if (result.exitCode != 0) {
      throw KeyStoreException(
        'Failed to enumerate macOS Keychain items',
        cause: result.stderr.toString().trim(),
      );
    }

    return parseDumpKeychainOutput(
      result.stdout.toString(),
      project: project,
      environment: environment,
    );
  }

  /// Parses `security dump-keychain` text output into safe [SecretMetadata].
  static List<SecretMetadata> parseDumpKeychainOutput(
    String output, {
    String? project,
    String? environment,
  }) {
    final items = <SecretMetadata>[];
    final seen = <String>{};

    final blocks = output.split(RegExp(r'(?=^keychain: )', multiLine: true));
    final svceRegex = RegExp(r'"svce"<blob>="([^"]*)"');
    final acctRegex = RegExp(r'"acct"<blob>="([^"]*)"');

    for (final block in blocks) {
      final svce = svceRegex.firstMatch(block)?.group(1);
      final acct = acctRegex.firstMatch(block)?.group(1);
      if (svce == null || acct == null) continue;
      if (!svce.startsWith(_servicePrefix)) continue;

      final rest = svce.substring(_servicePrefix.length);
      final slashIndex = rest.indexOf('/');
      if (slashIndex <= 0 || slashIndex == rest.length - 1) continue;

      final itemProject = rest.substring(0, slashIndex);
      final itemEnv = rest.substring(slashIndex + 1);

      if (project != null && itemProject != project) continue;
      if (environment != null && itemEnv != environment) continue;

      final uniqueKey = '$itemProject/$itemEnv/$acct';
      if (!seen.add(uniqueKey)) continue;

      items.add(
        SecretMetadata(
          project: itemProject,
          environment: itemEnv,
          key: acct,
          isSet: true,
        ),
      );
    }

    items.sort((a, b) => a.key.compareTo(b.key));
    return items;
  }

  /// Parses `security find-generic-password -g` password line.
  ///
  /// macOS emits either:
  /// - `password: "plain text"`
  /// - `password: 0x61620a6364  "ab\012cd"` (for multiline/special bytes)
  /// - `password: ""`
  static String? _parseFindGenericPasswordOutput(String output) {
    final lines = output.replaceAll('\r\n', '\n').split('\n');
    for (final line in lines) {
      if (!line.startsWith('password:')) continue;
      final rest = line.substring('password:'.length).trim();
      if (rest.startsWith('0x')) {
        final hexPart = rest.split(RegExp(r'\s+')).first.substring(2);
        return utf8.decode(_fromHex(hexPart));
      }
      if (rest.startsWith('"') && rest.endsWith('"') && rest.length >= 2) {
        return rest.substring(1, rest.length - 1);
      }
      return rest;
    }
    return null;
  }

  Future<ProcessResult> _runInteractive(String commands) async {
    final process = await Process.start('/usr/bin/security', ['-i']);
    process.stdin.write(commands);
    await process.stdin.close();
    final stdoutFuture = utf8.decodeStream(process.stdout);
    final stderrFuture = utf8.decodeStream(process.stderr);
    final code = await process.exitCode;
    return ProcessResult(
      process.pid,
      code,
      await stdoutFuture,
      await stderrFuture,
    );
  }

  static String _quoteArg(String value) {
    final escaped = value.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
    return '"$escaped"';
  }

  static String _toHex(List<int> bytes) {
    final buf = StringBuffer();
    for (final b in bytes) {
      buf.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }

  static List<int> _fromHex(String hex) {
    final bytes = <int>[];
    for (var i = 0; i + 1 < hex.length; i += 2) {
      bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
    }
    return bytes;
  }
}
