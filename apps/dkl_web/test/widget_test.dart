import 'package:dkl_core/dkl_core.dart';
import 'package:dkl_web/main.dart';
import 'package:dkl_web/src/locker_api_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeLockerApi implements LockerApi {
  final Map<String, Map<String, String>> _store = {
    'demo-api/dev': {'STRIPE_KEY': 'sk_test_fake1234'},
  };

  @override
  Future<VaultHealth> health() async => const VaultHealth(
        ok: true,
        backend: 'macOS Keychain',
        os: 'macos',
        version: '0.1.0',
      );

  @override
  Future<List<RegisteredProject>> listProjects() async => const [
        RegisteredProject(
          name: 'demo-api',
          path: '/tmp/demo-api',
          environments: ['dev', 'prod'],
          defaultEnvironment: 'dev',
        ),
      ];

  @override
  Future<RegisteredProject> upsertProject({
    required String name,
    required String path,
    required List<String> environments,
    required String defaultEnvironment,
  }) async =>
      RegisteredProject(
        name: name,
        path: path,
        environments: environments,
        defaultEnvironment: defaultEnvironment,
      );

  @override
  Future<void> deleteProject(String name) async {}

  @override
  Future<List<SecretMetadata>> listSecrets(
    String project,
    String environment,
  ) async {
    final map = _store['$project/$environment'] ?? {};
    return map.keys
        .map(
          (k) => SecretMetadata(
            project: project,
            environment: environment,
            key: k,
            isSet: true,
          ),
        )
        .toList();
  }

  @override
  Future<String> revealSecret(
    String project,
    String environment,
    String key,
  ) async =>
      _store['$project/$environment']?[key] ?? '';

  @override
  Future<void> setSecret({
    required String project,
    required String environment,
    required String key,
    required String value,
    String description = '',
    bool required = false,
    bool sensitive = true,
    String type = 'string',
  }) async {
    _store.putIfAbsent('$project/$environment', () => {})[key] = value;
  }

  @override
  Future<void> deleteSecret(
    String project,
    String environment,
    String key,
  ) async {
    _store['$project/$environment']?.remove(key);
  }

  @override
  Future<int> importDotEnv({
    required String project,
    required String environment,
    required String envContent,
  }) async =>
      0;

  @override
  Future<int> cloneEnvironment({
    required String project,
    required String fromEnv,
    required String toEnv,
    bool overwrite = false,
  }) async =>
      1;

  @override
  Future<SchemaBundle> getSchema(String project, String environment) async =>
      const SchemaBundle(envSchema: 'STRIPE_KEY=locker://demo-api/dev/STRIPE_KEY', envExample: 'STRIPE_KEY=');

  @override
  Future<ScanReport> scanProject(String project) async =>
      const ScanReport(scanned: true, findings: []);
}

void main() {
  testWidgets('renders projects, masks secret values by default, and reveals on click', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      DevKeysLockerApp(
        initialBaseUrl: 'http://127.0.0.1:8080',
        apiOverride: _FakeLockerApi(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Dev Keys Locker'), findsOneWidget);
    expect(find.text('macOS Keychain'), findsOneWidget);
    expect(find.text('demo-api'), findsWidgets);
    expect(find.text('STRIPE_KEY'), findsOneWidget);

    // Value must be masked initially
    expect(find.text('sk_test_fake1234'), findsNothing);

    // Clicking Reveal exposes the secret value
    await tester.tap(find.byIcon(Icons.visibility));
    await tester.pumpAndSettle();
    expect(find.text('sk_test_fake1234'), findsOneWidget);

    // Import .env modal opens cleanly with drag-and-drop & Choose File controls
    await tester.tap(find.text('Import .env'));
    await tester.pumpAndSettle();
    expect(find.text('Choose File'), findsOneWidget);
    expect(find.text('Drag & drop .env file here'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    // Clone Env dialog opens cleanly
    await tester.tap(find.text('Clone Env'));
    await tester.pumpAndSettle();
    expect(find.text('Clone Secrets'), findsOneWidget);
  });
}
