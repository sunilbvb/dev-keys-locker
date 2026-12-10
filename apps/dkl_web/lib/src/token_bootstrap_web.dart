import 'package:web/web.dart' as web;

/// Reads `#token=<sessionToken>` from the browser URL fragment and removes it
/// from history immediately so the bearer token stays only in memory.
String? readAndScrubSessionToken() {
  final fragment = Uri.base.fragment;
  if (fragment.isEmpty) return null;

  final params = Uri.splitQueryString(fragment);
  final token = params['token'];
  if (token != null && token.isNotEmpty) {
    final cleanUrl = Uri.base.replace(fragment: '').toString();
    final stripped = cleanUrl.endsWith('#')
        ? cleanUrl.substring(0, cleanUrl.length - 1)
        : cleanUrl;
    web.window.history.replaceState(null, '', stripped);
    return token;
  }
  return null;
}

String resolveDefaultBaseUrl() => Uri.base.origin;
