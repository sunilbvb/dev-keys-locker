import 'dart:io';

import 'package:path/path.dart' as p;

import 'models.dart';

/// Parses and formats `.env`, `.env.example`, and `.env.schema` files.
class EnvParser {
  const EnvParser._();

  static final RegExp _lineKeyRegex = RegExp(
    r'^(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=(.*)$',
  );

  /// Parses raw `.env` content into an ordered map of `KEY -> VALUE`.
  ///
  /// Supports `export KEY=VAL`, single/double-quoted values, escape sequences
  /// in double quotes (`\n`, `\r`, `\t`, `\"`, `\\`), and unquoted inline `#`
  /// comments.
  static Map<String, String> parseDotEnv(String content) {
    final result = <String, String>{};
    final lines = content.replaceAll('\r\n', '\n').split('\n');

    var i = 0;
    while (i < lines.length) {
      final rawLine = lines[i].trim();
      i++;

      if (rawLine.isEmpty || rawLine.startsWith('#')) {
        continue;
      }

      final match = _lineKeyRegex.firstMatch(rawLine);
      if (match == null) continue;

      final key = match.group(1)!;
      var rest = match.group(2)!.trimLeft();

      if (rest.isEmpty) {
        result[key] = '';
        continue;
      }

      final quote = rest[0];
      if (quote == '"' || quote == "'") {
        final buffer = StringBuffer();
        var current = rest.substring(1);
        var closed = false;

        while (!closed) {
          final endIndex = _findClosingQuote(current, quote);
          if (endIndex != -1) {
            buffer.write(current.substring(0, endIndex));
            closed = true;
          } else {
            buffer.write(current);
            if (i >= lines.length) break;
            buffer.write('\n');
            current = lines[i];
            i++;
          }
        }

        final rawValue = buffer.toString();
        result[key] = quote == '"' ? _unescapeDoubleQuoted(rawValue) : rawValue;
      } else {
        result[key] = _stripInlineComment(rest).trimRight();
      }
    }

    return result;
  }

  /// Parses an AI-safe `.env.schema` file into [SchemaEntry] declarations.
  ///
  /// Supports annotations above each key:
  /// ```dotenv
  /// # @required @sensitive @type=api_key
  /// # Stripe secret key for billing webhooks
  /// STRIPE_SECRET_KEY=locker://my-app/dev/STRIPE_SECRET_KEY
  /// ```
  static List<SchemaEntry> parseSchema(String content) {
    final entries = <SchemaEntry>[];
    final lines = content.replaceAll('\r\n', '\n').split('\n');

    var pendingRequired = false;
    var pendingSensitive = true;
    var pendingType = 'string';
    final pendingDesc = <String>[];

    void resetAnnotations() {
      pendingRequired = false;
      pendingSensitive = true;
      pendingType = 'string';
      pendingDesc.clear();
    }

    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) {
        resetAnnotations();
        continue;
      }

      if (line.startsWith('#')) {
        final comment = line.substring(1).trim();
        if (comment.startsWith('@')) {
          final tokens = comment.split(RegExp(r'\s+'));
          for (final token in tokens) {
            if (token == '@required') {
              pendingRequired = true;
            } else if (token == '@optional') {
              pendingRequired = false;
            } else if (token == '@sensitive') {
              pendingSensitive = true;
            } else if (token == '@public') {
              pendingSensitive = false;
            } else if (token.startsWith('@type=')) {
              pendingType = token.substring('@type='.length);
            } else if (token.startsWith('@description=')) {
              pendingDesc.add(token.substring('@description='.length));
            }
          }
        } else if (comment.isNotEmpty) {
          pendingDesc.add(comment);
        }
        continue;
      }

      final match = _lineKeyRegex.firstMatch(line);
      if (match == null) {
        resetAnnotations();
        continue;
      }

      final key = match.group(1)!;
      final value = _stripQuotes(_stripInlineComment(match.group(2)!.trim()));
      final ref = SecretRef.tryParse(value);

      entries.add(
        SchemaEntry(
          key: key,
          type: pendingType,
          required: pendingRequired,
          sensitive: pendingSensitive,
          description: pendingDesc.join(' '),
          defaultValue: ref == null && value.isNotEmpty ? value : null,
          referenceUri: ref?.toUri(),
        ),
      );
      resetAnnotations();
    }

    return entries;
  }

  /// Generates an AI-safe `.env.schema` string containing NO secret values.
  static String formatSchema({
    required String project,
    required String environment,
    required List<SchemaEntry> entries,
  }) {
    final buf = StringBuffer()
      ..writeln('# Dev Keys Locker — AI-Safe Environment Schema')
      ..writeln('# Safe to commit to Git and share with AI coding assistants.')
      ..writeln('# Real values are stored encrypted in your OS Keychain.')
      ..writeln('# Run your app with: dkl run --env $environment -- <command>')
      ..writeln();

    for (final entry in entries) {
      final tags = <String>[
        if (entry.required) '@required' else '@optional',
        if (entry.sensitive) '@sensitive' else '@public',
        '@type=${entry.type}',
      ];
      buf.writeln('# ${tags.join(' ')}');
      if (entry.description.isNotEmpty) {
        buf.writeln('# ${entry.description}');
      }
      final rhs = entry.sensitive
          ? (entry.referenceUri ?? 'locker://$project/$environment/${entry.key}')
          : (entry.defaultValue ?? '');
      buf.writeln('${entry.key}=$rhs');
      buf.writeln();
    }

    return buf.toString();
  }

  /// Generates a minimal `.env.example` with empty placeholders for sensitive keys.
  static String formatEnvExample(List<SchemaEntry> entries) {
    final buf = StringBuffer()
      ..writeln('# Example environment variables (no secrets stored here)')
      ..writeln();
    for (final entry in entries) {
      if (entry.description.isNotEmpty) {
        buf.writeln('# ${entry.description}');
      }
      final val = entry.sensitive ? '' : (entry.defaultValue ?? '');
      buf.writeln('${entry.key}=$val');
    }
    return buf.toString();
  }

  /// Formats a runtime `.env` map for ephemeral `--temp-env` usage.
  static String formatDotEnv(Map<String, String> values) {
    final buf = StringBuffer()
      ..writeln('# Ephemeral runtime env generated by Dev Keys Locker');
    final keys = values.keys.toList()..sort();
    for (final key in keys) {
      final raw = values[key] ?? '';
      final escaped = raw
          .replaceAll(r'\', r'\\')
          .replaceAll('"', r'\"')
          .replaceAll('\n', r'\n')
          .replaceAll('\r', r'\r')
          .replaceAll('\t', r'\t');
      buf.writeln('$key="$escaped"');
    }
    return buf.toString();
  }

  /// Upserts [entry] into `<directory>/<schemaFileName>` (and updates `.env.example`
  /// if it already exists in [directory]), sorting keys alphabetically.
  static Future<void> upsertSchemaFile({
    required String directory,
    required String project,
    required String environment,
    required SchemaEntry entry,
    String schemaFileName = '.env.schema',
    bool preserveExistingMetadata = false,
  }) async {
    final dir = Directory(directory);
    if (!await dir.exists()) return;

    final schemaFile = File(p.join(directory, schemaFileName));
    final existing = await schemaFile.exists()
        ? parseSchema(await schemaFile.readAsString())
        : <SchemaEntry>[];

    final byKey = <String, SchemaEntry>{
      for (final s in existing) s.key: s,
    };

    final prev = byKey[entry.key];
    if (preserveExistingMetadata && prev != null) {
      byKey[entry.key] = SchemaEntry(
        key: entry.key,
        type: entry.type != 'string' ? entry.type : prev.type,
        required: entry.required || prev.required,
        sensitive: entry.sensitive,
        description:
            entry.description.isNotEmpty ? entry.description : prev.description,
        defaultValue: entry.defaultValue ?? prev.defaultValue,
        referenceUri: entry.referenceUri ?? prev.referenceUri,
      );
    } else {
      byKey[entry.key] = entry;
    }

    final sorted = byKey.values.toList()..sort((a, b) => a.key.compareTo(b.key));
    await schemaFile.writeAsString(
      formatSchema(
        project: project,
        environment: environment,
        entries: sorted,
      ),
    );

    final exampleFile = File(p.join(directory, '.env.example'));
    if (await exampleFile.exists()) {
      await exampleFile.writeAsString(formatEnvExample(sorted));
    }
  }

  static int _findClosingQuote(String text, String quote) {
    for (var i = 0; i < text.length; i++) {
      if (text[i] == quote) {
        if (quote == '"' && i > 0 && _isEscaped(text, i)) {
          continue;
        }
        return i;
      }
    }
    return -1;
  }

  static bool _isEscaped(String text, int index) {
    var backslashes = 0;
    var cursor = index - 1;
    while (cursor >= 0 && text[cursor] == r'\') {
      backslashes++;
      cursor--;
    }
    return backslashes.isOdd;
  }

  static String _unescapeDoubleQuoted(String raw) {
    final buf = StringBuffer();
    for (var i = 0; i < raw.length; i++) {
      if (raw[i] == r'\' && i + 1 < raw.length) {
        final next = raw[i + 1];
        switch (next) {
          case 'n':
            buf.write('\n');
            i++;
          case 'r':
            buf.write('\r');
            i++;
          case 't':
            buf.write('\t');
            i++;
          case '"':
            buf.write('"');
            i++;
          case r'\':
            buf.write(r'\');
            i++;
          default:
            buf.write(raw[i]);
        }
      } else {
        buf.write(raw[i]);
      }
    }
    return buf.toString();
  }

  static String _stripInlineComment(String value) {
    final idx = value.indexOf(' #');
    return idx == -1 ? value : value.substring(0, idx);
  }

  static String _stripQuotes(String value) {
    if (value.length >= 2) {
      final first = value[0];
      final last = value[value.length - 1];
      if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
        return value.substring(1, value.length - 1);
      }
    }
    return value;
  }
}
