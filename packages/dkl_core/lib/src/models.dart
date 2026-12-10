/// Reference to a secret stored in the OS keychain.
///
/// Format: `locker://<project>/<environment>/<key>`
class SecretRef {
  const SecretRef({
    required this.project,
    required this.environment,
    required this.key,
  });

  final String project;
  final String environment;
  final String key;

  static final RegExp _uriPattern = RegExp(
    r'^locker://([a-zA-Z0-9._-]+)/([a-zA-Z0-9._-]+)/([A-Za-z_][A-Za-z0-9_]*)$',
  );

  /// Parses a `locker://project/env/KEY` URI, returning null if invalid.
  static SecretRef? tryParse(String raw) {
    final match = _uriPattern.firstMatch(raw.trim());
    if (match == null) return null;
    return SecretRef(
      project: match.group(1)!,
      environment: match.group(2)!,
      key: match.group(3)!,
    );
  }

  /// Keychain service identifier used across OS backends.
  ///
  /// Uses one credential per key so Windows Credential Manager's 2,560-byte
  /// per-credential limit is never hit by a large project bundle.
  String get serviceName => 'dev-keys-locker/$project/$environment';

  String toUri() => 'locker://$project/$environment/$key';

  Map<String, dynamic> toJson() => {
        'project': project,
        'environment': environment,
        'key': key,
        'uri': toUri(),
      };

  @override
  bool operator ==(Object other) =>
      other is SecretRef &&
      other.project == project &&
      other.environment == environment &&
      other.key == key;

  @override
  int get hashCode => Object.hash(project, environment, key);

  @override
  String toString() => toUri();
}

/// Safe metadata about a secret (never carries the plaintext secret value).
class SecretMetadata {
  const SecretMetadata({
    required this.project,
    required this.environment,
    required this.key,
    this.isSet = true,
    this.sensitive = true,
    this.required = false,
    this.type = 'string',
    this.description = '',
    this.updatedAt,
  });

  final String project;
  final String environment;
  final String key;
  final bool isSet;
  final bool sensitive;
  final bool required;
  final String type;
  final String description;
  final DateTime? updatedAt;

  String get uri => 'locker://$project/$environment/$key';

  Map<String, dynamic> toJson() => {
        'project': project,
        'environment': environment,
        'key': key,
        'uri': uri,
        'isSet': isSet,
        'sensitive': sensitive,
        'required': required,
        'type': type,
        'description': description,
        if (updatedAt != null) 'updatedAt': updatedAt!.toUtc().toIso8601String(),
      };

  factory SecretMetadata.fromJson(Map<String, dynamic> json) => SecretMetadata(
        project: json['project'] as String,
        environment: json['environment'] as String,
        key: json['key'] as String,
        isSet: json['isSet'] as bool? ?? true,
        sensitive: json['sensitive'] as bool? ?? true,
        required: json['required'] as bool? ?? false,
        type: json['type'] as String? ?? 'string',
        description: json['description'] as String? ?? '',
        updatedAt: json['updatedAt'] != null
            ? DateTime.tryParse(json['updatedAt'] as String)
            : null,
      );
}

/// Schema declaration for an environment variable stored in `.env.schema`.
/// Safe to commit to Git and expose to AI coding assistants.
class SchemaEntry {
  const SchemaEntry({
    required this.key,
    this.type = 'string',
    this.required = false,
    this.sensitive = true,
    this.description = '',
    this.defaultValue,
    this.referenceUri,
  });

  final String key;
  final String type;
  final bool required;
  final bool sensitive;
  final String description;
  final String? defaultValue;
  final String? referenceUri;

  Map<String, dynamic> toJson() => {
        'key': key,
        'type': type,
        'required': required,
        'sensitive': sensitive,
        'description': description,
        if (defaultValue != null) 'defaultValue': defaultValue,
        if (referenceUri != null) 'referenceUri': referenceUri,
      };

  factory SchemaEntry.fromJson(Map<String, dynamic> json) => SchemaEntry(
        key: json['key'] as String,
        type: json['type'] as String? ?? 'string',
        required: json['required'] as bool? ?? false,
        sensitive: json['sensitive'] as bool? ?? true,
        description: json['description'] as String? ?? '',
        defaultValue: json['defaultValue'] as String?,
        referenceUri: json['referenceUri'] as String?,
      );
}

/// Registered local project entry tracked in `~/.dev-keys-locker/projects.json`.
class RegisteredProject {
  const RegisteredProject({
    required this.name,
    required this.path,
    required this.environments,
    required this.defaultEnvironment,
    this.lastOpenedAt,
  });

  final String name;
  final String path;
  final List<String> environments;
  final String defaultEnvironment;
  final DateTime? lastOpenedAt;

  RegisteredProject copyWith({
    String? name,
    String? path,
    List<String>? environments,
    String? defaultEnvironment,
    DateTime? lastOpenedAt,
  }) =>
      RegisteredProject(
        name: name ?? this.name,
        path: path ?? this.path,
        environments: environments ?? this.environments,
        defaultEnvironment: defaultEnvironment ?? this.defaultEnvironment,
        lastOpenedAt: lastOpenedAt ?? this.lastOpenedAt,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'path': path,
        'environments': environments,
        'defaultEnvironment': defaultEnvironment,
        if (lastOpenedAt != null)
          'lastOpenedAt': lastOpenedAt!.toUtc().toIso8601String(),
      };

  factory RegisteredProject.fromJson(Map<String, dynamic> json) =>
      RegisteredProject(
        name: json['name'] as String,
        path: json['path'] as String,
        environments: (json['environments'] as List<dynamic>? ?? ['dev', 'prod'])
            .cast<String>(),
        defaultEnvironment: json['defaultEnvironment'] as String? ?? 'dev',
        lastOpenedAt: json['lastOpenedAt'] != null
            ? DateTime.tryParse(json['lastOpenedAt'] as String)
            : null,
      );
}
