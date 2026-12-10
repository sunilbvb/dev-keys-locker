import 'package:flutter/material.dart';

import 'src/dashboard_page.dart';
import 'src/locker_api_client.dart';
import 'src/token_bootstrap.dart';

void main() {
  final initialToken = readAndScrubSessionToken();
  runApp(
    DevKeysLockerApp(
      initialBaseUrl: resolveDefaultBaseUrl(),
      initialToken: initialToken,
    ),
  );
}

class DevKeysLockerApp extends StatefulWidget {
  const DevKeysLockerApp({
    super.key,
    required this.initialBaseUrl,
    this.initialToken,
    this.apiOverride,
  });

  final String initialBaseUrl;
  final String? initialToken;
  final LockerApi? apiOverride;

  @override
  State<DevKeysLockerApp> createState() => _DevKeysLockerAppState();
}

class _DevKeysLockerAppState extends State<DevKeysLockerApp> {
  String? _token;
  late String _baseUrl;

  @override
  void initState() {
    super.initState();
    _token = widget.initialToken;
    _baseUrl = widget.initialBaseUrl;
  }

  @override
  Widget build(BuildContext context) {
    final theme = ThemeData(
      brightness: Brightness.dark,
      colorSchemeSeed: const Color(0xFF10B981),
      useMaterial3: true,
    );

    final api = widget.apiOverride ??
        (_token != null
            ? HttpLockerApi(baseUrl: _baseUrl, sessionToken: _token!)
            : null);

    return MaterialApp(
      title: 'Dev Keys Locker',
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: api != null
          ? DashboardPage(api: api)
          : _SessionConnectScreen(
              initialBaseUrl: _baseUrl,
              onConnect: (url, token) {
                setState(() {
                  _baseUrl = url;
                  _token = token;
                });
              },
            ),
    );
  }
}

class _SessionConnectScreen extends StatefulWidget {
  const _SessionConnectScreen({
    required this.initialBaseUrl,
    required this.onConnect,
  });

  final String initialBaseUrl;
  final void Function(String url, String token) onConnect;

  @override
  State<_SessionConnectScreen> createState() => _SessionConnectScreenState();
}

class _SessionConnectScreenState extends State<_SessionConnectScreen> {
  late final TextEditingController _urlCtrl;
  final TextEditingController _tokenCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(text: widget.initialBaseUrl);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Card(
          child: Container(
            width: 440,
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(
                  Icons.enhanced_encryption,
                  size: 44,
                  color: Color(0xFF10B981),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Connect to Local Keychain Daemon',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Run `dkl ui` in your terminal to open automatically with a '
                  'single-use session token, or paste the daemon URL & token below.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey, fontSize: 13),
                ),
                const SizedBox(height: 18),
                TextField(
                  controller: _urlCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Daemon URL',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _tokenCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Session Bearer Token',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: () {
                    final token = _tokenCtrl.text.trim();
                    if (token.isEmpty) return;
                    widget.onConnect(_urlCtrl.text.trim(), token);
                  },
                  child: const Text('Connect'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
