import 'dart:async';
import 'dart:convert';

/// Masks known secret values in strings and byte streams so runtime output
/// never leaks credentials into terminals, logs, or AI assistant context.
class SecretRedactor {
  SecretRedactor(
    Map<String, String> secrets, {
    int minSecretLength = 4,
  }) : _entries = _buildOrderedEntries(secrets, minSecretLength);

  final List<({String key, String value, String replacement})> _entries;

  static List<({String key, String value, String replacement})>
      _buildOrderedEntries(
    Map<String, String> secrets,
    int minSecretLength,
  ) {
    final entries = <({String key, String value, String replacement})>[];
    final seenValues = <String>{};
    for (final MapEntry(:key, :value) in secrets.entries) {
      if (value.length < minSecretLength) continue;
      if (seenValues.add(value)) {
        entries.add((
          key: key,
          value: value,
          replacement: '[REDACTED:$key]',
        ));
      }

      // Also scrub base64 and URL-encoded forms for longer secrets so encoded
      // auth headers or query strings don't leak raw credentials.
      if (value.length >= 8) {
        final b64 = base64Encode(utf8.encode(value));
        if (b64 != value && seenValues.add(b64)) {
          entries.add((
            key: key,
            value: b64,
            replacement: '[REDACTED:$key:b64]',
          ));
        }
        final urlEncoded = Uri.encodeComponent(value);
        if (urlEncoded != value && seenValues.add(urlEncoded)) {
          entries.add((
            key: key,
            value: urlEncoded,
            replacement: '[REDACTED:$key:url]',
          ));
        }
      }
    }
    // Replace longest secrets first to avoid partial masking leaks.
    entries.sort((a, b) => b.value.length.compareTo(a.value.length));
    return entries;
  }

  bool get hasSecrets => _entries.isNotEmpty;

  int get maxSecretLength =>
      _entries.isEmpty ? 0 : _entries.first.value.length;

  /// Scrubs all configured secrets from [input].
  String redactString(String input) {
    if (_entries.isEmpty || input.isEmpty) return input;
    var output = input;
    for (final entry in _entries) {
      if (output.contains(entry.value)) {
        output = output.replaceAll(entry.value, entry.replacement);
      }
    }
    return output;
  }

  /// Transforms a raw byte stream (e.g. process stdout/stderr) while safely
  /// handling secrets split across chunk boundaries.
  Stream<List<int>> transformByteStream(Stream<List<int>> source) {
    if (_entries.isEmpty) return source;

    final overlapSize = maxSecretLength - 1;
    final decoder = const Utf8Decoder(allowMalformed: true);
    var carry = '';

    return source.transform(
      StreamTransformer<List<int>, List<int>>.fromHandlers(
        handleData: (chunk, sink) {
          final combined = carry + decoder.convert(chunk);
          final scrubbed = redactString(combined);

          if (overlapSize <= 0 || scrubbed.length <= overlapSize) {
            carry = scrubbed;
            return;
          }

          final flushEnd = scrubbed.length - overlapSize;
          sink.add(utf8.encode(scrubbed.substring(0, flushEnd)));
          carry = scrubbed.substring(flushEnd);
        },
        handleDone: (sink) {
          if (carry.isNotEmpty) {
            sink.add(utf8.encode(redactString(carry)));
            carry = '';
          }
          sink.close();
        },
      ),
    );
  }
}
