import 'dart:async';

import 'package:dkl_core/dkl_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'dialogs.dart';
import 'locker_api_client.dart';

class DashboardPage extends StatefulWidget {
  const DashboardPage({
    super.key,
    required this.api,
  });

  final LockerApi api;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  VaultHealth? _health;
  List<RegisteredProject> _projects = [];
  RegisteredProject? _selectedProject;
  String _selectedEnv = 'dev';
  List<SecretMetadata> _secrets = [];
  final Map<String, String> _revealedValues = {};
  final Map<String, Timer> _hideTimers = {};
  String _searchQuery = '';
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    for (final timer in _hideTimers.values) {
      timer.cancel();
    }
    super.dispose();
  }

  Future<void> _bootstrap() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final health = await widget.api.health();
      final projects = await widget.api.listProjects();
      RegisteredProject? active = _selectedProject;
      if (active != null) {
        active = projects.where((p) => p.name == active!.name).firstOrNull;
      }
      active ??= projects.firstOrNull;
      final env = active?.defaultEnvironment ?? 'dev';

      List<SecretMetadata> secrets = [];
      if (active != null) {
        secrets = await widget.api.listSecrets(active.name, env);
      }

      if (!mounted) return;
      setState(() {
        _health = health;
        _projects = projects;
        _selectedProject = active;
        _selectedEnv = env;
        _secrets = secrets;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _selectProject(RegisteredProject project) async {
    final env = project.environments.contains(_selectedEnv)
        ? _selectedEnv
        : project.defaultEnvironment;
    _clearRevealed();
    setState(() {
      _selectedProject = project;
      _selectedEnv = env;
      _loading = true;
    });
    await _reloadSecrets();
  }

  Future<void> _selectEnvironment(String env) async {
    _clearRevealed();
    setState(() {
      _selectedEnv = env;
      _loading = true;
    });
    await _reloadSecrets();
  }

  Future<void> _reloadSecrets() async {
    final project = _selectedProject;
    if (project == null) {
      setState(() {
        _secrets = [];
        _loading = false;
      });
      return;
    }
    try {
      final secrets = await widget.api.listSecrets(project.name, _selectedEnv);
      if (!mounted) return;
      setState(() {
        _secrets = secrets;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  void _clearRevealed() {
    for (final timer in _hideTimers.values) {
      timer.cancel();
    }
    _hideTimers.clear();
    _revealedValues.clear();
  }

  Future<void> _toggleReveal(SecretMetadata item) async {
    final project = _selectedProject;
    if (project == null || !item.isSet) return;

    if (_revealedValues.containsKey(item.key)) {
      _hideTimers.remove(item.key)?.cancel();
      setState(() => _revealedValues.remove(item.key));
      return;
    }

    try {
      final val = await widget.api.revealSecret(
        project.name,
        _selectedEnv,
        item.key,
      );
      if (!mounted) return;
      _hideTimers[item.key]?.cancel();
      _hideTimers[item.key] = Timer(const Duration(seconds: 15), () {
        if (!mounted) return;
        setState(() => _revealedValues.remove(item.key));
      });
      setState(() => _revealedValues[item.key] = val);
    } catch (e) {
      _showSnack('Failed to reveal ${item.key}: $e');
    }
  }

  Future<void> _copySecretValue(SecretMetadata item) async {
    final project = _selectedProject;
    if (project == null || !item.isSet) return;
    try {
      final val = _revealedValues[item.key] ??
          await widget.api.revealSecret(project.name, _selectedEnv, item.key);
      await Clipboard.setData(ClipboardData(text: val));
      _showSnack('Copied ${item.key} value to clipboard');
    } catch (e) {
      _showSnack('Copy failed: $e');
    }
  }

  Future<void> _addOrEditKey({SecretMetadata? existing}) async {
    final project = _selectedProject;
    if (project == null) return;

    try {
      String? initialValue;
      if (existing != null && existing.isSet) {
        initialValue = _revealedValues[existing.key] ??
            await widget.api.revealSecret(project.name, _selectedEnv, existing.key);
      }
      if (!mounted) return;

      final result = await showKeyEditorDialog(
        context,
        existing: existing,
        initialValue: initialValue,
      );
      if (result == null) return;

      await widget.api.setSecret(
        project: project.name,
        environment: _selectedEnv,
        key: result.key,
        value: result.value,
        description: result.description,
        required: result.required,
        sensitive: result.sensitive,
        type: result.type,
      );
      _revealedValues.remove(result.key);
      await _reloadSecrets();
      _showSnack('Saved ${result.key} to ${_health?.backend ?? 'OS Keychain'}');
    } catch (e) {
      _showSnack('Failed to save key: $e');
    }
  }

  Future<void> _deleteKey(SecretMetadata item) async {
    final project = _selectedProject;
    if (project == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${item.key}?'),
        content: Text(
          'Removes ${item.uri} from your OS Keychain.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await widget.api.deleteSecret(project.name, _selectedEnv, item.key);
      _revealedValues.remove(item.key);
      await _reloadSecrets();
      _showSnack('Deleted ${item.key}');
    } catch (e) {
      _showSnack('Delete failed: $e');
    }
  }

  Future<void> _createProject() async {
    final result = await showNewProjectDialog(context);
    if (result == null) return;
    try {
      final created = await widget.api.upsertProject(
        name: result.name,
        path: result.path,
        environments: result.environments,
        defaultEnvironment: result.environments.first,
      );
      await _bootstrap();
      await _selectProject(created);
      _showSnack('Registered project "${created.name}"');
    } catch (e) {
      _showSnack('Project creation failed: $e');
    }
  }

  Future<void> _importEnv() async {
    final project = _selectedProject;
    if (project == null) return;
    final content = await showImportEnvDialog(
      context,
      project: project.name,
      environment: _selectedEnv,
    );
    if (content == null || content.trim().isEmpty) return;
    try {
      final count = await widget.api.importDotEnv(
        project: project.name,
        environment: _selectedEnv,
        envContent: content,
      );
      await _reloadSecrets();
      _showSnack('Imported $count keys into OS Keychain');
    } catch (e) {
      _showSnack('Import failed: $e');
    }
  }

  Future<void> _showSchema() async {
    final project = _selectedProject;
    if (project == null) return;
    try {
      final bundle = await widget.api.getSchema(project.name, _selectedEnv);
      if (!mounted) return;
      await showSchemaPreviewDialog(context, bundle: bundle);
    } catch (e) {
      _showSnack('Failed to load schema: $e');
    }
  }

  Future<void> _runScan() async {
    final project = _selectedProject;
    if (project == null) return;
    try {
      final report = await widget.api.scanProject(project.name);
      if (!mounted) return;
      await showScanReportDialog(context, report: report);
    } catch (e) {
      _showSnack('Scan failed: $e');
    }
  }

  Future<void> _cloneEnvironment() async {
    final project = _selectedProject;
    if (project == null) return;
    final result = await showCloneEnvDialog(
      context,
      project: project.name,
      fromEnv: _selectedEnv,
      availableEnvs: project.environments,
    );
    if (result == null) return;
    try {
      final copied = await widget.api.cloneEnvironment(
        project: project.name,
        fromEnv: _selectedEnv,
        toEnv: result.toEnv,
        overwrite: result.overwrite,
      );
      await _bootstrap();
      final updated =
          _projects.where((p) => p.name == project.name).firstOrNull;
      if (updated != null) {
        setState(() {
          _selectedProject = updated;
          _selectedEnv = result.toEnv;
        });
        await _reloadSecrets();
      }
      _showSnack('Copied $copied key(s) from $_selectedEnv to ${result.toEnv}');
    } catch (e) {
      _showSnack('Clone failed: $e');
    }
  }

  Future<void> _deleteProject(RegisteredProject project) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Unregister ${project.name}?'),
        content: const Text(
          'Removes the project from the Dev Keys Locker registry. '
          'Existing secrets in your OS Keychain are preserved unless deleted individually.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Unregister'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await widget.api.deleteProject(project.name);
      if (_selectedProject?.name == project.name) {
        _selectedProject = null;
      }
      await _bootstrap();
      _showSnack('Unregistered "${project.name}"');
    } catch (e) {
      _showSnack('Failed to unregister: $e');
    }
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _secrets.where((s) {
      if (_searchQuery.isEmpty) return true;
      final q = _searchQuery.toLowerCase();
      return s.key.toLowerCase().contains(q) ||
          s.description.toLowerCase().contains(q);
    }).toList();

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 900;
        final mainContent = Column(
          children: [
            _buildTopBar(context, isCompact: isCompact),
            const Divider(height: 1),
            if (_error != null)
              MaterialBanner(
                content: Text(_error!),
                actions: [
                  TextButton(
                    onPressed: _bootstrap,
                    child: const Text('Retry'),
                  ),
                ],
              ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _selectedProject == null
                      ? _buildEmptyState(context)
                      : _buildProjectWorkspace(
                          context,
                          filtered,
                          isCompact: isCompact,
                        ),
            ),
          ],
        );

        return Scaffold(
          appBar: isCompact
              ? AppBar(
                  title: const Text('Dev Keys Locker'),
                  actions: [
                    if (_health != null)
                      Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: Chip(
                          avatar: const Icon(
                            Icons.verified_user,
                            size: 16,
                            color: Color(0xFF10B981),
                          ),
                          label: Text(
                            _health!.backend,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                  ],
                )
              : null,
          drawer: isCompact
              ? Drawer(
                  child: SafeArea(
                    child: _buildSidebar(context, closeDrawerOnSelect: true),
                  ),
                )
              : null,
          body: isCompact
              ? mainContent
              : Row(
                  children: [
                    _buildSidebar(context),
                    const VerticalDivider(width: 1),
                    Expanded(child: mainContent),
                  ],
                ),
        );
      },
    );
  }

  Widget _buildSidebar(
    BuildContext context, {
    bool closeDrawerOnSelect = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerLow,
      child: SizedBox(
        width: 280,
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF10B981).withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.enhanced_encryption,
                    color: Color(0xFF10B981),
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Dev Keys Locker',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                      Text(
                        'AI-Safe OS Keychain Vault',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (_health != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.verified_user,
                      size: 16,
                      color: Color(0xFF10B981),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _health!.backend,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'PROJECTS',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.0,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                IconButton(
                  tooltip: 'Register project',
                  icon: const Icon(Icons.add, size: 18),
                  onPressed: _createProject,
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: _projects.length,
              itemBuilder: (_, index) {
                final proj = _projects[index];
                final isSelected = _selectedProject?.name == proj.name;
                return ListTile(
                  selected: isSelected,
                  leading: const Icon(Icons.folder_outlined, size: 20),
                  title: Text(
                    proj.name,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: proj.path.isNotEmpty
                      ? Text(
                          proj.path,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11),
                        )
                      : null,
                  trailing: IconButton(
                    tooltip: 'Unregister project',
                    icon: const Icon(Icons.close, size: 16),
                    onPressed: () => _deleteProject(proj),
                  ),
                  onTap: () {
                    if (closeDrawerOnSelect) {
                      Navigator.of(context).pop();
                    }
                    _selectProject(proj);
                  },
                );
              },
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildTopBar(BuildContext context, {required bool isCompact}) {
    final project = _selectedProject;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      project?.name ?? 'No Project Selected',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                    ),
                    if (project != null && project.path.isNotEmpty)
                      Text(
                        project.path,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
              if (!isCompact && project != null)
                SegmentedButton<String>(
                  segments: project.environments
                      .map((e) => ButtonSegment(value: e, label: Text(e)))
                      .toList(),
                  selected: {_selectedEnv},
                  onSelectionChanged: (set) => _selectEnvironment(set.first),
                ),
            ],
          ),
          if (project != null) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (isCompact)
                  SegmentedButton<String>(
                    segments: project.environments
                        .map((e) => ButtonSegment(value: e, label: Text(e)))
                        .toList(),
                    selected: {_selectedEnv},
                    onSelectionChanged: (set) => _selectEnvironment(set.first),
                  ),
                OutlinedButton.icon(
                  onPressed: _runScan,
                  icon: const Icon(Icons.shield_outlined, size: 18),
                  label: const Text('AI Scan'),
                ),
                OutlinedButton.icon(
                  onPressed: _showSchema,
                  icon: const Icon(Icons.description_outlined, size: 18),
                  label: const Text('.env.schema'),
                ),
                OutlinedButton.icon(
                  onPressed: _importEnv,
                  icon: const Icon(Icons.upload_file, size: 18),
                  label: const Text('Import .env'),
                ),
                OutlinedButton.icon(
                  onPressed: _cloneEnvironment,
                  icon: const Icon(Icons.copy_all, size: 18),
                  label: const Text('Clone Env'),
                ),
                FilledButton.icon(
                  onPressed: () => _addOrEditKey(),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Add Key'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.vpn_key_outlined, size: 56, color: Colors.grey),
          const SizedBox(height: 16),
          const Text(
            'Register a project to store secrets in your OS Keychain',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          const Text(
            'AI assistants see only .env.schema keys — never your live values.',
            style: TextStyle(color: Colors.grey),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _createProject,
            icon: const Icon(Icons.add),
            label: const Text('New Project'),
          ),
        ],
      ),
    );
  }

  Widget _buildProjectWorkspace(
    BuildContext context,
    List<SecretMetadata> items, {
    required bool isCompact,
  }) {
    final project = _selectedProject!;
    final runCmd = 'dkl run --project ${project.name} --env $_selectedEnv -- <cmd>';
    final cs = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Theme.of(context).dividerColor),
            ),
            child: Row(
              children: [
                const Icon(Icons.terminal, size: 18, color: Color(0xFF10B981)),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Run without plaintext .env:',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 2),
                      SelectableText(
                        runCmd,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Copy run command',
                  icon: const Icon(Icons.copy, size: 16),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: runCmd));
                    _showSnack('Copied runtime injection command');
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Filter keys by name or description...',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (v) => setState(() => _searchQuery = v.trim()),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: items.isEmpty
                ? Center(
                    child: Text(
                      'No keys in ${project.name} ($_selectedEnv) yet. '
                      'Click "Add Key" or "Import .env".',
                      style: const TextStyle(color: Colors.grey),
                    ),
                  )
                : ListView.separated(
                    itemCount: items.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, index) => _buildSecretRow(
                      context,
                      items[index],
                      isCompact: isCompact,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildSecretRow(
    BuildContext context,
    SecretMetadata item, {
    required bool isCompact,
  }) {
    final revealed = _revealedValues[item.key];
    final cs = Theme.of(context).colorScheme;

    final metaColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SelectableText(
              item.key,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontWeight: FontWeight.bold,
                fontSize: 14,
              ),
            ),
            _StatusBadge(isSet: item.isSet, required: item.required),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          item.uri,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 11.5,
            color: cs.onSurfaceVariant,
          ),
        ),
        if (item.description.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            item.description,
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
        ],
      ],
    );

    final valueBox = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: SelectableText(
        !item.isSet
            ? '(missing from OS Keychain)'
            : (revealed ?? '••••••••••••••••••••'),
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 13,
          color: !item.isSet ? Colors.amber : null,
        ),
      ),
    );

    final actionButtons = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: revealed == null ? 'Reveal (auto-hides in 15s)' : 'Hide',
          icon: Icon(
            revealed == null ? Icons.visibility : Icons.visibility_off,
          ),
          onPressed: item.isSet ? () => _toggleReveal(item) : null,
        ),
        IconButton(
          tooltip: 'Copy secret value',
          icon: const Icon(Icons.copy),
          onPressed: item.isSet ? () => _copySecretValue(item) : null,
        ),
        IconButton(
          tooltip: item.isSet ? 'Edit value' : 'Set value',
          icon: const Icon(Icons.edit_outlined),
          onPressed: () => _addOrEditKey(existing: item),
        ),
        IconButton(
          tooltip: 'Delete from Keychain',
          icon: const Icon(Icons.delete_outline),
          onPressed: item.isSet ? () => _deleteKey(item) : null,
        ),
      ],
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: item.isSet
              ? Theme.of(context).dividerColor
              : Colors.amber.withValues(alpha: 0.7),
        ),
      ),
      child: isCompact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                metaColumn,
                const SizedBox(height: 10),
                valueBox,
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerRight,
                  child: actionButtons,
                ),
              ],
            )
          : Row(
              children: [
                Expanded(flex: 3, child: metaColumn),
                const SizedBox(width: 16),
                Expanded(flex: 3, child: valueBox),
                const SizedBox(width: 12),
                actionButtons,
              ],
            ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.isSet, required this.required});

  final bool isSet;
  final bool required;

  @override
  Widget build(BuildContext context) {
    final color = isSet
        ? const Color(0xFF10B981)
        : (required ? Colors.redAccent : Colors.amber);
    final label = isSet
        ? 'In Keychain'
        : (required ? 'Missing (Required)' : 'Unset');

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}
