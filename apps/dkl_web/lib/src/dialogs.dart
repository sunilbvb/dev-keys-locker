import 'package:dkl_core/dkl_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'env_file_picker.dart';
import 'locker_api_client.dart';

class KeyFormResult {
  const KeyFormResult({
    required this.key,
    required this.value,
    required this.description,
    required this.type,
    required this.required,
    required this.sensitive,
  });

  final String key;
  final String value;
  final String description;
  final String type;
  final bool required;
  final bool sensitive;
}

class ProjectFormResult {
  const ProjectFormResult({
    required this.name,
    required this.path,
    required this.environments,
  });

  final String name;
  final String path;
  final List<String> environments;
}

class CloneEnvResult {
  const CloneEnvResult({
    required this.toEnv,
    required this.overwrite,
  });

  final String toEnv;
  final bool overwrite;
}

Future<CloneEnvResult?> showCloneEnvDialog(
  BuildContext context, {
  required String project,
  required String fromEnv,
  required List<String> availableEnvs,
}) {
  final targets = availableEnvs.where((e) => e != fromEnv).toList();
  var selectedTarget = targets.isNotEmpty ? targets.first : 'staging';
  final customCtrl = TextEditingController(text: selectedTarget);
  var overwrite = false;

  return showDialog<CloneEnvResult>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: Text('Clone $project ($fromEnv)'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Copy secrets from "$fromEnv" into another environment in your OS Keychain.',
              ),
              const SizedBox(height: 12),
              if (targets.isNotEmpty) ...[
                DropdownButtonFormField<String>(
                  initialValue: selectedTarget,
                  decoration: const InputDecoration(
                    labelText: 'Target Environment',
                    border: OutlineInputBorder(),
                  ),
                  items: targets
                      .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                      .toList(),
                  onChanged: (v) {
                    if (v == null) return;
                    setState(() {
                      selectedTarget = v;
                      customCtrl.text = v;
                    });
                  },
                ),
                const SizedBox(height: 10),
              ],
              TextField(
                controller: customCtrl,
                decoration: const InputDecoration(
                  labelText: 'Or type custom environment name',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: overwrite,
                onChanged: (v) => setState(() => overwrite = v ?? false),
                title: const Text('Overwrite existing keys in target env'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () {
              final target = customCtrl.text.trim();
              if (target.isEmpty || target == fromEnv) return;
              Navigator.of(ctx).pop(
                CloneEnvResult(toEnv: target, overwrite: overwrite),
              );
            },
            icon: const Icon(Icons.copy_all),
            label: const Text('Clone Secrets'),
          ),
        ],
      ),
    ),
  );
}

Future<KeyFormResult?> showKeyEditorDialog(
  BuildContext context, {
  SecretMetadata? existing,
  String? initialValue,
}) {
  final keyCtrl = TextEditingController(text: existing?.key ?? '');
  final valCtrl = TextEditingController(text: initialValue ?? '');
  final descCtrl = TextEditingController(text: existing?.description ?? '');
  var type = existing?.type ?? 'string';
  var requiredFlag = existing?.required ?? true;
  var sensitiveFlag = existing?.sensitive ?? true;
  var obscure = true;
  final formKey = GlobalKey<FormState>();

  return showDialog<KeyFormResult>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: Text(existing == null ? 'Add Secret Key' : 'Update ${existing.key}'),
        content: SizedBox(
          width: 480,
          child: Form(
            key: formKey,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    controller: keyCtrl,
                    readOnly: existing != null,
                    decoration: const InputDecoration(
                      labelText: 'Environment Variable Name',
                      hintText: 'STRIPE_SECRET_KEY',
                      border: OutlineInputBorder(),
                    ),
                    style: const TextStyle(fontFamily: 'monospace'),
                    validator: (v) {
                      final trimmed = v?.trim() ?? '';
                      if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(trimmed)) {
                        return 'Use uppercase letters, digits, and underscores (e.g. API_KEY)';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: valCtrl,
                    obscureText: obscure,
                    maxLines: obscure ? 1 : 4,
                    decoration: InputDecoration(
                      labelText: 'Secret Value (stored only in OS Keychain)',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        tooltip: obscure ? 'Show value' : 'Hide value',
                        icon: Icon(
                          obscure ? Icons.visibility : Icons.visibility_off,
                        ),
                        onPressed: () => setState(() => obscure = !obscure),
                      ),
                    ),
                    style: const TextStyle(fontFamily: 'monospace'),
                    validator: (v) =>
                        (v == null || v.isEmpty) ? 'Value cannot be empty' : null,
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: type,
                          decoration: const InputDecoration(
                            labelText: 'Schema Type',
                            border: OutlineInputBorder(),
                          ),
                          items: const [
                            DropdownMenuItem(value: 'string', child: Text('string')),
                            DropdownMenuItem(value: 'api_key', child: Text('api_key')),
                            DropdownMenuItem(value: 'url', child: Text('url')),
                            DropdownMenuItem(value: 'port', child: Text('port')),
                            DropdownMenuItem(value: 'pem', child: Text('pem / cert')),
                          ],
                          onChanged: (v) => setState(() => type = v ?? 'string'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextFormField(
                          controller: descCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Description (AI-safe)',
                            hintText: 'Used for Stripe webhooks',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: requiredFlag,
                    onChanged: (v) => setState(() => requiredFlag = v ?? true),
                    title: const Text('Required in .env.schema'),
                  ),
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: sensitiveFlag,
                    onChanged: (v) => setState(() => sensitiveFlag = v ?? true),
                    title: const Text('Sensitive (mask in logs & hide from AI)'),
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () {
              if (!formKey.currentState!.validate()) return;
              Navigator.of(ctx).pop(
                KeyFormResult(
                  key: keyCtrl.text.trim(),
                  value: valCtrl.text,
                  description: descCtrl.text.trim(),
                  type: type,
                  required: requiredFlag,
                  sensitive: sensitiveFlag,
                ),
              );
            },
            icon: const Icon(Icons.lock),
            label: const Text('Save to Keychain'),
          ),
        ],
      ),
    ),
  );
}

Future<ProjectFormResult?> showNewProjectDialog(BuildContext context) {
  final nameCtrl = TextEditingController();
  final pathCtrl = TextEditingController();
  final envsCtrl = TextEditingController(text: 'dev, staging, prod');
  final formKey = GlobalKey<FormState>();

  return showDialog<ProjectFormResult>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Register Real-Time Project'),
      content: SizedBox(
        width: 460,
        child: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: nameCtrl,
                decoration: const InputDecoration(
                  labelText: 'Project Name',
                  hintText: 'my-saas-api',
                  border: OutlineInputBorder(),
                ),
                validator: (v) {
                  final val = v?.trim() ?? '';
                  if (!RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(val)) {
                    return 'Use letters, numbers, ".", "_", or "-"';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: pathCtrl,
                decoration: const InputDecoration(
                  labelText: 'Local Repo Path (optional)',
                  hintText: '/Users/dev/projects/my-saas-api',
                  helperText:
                      'If provided, writes devkeys.yaml, .env.schema & .aiignore',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: envsCtrl,
                decoration: const InputDecoration(
                  labelText: 'Environments (comma-separated)',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            if (!formKey.currentState!.validate()) return;
            final envs = envsCtrl.text
                .split(',')
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty)
                .toList();
            Navigator.of(ctx).pop(
              ProjectFormResult(
                name: nameCtrl.text.trim(),
                path: pathCtrl.text.trim(),
                environments: envs.isEmpty ? const ['dev', 'prod'] : envs,
              ),
            );
          },
          child: const Text('Create / Register'),
        ),
      ],
    ),
  );
}

Future<String?> showImportEnvDialog(
  BuildContext context, {
  required String project,
  required String environment,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _ImportEnvDialog(
      project: project,
      environment: environment,
    ),
  );
}

class _ImportEnvDialog extends StatefulWidget {
  const _ImportEnvDialog({
    required this.project,
    required this.environment,
  });

  final String project;
  final String environment;

  @override
  State<_ImportEnvDialog> createState() => _ImportEnvDialogState();
}

class _ImportEnvDialogState extends State<_ImportEnvDialog> {
  final TextEditingController _ctrl = TextEditingController();
  FileDropDisposer? _dropDisposer;
  bool _isDragging = false;
  String? _loadedFileName;

  @override
  void initState() {
    super.initState();
    _dropDisposer = registerWindowEnvDrop(
      onDragState: (dragging) {
        if (mounted && dragging != _isDragging) {
          setState(() => _isDragging = dragging);
        }
      },
      onFile: (name, content) {
        if (!mounted) return;
        setState(() {
          _loadedFileName = name;
          _ctrl.text = content;
          _isDragging = false;
        });
      },
    );
  }

  @override
  void dispose() {
    _dropDisposer?.call();
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _chooseFile() async {
    final picked = await pickEnvFile();
    if (picked == null || !mounted) return;
    setState(() {
      _loadedFileName = picked.name;
      _ctrl.text = picked.content;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text('Import .env into ${widget.project} (${widget.environment})'),
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Drop a .env file, choose one from disk, or paste contents below. '
              'Real values go straight into your OS Keychain; only AI-safe '
              'references appear in .env.schema.',
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: _isDragging
                    ? const Color(0xFF10B981).withValues(alpha: 0.14)
                    : cs.surfaceContainerHighest.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _isDragging
                      ? const Color(0xFF10B981)
                      : Theme.of(context).dividerColor,
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.file_upload_outlined,
                    color: Color(0xFF10B981),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _loadedFileName != null
                          ? 'Loaded: $_loadedFileName'
                          : (_isDragging
                              ? 'Drop .env file to load'
                              : 'Drag & drop .env file here'),
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _chooseFile,
                    icon: const Icon(Icons.folder_open, size: 16),
                    label: const Text('Choose File'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _ctrl,
              maxLines: 9,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
              decoration: const InputDecoration(
                hintText:
                    'STRIPE_SECRET_KEY=sk_test_...\nDATABASE_URL=postgres://...',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.of(context).pop(_ctrl.text),
          icon: const Icon(Icons.upload),
          label: const Text('Import to Keychain'),
        ),
      ],
    );
  }
}

Future<void> showSchemaPreviewDialog(
  BuildContext context, {
  required SchemaBundle bundle,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => DefaultTabController(
      length: 2,
      child: AlertDialog(
        title: const Text('AI-Safe Environment Templates'),
        content: SizedBox(
          width: 600,
          height: 400,
          child: Column(
            children: [
              const TabBar(
                tabs: [
                  Tab(text: '.env.schema (Recommended for AI)'),
                  Tab(text: '.env.example'),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                child: TabBarView(
                  children: [
                    _CopyableCodeBox(code: bundle.envSchema),
                    _CopyableCodeBox(code: bundle.envExample),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    ),
  );
}

Future<void> showScanReportDialog(
  BuildContext context, {
  required ScanReport report,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Row(
        children: [
          Icon(
            report.findings.isEmpty ? Icons.verified_user : Icons.warning_amber,
            color: report.findings.isEmpty
                ? const Color(0xFF10B981)
                : Colors.amber,
          ),
          const SizedBox(width: 8),
          const Text('AI-Safety Secret Scan'),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: !report.scanned
            ? Text(report.reason ?? 'Could not scan project.')
            : report.findings.isEmpty
                ? const Text(
                    'No plaintext .env files or leaked credentials detected. '
                    'Your workspace is safe for AI coding assistants.',
                  )
                : SizedBox(
                    height: 300,
                    child: ListView.separated(
                      itemCount: report.findings.length,
                      separatorBuilder: (_, __) => const Divider(),
                      itemBuilder: (_, i) {
                        final f = report.findings[i];
                        return ListTile(
                          dense: true,
                          leading: const Icon(Icons.error_outline, color: Colors.amber),
                          title: Text('${f.filePath}:${f.lineNumber}'),
                          subtitle: Text('${f.ruleName} — ${f.preview}'),
                        );
                      },
                    ),
                  ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}

class _CopyableCodeBox extends StatelessWidget {
  const _CopyableCodeBox({required this.code});

  final String code;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Theme.of(context).dividerColor),
            ),
            child: SingleChildScrollView(
              child: SelectableText(
                code,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: OutlinedButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: code));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Copied to clipboard')),
              );
            },
            icon: const Icon(Icons.copy, size: 16),
            label: const Text('Copy'),
          ),
        ),
      ],
    );
  }
}
