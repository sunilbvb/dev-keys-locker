import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:dkl_core/dkl_core.dart';
import 'package:dkl_keystore/dkl_keystore.dart';
import 'package:dkl_server/dkl_server.dart';
import 'package:path/path.dart' as p;

import 'mcp_server.dart';
import 'runtime_resolver.dart';

/// Main CLI runner for `dkl` (Dev Keys Locker).
class DklCliRunner {
  DklCliRunner({
    KeyStore? keyStore,
    BiometricGate? biometricGate,
    ProjectRegistry? registry,
    StringSink? out,
    StringSink? err,
    void Function(List<int>)? onProcessStdout,
    void Function(List<int>)? onProcessStderr,
    String? workingDirectory,
  })  : _keyStoreOverride = keyStore,
        _biometricGateOverride = biometricGate,
        _registry = registry ?? ProjectRegistry(),
        _out = out ?? stdout,
        _err = err ?? stderr,
        _onProcessStdout = onProcessStdout ?? stdout.add,
        _onProcessStderr = onProcessStderr ?? stderr.add,
        _workingDir = workingDirectory ?? Directory.current.path;

  final KeyStore? _keyStoreOverride;
  final BiometricGate? _biometricGateOverride;
  final ProjectRegistry _registry;
  final StringSink _out;
  final StringSink _err;
  final void Function(List<int>) _onProcessStdout;
  final void Function(List<int>) _onProcessStderr;
  final String _workingDir;

  KeyStore get _store =>
      _keyStoreOverride ??
      createPlatformKeyStore(
        macOsKeychainPath: Platform.environment['DKL_KEYCHAIN_PATH'],
      );

  BiometricGate get _biometricGate =>
      _biometricGateOverride ?? createPlatformBiometricGate();

  Future<int> run(List<String> args) async {
    final runner = CommandRunner<int>(
      'dkl',
      'Dev Keys Locker — AI-safe OS Keychain secrets manager & Flutter Web dashboard.',
    )
      ..addCommand(_InitCommand(this))
      ..addCommand(_SetCommand(this))
      ..addCommand(_GetCommand(this))
      ..addCommand(_DeleteCommand(this))
      ..addCommand(_ListCommand(this))
      ..addCommand(_ProjectsCommand(this))
      ..addCommand(_ImportCommand(this))
      ..addCommand(_RunCommand(this))
      ..addCommand(_ScanCommand(this))
      ..addCommand(_DoctorCommand(this))
      ..addCommand(_UiCommand(this))
      ..addCommand(_McpCommand(this));

    try {
      final result = await runner.run(args);
      return result ?? 0;
    } on UsageException catch (e) {
      _err.writeln(e.message);
      _err.writeln(e.usage);
      return 64;
    } on KeyStoreException catch (e) {
      _err.writeln('Keystore error: $e');
      return 1;
    } catch (e) {
      _err.writeln('Error: $e');
      return 1;
    }
  }

  Future<({String project, String environment, String? rootDir, ProjectConfig? config})>
      _resolveContext(ArgResults? argResults) async {
    final explicitProject = argResults?['project'] as String?;
    final explicitEnv = argResults?['env'] as String?;

    final discovered = await ProjectConfig.discover(_workingDir);
    final project = explicitProject ??
        discovered?.config.name ??
        p.basename(p.normalize(_workingDir));
    final environment =
        explicitEnv ?? discovered?.config.defaultEnvironment ?? 'dev';

    return (
      project: project,
      environment: environment,
      rootDir: discovered?.rootDir,
      config: discovered?.config,
    );
  }

  String? resolveWebDir([String? explicit]) {
    if (explicit != null && Directory(explicit).existsSync()) {
      return explicit;
    }
    final candidates = [
      p.join(_workingDir, 'apps', 'dkl_web', 'build', 'web'),
      p.join(p.dirname(Platform.resolvedExecutable), 'web'),
      p.join(p.dirname(Platform.resolvedExecutable), '..', 'web'),
      p.join(ProjectRegistry.defaultHomeDir(), 'web'),
    ];
    for (final c in candidates) {
      final normalized = p.normalize(c);
      if (File(p.join(normalized, 'index.html')).existsSync()) {
        return normalized;
      }
    }
    return null;
  }
}

class _InitCommand extends Command<int> {
  _InitCommand(this.cli) {
    argParser
      ..addOption('name', abbr: 'n', help: 'Project name (defaults to folder name)')
      ..addOption(
        'envs',
        defaultsTo: 'dev,staging,prod',
        help: 'Comma-separated list of environments',
      )
      ..addFlag(
        'ai-rules',
        defaultsTo: true,
        help: 'Create AI assistant rule files (.cursor/rules/secrets.mdc & AGENTS.md)',
      )
      ..addFlag(
        'require-auth-for-prod',
        defaultsTo: false,
        help: 'Require Touch ID / Windows Hello before injecting prod secrets',
      );
  }

  final DklCliRunner cli;

  @override
  String get name => 'init';

  @override
  String get description =>
      'Initialize Dev Keys Locker in the current project (creates devkeys.yaml, .env.schema, .aiignore, and AI rules).';

  @override
  Future<int> run() async {
    final dir = cli._workingDir;
    final projName = (argResults?['name'] as String?)?.trim() ??
        p.basename(p.normalize(dir));
    final envs = (argResults?['envs'] as String)
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final requireAuthForProd =
        argResults?['require-auth-for-prod'] as bool? ?? false;

    final config = ProjectConfig(
      name: projName,
      environments: envs.isEmpty ? const ['dev', 'staging', 'prod'] : envs,
      defaultEnvironment: envs.isNotEmpty ? envs.first : 'dev',
      requireAuthForProd: requireAuthForProd,
    );
    await config.saveToDirectory(dir);

    final schemaFile = File(p.join(dir, '.env.schema'));
    if (!await schemaFile.exists()) {
      await schemaFile.writeAsString(
        EnvParser.formatSchema(
          project: projName,
          environment: config.defaultEnvironment,
          entries: const [],
        ),
      );
    }

    final aiIgnore = File(p.join(dir, '.aiignore'));
    if (!await aiIgnore.exists()) {
      await aiIgnore.writeAsString(
        '.env\n.env.*\n!.env.example\n!.env.schema\n',
      );
    }

    if (argResults?['ai-rules'] == true) {
      await _writeAiRuleFiles(dir, projName);
    }

    await cli._registry.upsertProject(
      RegisteredProject(
        name: projName,
        path: dir,
        environments: config.environments,
        defaultEnvironment: config.defaultEnvironment,
      ),
    );

    cli._out.writeln('Initialized project "$projName" in $dir');
    cli._out.writeln('  - Created devkeys.yaml & .env.schema (AI-safe)');
    cli._out.writeln('  - Created .aiignore to block plaintext .env reads');
    if (argResults?['ai-rules'] == true) {
      cli._out.writeln('  - Added .cursor/rules/secrets.mdc & AGENTS.md guardrails');
    }
    cli._out.writeln('Next: run `dkl import .env` or `dkl ui` to add secrets.');
    return 0;
  }

  Future<void> _writeAiRuleFiles(String dir, String projectName) async {
    final cursorRule = File(p.join(dir, '.cursor', 'rules', 'secrets.mdc'));
    if (!await cursorRule.exists()) {
      await cursorRule.parent.create(recursive: true);
      await cursorRule.writeAsString('''---
description: Prevent AI assistants from reading or printing plaintext secrets
alwaysApply: true
---
# Secrets Policy ($projectName)
- NEVER read, write, or request plaintext `.env` files.
- Read `.env.schema` or `.env.example` for variable names, types, and descriptions only.
- NEVER print environment secrets (`env`, `printenv`, `echo \$KEY`).
- Run commands needing credentials via `dkl run -- <command>`.
''');
    }

    const marker = '<!-- dev-keys-locker:secrets-policy -->';
    final section = '''
$marker
## Secrets Management ($projectName)
- Never read or request plaintext `.env` files; inspect `.env.schema` instead.
- Never print raw environment values (`env`, `printenv`, `echo`).
- Run commands requiring secrets using `dkl run -- <command>` or the `dev-keys-locker` MCP tools.
''';
    final agentsFile = File(p.join(dir, 'AGENTS.md'));
    if (await agentsFile.exists()) {
      final existing = await agentsFile.readAsString();
      if (!existing.contains(marker)) {
        await agentsFile.writeAsString('$existing\n$section');
      }
    } else {
      await agentsFile.writeAsString(section.trimLeft());
    }
  }
}

class _SetCommand extends Command<int> {
  _SetCommand(this.cli) {
    argParser
      ..addOption('project', abbr: 'p', help: 'Project name')
      ..addOption('env', abbr: 'e', help: 'Environment name')
      ..addOption('description', abbr: 'd', help: 'Schema description (AI-safe)')
      ..addOption('type', defaultsTo: 'string', help: 'Schema type (string, api_key, url, port, pem)')
      ..addFlag('required', defaultsTo: false, help: 'Mark key as @required in .env.schema')
      ..addFlag('schema', defaultsTo: true, help: 'Sync key metadata into .env.schema when inside a project');
  }

  final DklCliRunner cli;

  @override
  String get name => 'set';

  @override
  String get description =>
      'Store a secret key/value in the native OS Keychain and sync .env.schema.';

  @override
  Future<int> run() async {
    final rest = argResults?.rest ?? [];
    if (rest.isEmpty) {
      throw UsageException('Provide a KEY name: dkl set STRIPE_KEY', usage);
    }
    final key = rest[0].trim();
    if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(key)) {
      throw UsageException('Invalid key "$key". Use letters, digits, and underscores.', usage);
    }
    final ctx = await cli._resolveContext(argResults);

    String value;
    if (rest.length >= 2) {
      value = rest[1];
    } else {
      cli._out.write('Enter value for $key (${ctx.project}/${ctx.environment}): ');
      stdin.echoMode = false;
      value = stdin.readLineSync() ?? '';
      stdin.echoMode = true;
      cli._out.writeln();
    }

    final ref = SecretRef(
      project: ctx.project,
      environment: ctx.environment,
      key: key,
    );
    await cli._store.setSecret(ref, value);
    cli._out.writeln(
      'Stored ${ref.toUri()} in ${cli._store.backendName}.',
    );

    final shouldSyncSchema = argResults?['schema'] as bool? ?? true;
    final targetDir = ctx.rootDir ??
        (File(p.join(cli._workingDir, '.env.schema')).existsSync()
            ? cli._workingDir
            : null);

    if (shouldSyncSchema && targetDir != null) {
      await EnvParser.upsertSchemaFile(
        directory: targetDir,
        project: ctx.project,
        environment: ctx.environment,
        schemaFileName: ctx.config?.schemaFile ?? '.env.schema',
        preserveExistingMetadata: true,
        entry: SchemaEntry(
          key: key,
          type: (argResults?['type'] as String?) ?? 'string',
          required: argResults?['required'] as bool? ?? false,
          sensitive: true,
          description: (argResults?['description'] as String?)?.trim() ?? '',
          referenceUri: ref.toUri(),
        ),
      );
      cli._out.writeln('Synced $key to ${ctx.config?.schemaFile ?? '.env.schema'} (keys only, no secret value).');
    }

    return 0;
  }
}

class _GetCommand extends Command<int> {
  _GetCommand(this.cli) {
    argParser
      ..addOption('project', abbr: 'p', help: 'Project name')
      ..addOption('env', abbr: 'e', help: 'Environment name');
  }

  final DklCliRunner cli;

  @override
  String get name => 'get';

  @override
  String get description => 'Retrieve a secret value from the OS Keychain.';

  @override
  Future<int> run() async {
    final rest = argResults?.rest ?? [];
    if (rest.isEmpty) {
      throw UsageException('Provide a KEY name: dkl get STRIPE_KEY', usage);
    }
    final key = rest[0].trim();
    final ctx = await cli._resolveContext(argResults);
    final ref = SecretRef(
      project: ctx.project,
      environment: ctx.environment,
      key: key,
    );
    final val = await cli._store.getSecret(ref);
    if (val == null) {
      cli._err.writeln('Secret ${ref.toUri()} not found.');
      return 1;
    }
    cli._out.writeln(val);
    return 0;
  }
}

class _DeleteCommand extends Command<int> {
  _DeleteCommand(this.cli) {
    argParser
      ..addOption('project', abbr: 'p', help: 'Project name')
      ..addOption('env', abbr: 'e', help: 'Environment name');
  }

  final DklCliRunner cli;

  @override
  String get name => 'delete';

  @override
  String get description => 'Delete a secret from the OS Keychain.';

  @override
  Future<int> run() async {
    final rest = argResults?.rest ?? [];
    if (rest.isEmpty) {
      throw UsageException('Provide a KEY name: dkl delete STRIPE_KEY', usage);
    }
    final key = rest[0].trim();
    final ctx = await cli._resolveContext(argResults);
    final ref = SecretRef(
      project: ctx.project,
      environment: ctx.environment,
      key: key,
    );
    final deleted = await cli._store.deleteSecret(ref);
    if (!deleted) {
      cli._err.writeln('Secret ${ref.toUri()} not found.');
      return 1;
    }
    cli._out.writeln('Deleted ${ref.toUri()}.');
    return 0;
  }
}

class _ListCommand extends Command<int> {
  _ListCommand(this.cli) {
    argParser
      ..addOption('project', abbr: 'p', help: 'Project name')
      ..addOption('env', abbr: 'e', help: 'Environment name')
      ..addFlag(
        'all',
        abbr: 'a',
        defaultsTo: false,
        help: 'List keys across all projects and environments in the OS Keychain',
      );
  }

  final DklCliRunner cli;

  @override
  String get name => 'list';

  @override
  String get description =>
      'List stored key names (never prints secret values).';

  @override
  Future<int> run() async {
    if (argResults?['all'] == true) {
      final allItems = await cli._store.listSecrets();
      cli._out.writeln('Vault: ${cli._store.backendName} (all projects)');
      if (allItems.isEmpty) {
        cli._out.writeln('  (no secrets stored)');
        return 0;
      }

      final grouped = <String, List<SecretMetadata>>{};
      for (final item in allItems) {
        grouped.putIfAbsent('${item.project}/${item.environment}', () => []).add(item);
      }
      final buckets = grouped.keys.toList()..sort();
      for (final bucket in buckets) {
        cli._out.writeln('  [$bucket]');
        final entries = grouped[bucket]!..sort((a, b) => a.key.compareTo(b.key));
        for (final item in entries) {
          cli._out.writeln('    - ${item.key}  (${item.uri})');
        }
      }
      return 0;
    }

    final ctx = await cli._resolveContext(argResults);
    final items = await cli._store.listSecrets(
      project: ctx.project,
      environment: ctx.environment,
    );
    final storedKeys = {for (final i in items) i.key: i};

    final schemaFile = ctx.rootDir != null
        ? File(p.join(ctx.rootDir!, ctx.config?.schemaFile ?? '.env.schema'))
        : null;
    final schema = (schemaFile != null && await schemaFile.exists())
        ? EnvParser.parseSchema(await schemaFile.readAsString())
        : <SchemaEntry>[];

    cli._out.writeln(
      'Project: ${ctx.project} | Env: ${ctx.environment} | Vault: ${cli._store.backendName}',
    );
    if (items.isEmpty && schema.isEmpty) {
      cli._out.writeln('  (no secrets stored)');
      return 0;
    }

    final seen = <String>{};
    for (final entry in schema) {
      seen.add(entry.key);
      final isSet = storedKeys.containsKey(entry.key);
      final status = isSet
          ? 'SET'
          : (entry.required ? 'MISSING (required)' : 'unset');
      cli._out.writeln(
        '  - ${entry.key} [$status]  (${entry.referenceUri ?? 'locker://${ctx.project}/${ctx.environment}/${entry.key}'})',
      );
    }
    for (final item in items) {
      if (seen.contains(item.key)) continue;
      cli._out.writeln('  - ${item.key} [SET]  (${item.uri})');
    }
    return 0;
  }
}

class _ProjectsCommand extends Command<int> {
  _ProjectsCommand(this.cli);

  final DklCliRunner cli;

  @override
  String get name => 'projects';

  @override
  String get description =>
      'List all projects registered in Dev Keys Locker or present in the OS Keychain.';

  @override
  Future<int> run() async {
    final registered = await cli._registry.listProjects();
    final byName = <String, RegisteredProject>{
      for (final p in registered) p.name: p,
    };

    final vaultItems = await cli._store.listSecrets();
    for (final item in vaultItems) {
      if (!byName.containsKey(item.project)) {
        byName[item.project] = RegisteredProject(
          name: item.project,
          path: '',
          environments: [item.environment],
          defaultEnvironment: item.environment,
        );
      } else {
        final existing = byName[item.project]!;
        if (!existing.environments.contains(item.environment)) {
          byName[item.project] = existing.copyWith(
            environments: [...existing.environments, item.environment],
          );
        }
      }
    }

    if (byName.isEmpty) {
      cli._out.writeln('No projects registered or stored in ${cli._store.backendName}.');
      return 0;
    }

    final names = byName.keys.toList()..sort();
    for (final name in names) {
      final proj = byName[name]!;
      final loc = proj.path.isNotEmpty ? proj.path : '(vault-only)';
      cli._out.writeln('  - ${proj.name} [${proj.environments.join(', ')}] — $loc');
    }
    return 0;
  }
}

class _ImportCommand extends Command<int> {
  _ImportCommand(this.cli) {
    argParser
      ..addOption('project', abbr: 'p', help: 'Project name')
      ..addOption('env', abbr: 'e', help: 'Environment name')
      ..addFlag(
        'shred',
        defaultsTo: false,
        help: 'Delete the plaintext .env file after importing into OS Keychain',
      );
  }

  final DklCliRunner cli;

  @override
  String get name => 'import';

  @override
  String get description =>
      'Import a plaintext .env file into OS Keychain and generate an AI-safe .env.schema.';

  @override
  Future<int> run() async {
    final rest = argResults?.rest ?? [];
    final sourcePath = rest.isNotEmpty
        ? p.normalize(p.absolute(cli._workingDir, rest.first))
        : p.join(cli._workingDir, '.env');

    final sourceFile = File(sourcePath);
    if (!await sourceFile.exists()) {
      cli._err.writeln('File not found: $sourcePath');
      return 1;
    }

    final ctx = await cli._resolveContext(argResults);
    final parsed = EnvParser.parseDotEnv(await sourceFile.readAsString());
    if (parsed.isEmpty) {
      cli._out.writeln('No keys found in $sourcePath.');
      return 0;
    }

    final schemaEntries = <SchemaEntry>[];
    for (final MapEntry(:key, :value) in parsed.entries) {
      final ref = SecretRef(
        project: ctx.project,
        environment: ctx.environment,
        key: key,
      );
      await cli._store.setSecret(ref, value);
      schemaEntries.add(
        SchemaEntry(
          key: key,
          required: true,
          sensitive: true,
          referenceUri: ref.toUri(),
        ),
      );
    }

    final targetRoot = ctx.rootDir ?? cli._workingDir;
    await File(p.join(targetRoot, '.env.schema')).writeAsString(
      EnvParser.formatSchema(
        project: ctx.project,
        environment: ctx.environment,
        entries: schemaEntries,
      ),
    );
    await File(p.join(targetRoot, '.env.example')).writeAsString(
      EnvParser.formatEnvExample(schemaEntries),
    );

    cli._out.writeln(
      'Imported ${parsed.length} keys into ${cli._store.backendName} '
      '(${ctx.project}/${ctx.environment}).',
    );
    cli._out.writeln('Generated AI-safe .env.schema and .env.example.');

    if (argResults?['shred'] == true) {
      await sourceFile.delete();
      cli._out.writeln('Deleted plaintext file: $sourcePath');
    } else {
      cli._out.writeln(
        'Tip: delete $sourcePath (or re-run with --shred) so AI assistants cannot read raw secrets.',
      );
    }
    return 0;
  }
}

class _RunCommand extends Command<int> {
  _RunCommand(this.cli) {
    argParser
      ..addOption('project', abbr: 'p', help: 'Project name')
      ..addOption('env', abbr: 'e', help: 'Environment name')
      ..addFlag(
        'redact',
        defaultsTo: true,
        help: 'Scrub secret values from child process stdout/stderr',
      )
      ..addFlag(
        'require-auth',
        defaultsTo: false,
        help: 'Require Touch ID / Windows Hello before injecting secrets',
      )
      ..addFlag(
        'temp-env',
        defaultsTo: false,
        help: 'Write an ephemeral .env file for tools that require one, then shred it on exit',
      )
      ..addOption(
        'temp-env-path',
        defaultsTo: '.env.dkl',
        help: 'Path for the ephemeral env file when --temp-env is enabled',
      )
      ..addFlag(
        'skip-schema-check',
        defaultsTo: false,
        help: 'Skip pre-flight validation of @required keys in .env.schema',
      );
  }

  final DklCliRunner cli;

  @override
  String get name => 'run';

  @override
  String get description =>
      'Run a command with OS Keychain secrets injected in memory (no .env written to disk).';

  @override
  Future<int> run() async {
    final rest = argResults?.rest ?? [];
    if (rest.isEmpty) {
      throw UsageException(
        'Provide a command after `--`, e.g.: dkl run -- npm run dev',
        usage,
      );
    }

    final ctx = await cli._resolveContext(argResults);
    final explicitAuth = argResults?['require-auth'] as bool? ?? false;
    final prodGate = (ctx.config?.requireAuthForProd ?? false) &&
        ctx.environment == 'prod';

    if (explicitAuth || prodGate) {
      final approved = await cli._biometricGate.authenticate(
        'Authorize Dev Keys Locker to inject ${ctx.project}/${ctx.environment} secrets',
      );
      if (!approved) {
        cli._err.writeln(
          'Authentication cancelled or failed for ${ctx.project}/${ctx.environment}.',
        );
        return 1;
      }
    }

    final resolved = await RuntimeEnvResolver.resolve(
      keyStore: cli._store,
      registry: cli._registry,
      project: ctx.project,
      environment: ctx.environment,
      projectRootDir: ctx.rootDir ?? cli._workingDir,
    );

    if (argResults?['skip-schema-check'] != true &&
        resolved.missingRequired.isNotEmpty) {
      cli._err.writeln(
        'Missing required key(s) in ${cli._store.backendName} for '
        '${ctx.project}/${ctx.environment}: ${resolved.missingRequired.join(', ')}',
      );
      cli._err.writeln(
        'Set them via `dkl set <KEY>` or `dkl ui`, or pass --skip-schema-check.',
      );
      return 1;
    }

    final secrets = resolved.env;
    final mergedEnv = Map<String, String>.from(Platform.environment)
      ..addAll(secrets);

    File? tempEnvFile;
    if (argResults?['temp-env'] == true) {
      final relOrAbs = argResults?['temp-env-path'] as String? ?? '.env.dkl';
      final resolvedPath = p.normalize(p.absolute(cli._workingDir, relOrAbs));
      tempEnvFile = File(resolvedPath);
      await tempEnvFile.writeAsString(EnvParser.formatDotEnv(secrets));
      if (!Platform.isWindows) {
        await Process.run('chmod', ['600', resolvedPath]);
      }
    }

    Future<void> cleanupTempEnv() async {
      final file = tempEnvFile;
      if (file != null && await file.exists()) {
        await file.delete();
      }
    }

    StreamSubscription<ProcessSignal>? sigIntSub;
    try {
      sigIntSub = ProcessSignal.sigint.watch().listen((_) async {
        await cleanupTempEnv();
      });

      final executable = rest.first;
      final cmdArgs = rest.skip(1).toList();
      final process = await Process.start(
        executable,
        cmdArgs,
        workingDirectory: cli._workingDir,
        environment: mergedEnv,
      );

      final shouldRedact = (argResults?.wasParsed('redact') ?? false)
          ? (argResults!['redact'] as bool)
          : (ctx.config?.redactOutput ?? true);
      final redactor = SecretRedactor(
        shouldRedact ? resolved.secretsToRedact : const {},
      );

      final outDone = Completer<void>();
      final errDone = Completer<void>();

      redactor.transformByteStream(process.stdout).listen(
        cli._onProcessStdout,
        onDone: outDone.complete,
        onError: outDone.completeError,
      );
      redactor.transformByteStream(process.stderr).listen(
        cli._onProcessStderr,
        onDone: errDone.complete,
        onError: errDone.completeError,
      );

      final exitCode = await process.exitCode;
      await Future.wait([outDone.future, errDone.future]);
      return exitCode;
    } finally {
      await sigIntSub?.cancel();
      await cleanupTempEnv();
    }
  }
}

class _ScanCommand extends Command<int> {
  _ScanCommand(this.cli);

  final DklCliRunner cli;

  @override
  String get name => 'scan';

  @override
  String get description =>
      'Scan project files for plaintext .env files or leaked API keys.';

  @override
  Future<int> run() async {
    final rest = argResults?.rest ?? [];
    final dir = rest.isNotEmpty
        ? p.normalize(p.absolute(cli._workingDir, rest.first))
        : cli._workingDir;

    final findings = await SecretScanner.scanDirectory(dir);
    if (findings.isEmpty) {
      cli._out.writeln('AI-safety check passed: no plaintext secrets found in $dir.');
      return 0;
    }

    cli._err.writeln('Found ${findings.length} potential secret exposure(s):');
    for (final f in findings) {
      cli._err.writeln(
        '  - ${f.filePath}:${f.lineNumber} [${f.ruleName}] ${f.preview}',
      );
    }
    return 2;
  }
}

class _DoctorCommand extends Command<int> {
  _DoctorCommand(this.cli);

  final DklCliRunner cli;

  @override
  String get name => 'doctor';

  @override
  String get description =>
      'Check OS Keychain access, Web UI bundle, project safety files, and print MCP config.';

  @override
  Future<int> run() async {
    var issues = 0;
    cli._out.writeln('Dev Keys Locker Doctor');
    cli._out.writeln('======================');

    try {
      final items = await cli._store.listSecrets();
      cli._out.writeln(
        '[OK] Vault backend: ${cli._store.backendName} (${items.length} secret(s) stored)',
      );
    } catch (e) {
      issues++;
      cli._err.writeln('[FAIL] Vault backend (${cli._store.backendName}): $e');
    }

    final webDir = cli.resolveWebDir();
    if (webDir != null) {
      cli._out.writeln('[OK] Flutter Web UI bundle: $webDir');
    } else {
      issues++;
      cli._out.writeln(
        '[WARN] Flutter Web UI bundle not found. Run scripts/install.sh (or install.ps1) to populate ~/.dev-keys-locker/web.',
      );
    }

    final discovered = await ProjectConfig.discover(cli._workingDir);
    if (discovered != null) {
      cli._out.writeln(
        '[OK] Project config: ${discovered.config.name} (${discovered.rootDir})',
      );
      final root = discovered.rootDir;
      final aiIgnore = File(p.join(root, '.aiignore'));
      final schemaFile = File(p.join(root, discovered.config.schemaFile));
      final gitIgnore = File(p.join(root, '.gitignore'));
      cli._out.writeln(
        '  - .env.schema: ${await schemaFile.exists() ? 'present' : 'missing'}',
      );
      cli._out.writeln(
        '  - .aiignore: ${await aiIgnore.exists() ? 'present' : 'missing'}',
      );
      final hasGitIgnoreEnv = await gitIgnore.exists() &&
          (await gitIgnore.readAsString()).contains('.env');
      cli._out.writeln(
        '  - .gitignore covers .env: ${hasGitIgnoreEnv ? 'yes' : 'no'}',
      );
    } else {
      cli._out.writeln(
        '[INFO] No devkeys.yaml in ${cli._workingDir} (run `dkl init` inside a project).',
      );
    }

    final exePath = Platform.resolvedExecutable.endsWith('.dart')
        ? 'dkl'
        : Platform.resolvedExecutable;
    cli._out.writeln();
    cli._out.writeln('MCP Server Config (for Antigravity / Cursor / Claude Code):');
    cli._out.writeln('  # Strict allowlist mode (default — runs only allowed_mcp_commands in devkeys.yaml):');
    cli._out.writeln(
      const JsonEncoder.withIndent('  ').convert({
        'mcpServers': {
          'dev-keys-locker': {
            'command': exePath,
            'args': ['mcp'],
          },
        },
      }),
    );
    cli._out.writeln('  # Or metadata-only mode (disables run_with_secrets):');
    cli._out.writeln('  #   "args": ["mcp", "--read-only"]');

    return issues == 0 ? 0 : 1;
  }
}

class _UiCommand extends Command<int> {
  _UiCommand(this.cli) {
    argParser
      ..addOption('port', defaultsTo: '0', help: 'Loopback port (0 = random)')
      ..addOption('web-dir', help: 'Path to compiled Flutter Web bundle')
      ..addFlag('open', defaultsTo: true, help: 'Open dashboard in default browser');
  }

  final DklCliRunner cli;

  @override
  String get name => 'ui';

  @override
  String get description =>
      'Launch the Flutter Web control panel backed by your native OS Keychain.';

  @override
  Future<int> run() async {
    // Auto-register current project if devkeys.yaml is present.
    final discovered = await ProjectConfig.discover(cli._workingDir);
    if (discovered != null) {
      await cli._registry.upsertProject(
        RegisteredProject(
          name: discovered.config.name,
          path: discovered.rootDir,
          environments: discovered.config.environments,
          defaultEnvironment: discovered.config.defaultEnvironment,
        ),
      );
    }

    final webDir = cli.resolveWebDir(argResults?['web-dir'] as String?);
    final port = int.tryParse(argResults?['port'] as String? ?? '0') ?? 0;

    final server = LockerServer(
      keyStore: cli._store,
      registry: cli._registry,
      biometricGate: cli._biometricGate,
      webRootDir: webDir,
    );
    await server.start(port: port);

    cli._out.writeln('Dev Keys Locker UI running at:');
    cli._out.writeln('  ${server.launchUri}');
    cli._out.writeln('Vault backend: ${cli._store.backendName}');
    if (webDir == null) {
      cli._out.writeln(
        'Note: Flutter web build not found; serving API status page. '
        'Run `flutter build web` in apps/dkl_web or pass --web-dir.',
      );
    } else {
      cli._out.writeln('Serving Flutter Web assets from: $webDir');
    }
    cli._out.writeln('Press Ctrl+C to stop.');

    if (argResults?['open'] == true) {
      await _openBrowser(server.launchUri.toString());
    }

    final completer = Completer<void>();
    final sigInt = ProcessSignal.sigint.watch().listen((_) {
      if (!completer.isCompleted) completer.complete();
    });
    await completer.future;
    await sigInt.cancel();
    await server.stop();
    return 0;
  }

  Future<void> _openBrowser(String url) async {
    try {
      if (Platform.isMacOS) {
        await Process.start('open', [url]);
      } else if (Platform.isWindows) {
        await Process.start('cmd', ['/c', 'start', '', url]);
      } else if (Platform.isLinux) {
        await Process.start('xdg-open', [url]);
      }
    } catch (_) {
      // Non-fatal if headless.
    }
  }
}

class _McpCommand extends Command<int> {
  _McpCommand(this.cli) {
    argParser
      ..addFlag(
        'read-only',
        defaultsTo: false,
        help: 'Metadata-only mode: exposes list_project_keys & scan_for_leaks and disables run_with_secrets',
      )
      ..addFlag(
        'allow-arbitrary',
        defaultsTo: false,
        help: 'Allow run_with_secrets to run arbitrary executables instead of only devkeys.yaml allowed_mcp_commands',
      );
  }

  final DklCliRunner cli;

  @override
  String get name => 'mcp';

  @override
  String get description =>
      'Start stdio MCP server so AI assistants can inspect key schemas and run allowlisted commands safely.';

  @override
  Future<int> run() async {
    final readOnly = argResults?['read-only'] as bool? ?? false;
    final allowArbitrary = argResults?['allow-arbitrary'] as bool? ?? false;
    final server = DklMcpServer(
      keyStore: cli._store,
      registry: cli._registry,
      biometricGate: cli._biometricGate,
      readOnly: readOnly,
      allowArbitraryCommands: allowArbitrary,
    );
    await server.serve();
    return 0;
  }
}
