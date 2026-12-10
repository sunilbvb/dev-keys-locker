import 'dart:convert';
import 'dart:io';

import 'package:dkl_cli/dkl_cli.dart';
import 'package:dkl_core/dkl_core.dart';
import 'package:dkl_keystore/dkl_keystore.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _DenyBiometricGate implements BiometricGate {
  @override
  Future<bool> authenticate(String reason) async => false;
}

void main() {
  late Directory tempDir;
  late MemoryKeyStore keyStore;
  late ProjectRegistry registry;
  late StringBuffer out;
  late StringBuffer err;
  late List<int> procOut;
  late List<int> procErr;
  late DklCliRunner cli;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('dkl_cli_test_');
    keyStore = MemoryKeyStore();
    registry = ProjectRegistry(
      registryFilePath: p.join(tempDir.path, 'registry.json'),
    );
    out = StringBuffer();
    err = StringBuffer();
    procOut = <int>[];
    procErr = <int>[];
    cli = DklCliRunner(
      keyStore: keyStore,
      biometricGate: const AllowAllBiometricGate(),
      registry: registry,
      out: out,
      err: err,
      onProcessStdout: procOut.addAll,
      onProcessStderr: procErr.addAll,
      workingDirectory: tempDir.path,
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('init creates devkeys.yaml, .aiignore, Cursor rule, and AGENTS.md', () async {
    expect(await cli.run(['init', '--name', 'acme-api']), 0);
    expect(File(p.join(tempDir.path, 'devkeys.yaml')).existsSync(), isTrue);
    expect(File(p.join(tempDir.path, '.aiignore')).existsSync(), isTrue);
    expect(
      File(p.join(tempDir.path, '.cursor', 'rules', 'secrets.mdc')).existsSync(),
      isTrue,
    );
    final agents = await File(p.join(tempDir.path, 'AGENTS.md')).readAsString();
    expect(agents, contains('acme-api'));
    expect(agents, contains('dkl run'));

    // Re-running init should not duplicate AGENTS.md section.
    expect(await cli.run(['init', '--name', 'acme-api']), 0);
    final agentsSecond =
        await File(p.join(tempDir.path, 'AGENTS.md')).readAsString();
    expect(
      RegExp('dev-keys-locker:secrets-policy').allMatches(agentsSecond).length,
      1,
    );
  });

  test('set, get, list, list --all, projects, delete workflow syncs .env.schema', () async {
    await cli.run(['init', '--name', 'acme-api']);

    expect(
      await cli.run([
        'set',
        '--required',
        '--type',
        'api_key',
        '--description',
        'Stripe billing key',
        'STRIPE_KEY',
        'sk_test_abc123', // dkl-ignore
      ]),
      0,
    );

    // Updating the value without repeating metadata preserves existing schema metadata.
    expect(await cli.run(['set', 'STRIPE_KEY', 'sk_test_xyz789']), 0); // dkl-ignore
    final schemaText =
        await File(p.join(tempDir.path, '.env.schema')).readAsString();
    expect(schemaText, contains('@required @sensitive @type=api_key'));
    expect(schemaText, contains('Stripe billing key'));
    expect(schemaText, contains('locker://acme-api/dev/STRIPE_KEY'));
    expect(schemaText, isNot(contains('sk_test_xyz789'))); // dkl-ignore

    out.clear();
    expect(await cli.run(['get', 'STRIPE_KEY']), 0);
    expect(out.toString().trim(), 'sk_test_xyz789'); // dkl-ignore

    out.clear();
    expect(await cli.run(['list']), 0);
    expect(out.toString(), contains('STRIPE_KEY [SET]'));
    expect(out.toString(), isNot(contains('sk_test_xyz789'))); // dkl-ignore

    // Add a second project directly in the vault and verify workspace-level listing.
    await keyStore.setSecret(
      const SecretRef(project: 'other-svc', environment: 'prod', key: 'JWT_KEY'),
      'jwt_val_123',
    );

    out.clear();
    expect(await cli.run(['list', '--all']), 0);
    expect(out.toString(), contains('[acme-api/dev]'));
    expect(out.toString(), contains('[other-svc/prod]'));
    expect(out.toString(), contains('JWT_KEY'));
    expect(out.toString(), isNot(contains('jwt_val_123')));

    out.clear();
    expect(await cli.run(['projects']), 0);
    expect(out.toString(), contains('acme-api'));
    expect(out.toString(), contains('other-svc'));

    expect(await cli.run(['delete', 'STRIPE_KEY']), 0);
    expect(await cli.run(['get', 'STRIPE_KEY']), 1);

    // List now surfaces the required key as MISSING from Keychain.
    out.clear();
    expect(await cli.run(['list']), 0);
    expect(out.toString(), contains('STRIPE_KEY [MISSING (required)]'));
  });

  test('import --shred moves .env into keystore and creates AI-safe .env.schema', () async {
    await cli.run(['init', '--name', 'web-app']);
    final dotEnv = File(p.join(tempDir.path, '.env'));
    await dotEnv.writeAsString(
      'DB_URL=postgres://user:secret@localhost/db\nAPI_TOKEN=tok_live_987654\n', // dkl-ignore
    );

    final code = await cli.run(['import', '.env', '--shred']);
    expect(code, 0);
    expect(dotEnv.existsSync(), isFalse);

    final schemaText =
        await File(p.join(tempDir.path, '.env.schema')).readAsString();
    expect(schemaText, contains('locker://web-app/dev/DB_URL'));
    expect(schemaText, contains('locker://web-app/dev/API_TOKEN'));
    expect(schemaText, isNot(contains('tok_live_987654')));

    expect(
      await keyStore.getSecret(
        const SecretRef(project: 'web-app', environment: 'dev', key: 'API_TOKEN'),
      ),
      'tok_live_987654',
    );
  });

  test('dkl run injects secrets in memory, redacts stdout/stderr, and cleans --temp-env', () async {
    await cli.run(['init', '--name', 'runner-app']);
    await cli.run(['set', 'MY_API_SECRET', 'value_secret_xyz987']);

    final tempEnvPath = p.join(tempDir.path, '.env.runtime');
    final exitCode = await cli.run([
      'run',
      '--temp-env',
      '--temp-env-path',
      tempEnvPath,
      '--',
      Platform.isWindows ? 'cmd' : '/bin/sh',
      if (Platform.isWindows) ...[
        '/c',
        'echo %MY_API_SECRET% & type .env.runtime',
      ] else ...[
        '-c',
        'printf "out=%s\\n" "\$MY_API_SECRET"; '
            'printf "err=%s\\n" "\$MY_API_SECRET" >&2; '
            'test -f .env.runtime && echo "temp_exists=yes"',
      ],
    ]);

    expect(exitCode, 0);
    final stdoutStr = utf8.decode(procOut);
    final stderrStr = utf8.decode(procErr);

    expect(stdoutStr, contains('out=[REDACTED:MY_API_SECRET]'));
    expect(stdoutStr, contains('temp_exists=yes'));
    expect(stdoutStr, isNot(contains('value_secret_xyz987')));
    expect(stderrStr, contains('err=[REDACTED:MY_API_SECRET]'));
    expect(stderrStr, isNot(contains('value_secret_xyz987')));

    // Ephemeral env file must be deleted after process exits.
    expect(File(tempEnvPath).existsSync(), isFalse);
  });

  test('dkl run blocks prod when biometric gate denies authentication', () async {
    final gatedCli = DklCliRunner(
      keyStore: keyStore,
      biometricGate: _DenyBiometricGate(),
      registry: registry,
      out: out,
      err: err,
      workingDirectory: tempDir.path,
    );

    await gatedCli.run(['init', '--name', 'prod-app', '--require-auth-for-prod']);
    await gatedCli.run(['set', '--env', 'prod', 'PROD_KEY', 'prod_secret_123']);

    final code = await gatedCli.run([
      'run',
      '--env',
      'prod',
      '--',
      Platform.isWindows ? 'cmd' : '/bin/sh',
      if (Platform.isWindows) ...['/c', 'echo ok'] else ...['-c', 'echo ok'],
    ]);
    expect(code, 1);
    expect(err.toString(), contains('Authentication cancelled or failed'));
  });

  test('DklMcpServer exposes key metadata without secret values and redacts tool output', () async {
    await cli.run(['init', '--name', 'mcp-proj']);
    await cli.run(['set', 'SECRET_TOKEN', 'super_secret_token_999']);

    final mcp = DklMcpServer(
      keyStore: keyStore,
      registry: registry,
      allowArbitraryCommands: true,
    );

    final initResp = await mcp.handleLine(
      jsonEncode({'jsonrpc': '2.0', 'id': 1, 'method': 'initialize'}),
    );
    expect(initResp?['result']?['serverInfo']?['name'], 'dev-keys-locker');

    final listResp = await mcp.handleLine(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {
          'name': 'list_project_keys',
          'arguments': {'project': 'mcp-proj', 'environment': 'dev'},
        },
      }),
    );
    final listText = jsonEncode(listResp);
    expect(listText, contains('SECRET_TOKEN'));
    expect(listText, isNot(contains('super_secret_token_999')));

    final runResp = await mcp.handleLine(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/call',
        'params': {
          'name': 'run_with_secrets',
          'arguments': {
            'project': 'mcp-proj',
            'environment': 'dev',
            'executable': Platform.isWindows ? 'cmd' : '/bin/sh',
            'args': Platform.isWindows
                ? ['/c', 'echo %SECRET_TOKEN%']
                : ['-c', 'printf "%s" "\$SECRET_TOKEN"'],
          },
        },
      }),
    );
    final runText = jsonEncode(runResp);
    expect(runText, contains('[REDACTED:SECRET_TOKEN]'));
    expect(runText, isNot(contains('super_secret_token_999')));
  });

  test('dkl run validates @required schema keys and resolves cross-project locker:// refs', () async {
    await cli.run(['init', '--name', 'micro-svc']);
    await File(p.join(tempDir.path, '.env.schema')).writeAsString('''
# @required @sensitive
# Shared Redis URL
REDIS_URL=locker://shared-infra/dev/REDIS_URL

# @required @sensitive
SERVICE_SECRET=locker://micro-svc/dev/SERVICE_SECRET

# @optional @public @type=port
PORT=4040
''');

    // Missing required keys should fail pre-flight check.
    final failCode = await cli.run([
      'run',
      '--',
      Platform.isWindows ? 'cmd' : '/bin/sh',
      if (Platform.isWindows) ...['/c', 'echo ok'] else ...['-c', 'echo ok'],
    ]);
    expect(failCode, 1);
    expect(err.toString(), contains('REDIS_URL'));
    expect(err.toString(), contains('SERVICE_SECRET'));

    // Provide shared-infra and service secret, then verify injection + default PORT.
    await keyStore.setSecret(
      const SecretRef(project: 'shared-infra', environment: 'dev', key: 'REDIS_URL'),
      'redis://secret-host:6379',
    );
    await keyStore.setSecret(
      const SecretRef(project: 'micro-svc', environment: 'dev', key: 'SERVICE_SECRET'),
      'svc_tok_888888',
    );

    procOut.clear();
    final okCode = await cli.run([
      'run',
      '--',
      Platform.isWindows ? 'cmd' : '/bin/sh',
      if (Platform.isWindows) ...[
        '/c',
        'echo %PORT%:%REDIS_URL%:%SERVICE_SECRET%',
      ] else ...[
        '-c',
        'printf "%s|%s|%s" "\$PORT" "\$REDIS_URL" "\$SERVICE_SECRET"',
      ],
    ]);
    expect(okCode, 0);
    expect(
      utf8.decode(procOut),
      '4040|[REDACTED:REDIS_URL]|[REDACTED:SERVICE_SECRET]',
    );
  });

  test('DklMcpServer enforces biometric gate for prod and dkl doctor prints MCP config', () async {
    await cli.run(['init', '--name', 'gated-proj', '--require-auth-for-prod']);
    await keyStore.setSecret(
      const SecretRef(project: 'gated-proj', environment: 'prod', key: 'PROD_KEY'),
      'prod_secret_val',
    );

    final mcpDenied = DklMcpServer(
      keyStore: keyStore,
      registry: registry,
      biometricGate: _DenyBiometricGate(),
      allowArbitraryCommands: true,
    );
    final resp = await mcpDenied.handleLine(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 9,
        'method': 'tools/call',
        'params': {
          'name': 'run_with_secrets',
          'arguments': {
            'project': 'gated-proj',
            'environment': 'prod',
            'executable': Platform.isWindows ? 'cmd' : '/bin/sh',
            'args': Platform.isWindows ? ['/c', 'echo hi'] : ['-c', 'echo hi'],
          },
        },
      }),
    );
    expect(resp?['result']?['isError'], isTrue);
    expect(jsonEncode(resp), contains('Biometric/OS authentication denied'));

    out.clear();
    final doctorCode = await cli.run(['doctor']);
    // doctor returns 0 or 1 depending on whether web build exists relative to workingDirectory;
    // either way it must inspect the vault and print MCP config JSON.
    expect(doctorCode, anyOf(0, 1));
    expect(out.toString(), contains('Vault backend:'));
    expect(out.toString(), contains('"dev-keys-locker"'));
  });

  test('DklMcpServer enforces devkeys.yaml allowlist by default and supports --read-only mode', () async {
    await cli.run(['init', '--name', 'strict-mcp']);
    await cli.run(['set', 'API_SECRET', 'strict_secret_value_777']);

    final cmdLine = Platform.isWindows
        ? 'cmd /c "echo %API_SECRET%"'
        : '/bin/sh -c \'printf "%s" "\$API_SECRET"\'';
    await const ProjectConfig(
      name: 'strict-mcp',
      allowedMcpCommands: {},
    ).copyWithCommands({'echo_secret': cmdLine}).saveToDirectory(tempDir.path);

    final strictMcp = DklMcpServer(keyStore: keyStore, registry: registry);

    // Arbitrary executable is rejected by default
    final blockedArbitrary = await strictMcp.handleLine(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 10,
        'method': 'tools/call',
        'params': {
          'name': 'run_with_secrets',
          'arguments': {
            'project': 'strict-mcp',
            'environment': 'dev',
            'executable': Platform.isWindows ? 'cmd' : '/bin/sh',
            'args': ['-c', 'echo hi'],
          },
        },
      }),
    );
    expect(blockedArbitrary?['result']?['isError'], isTrue);
    expect(
      jsonEncode(blockedArbitrary),
      contains('Arbitrary commands are blocked by default'),
    );

    // Allowlisted command_name succeeds and output is still redacted
    final allowedRun = await strictMcp.handleLine(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 11,
        'method': 'tools/call',
        'params': {
          'name': 'run_with_secrets',
          'arguments': {
            'project': 'strict-mcp',
            'environment': 'dev',
            'command_name': 'echo_secret',
          },
        },
      }),
    );
    expect(allowedRun?['result']?['isError'], isFalse);
    expect(jsonEncode(allowedRun), contains('[REDACTED:API_SECRET]'));
    expect(jsonEncode(allowedRun), isNot(contains('strict_secret_value_777')));

    // Read-only mode omits run_with_secrets and blocks calls to it
    final roMcp = DklMcpServer(
      keyStore: keyStore,
      registry: registry,
      readOnly: true,
    );
    final toolsResp = await roMcp.handleLine(
      jsonEncode({'jsonrpc': '2.0', 'id': 12, 'method': 'tools/list'}),
    );
    final toolNames = (toolsResp?['result']?['tools'] as List)
        .map((t) => (t as Map)['name'])
        .toList();
    expect(toolNames, ['list_project_keys', 'scan_for_leaks']);

    final roBlocked = await roMcp.handleLine(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 13,
        'method': 'tools/call',
        'params': {
          'name': 'run_with_secrets',
          'arguments': {'project': 'strict-mcp', 'command_name': 'echo_secret'},
        },
      }),
    );
    expect(roBlocked?['result']?['isError'], isTrue);
    expect(jsonEncode(roBlocked), contains('--read-only'));
  });
}

extension on ProjectConfig {
  ProjectConfig copyWithCommands(Map<String, String> commands) => ProjectConfig(
        name: name,
        environments: environments,
        defaultEnvironment: defaultEnvironment,
        schemaFile: schemaFile,
        redactOutput: redactOutput,
        requireAuthForProd: requireAuthForProd,
        allowedMcpCommands: commands,
      );
}
