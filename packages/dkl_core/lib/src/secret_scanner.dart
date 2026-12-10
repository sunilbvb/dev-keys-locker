import 'dart:io';

import 'package:path/path.dart' as p;

/// Finding produced when scanning a workspace for plaintext secrets.
class ScanFinding {
  const ScanFinding({
    required this.filePath,
    required this.lineNumber,
    required this.ruleName,
    required this.preview,
  });

  final String filePath;
  final int lineNumber;
  final String ruleName;
  final String preview;

  Map<String, dynamic> toJson() => {
        'filePath': filePath,
        'lineNumber': lineNumber,
        'ruleName': ruleName,
        'preview': preview,
      };
}

/// Scans project directories for exposed `.env` files and common credential patterns
/// so developers can migrate them into the OS Keychain before AI tools read them.
class SecretScanner {
  const SecretScanner._();

  static final List<({String name, RegExp pattern})> _patterns = [
    (name: 'AWS Access Key', pattern: RegExp(r'\bAKIA[0-9A-Z]{16}\b')),
    (name: 'GitHub Token', pattern: RegExp(r'\bgh[pousr]_[A-Za-z0-9_]{20,}\b')),
    (name: 'Stripe Secret Key', pattern: RegExp(r'\bsk_(live|test)_[0-9a-zA-Z]{16,}\b')),
    (name: 'Anthropic API Key', pattern: RegExp(r'\bsk-ant-[A-Za-z0-9_-]{20,}\b')),
    (name: 'OpenAI Key', pattern: RegExp(r'\bsk-[A-Za-z0-9_-]{20,}\b')),
    (name: 'Google API Key', pattern: RegExp(r'\bAIza[0-9A-Za-z_-]{35}\b')),
    (name: 'Slack Token', pattern: RegExp(r'\bxox[baprs]-[0-9A-Za-z-]{10,}\b')),
    (
      name: 'Database URI with Password',
      pattern: RegExp(
        r'\b(?:postgres(?:ql)?|mysql|mongodb(?:\+srv)?|redis)://[^:\s/@]+:[^@\s/]+@[^\s]+',
      ),
    ),
    (
      name: 'Private Key Header',
      pattern: RegExp(r'-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----'),
    ),
  ];

  static const Set<String> _ignoredDirs = {
    '.git',
    '.dart_tool',
    'node_modules',
    'build',
    '.idea',
    '.vscode',
  };

  static Future<List<ScanFinding>> scanDirectory(String rootPath) async {
    final findings = <ScanFinding>[];
    final root = Directory(rootPath);
    if (!await root.exists()) return findings;

    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;

      final rel = p.relative(entity.path, from: rootPath);
      final segments = p.split(rel);
      if (segments.any(_ignoredDirs.contains)) continue;

      final base = p.basename(entity.path);
      if (base == '.env' ||
          (base.startsWith('.env.') &&
              base != '.env.example' &&
              base != '.env.schema')) {
        findings.add(
          ScanFinding(
            filePath: rel,
            lineNumber: 1,
            ruleName: 'Plaintext .env file',
            preview: 'Migrate into OS Keychain via `dkl import $rel`',
          ),
        );
        continue;
      }

      if (await entity.length() > 512 * 1024) continue;

      try {
        final lines = await entity.readAsLines();
        for (var idx = 0; idx < lines.length; idx++) {
          final line = lines[idx];
          if (line.contains('locker://') || line.contains('dkl-ignore')) {
            continue;
          }
          for (final rule in _patterns) {
            final match = rule.pattern.firstMatch(line);
            if (match != null) {
              findings.add(
                ScanFinding(
                  filePath: rel,
                  lineNumber: idx + 1,
                  ruleName: rule.name,
                  preview: _maskMatch(match.group(0)!),
                ),
              );
            }
          }
        }
      } on FileSystemException {
        // Ignore binary or unreadable files.
      }
    }

    return findings;
  }

  static String _maskMatch(String raw) {
    if (raw.length <= 8) return '***';
    return '${raw.substring(0, 6)}...${raw.substring(raw.length - 4)}';
  }
}
