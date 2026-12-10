import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dkl_core/dkl_core.dart';
import 'package:dkl_keystore/dkl_keystore.dart';
import 'package:path/path.dart' as p;

import 'runtime_resolver.dart';

/// Stdio Model Context Protocol (MCP) server for AI-safe secret workflows.
///
/// Gives AI coding assistants visibility into *which* environment keys exist
/// and lets them run build/test commands with Keychain secrets injected in
/// memory + redacted output — without ever exposing raw secret values.
class DklMcpServer {
  DklMcpServer({
    required this.keyStore,
    required this.registry,
    BiometricGate? biometricGate,
    this.readOnly = false,
    this.allowArbitraryCommands = false,
    Stream<List<int>>? input,
    IOSink? output,
  })  : biometricGate = biometricGate ?? const AllowAllBiometricGate(),
        _input = input ?? stdin,
        _output = output ?? stdout;

  final KeyStore keyStore;
  final ProjectRegistry registry;
  final BiometricGate biometricGate;
  final bool readOnly;
  final bool allowArbitraryCommands;
  final Stream<List<int>> _input;
  final IOSink _output;

  Future<void> serve() async {
    final lines = _input
        .transform(utf8.decoder)
        .transform(const LineSplitter());

    await for (final line in lines) {
      if (line.trim().isEmpty) continue;
      final response = await handleLine(line);
      if (response != null) {
        _output.writeln(jsonEncode(response));
        await _output.flush();
      }
    }
  }

  Future<Map<String, dynamic>?> handleLine(String line) async {
    dynamic decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException catch (e) {
      return {
        'jsonrpc': '2.0',
        'id': null,
        'error': {'code': -32700, 'message': 'Parse error: ${e.message}'},
      };
    }

    if (decoded is! Map<String, dynamic>) return null;
    final id = decoded['id'];
    final method = decoded['method'] as String?;
    final params = (decoded['params'] as Map<String, dynamic>?) ?? const {};

    // Notifications (no id) require no response.
    if (method == null) return null;
    if (id == null && method.startsWith('notifications/')) {
      return null;
    }

    try {
      final result = await _dispatch(method, params);
      if (id == null) return null;
      return {'jsonrpc': '2.0', 'id': id, 'result': result};
    } catch (e) {
      if (id == null) return null;
      return {
        'jsonrpc': '2.0',
        'id': id,
        'error': {'code': -32000, 'message': e.toString()},
      };
    }
  }

  Future<Map<String, dynamic>> _dispatch(
    String method,
    Map<String, dynamic> params,
  ) async {
    switch (method) {
      case 'initialize':
        return {
          'protocolVersion': '2024-11-05',
          'capabilities': {
            'tools': {'listChanged': false},
          },
          'serverInfo': {
            'name': 'dev-keys-locker',
            'version': '0.1.0',
          },
        };
      case 'ping':
        return {};
      case 'tools/list':
        return {
          'tools': [
            {
              'name': 'list_project_keys',
              'description':
                  'Lists configured environment variable names and whether each is set in the OS Keychain. Never returns secret values.',
              'inputSchema': {
                'type': 'object',
                'properties': {
                  'project': {'type': 'string'},
                  'environment': {'type': 'string', 'default': 'dev'},
                },
                'required': ['project'],
              },
            },
            {
              'name': 'scan_for_leaks',
              'description':
                  'Scans a project directory for plaintext .env files or leaked credentials.',
              'inputSchema': {
                'type': 'object',
                'properties': {
                  'directory': {'type': 'string'},
                },
                'required': ['directory'],
              },
            },
            if (!readOnly)
              {
                'name': 'run_with_secrets',
                'description': allowArbitraryCommands
                    ? 'Runs a command in a project directory with OS Keychain secrets injected in memory and stdout/stderr redacted.'
                    : 'Runs a pre-approved command from devkeys.yaml (allowed_mcp_commands) with OS Keychain secrets injected in memory and stdout/stderr redacted.',
                'inputSchema': {
                  'type': 'object',
                  'properties': {
                    'project': {'type': 'string'},
                    'environment': {'type': 'string', 'default': 'dev'},
                    'command_name': {
                      'type': 'string',
                      'description':
                          'Named command key defined under allowed_mcp_commands in devkeys.yaml',
                    },
                    if (allowArbitraryCommands) ...{
                      'executable': {'type': 'string'},
                      'args': {
                        'type': 'array',
                        'items': {'type': 'string'},
                      },
                    },
                  },
                  'required': [
                    'project',
                    if (!allowArbitraryCommands) 'command_name',
                  ],
                },
              },
          ],
        };
      case 'tools/call':
        return _callTool(params);
      default:
        throw StateError('Unknown MCP method: $method');
    }
  }

  Future<Map<String, dynamic>> _callTool(Map<String, dynamic> params) async {
    final name = params['name'] as String? ?? '';
    final args = (params['arguments'] as Map<String, dynamic>?) ?? const {};

    switch (name) {
      case 'list_project_keys':
        final project = args['project'] as String;
        final env = args['environment'] as String? ?? 'dev';
        final stored = await keyStore.listSecrets(
          project: project,
          environment: env,
        );
        final reg = await registry.findByName(project);
        final discovered = (reg != null && reg.path.isNotEmpty)
            ? await ProjectConfig.discover(reg.path)
            : null;
        final schemaFile = reg != null && reg.path.isNotEmpty
            ? File(p.join(reg.path, discovered?.config.schemaFile ?? '.env.schema'))
            : null;
        final schema = (schemaFile != null && await schemaFile.exists())
            ? EnvParser.parseSchema(await schemaFile.readAsString())
            : <SchemaEntry>[];

        final storedMap = {for (final s in stored) s.key: s};
        final combined = <Map<String, dynamic>>[];
        final seen = <String>{};
        for (final entry in schema) {
          seen.add(entry.key);
          combined.add({
            'key': entry.key,
            'isSet': storedMap.containsKey(entry.key),
            'required': entry.required,
            'type': entry.type,
            'description': entry.description,
          });
        }
        for (final s in stored) {
          if (seen.contains(s.key)) continue;
          combined.add({'key': s.key, 'isSet': true});
        }

        return _textResult(
          jsonEncode({
            'project': project,
            'environment': env,
            'backend': keyStore.backendName,
            'readOnly': readOnly,
            'allowedMcpCommands':
                discovered?.config.allowedMcpCommands.keys.toList() ?? const [],
            'keys': combined,
          }),
        );

      case 'scan_for_leaks':
        final dir = args['directory'] as String;
        final findings = await SecretScanner.scanDirectory(dir);
        return _textResult(
          jsonEncode({
            'directory': dir,
            'findingCount': findings.length,
            'findings': findings.map((f) => f.toJson()).toList(),
          }),
        );

      case 'run_with_secrets':
        if (readOnly) {
          return _textResult(
            jsonEncode({
              'error': 'run_with_secrets is disabled in --read-only MCP mode.',
            }),
            isError: true,
          );
        }

        final project = args['project'] as String;
        final envName = args['environment'] as String? ?? 'dev';
        final commandName = (args['command_name'] as String?)?.trim();
        final rawExecutable = (args['executable'] as String?)?.trim();
        final rawArgs = (args['args'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList();

        final resolved = await RuntimeEnvResolver.resolve(
          keyStore: keyStore,
          registry: registry,
          project: project,
          environment: envName,
        );

        late final String executable;
        late final List<String> cmdArgs;
        final allowlist = resolved.config?.allowedMcpCommands ?? const {};

        if (commandName != null && commandName.isNotEmpty) {
          final allowedCmd = allowlist[commandName];
          if (allowedCmd == null) {
            return _textResult(
              jsonEncode({
                'error':
                    'Command "$commandName" is not in devkeys.yaml allowed_mcp_commands.',
                'allowedMcpCommands': allowlist.keys.toList(),
              }),
              isError: true,
            );
          }
          final parts = ProjectConfig.splitCommandLine(allowedCmd);
          if (parts.isEmpty) {
            return _textResult(
              jsonEncode({
                'error': 'Allowlisted command "$commandName" is empty.',
              }),
              isError: true,
            );
          }
          executable = parts.first;
          cmdArgs = parts.skip(1).toList();
        } else if (allowArbitraryCommands &&
            rawExecutable != null &&
            rawExecutable.isNotEmpty) {
          executable = rawExecutable;
          cmdArgs = rawArgs;
        } else {
          return _textResult(
            jsonEncode({
              'error': allowArbitraryCommands
                  ? 'Provide "command_name" or "executable".'
                  : 'Arbitrary commands are blocked by default. Pass "command_name" matching devkeys.yaml allowed_mcp_commands (or start dkl mcp with --allow-arbitrary).',
              'allowedMcpCommands': allowlist.keys.toList(),
            }),
            isError: true,
          );
        }

        if ((resolved.config?.requireAuthForProd ?? false) &&
            envName == 'prod') {
          final approved = await biometricGate.authenticate(
            'Authorize MCP tool to inject $project/prod secrets',
          );
          if (!approved) {
            return _textResult(
              jsonEncode({
                'error':
                    'Biometric/OS authentication denied for $project/prod.',
              }),
              isError: true,
            );
          }
        }

        if (resolved.missingRequired.isNotEmpty) {
          return _textResult(
            jsonEncode({
              'error':
                  'Missing required secret(s) in $project/$envName: ${resolved.missingRequired.join(', ')}',
            }),
            isError: true,
          );
        }

        final workingDir = resolved.rootDir ?? Directory.current.path;
        final secrets = resolved.env;
        final redactor = SecretRedactor(resolved.secretsToRedact);

        final mergedEnv = Map<String, String>.from(Platform.environment)
          ..addAll(secrets);

        final process = await Process.start(
          executable,
          cmdArgs,
          workingDirectory: workingDir,
          environment: mergedEnv,
        );

        final outText = await utf8.decodeStream(
          redactor.transformByteStream(process.stdout),
        );
        final errText = await utf8.decodeStream(
          redactor.transformByteStream(process.stderr),
        );
        final code = await process.exitCode;

        return _textResult(
          jsonEncode({
            'exitCode': code,
            'stdout': outText,
            'stderr': errText,
          }),
          isError: code != 0,
        );

      default:
        throw StateError('Unknown MCP tool: $name');
    }
  }

  Map<String, dynamic> _textResult(String text, {bool isError = false}) => {
        'content': [
          {'type': 'text', 'text': text},
        ],
        'isError': isError,
      };
}
