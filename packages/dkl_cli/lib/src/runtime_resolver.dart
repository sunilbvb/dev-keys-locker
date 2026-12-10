import 'dart:io';

import 'package:dkl_core/dkl_core.dart';
import 'package:dkl_keystore/dkl_keystore.dart';
import 'package:path/path.dart' as p;

/// Resolves runtime environment variables by combining OS Keychain entries,
/// cross-project `locker://` references from `.env.schema`, and `@public`
/// defaults, while validating `@required` declarations.
class RuntimeEnvResolver {
  const RuntimeEnvResolver._();

  static Future<
      ({
        Map<String, String> env,
        Map<String, String> secretsToRedact,
        List<String> missingRequired,
        ProjectConfig? config,
        String? rootDir,
      })> resolve({
    required KeyStore keyStore,
    required ProjectRegistry registry,
    required String project,
    required String environment,
    String? projectRootDir,
  }) async {
    String? rootDir = projectRootDir;
    ProjectConfig? config;

    if (rootDir != null) {
      final discovered = await ProjectConfig.discover(rootDir);
      config = discovered?.config;
      rootDir = discovered?.rootDir ?? rootDir;
    } else {
      final reg = await registry.findByName(project);
      if (reg != null && reg.path.isNotEmpty) {
        rootDir = reg.path;
        final discovered = await ProjectConfig.discover(reg.path);
        config = discovered?.config;
      }
    }

    final resolved = await keyStore.getAllForEnvironment(project, environment);
    final publicKeys = <String>{};
    final missingRequired = <String>[];

    if (rootDir != null) {
      final schemaPath = p.join(rootDir, config?.schemaFile ?? '.env.schema');
      final schemaFile = File(schemaPath);
      if (await schemaFile.exists()) {
        final entries = EnvParser.parseSchema(await schemaFile.readAsString());
        for (final entry in entries) {
          if (!entry.sensitive) {
            publicKeys.add(entry.key);
          }

          if (!resolved.containsKey(entry.key)) {
            if (entry.referenceUri != null) {
              final ref = SecretRef.tryParse(entry.referenceUri!);
              if (ref != null) {
                final referencedValue = await keyStore.getSecret(ref);
                if (referencedValue != null) {
                  resolved[entry.key] = referencedValue;
                }
              }
            } else if (!entry.sensitive && entry.defaultValue != null) {
              resolved[entry.key] = entry.defaultValue!;
            }
          }

          if (entry.required &&
              (!resolved.containsKey(entry.key) ||
                  resolved[entry.key]!.isEmpty)) {
            missingRequired.add(entry.key);
          }
        }
      }
    }

    final secretsToRedact = <String, String>{
      for (final MapEntry(:key, :value) in resolved.entries)
        if (!publicKeys.contains(key)) key: value,
    };

    return (
      env: resolved,
      secretsToRedact: secretsToRedact,
      missingRequired: missingRequired,
      config: config,
      rootDir: rootDir,
    );
  }
}
