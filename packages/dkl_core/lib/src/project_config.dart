import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

/// Project-level configuration stored in `devkeys.yaml` (safe to commit to Git).
class ProjectConfig {
  const ProjectConfig({
    required this.name,
    this.environments = const ['dev', 'staging', 'prod'],
    this.defaultEnvironment = 'dev',
    this.schemaFile = '.env.schema',
    this.redactOutput = true,
    this.requireAuthForProd = false,
  });

  static const String configFileName = 'devkeys.yaml';

  final String name;
  final List<String> environments;
  final String defaultEnvironment;
  final String schemaFile;
  final bool redactOutput;
  final bool requireAuthForProd;

  /// Loads `devkeys.yaml` from [directory] or walks up parent directories.
  static Future<({ProjectConfig config, String rootDir})?> discover(
    String startDirectory,
  ) async {
    var current = Directory(p.normalize(p.absolute(startDirectory)));
    while (true) {
      final candidate = File(p.join(current.path, configFileName));
      if (await candidate.exists()) {
        final content = await candidate.readAsString();
        return (config: parseYaml(content), rootDir: current.path);
      }
      final parent = current.parent;
      if (parent.path == current.path) return null;
      current = parent;
    }
  }

  static ProjectConfig parseYaml(String content) {
    final doc = loadYaml(content);
    if (doc is! YamlMap) {
      throw const FormatException('devkeys.yaml must be a YAML mapping.');
    }
    final name = doc['name']?.toString().trim();
    if (name == null || name.isEmpty) {
      throw const FormatException('devkeys.yaml must specify a non-empty "name".');
    }

    final envsRaw = doc['environments'];
    final envs = envsRaw is YamlList
        ? envsRaw.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList()
        : <String>['dev', 'staging', 'prod'];

    final defaultEnv =
        doc['default_environment']?.toString().trim() ??
        (envs.isNotEmpty ? envs.first : 'dev');

    final schemaFile = doc['schema_file']?.toString().trim() ?? '.env.schema';
    final redactOutput = doc['redact_output'] as bool? ?? true;
    final requireAuthForProd = doc['require_auth_for_prod'] as bool? ?? false;

    return ProjectConfig(
      name: name,
      environments: envs.isEmpty ? const ['dev'] : envs,
      defaultEnvironment: defaultEnv,
      schemaFile: schemaFile,
      redactOutput: redactOutput,
      requireAuthForProd: requireAuthForProd,
    );
  }

  String toYaml() {
    final buf = StringBuffer()
      ..writeln('# Dev Keys Locker configuration (safe to commit)')
      ..writeln('name: $name')
      ..writeln('default_environment: $defaultEnvironment')
      ..writeln('schema_file: $schemaFile')
      ..writeln('redact_output: $redactOutput')
      ..writeln('require_auth_for_prod: $requireAuthForProd')
      ..writeln('environments:');
    for (final env in environments) {
      buf.writeln('  - $env');
    }
    return buf.toString();
  }

  Future<void> saveToDirectory(String directory) async {
    final file = File(p.join(directory, configFileName));
    await file.writeAsString(toYaml());
  }
}
