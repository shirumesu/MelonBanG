import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/notices.dart';
import '../../features/appearance/appearance.dart';
import '../../features/cleanup/cleanup.dart';
import '../core/action_feedback.dart';
import '../core/byte_units.dart';
import '../core/dialogs.dart';
import '../core/motion.dart';
import '../core/scroll_edge_fade.dart';
import '../core/selection_controls.dart';
import '../core/theme.dart';

/// Lets the user pick what to clean and how old it has to be; completes when
/// the window closes. [cleanup] ends with it. [onRelaunch] starts the app
/// again after what needs that.
Future<void> showCleanup(
  BuildContext context, {
  required Cleanup cleanup,
  required VoidCallback onRelaunch,
}) => showMelonDialog<void>(
  context: context,
  builder: (context) => Dialog(
    child: SizedBox(
      width: 560,
      height: 660,
      child: _CleanupView(cleanup: cleanup, onRelaunch: onRelaunch),
    ),
  ),
);

class _CleanupView extends StatefulWidget {
  const _CleanupView({required this.cleanup, required this.onRelaunch});
  final Cleanup cleanup;
  final VoidCallback onRelaunch;

  @override
  State<_CleanupView> createState() => _CleanupViewState();
}

class _CleanupViewState extends State<_CleanupView> {
  Cleanup get cleanup => widget.cleanup;

  @override
  void initState() {
    super.initState();
    unawaited(cleanup.measure());
  }

  @override
  void dispose() {
    cleanup.dispose();
    super.dispose();
  }

  /// Goes on when the window closes meanwhile.
  Future<void> _run() async {
    final relaunch = widget.onRelaunch;
    if (await cleanup.run()) relaunch();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: cleanup,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const DialogHeader('清理缓存和数据'),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            dialogInset,
            Gap.xs,
            dialogInset,
            Gap.sm,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MelonSegmentedControl<CleanupRange>(
                semanticLabel: '清理范围',
                options: {
                  for (final range in CleanupRange.values) range: range.label,
                },
                value: cleanup.range,
                onChanged: cleanup.running
                    ? null
                    : (range) => unawaited(cleanup.select(range)),
              ),
              MotionReveal(
                visible: cleanup.range != CleanupRange.all,
                child: Padding(
                  padding: const EdgeInsets.only(top: Gap.sm),
                  child: Text(
                    '视频按加入缓存的时间算，其他按最后一次用到或改动的时间算',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ScrollEdgeFade(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(Gap.sm, 0, Gap.sm, Gap.md),
              children: [
                const _Heading('缓存', '清掉后用到时会重新获取'),
                for (final item in cleanup.items)
                  if (item.cache) _ItemRow(cleanup, item),
                const _Heading('数据', '你自己的内容，清掉前先看清影响'),
                for (final item in cleanup.items)
                  if (!item.cache) _ItemRow(cleanup, item),
              ],
            ),
          ),
        ),
        const Divider(),
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: dialogInset,
            vertical: Gap.md,
          ),
          child: _Footer(cleanup, onRun: () => unawaited(_run())),
        ),
      ],
    ),
  );
}

/// From a row's edge to its content, which lines up with the window's title.
const double _inset = dialogInset - Gap.sm;

class _Heading extends StatelessWidget {
  const _Heading(this.title, this.note);
  final String title;
  final String note;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(_inset, Gap.md, _inset, Gap.xs),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(title, style: TextRole.bodyStrong),
        const SizedBox(width: Gap.sm),
        Expanded(
          child: Text(note, style: Theme.of(context).textTheme.bodySmall),
        ),
      ],
    ),
  );
}

/// What can be cleaned: its check, its name and what it holds, and under it
/// what picking it costs.
class _ItemRow extends StatelessWidget {
  const _ItemRow(this.cleanup, this.item);
  final Cleanup cleanup;
  final CleanupItem item;

  @override
  Widget build(BuildContext context) {
    final holds = cleanup.holds(item);
    final on = holds && cleanup.picked.contains(item);
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MergeSemantics(
          child: Semantics(
            checked: on,
            enabled: holds && !cleanup.running,
            child: InkWell(
              borderRadius: controlBorderRadius,
              onTap: holds && !cleanup.running
                  ? () => cleanup.toggle(item)
                  : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: _inset,
                  vertical: Gap.sm,
                ),
                child: AnimatedOpacity(
                  opacity: holds ? 1 : Dim.disabled,
                  duration: motionDuration(context, 160),
                  child: Row(
                    children: [
                      FilterCheck(on),
                      const SizedBox(width: Gap.md),
                      Text(item.label, style: text.bodyMedium),
                      const SizedBox(width: Gap.lg),
                      Expanded(
                        child: Text(
                          _amount(context),
                          textAlign: TextAlign.end,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodySmall?.copyWith(
                            fontFeatures: tabularFigures,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        MotionReveal(
          visible: on && _cost != null,
          childBuilder: (context) =>
              _note(InlineIssue(_cost!, tone: NoticeTone.warning)),
        ),
        MotionReveal(
          visible: cleanup.issues[item] != null,
          childBuilder: (context) => _note(InlineIssue(cleanup.issues[item]!)),
        ),
      ],
    );
  }

  /// Under the name, past the check.
  Widget _note(Widget child) => Padding(
    padding: const EdgeInsets.fromLTRB(_inset + 16 + Gap.md, 0, _inset, Gap.sm),
    child: child,
  );

  /// What cleaning it costs, which tells that all of it goes where that is
  /// so; null for a cache cleaned as the range says.
  String? get _cost =>
      item.risk?.call() ??
      (item.dated || cleanup.range == CleanupRange.all ? null : '不分时间，会全部清理');

  String _amount(BuildContext context) {
    final usage = cleanup.usages[item];
    if (usage == null) return cleanup.issues[item] == null ? '正在统计…' : '';
    final units = ByteUnitsScope.of(context);
    String describe(CleanupUsage usage) =>
        [?usage.note, if (usage.bytes > 0) units.format(usage.bytes)].join('，');
    final within = describe(usage.within);
    final all = describe(usage.all);
    if (all.isEmpty) return '没有';
    if (within == all) return all;
    final (:bytes, :note) = usage.all;
    return '${within.isEmpty ? '没有' : within}'
        '，共 ${bytes > 0 ? units.format(bytes) : note}';
  }
}

/// What cleaning frees or has freed, and the button that starts it.
class _Footer extends StatelessWidget {
  const _Footer(this.cleanup, {required this.onRun});
  final Cleanup cleanup;
  final VoidCallback onRun;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Semantics(
          liveRegion: true,
          child: Text(
            _status(ByteUnitsScope.of(context)),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ),
      const SizedBox(width: Gap.lg),
      DelayedBusy(
        busy: cleanup.running,
        builder: (context, spinning) => FilledButton(
          style: cleanup.destructive
              ? destructiveButtonStyle(Theme.of(context).colorScheme)
              : null,
          onPressed: cleanup.running || cleanup.idle ? null : onRun,
          child: SteadyLabel(
            labels: const ['清理', '清理中'],
            current: spinning ? '清理中' : '清理',
          ),
        ),
      ),
    ],
  );

  String _status(ByteUnits units) {
    if (cleanup.running) return '';
    if (cleanup.freed case final freed?) {
      final failed = cleanup.issues.length;
      return [
        if (failed > 0) '$failed 项没能清理' else '已清理',
        if (cleanup.unfreed case final issue?)
          '空间没能全部腾出：$issue'
        else if (freed > 0)
          '腾出 ${units.format(freed)}',
      ].join('，');
    }
    if (cleanup.usages.isEmpty) return '';
    if (cleanup.idle) return '勾选要清理的内容';
    return cleanup.bytes == 0 ? '' : '将腾出 ${units.format(cleanup.bytes)}';
  }
}
