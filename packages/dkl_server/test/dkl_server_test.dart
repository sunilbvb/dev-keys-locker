import 'dart:convert';
import 'dart:io';

import 'package:dkl_core/dkl_core.dart';
import 'package:dkl_keystore/dkl_keystore.dart';
import 'package:dkl_server/dkl_server.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempDir;
  late MemoryKeyStore keyStore;
  late ProjectRegistry registry;
  late LockerServer server;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('dkl_server_test_');
    keyStore = MemoryKeyStore();
    registry = ProjectRegistry(
      registryFilePath: p.join(tempDir.path, 'registry.json'),
    );
    server = LockerServer(keyStore: keyStore, registry: registry);
    await server.start();
  });

  tearDown(() async {
    await server.stop();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Map<String, String> authHeaders() => {
        'authorization': 'Bearer ${server.sessionToken}',
        'content-type': 'application/json',
      };

  test('rejects unauthenticated and cross-origin requests', () async {
    final unauth = await http.get(server.baseUri.resolve('/api/health'));
    expect(unauth.statusCode, 401);

    final badOrigin = await http.get(
      server.baseUri.resolve('/api/health'),
      headers: {
        ...authHeaders(),
        'origin': 'https://evil.example.com',
      },
    );
    expect(badOrigin.statusCode, 403);

    final wrongPortOrigin = await http.get(
      server.baseUri.resolve('/api/health'),
      headers: {
        ...authHeaders(),
        'origin': 'http://127.0.0.1:${server.port + 1}',
      },
    );
    expect(wrongPortOrigin.statusCode, 403);

    final ok = await http.get(
      server.baseUri.resolve('/api/health'),
      headers: authHeaders(),
    );
    expect(ok.statusCode, 200);
    expect(ok.headers['cache-control'], 'no-store');
  });

  test('manages projects, imports .env, never leaks values in list, and scans repo', () async {
    final projectDir = Directory(p.join(tempDir.path, 'my-saas'));
    await projectDir.create(recursive: true);
    await File(p.join(projectDir.path, '.env')).writeAsString('OLD=123\n');

    final createRes = await http.post(
      server.baseUri.resolve('/api/projects'),
      headers: authHeaders(),
      body: jsonEncode({
        'name': 'my-saas',
        'path': projectDir.path,
        'environments': ['dev', 'prod'],
      }),
    );
    expect(createRes.statusCode, 200);
    expect(File(p.join(projectDir.path, 'devkeys.yaml')).existsSync(), isTrue);
    expect(File(p.join(projectDir.path, '.aiignore')).existsSync(), isTrue);

    final importRes = await http.post(
      server.baseUri.resolve('/api/projects/my-saas/import'),
      headers: authHeaders(),
      body: jsonEncode({
        'environment': 'dev',
        'envContent': 'STRIPE_KEY=sk_test_123456\nDB_PASS=supersecret\n',
      }),
    );
    expect(importRes.statusCode, 200);
    final importJson = jsonDecode(importRes.body) as Map<String, dynamic>;
    expect(importJson['importedCount'], 2);

    // List endpoint MUST NOT include secret values
    final listRes = await http.get(
      server.baseUri.resolve('/api/projects/my-saas/secrets?env=dev'),
      headers: authHeaders(),
    );
    expect(listRes.statusCode, 200);
    expect(listRes.body, isNot(contains('sk_test_123456')));
    expect(listRes.body, isNot(contains('supersecret')));

    // Explicit reveal returns the secret value
    final revealRes = await http.get(
      server.baseUri.resolve('/api/projects/my-saas/secrets/STRIPE_KEY?env=dev'),
      headers: authHeaders(),
    );
    expect(revealRes.statusCode, 200);
    expect(
      (jsonDecode(revealRes.body) as Map<String, dynamic>)['value'],
      'sk_test_123456',
    );

    // Scan detects the plaintext .env file
    final scanRes = await http.post(
      server.baseUri.resolve('/api/projects/my-saas/scan'),
      headers: authHeaders(),
    );
    expect(scanRes.statusCode, 200);
    final scanJson = jsonDecode(scanRes.body) as Map<String, dynamic>;
    expect((scanJson['findings'] as List).length, 1);

    // Clone dev -> staging without overwriting existing staging keys
    await keyStore.setSecret(
      const SecretRef(project: 'my-saas', environment: 'staging', key: 'DB_PASS'),
      'existing_staging_pass',
    );
    final cloneRes = await http.post(
      server.baseUri.resolve('/api/projects/my-saas/clone-env'),
      headers: authHeaders(),
      body: jsonEncode({
        'fromEnv': 'dev',
        'toEnv': 'staging',
        'overwrite': false,
      }),
    );
    expect(cloneRes.statusCode, 200);
    final cloneJson = jsonDecode(cloneRes.body) as Map<String, dynamic>;
    expect(cloneJson['copiedCount'], 1);
    expect(cloneJson['skippedKeys'], ['DB_PASS']);
    expect(
      await keyStore.getSecret(
        const SecretRef(project: 'my-saas', environment: 'staging', key: 'STRIPE_KEY'),
      ),
      'sk_test_123456',
    );
    expect(
      await keyStore.getSecret(
        const SecretRef(project: 'my-saas', environment: 'staging', key: 'DB_PASS'),
      ),
      'existing_staging_pass',
    );
  });
}
