import 'package:dkl_core/dkl_core.dart';

import 'keystore.dart';

/// Deterministic in-memory [KeyStore] for tests and ephemeral sandboxes.
class MemoryKeyStore extends KeyStore {
  final Map<String, ({SecretRef ref, String value, DateTime updatedAt})>
      _entries = {};

  @override
  String get backendName => 'In-Memory Vault (Test)';

  String _keyOf(SecretRef ref) => '${ref.project}::${ref.environment}::${ref.key}';

  @override
  Future<void> setSecret(SecretRef ref, String value) async {
    _entries[_keyOf(ref)] = (
      ref: ref,
      value: value,
      updatedAt: DateTime.now().toUtc(),
    );
  }

  @override
  Future<String?> getSecret(SecretRef ref) async => _entries[_keyOf(ref)]?.value;

  @override
  Future<bool> deleteSecret(SecretRef ref) async =>
      _entries.remove(_keyOf(ref)) != null;

  @override
  Future<List<SecretMetadata>> listSecrets({
    String? project,
    String? environment,
  }) async {
    final results = <SecretMetadata>[];
    for (final entry in _entries.values) {
      if (project != null && entry.ref.project != project) continue;
      if (environment != null && entry.ref.environment != environment) continue;
      results.add(
        SecretMetadata(
          project: entry.ref.project,
          environment: entry.ref.environment,
          key: entry.ref.key,
          isSet: true,
          updatedAt: entry.updatedAt,
        ),
      );
    }
    results.sort((a, b) => a.key.compareTo(b.key));
    return results;
  }
}
