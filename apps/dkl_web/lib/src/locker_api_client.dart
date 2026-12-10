import 'dart:convert';

import 'package:dkl_core/dkl_core.dart';
import 'package:http/http.dart' as http;

class VaultHealth {
  const VaultHealth({
    required this.ok,
    required this.backend,
    required this.os,
    required this.version,
  });

  final bool ok;
  final String backend;
  final String os;
  final String version;

  factory VaultHealth.fromJson(Map<String, dynamic> json) => VaultHealth(
        ok: json['ok'] as bool? ?? false,
        backend: json['backend'] as String? ?? 'Unknown',
        os: json['os'] as String? ?? 'unknown',
        version: json['version'] as String? ?? '0.1.0',
      );
}

class SchemaBundle {
  const SchemaBundle({
    required this.envSchema,
    required this.envExample,
  });

  final String envSchema;
  final String envExample;
}

class ScanReport {
  const ScanReport({
    required this.scanned,
    this.reason,
    required this.findings,
  });

  final bool scanned;
  final String? reason;
  final List<ScanFinding> findings;
}

class ApiException implements Exception {
  const ApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'API error ($statusCode): $message';
}

/// Abstract client interface for easy testing and live HTTP communication.
abstract class LockerApi {
  Future<VaultHealth> health();
  Future<List<RegisteredProject>> listProjects();
  Future<RegisteredProject> upsertProject({
    required String name,
    required String path,
    required List<String> environments,
    required String defaultEnvironment,
  });
  Future<void> deleteProject(String name);
  Future<List<SecretMetadata>> listSecrets(String project, String environment);
  Future<String> revealSecret(String project, String environment, String key);
  Future<void> setSecret({
    required String project,
    required String environment,
    required String key,
    required String value,
    String description = '',
    bool required = false,
    bool sensitive = true,
    String type = 'string',
  });
  Future<void> deleteSecret(String project, String environment, String key);
  Future<int> importDotEnv({
    required String project,
    required String environment,
    required String envContent,
  });
  Future<int> cloneEnvironment({
    required String project,
    required String fromEnv,
    required String toEnv,
    bool overwrite = false,
  });
  Future<SchemaBundle> getSchema(String project, String environment);
  Future<ScanReport> scanProject(String project);
}

class HttpLockerApi implements LockerApi {
  HttpLockerApi({
    required this.baseUrl,
    required this.sessionToken,
    http.Client? client,
  }) : _client = client ?? http.Client();

  final String baseUrl;
  final String sessionToken;
  final http.Client _client;

  Uri _uri(String path, [Map<String, String>? query]) {
    final normalized = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    return Uri.parse('$normalized$path').replace(queryParameters: query);
  }

  Map<String, String> get _headers => {
        'authorization': 'Bearer $sessionToken',
        'content-type': 'application/json',
      };

  Map<String, dynamic> _decodeResponse(http.Response res) {
    final body = res.body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw ApiException(
        res.statusCode,
        body['error'] as String? ?? 'Request failed',
      );
    }
    return body;
  }

  @override
  Future<VaultHealth> health() async {
    final res = await _client.get(_uri('/api/health'), headers: _headers);
    return VaultHealth.fromJson(_decodeResponse(res));
  }

  @override
  Future<List<RegisteredProject>> listProjects() async {
    final res = await _client.get(_uri('/api/projects'), headers: _headers);
    final data = _decodeResponse(res);
    return (data['projects'] as List<dynamic>? ?? [])
        .whereType<Map<String, dynamic>>()
        .map(RegisteredProject.fromJson)
        .toList();
  }

  @override
  Future<RegisteredProject> upsertProject({
    required String name,
    required String path,
    required List<String> environments,
    required String defaultEnvironment,
  }) async {
    final res = await _client.post(
      _uri('/api/projects'),
      headers: _headers,
      body: jsonEncode({
        'name': name,
        'path': path,
        'environments': environments,
        'defaultEnvironment': defaultEnvironment,
      }),
    );
    final data = _decodeResponse(res);
    return RegisteredProject.fromJson(data['project'] as Map<String, dynamic>);
  }

  @override
  Future<void> deleteProject(String name) async {
    final res = await _client.delete(
      _uri('/api/projects/${Uri.encodeComponent(name)}'),
      headers: _headers,
    );
    _decodeResponse(res);
  }

  @override
  Future<List<SecretMetadata>> listSecrets(
    String project,
    String environment,
  ) async {
    final res = await _client.get(
      _uri('/api/projects/${Uri.encodeComponent(project)}/secrets', {
        'env': environment,
      }),
      headers: _headers,
    );
    final data = _decodeResponse(res);
    return (data['secrets'] as List<dynamic>? ?? [])
        .whereType<Map<String, dynamic>>()
        .map(SecretMetadata.fromJson)
        .toList();
  }

  @override
  Future<String> revealSecret(
    String project,
    String environment,
    String key,
  ) async {
    final res = await _client.get(
      _uri(
        '/api/projects/${Uri.encodeComponent(project)}/secrets/${Uri.encodeComponent(key)}',
        {'env': environment},
      ),
      headers: _headers,
    );
    final data = _decodeResponse(res);
    return data['value'] as String;
  }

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
    final res = await _client.put(
      _uri(
        '/api/projects/${Uri.encodeComponent(project)}/secrets/${Uri.encodeComponent(key)}',
      ),
      headers: _headers,
      body: jsonEncode({
        'environment': environment,
        'value': value,
        'description': description,
        'required': required,
        'sensitive': sensitive,
        'type': type,
        'updateSchema': true,
      }),
    );
    _decodeResponse(res);
  }

  @override
  Future<void> deleteSecret(
    String project,
    String environment,
    String key,
  ) async {
    final res = await _client.delete(
      _uri(
        '/api/projects/${Uri.encodeComponent(project)}/secrets/${Uri.encodeComponent(key)}',
        {'env': environment},
      ),
      headers: _headers,
    );
    _decodeResponse(res);
  }

  @override
  Future<int> importDotEnv({
    required String project,
    required String environment,
    required String envContent,
  }) async {
    final res = await _client.post(
      _uri('/api/projects/${Uri.encodeComponent(project)}/import'),
      headers: _headers,
      body: jsonEncode({
        'environment': environment,
        'envContent': envContent,
        'updateSchema': true,
      }),
    );
    final data = _decodeResponse(res);
    return data['importedCount'] as int? ?? 0;
  }

  @override
  Future<int> cloneEnvironment({
    required String project,
    required String fromEnv,
    required String toEnv,
    bool overwrite = false,
  }) async {
    final res = await _client.post(
      _uri('/api/projects/${Uri.encodeComponent(project)}/clone-env'),
      headers: _headers,
      body: jsonEncode({
        'fromEnv': fromEnv,
        'toEnv': toEnv,
        'overwrite': overwrite,
      }),
    );
    final data = _decodeResponse(res);
    return data['copiedCount'] as int? ?? 0;
  }

  @override
  Future<SchemaBundle> getSchema(String project, String environment) async {
    final res = await _client.get(
      _uri('/api/projects/${Uri.encodeComponent(project)}/schema', {
        'env': environment,
      }),
      headers: _headers,
    );
    final data = _decodeResponse(res);
    return SchemaBundle(
      envSchema: data['envSchema'] as String? ?? '',
      envExample: data['envExample'] as String? ?? '',
    );
  }

  @override
  Future<ScanReport> scanProject(String project) async {
    final res = await _client.post(
      _uri('/api/projects/${Uri.encodeComponent(project)}/scan'),
      headers: _headers,
    );
    final data = _decodeResponse(res);
    final findings = (data['findings'] as List<dynamic>? ?? [])
        .whereType<Map<String, dynamic>>()
        .map(
          (f) => ScanFinding(
            filePath: f['filePath'] as String? ?? '',
            lineNumber: f['lineNumber'] as int? ?? 1,
            ruleName: f['ruleName'] as String? ?? '',
            preview: f['preview'] as String? ?? '',
          ),
        )
        .toList();
    return ScanReport(
      scanned: data['scanned'] as bool? ?? false,
      reason: data['reason'] as String?,
      findings: findings,
    );
  }
}
