import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dkl_core/dkl_core.dart';
import 'package:dkl_keystore/dkl_keystore.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';
import 'package:shelf_static/shelf_static.dart';

/// Secured loopback HTTP server powering the Flutter Web control panel.
///
/// Binds strictly to `127.0.0.1`, requires a per-session 256-bit Bearer token
/// for `/api/*`, validates `Host` and `Origin` headers to prevent cross-site
/// requests or DNS rebinding, and serves the compiled Flutter Web bundle.
class LockerServer {
  LockerServer({
    required this.keyStore,
    required this.registry,
    BiometricGate? biometricGate,
    this.webRootDir,
    String? sessionToken,
  })  : biometricGate = biometricGate ?? const AllowAllBiometricGate(),
        sessionToken = sessionToken ?? _generateToken();

  final KeyStore keyStore;
  final ProjectRegistry registry;
  final BiometricGate biometricGate;
  final String? webRootDir;
  final String sessionToken;

  HttpServer? _server;

  int get port => _server!.port;
  Uri get baseUri => Uri.parse('http://127.0.0.1:$port');
  Uri get launchUri => Uri.parse('http://127.0.0.1:$port/#token=$sessionToken');

  static String _generateToken() {
    final rng = Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  Future<void> start({int port = 0}) async {
    if (_server != null) return;
    final handler = _buildRootHandler();
    _server = await shelf_io.serve(
      handler,
      InternetAddress.loopbackIPv4,
      port,
    );
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Handler _buildRootHandler() {
    final apiRouter = _buildApiRouter();
    final securedApi = const Pipeline()
        .addMiddleware(_securityHeadersAndAuthMiddleware)
        .addHandler(apiRouter.call);

    Handler staticHandler = _fallbackHtmlHandler;
    if (webRootDir != null && Directory(webRootDir!).existsSync()) {
      staticHandler = createStaticHandler(
        webRootDir!,
        defaultDocument: 'index.html',
      );
    }

    return (Request request) async {
      if (request.url.path.startsWith('api/')) {
        return securedApi(request);
      }
      final resp = await staticHandler(request);
      if (resp.statusCode == 404 &&
          webRootDir != null &&
          File(p.join(webRootDir!, 'index.html')).existsSync()) {
        return Response.ok(
          await File(p.join(webRootDir!, 'index.html')).readAsBytes(),
          headers: {
            'content-type': 'text/html; charset=utf-8',
            'cache-control': 'no-cache',
          },
        );
      }
      return resp;
    };
  }

  Middleware get _securityHeadersAndAuthMiddleware {
    return (Handler inner) {
      return (Request request) async {
        final host = request.headers['host'] ?? '';
        if (!_isLoopbackHost(host)) {
          return _jsonError(403, 'Forbidden Host header');
        }

        final origin = request.headers['origin'];
        if (origin != null && !_isAllowedOrigin(origin)) {
          return _jsonError(403, 'Forbidden Origin header');
        }

        if (request.method == 'OPTIONS') {
          return Response.ok(
            '',
            headers: _corsHeaders(origin),
          );
        }

        final authHeader = request.headers['authorization'] ?? '';
        if (!_constantTimeEquals(authHeader, 'Bearer $sessionToken')) {
          return _jsonError(401, 'Missing or invalid session token');
        }

        Response response;
        try {
          response = await inner(request);
        } on KeyStoreException catch (e) {
          response = _jsonError(500, e.message);
        } on FormatException catch (e) {
          response = _jsonError(400, e.message);
        }
        return response.change(
          headers: {
            'cache-control': 'no-store',
            'x-content-type-options': 'nosniff',
            ..._corsHeaders(origin),
          },
        );
      };
    };
  }

  bool _isLoopbackHost(String hostHeader) {
    final parts = hostHeader.split(':');
    final cleanHost = parts.first.toLowerCase();
    if (cleanHost != '127.0.0.1' && cleanHost != 'localhost') return false;
    if (parts.length > 2) return false;
    if (parts.length == 2 && _server != null && parts[1] != '$port') {
      return false;
    }
    return true;
  }

  bool _isAllowedOrigin(String origin) {
    final uri = Uri.tryParse(origin);
    if (uri == null) return false;
    final isHttp = uri.scheme == 'http';
    final isLoopback = uri.host == '127.0.0.1' || uri.host == 'localhost';
    final matchesPort = _server == null || uri.port == port;
    return isHttp && isLoopback && matchesPort;
  }

  bool _constantTimeEquals(String a, String b) {
    final aUnits = utf8.encode(a);
    final bUnits = utf8.encode(b);
    var diff = aUnits.length ^ bUnits.length;
    final len = aUnits.length < bUnits.length ? aUnits.length : bUnits.length;
    for (var i = 0; i < len; i++) {
      diff |= aUnits[i] ^ bUnits[i];
    }
    return diff == 0;
  }

  Map<String, String> _corsHeaders(String? origin) {
    if (origin == null || !_isAllowedOrigin(origin)) return const {};
    return {
      'access-control-allow-origin': origin,
      'access-control-allow-methods': 'GET, POST, PUT, DELETE, OPTIONS',
      'access-control-allow-headers': 'Authorization, Content-Type',
    };
  }

  Router _buildApiRouter() {
    final router = Router();

    router.get('/api/health', (Request req) async {
      return _jsonOk({
        'ok': true,
        'backend': keyStore.backendName,
        'os': Platform.operatingSystem,
        'version': '0.1.0',
      });
    });

    router.get('/api/projects', (Request req) async {
      final registered = await registry.listProjects();
      final byName = <String, RegisteredProject>{
        for (final proj in registered) proj.name: proj,
      };

      // Also surface projects that already exist in the OS Keychain.
      final keychainItems = await keyStore.listSecrets();
      for (final item in keychainItems) {
        if (!byName.containsKey(item.project)) {
          byName[item.project] = RegisteredProject(
            name: item.project,
            path: '',
            environments: const ['dev', 'staging', 'prod'],
            defaultEnvironment: 'dev',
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

      return _jsonOk({
        'projects': byName.values.map((e) => e.toJson()).toList(),
      });
    });

    router.post('/api/projects', (Request req) async {
      final body = await _readJsonBody(req);
      final name = (body['name'] as String?)?.trim() ?? '';
      if (name.isEmpty || !RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(name)) {
        return _jsonError(
          400,
          'Invalid project name. Use letters, digits, ".", "_" or "-".',
        );
      }

      final projectPath = (body['path'] as String?)?.trim() ?? '';
      final envs = (body['environments'] as List<dynamic>?)
              ?.map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList() ??
          const ['dev', 'staging', 'prod'];
      final defaultEnv = (body['defaultEnvironment'] as String?)?.trim() ??
          (envs.isNotEmpty ? envs.first : 'dev');

      if (projectPath.isNotEmpty && await Directory(projectPath).exists()) {
        final config = ProjectConfig(
          name: name,
          environments: envs,
          defaultEnvironment: defaultEnv,
        );
        await config.saveToDirectory(projectPath);
        await _ensureIgnoreFiles(projectPath);
      }

      final saved = await registry.upsertProject(
        RegisteredProject(
          name: name,
          path: projectPath,
          environments: envs,
          defaultEnvironment: defaultEnv,
        ),
      );
      return _jsonOk({'project': saved.toJson()});
    });

    router.delete('/api/projects/<project>', (Request req, String project) async {
      final removed = await registry.removeProject(project);
      return _jsonOk({'removed': removed});
    });

    router.get('/api/projects/<project>/secrets', (Request req, String project) async {
      final env = req.url.queryParameters['env'] ?? 'dev';
      final stored = await keyStore.listSecrets(project: project, environment: env);
      final storedKeys = {for (final s in stored) s.key: s};

      final schemaEntries = await _loadProjectSchema(project);
      final merged = <SecretMetadata>[];
      final seen = <String>{};

      for (final schema in schemaEntries) {
        seen.add(schema.key);
        final inVault = storedKeys[schema.key];
        merged.add(
          SecretMetadata(
            project: project,
            environment: env,
            key: schema.key,
            isSet: inVault != null,
            sensitive: schema.sensitive,
            required: schema.required,
            type: schema.type,
            description: schema.description,
            updatedAt: inVault?.updatedAt,
          ),
        );
      }

      for (final item in stored) {
        if (seen.contains(item.key)) continue;
        merged.add(item);
      }

      merged.sort((a, b) => a.key.compareTo(b.key));
      return _jsonOk({
        'project': project,
        'environment': env,
        'secrets': merged.map((e) => e.toJson()).toList(),
      });
    });

    router.get('/api/projects/<project>/secrets/<key>', (
      Request req,
      String project,
      String key,
    ) async {
      final env = req.url.queryParameters['env'] ?? 'dev';
      if (env == 'prod') {
        final reg = await registry.findByName(project);
        if (reg != null && reg.path.isNotEmpty) {
          final discovered = await ProjectConfig.discover(reg.path);
          if (discovered?.config.requireAuthForProd ?? false) {
            final ok = await biometricGate.authenticate(
              'Authorize Dev Keys Locker Web UI to reveal $project/prod/$key',
            );
            if (!ok) {
              return _jsonError(403, 'Biometric/OS authentication denied');
            }
          }
        }
      }
      final ref = SecretRef(project: project, environment: env, key: key);
      final value = await keyStore.getSecret(ref);
      if (value == null) {
        return _jsonError(404, 'Secret ${ref.toUri()} not found');
      }
      return _jsonOk({
        'project': project,
        'environment': env,
        'key': key,
        'uri': ref.toUri(),
        'value': value,
      });
    });

    router.put('/api/projects/<project>/secrets/<key>', (
      Request req,
      String project,
      String key,
    ) async {
      if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(key)) {
        return _jsonError(400, 'Invalid environment variable key "$key".');
      }

      final body = await _readJsonBody(req);
      final env = (body['environment'] as String?)?.trim() ?? 'dev';
      final value = body['value'] as String?;
      if (value == null) {
        return _jsonError(400, 'Missing "value" in request body.');
      }

      final ref = SecretRef(project: project, environment: env, key: key);
      await keyStore.setSecret(ref, value);

      final updateSchema = body['updateSchema'] as bool? ?? true;
      if (updateSchema) {
        await _upsertSchemaKey(
          project: project,
          environment: env,
          entry: SchemaEntry(
            key: key,
            type: (body['type'] as String?) ?? 'string',
            required: body['required'] as bool? ?? false,
            sensitive: body['sensitive'] as bool? ?? true,
            description: (body['description'] as String?) ?? '',
            referenceUri: ref.toUri(),
          ),
        );
      }

      return _jsonOk({
        'saved': true,
        'metadata': SecretMetadata(
          project: project,
          environment: env,
          key: key,
          isSet: true,
          required: body['required'] as bool? ?? false,
          sensitive: body['sensitive'] as bool? ?? true,
          type: (body['type'] as String?) ?? 'string',
          description: (body['description'] as String?) ?? '',
          updatedAt: DateTime.now().toUtc(),
        ).toJson(),
      });
    });

    router.delete('/api/projects/<project>/secrets/<key>', (
      Request req,
      String project,
      String key,
    ) async {
      final env = req.url.queryParameters['env'] ?? 'dev';
      final ref = SecretRef(project: project, environment: env, key: key);
      final deleted = await keyStore.deleteSecret(ref);
      return _jsonOk({'deleted': deleted});
    });

    router.post('/api/projects/<project>/import', (
      Request req,
      String project,
    ) async {
      final body = await _readJsonBody(req);
      final env = (body['environment'] as String?)?.trim() ?? 'dev';
      final envContent = body['envContent'] as String? ?? '';
      final updateSchema = body['updateSchema'] as bool? ?? true;

      final parsed = EnvParser.parseDotEnv(envContent);
      final importedKeys = <String>[];
      for (final MapEntry(:key, :value) in parsed.entries) {
        final ref = SecretRef(project: project, environment: env, key: key);
        await keyStore.setSecret(ref, value);
        importedKeys.add(key);
        if (updateSchema) {
          await _upsertSchemaKey(
            project: project,
            environment: env,
            entry: SchemaEntry(
              key: key,
              required: true,
              sensitive: true,
              referenceUri: ref.toUri(),
            ),
          );
        }
      }

      return _jsonOk({
        'importedCount': importedKeys.length,
        'keys': importedKeys,
      });
    });

    router.post('/api/projects/<project>/clone-env', (
      Request req,
      String project,
    ) async {
      final body = await _readJsonBody(req);
      final fromEnv = (body['fromEnv'] as String?)?.trim() ?? '';
      final toEnv = (body['toEnv'] as String?)?.trim() ?? '';
      final overwrite = body['overwrite'] as bool? ?? false;

      if (fromEnv.isEmpty || toEnv.isEmpty || fromEnv == toEnv) {
        return _jsonError(
          400,
          'Provide distinct non-empty "fromEnv" and "toEnv" environments.',
        );
      }

      final sourceSecrets = await keyStore.getAllForEnvironment(project, fromEnv);
      final existingTarget = await keyStore.listSecrets(
        project: project,
        environment: toEnv,
      );
      final existingKeys = {for (final s in existingTarget) s.key};

      final copiedKeys = <String>[];
      final skippedKeys = <String>[];

      for (final MapEntry(:key, :value) in sourceSecrets.entries) {
        if (!overwrite && existingKeys.contains(key)) {
          skippedKeys.add(key);
          continue;
        }
        await keyStore.setSecret(
          SecretRef(project: project, environment: toEnv, key: key),
          value,
        );
        copiedKeys.add(key);
      }

      final registered = await registry.findByName(project);
      if (registered != null && !registered.environments.contains(toEnv)) {
        await registry.upsertProject(
          registered.copyWith(environments: [...registered.environments, toEnv]),
        );
      }

      return _jsonOk({
        'copiedCount': copiedKeys.length,
        'copiedKeys': copiedKeys,
        'skippedKeys': skippedKeys,
      });
    });

    router.get('/api/projects/<project>/schema', (
      Request req,
      String project,
    ) async {
      final env = req.url.queryParameters['env'] ?? 'dev';
      final stored = await keyStore.listSecrets(project: project, environment: env);
      final existingSchema = await _loadProjectSchema(project);
      final merged = <String, SchemaEntry>{
        for (final s in existingSchema) s.key: s,
      };
      for (final item in stored) {
        merged.putIfAbsent(
          item.key,
          () => SchemaEntry(
            key: item.key,
            sensitive: true,
            referenceUri: item.uri,
          ),
        );
      }
      final entries = merged.values.toList()
        ..sort((a, b) => a.key.compareTo(b.key));

      return _jsonOk({
        'envSchema': EnvParser.formatSchema(
          project: project,
          environment: env,
          entries: entries,
        ),
        'envExample': EnvParser.formatEnvExample(entries),
        'entries': entries.map((e) => e.toJson()).toList(),
      });
    });

    router.post('/api/projects/<project>/scan', (
      Request req,
      String project,
    ) async {
      final proj = await registry.findByName(project);
      if (proj == null || proj.path.isEmpty) {
        return _jsonOk({
          'scanned': false,
          'reason': 'Project has no local directory path configured.',
          'findings': <dynamic>[],
        });
      }
      final findings = await SecretScanner.scanDirectory(proj.path);
      return _jsonOk({
        'scanned': true,
        'path': proj.path,
        'findings': findings.map((f) => f.toJson()).toList(),
      });
    });

    return router;
  }

  Future<List<SchemaEntry>> _loadProjectSchema(String projectName) async {
    final project = await registry.findByName(projectName);
    if (project == null || project.path.isEmpty) return const [];
    final schemaFile = File(p.join(project.path, '.env.schema'));
    if (!await schemaFile.exists()) return const [];
    return EnvParser.parseSchema(await schemaFile.readAsString());
  }

  Future<void> _upsertSchemaKey({
    required String project,
    required String environment,
    required SchemaEntry entry,
  }) async {
    final registered = await registry.findByName(project);
    if (registered == null || registered.path.isEmpty) return;
    final dir = Directory(registered.path);
    if (!await dir.exists()) return;

    final schemaFile = File(p.join(registered.path, '.env.schema'));
    final existing = await schemaFile.exists()
        ? EnvParser.parseSchema(await schemaFile.readAsString())
        : <SchemaEntry>[];

    final byKey = <String, SchemaEntry>{
      for (final s in existing) s.key: s,
    };
    byKey[entry.key] = entry;
    final sorted = byKey.values.toList()..sort((a, b) => a.key.compareTo(b.key));

    await schemaFile.writeAsString(
      EnvParser.formatSchema(
        project: project,
        environment: environment,
        entries: sorted,
      ),
    );
  }

  Future<void> _ensureIgnoreFiles(String projectPath) async {
    final aiIgnore = File(p.join(projectPath, '.aiignore'));
    if (!await aiIgnore.exists()) {
      await aiIgnore.writeAsString(
        '.env\n.env.*\n!.env.example\n!.env.schema\n',
      );
    }
  }

  Future<Map<String, dynamic>> _readJsonBody(Request req) async {
    final raw = await req.readAsString();
    if (raw.trim().isEmpty) return {};
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    return {};
  }

  Response _jsonOk(Map<String, dynamic> data) => Response.ok(
        jsonEncode(data),
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  Response _jsonError(int status, String message) => Response(
        status,
        body: jsonEncode({'error': message}),
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  Response _fallbackHtmlHandler(Request request) {
    return Response.ok(
      '''<!DOCTYPE html>
<html>
<head><meta charset="utf-8"><title>Dev Keys Locker API</title></head>
<body style="font-family: system-ui; padding: 2rem;">
  <h1>Dev Keys Locker Daemon</h1>
  <p>API server is running on <code>127.0.0.1</code> using <strong>${keyStore.backendName}</strong>.</p>
  <p>Build the Flutter Web UI (<code>flutter build web</code>) or pass <code>--web-dir</code> to serve the dashboard here.</p>
</body>
</html>''',
      headers: {'content-type': 'text/html; charset=utf-8'},
    );
  }
}
