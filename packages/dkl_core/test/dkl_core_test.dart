import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dkl_core/dkl_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('SecretRef', () {
    test('parses valid locker URIs', () {
      final ref = SecretRef.tryParse('locker://my-app/dev/STRIPE_KEY');
      expect(ref, isNotNull);
      expect(ref!.project, 'my-app');
      expect(ref.environment, 'dev');
      expect(ref.key, 'STRIPE_KEY');
      expect(ref.serviceName, 'dev-keys-locker/my-app/dev');
      expect(ref.toUri(), 'locker://my-app/dev/STRIPE_KEY');
    });

    test('rejects invalid URIs', () {
      expect(SecretRef.tryParse('https://example.com'), isNull);
      expect(SecretRef.tryParse('locker://only-two/parts'), isNull);
      expect(SecretRef.tryParse('locker://proj/dev/123INVALID'), isNull);
    });
  });

  group('EnvParser', () {
    test('parses quoted, exported, multiline, and inline-commented .env entries', () {
      final sample = [
        '# Database settings',
        'export DB_URL="postgres://user:' 'pass@localhost:5432/app"',
        'API_KEY=plain_secret # inline comment',
        "SINGLE='has # hash inside'",
        'MULTILINE="line1\nline2"',
        r'ESCAPED="hello\nworld"',
        'EMPTY=',
      ].join('\n');
      final parsed = EnvParser.parseDotEnv(sample);
      expect(
        parsed['DB_URL'],
        'postgres://user:' 'pass@localhost:5432/app',
      );
      expect(parsed['API_KEY'], 'plain_secret');
      expect(parsed['SINGLE'], 'has # hash inside');
      expect(parsed['MULTILINE'], 'line1\nline2');
      expect(parsed['ESCAPED'], 'hello\nworld');
      expect(parsed['EMPTY'], '');
    });

    test('formats and parses .env.schema without exposing secret values', () {
      const entries = [
        SchemaEntry(
          key: 'STRIPE_SECRET_KEY',
          type: 'api_key',
          required: true,
          sensitive: true,
          description: 'Stripe billing key',
        ),
        SchemaEntry(
          key: 'PORT',
          type: 'port',
          required: false,
          sensitive: false,
          defaultValue: '8080',
          description: 'HTTP listen port',
        ),
      ];

      final formatted = EnvParser.formatSchema(
        project: 'billing',
        environment: 'dev',
        entries: entries,
      );
      expect(formatted, contains('locker://billing/dev/STRIPE_SECRET_KEY'));
      expect(formatted, contains('PORT=8080'));

      final reparsed = EnvParser.parseSchema(formatted);
      expect(reparsed, hasLength(2));
      expect(reparsed[0].key, 'STRIPE_SECRET_KEY');
      expect(reparsed[0].required, isTrue);
      expect(reparsed[0].sensitive, isTrue);
      expect(reparsed[0].type, 'api_key');
      expect(reparsed[0].referenceUri, 'locker://billing/dev/STRIPE_SECRET_KEY');
      expect(reparsed[1].key, 'PORT');
      expect(reparsed[1].sensitive, isFalse);
      expect(reparsed[1].defaultValue, '8080');
    });
  });

  group('SecretRedactor', () {
    test('redacts strings and byte streams across chunk boundaries', () async {
      final redactor = SecretRedactor({
        'STRIPE_KEY': 'sk_test_supersecret12345', // dkl-ignore
        'SHORT': 'abc', // below minSecretLength 4
      });

      expect(
        redactor.redactString('Using sk_test_supersecret12345 and abc'), // dkl-ignore
        'Using [REDACTED:STRIPE_KEY] and abc',
      );

      final encodedB64 = base64Encode(utf8.encode('sk_test_supersecret12345')); // dkl-ignore
      expect(
        redactor.redactString('Authorization: Basic $encodedB64'),
        'Authorization: Basic [REDACTED:STRIPE_KEY:b64]',
      );

      final chunks = Stream<List<int>>.fromIterable([
        utf8.encode('token=sk_test_super'),
        utf8.encode('secret12345; done\n'),
      ]);
      final outputBytes = await redactor
          .transformByteStream(chunks)
          .expand((c) => c)
          .toList();
      expect(utf8.decode(outputBytes), 'token=[REDACTED:STRIPE_KEY]; done\n');
    });
  });

  group('ProjectConfig & ProjectRegistry & SecretScanner', () {
    test('discovers devkeys.yaml in parent dir and scans plaintext secrets', () async {
      final temp = await Directory.systemTemp.createTemp('dkl_core_test_');
      addTearDown(() => temp.delete(recursive: true));

      const config = ProjectConfig(name: 'demo-app');
      await config.saveToDirectory(temp.path);

      final nested = Directory(p.join(temp.path, 'apps', 'api'));
      await nested.create(recursive: true);

      final discovered = await ProjectConfig.discover(nested.path);
      expect(discovered, isNotNull);
      expect(discovered!.config.name, 'demo-app');
      expect(discovered.rootDir, temp.path);

      await File(p.join(temp.path, '.env')).writeAsString('SECRET=123');
      await File(p.join(nested.path, 'leak.ts')).writeAsString(
        'const key = "AIzaSyA12345678901234567890123456789012";\n' // dkl-ignore
        'const db = "postgres://admin:superpass123@db.local:5432/prod";\n', // dkl-ignore
      );

      final findings = await SecretScanner.scanDirectory(temp.path);
      expect(findings.map((f) => f.ruleName), containsAll([
        'Plaintext .env file',
        'Google API Key',
        'Database URI with Password',
      ]));

      final registry = ProjectRegistry(
        registryFilePath: p.join(temp.path, 'registry.json'),
      );
      await registry.upsertProject(
        RegisteredProject(
          name: 'demo-app',
          path: temp.path,
          environments: const ['dev', 'prod'],
          defaultEnvironment: 'dev',
        ),
      );
      final projects = await registry.listProjects();
      expect(projects, hasLength(1));
      expect(projects.first.name, 'demo-app');
    });

    test('parses allowed_mcp_commands and splits command lines safely', () {
      const yaml = '''
name: svc
allowed_mcp_commands:
  test: dart test --reporter expanded
  greet: 'python3 -c "print(123)"'
''';
      final parsed = ProjectConfig.parseYaml(yaml);
      expect(parsed.allowedMcpCommands, {
        'test': 'dart test --reporter expanded',
        'greet': 'python3 -c "print(123)"',
      });
      expect(
        ProjectConfig.splitCommandLine(parsed.allowedMcpCommands['test']!),
        ['dart', 'test', '--reporter', 'expanded'],
      );
      expect(
        ProjectConfig.splitCommandLine(parsed.allowedMcpCommands['greet']!),
        ['python3', '-c', 'print(123)'],
      );
    });
  });
}
