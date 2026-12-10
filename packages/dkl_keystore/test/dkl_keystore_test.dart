import 'dart:io';

import 'package:dkl_core/dkl_core.dart';
import 'package:dkl_keystore/dkl_keystore.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('MemoryKeyStore', () {
    test('CRUD and environment scoping', () async {
      final store = MemoryKeyStore();
      const refDev = SecretRef(project: 'app', environment: 'dev', key: 'API_KEY');
      const refProd = SecretRef(project: 'app', environment: 'prod', key: 'API_KEY');

      await store.setSecret(refDev, 'dev-secret-123');
      await store.setSecret(refProd, 'prod-secret-456');

      expect(await store.getSecret(refDev), 'dev-secret-123');
      expect(await store.getSecret(refProd), 'prod-secret-456');

      final devItems = await store.listSecrets(project: 'app', environment: 'dev');
      expect(devItems, hasLength(1));
      expect(devItems.first.key, 'API_KEY');

      final bundle = await store.getAllForEnvironment('app', 'prod');
      expect(bundle, {'API_KEY': 'prod-secret-456'});

      expect(await store.deleteSecret(refDev), isTrue);
      expect(await store.getSecret(refDev), isNull);
      expect(await store.deleteSecret(refDev), isFalse);
    });
  });

  group('MacOsKeychainStore parsers', () {
    test('parses security dump-keychain output', () {
      const dump = '''
keychain: "/Users/dev/Library/Keychains/login.keychain-db"
version: 512
class: "genp"
attributes:
    "acct"<blob>="STRIPE_KEY"
    "svce"<blob>="dev-keys-locker/billing/dev"
keychain: "/Users/dev/Library/Keychains/login.keychain-db"
version: 512
class: "genp"
attributes:
    "acct"<blob>="unrelated"
    "svce"<blob>="com.apple.other"
keychain: "/Users/dev/Library/Keychains/login.keychain-db"
version: 512
class: "genp"
attributes:
    "acct"<blob>="DB_URL"
    "svce"<blob>="dev-keys-locker/billing/prod"
''';
      final all = MacOsKeychainStore.parseDumpKeychainOutput(dump);
      expect(all.map((e) => '${e.project}/${e.environment}/${e.key}'), [
        'billing/prod/DB_URL',
        'billing/dev/STRIPE_KEY',
      ]);

      final devOnly = MacOsKeychainStore.parseDumpKeychainOutput(
        dump,
        project: 'billing',
        environment: 'dev',
      );
      expect(devOnly.map((e) => e.key), ['STRIPE_KEY']);
    });
  });

  group('WindowsCredManStore target parser', () {
    test('parses valid and invalid target names', () {
      final ref = WindowsCredManStore.parseTargetName(
        'dev-keys-locker/my-app/staging/JWT_SECRET',
      );
      expect(ref, isNotNull);
      expect(ref!.project, 'my-app');
      expect(ref.environment, 'staging');
      expect(ref.key, 'JWT_SECRET');

      expect(WindowsCredManStore.parseTargetName('other/app/dev/KEY'), isNull);
      expect(WindowsCredManStore.parseTargetName('dev-keys-locker/incomplete'), isNull);
    });
  });

  if (Platform.isMacOS) {
    group('MacOsKeychainStore live integration (isolated temp keychain)', () {
      late Directory tempDir;
      late String keychainPath;
      late MacOsKeychainStore store;

      setUp(() async {
        tempDir = await Directory.systemTemp.createTemp('dkl_kc_test_');
        keychainPath = p.join(tempDir.path, 'test.keychain-db');
        final createRes = await Process.run('/usr/bin/security', [
          'create-keychain',
          '-p',
          'testpass',
          keychainPath,
        ]);
        expect(createRes.exitCode, 0, reason: createRes.stderr.toString());

        final unlockRes = await Process.run('/usr/bin/security', [
          'unlock-keychain',
          '-p',
          'testpass',
          keychainPath,
        ]);
        expect(unlockRes.exitCode, 0, reason: unlockRes.stderr.toString());

        store = MacOsKeychainStore(keychainPath: keychainPath);
      });

      tearDown(() async {
        await Process.run('/usr/bin/security', ['delete-keychain', keychainPath]);
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      test('stores, lists, updates, retrieves multiline secrets, and deletes', () async {
        const ref1 = SecretRef(
          project: 'web-api',
          environment: 'dev',
          key: 'STRIPE_KEY',
        );
        const ref2 = SecretRef(
          project: 'web-api',
          environment: 'dev',
          key: 'PRIVATE_PEM',
        );

        await store.setSecret(ref1, 'sk_test_99999');
        await store.setSecret(ref2, 'line1\nline2 "quoted" & \$special');

        expect(await store.getSecret(ref1), 'sk_test_99999');
        expect(await store.getSecret(ref2), 'line1\nline2 "quoted" & \$special');

        // Update existing key
        await store.setSecret(ref1, 'sk_test_updated');
        expect(await store.getSecret(ref1), 'sk_test_updated');

        final listed = await store.listSecrets(project: 'web-api', environment: 'dev');
        expect(listed.map((e) => e.key), ['PRIVATE_PEM', 'STRIPE_KEY']);

        expect(await store.deleteSecret(ref1), isTrue);
        expect(await store.getSecret(ref1), isNull);
        expect(await store.deleteSecret(ref1), isFalse);
      });
    });
  }
}
