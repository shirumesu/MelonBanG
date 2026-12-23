import 'package:material_ui/material_ui.dart';

import '../../features/sync/settings_sync.dart';
import '../core/dialogs.dart';
import '../core/scroll_edge_fade.dart';
import '../core/selection_controls.dart';
import '../core/theme.dart';

/// Asks which side each conflicting setting keeps, then syncs those.
/// Closing it with 稍后 leaves the choice waiting in Settings › 账户与同步;
/// everything else syncs meanwhile.
Future<void> showSyncConflicts(BuildContext context, SettingsSync sync) async {
  final conflicts = sync.conflicts;
  if (conflicts.isEmpty) return;
  final useRemote = await showMelonDialog<Set<String>>(
    context: context,
    builder: (context) => _ConflictDialog(sync: sync, conflicts: conflicts),
  );
  if (useRemote != null) await sync.resolve(conflicts, useRemote);
}

class _ConflictDialog extends StatefulWidget {
  const _ConflictDialog({required this.sync, required this.conflicts});
  final SettingsSync sync;

  /// The conflicts as the dialog opened; sync carries on meanwhile.
  final List<SettingConflict> conflicts;

  @override
  State<_ConflictDialog> createState() => _ConflictDialogState();
}

class _ConflictDialogState extends State<_ConflictDialog> {
  /// Conflicts that take the cloud's value; the rest keep this device's.
  final remote = <String>{};

  @override
  Widget build(BuildContext context) {
    final sync = widget.sync;
    final conflicts = widget.conflicts;
    final theme = Theme.of(context);

    return AlertDialog(
      title: const Text('设置同步冲突'),
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('选择每项要保留的版本，其余内容已同步', style: theme.textTheme.bodySmall),
            const SizedBox(height: Gap.lg),
            Flexible(
              child: ScrollEdgeFade(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      for (final (index, conflict) in conflicts.indexed) ...[
                        if (index > 0) const Divider(height: Gap.xl),
                        _ConflictRow(
                          name: sync.labelOf(conflict),
                          local: sync.describe(conflict, conflict.local),
                          remote: sync.describe(conflict, conflict.remote),
                          useRemote: remote.contains(conflict.id),
                          onChanged: (cloud) => setState(
                            () => cloud
                                ? remote.add(conflict.id)
                                : remote.remove(conflict.id),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('稍后'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, {
            for (final conflict in conflicts) conflict.id,
          }),
          child: const Text('全部用云端'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, {...remote}),
          child: const Text('确定'),
        ),
      ],
    );
  }
}

/// One setting with what each side holds, in full, and which one to keep.
class _ConflictRow extends StatelessWidget {
  const _ConflictRow({
    required this.name,
    required this.local,
    required this.remote,
    required this.useRemote,
    required this.onChanged,
  });
  final String name;
  final String local;
  final String remote;
  final bool useRemote;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget side(String label, String value, {required bool kept}) => Text(
      '$label：$value',
      style: theme.textTheme.bodySmall?.copyWith(
        color: kept ? theme.colorScheme.onSurface : null,
      ),
    );
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Gap.xs,
            children: [
              Text(name, style: const TextStyle(fontWeight: FontWeight.w700)),
              side('本机', local, kept: !useRemote),
              side('云端', remote, kept: useRemote),
            ],
          ),
        ),
        const SizedBox(width: Gap.lg),
        SizedBox(
          width: 160,
          child: MelonSegmentedControl<bool>(
            semanticLabel: name,
            options: const {false: '用本机', true: '用云端'},
            value: useRemote,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}
