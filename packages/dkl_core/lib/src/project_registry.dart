import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'models.dart';

/// Persists known developer projects in `~/.dev-keys-locker/registry.json`
/// so the Web UI and CLI can switch across real-time projects effortlessly.
class ProjectRegistry {
  ProjectRegistry({String? registryFilePath})
      : registryFilePath = registryFilePath ?? defaultRegistryPath();

  final String registryFilePath;

  static String defaultHomeDir() {
    final home = Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        Directory.current.path;
    return p.join(home, '.dev-keys-locker');
  }

  static String defaultRegistryPath() =>
      p.join(defaultHomeDir(), 'registry.json');

  Future<List<RegisteredProject>> listProjects() async {
    final file = File(registryFilePath);
    if (!await file.exists()) return [];

    try {
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return [];
      final list = decoded['projects'] as List<dynamic>? ?? [];
      final projects = list
          .whereType<Map<String, dynamic>>()
          .map(RegisteredProject.fromJson)
          .toList();
      projects.sort(
        (a, b) => (b.lastOpenedAt ?? DateTime.fromMillisecondsSinceEpoch(0))
            .compareTo(a.lastOpenedAt ?? DateTime.fromMillisecondsSinceEpoch(0)),
      );
      return projects;
    } on FormatException {
      return [];
    }
  }

  Future<RegisteredProject> upsertProject(RegisteredProject project) async {
    final projects = await listProjects();
    final updated = project.copyWith(lastOpenedAt: DateTime.now().toUtc());
    final index = projects.indexWhere((p) => p.name == updated.name);
    if (index >= 0) {
      projects[index] = updated;
    } else {
      projects.insert(0, updated);
    }
    await _writeAll(projects);
    return updated;
  }

  Future<bool> removeProject(String name) async {
    final projects = await listProjects();
    final before = projects.length;
    projects.removeWhere((p) => p.name == name);
    if (projects.length == before) return false;
    await _writeAll(projects);
    return true;
  }

  Future<RegisteredProject?> findByName(String name) async {
    final projects = await listProjects();
    for (final project in projects) {
      if (project.name == name) return project;
    }
    return null;
  }

  Future<void> _writeAll(List<RegisteredProject> projects) async {
    final file = File(registryFilePath);
    await file.parent.create(recursive: true);
    final payload = {
      'version': 1,
      'projects': projects.map((p) => p.toJson()).toList(),
    };
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(payload),
    );
  }
}
