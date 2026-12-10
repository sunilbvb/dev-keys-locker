import 'package:dkl_core/dkl_core.dart';

/// Exception thrown when interacting with the OS keystore fails.
class KeyStoreException implements Exception {
  const KeyStoreException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() =>
      cause == null ? 'KeyStoreException: $message' : 'KeyStoreException: $message ($cause)';
}

/// Abstract cross-platform interface to a secure credential vault.
abstract class KeyStore {
  /// Human-readable name of the active OS backend.
  String get backendName;

  /// Creates or updates a secret in the keystore.
  Future<void> setSecret(SecretRef ref, String value);

  /// Retrieves a secret value, or `null` if it does not exist.
  Future<String?> getSecret(SecretRef ref);

  /// Deletes a secret; returns `true` if an item existed and was deleted.
  Future<bool> deleteSecret(SecretRef ref);

  /// Lists metadata for stored secrets (never returns secret values).
  Future<List<SecretMetadata>> listSecrets({
    String? project,
    String? environment,
  });

  /// Fetches all `KEY -> VALUE` pairs for [project] and [environment].
  Future<Map<String, String>> getAllForEnvironment(
    String project,
    String environment,
  ) async {
    final items = await listSecrets(project: project, environment: environment);
    final result = <String, String>{};
    for (final item in items) {
      final ref = SecretRef(
        project: item.project,
        environment: item.environment,
        key: item.key,
      );
      final value = await getSecret(ref);
      if (value != null) {
        result[item.key] = value;
      }
    }
    return result;
  }
}
