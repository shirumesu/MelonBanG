import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/app_log.dart';
import '../../core/file_manager.dart';
import '../../core/notices.dart';
import '../../features/update/app_update.dart';
import '../core/action_feedback.dart';
import '../core/copy_button.dart';
import '../core/dialogs.dart';
import '../core/motion.dart';
import '../core/notice_cards.dart';
import '../core/page_widgets.dart';
import '../core/scroll_edge_fade.dart';
import '../core/selection_controls.dart';
import '../core/text_blocks.dart';
import '../core/theme.dart';
import '../core/tone.dart';

/// Shows what went wrong lately, the latest first, each with the technical
/// side the rest of the interface leaves out.
void showAppLog(BuildContext context) => unawaited(
  showMelonDialog<void>(
    context: context,
    builder: (context) => const Dialog(
      child: SizedBox(width: 660, height: 600, child: AppLogView()),
    ),
  ),
);

class AppLogView extends StatefulWidget {
  const AppLogView({super.key});

  @override
  State<AppLogView> createState() => _AppLogViewState();
}

class _AppLogViewState extends State<AppLogView> {
  final Future<List<LogEntry>> _entries = Future(appLog.read);

  /// The one level listed, null for all.
  LogLevel? _level;

  /// The entries whose detail shows.
  final _open = <LogEntry>{};

  Future<void> _showFolder(String folder) async {
    final notices = NoticesScope.of(context);
    try {
      await showInFileManager(folder);
    } on Object catch (error) {
      showMessage(
        notices,
        '打开失败：${appLog.failed('打开日志文件夹', error)}',
        tone: NoticeTone.failed,
      );
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      DialogHeader(
        '软件日志',
        actions: [
          if (appLog.folder case final folder?)
            TextButton.icon(
              onPressed: () => unawaited(_showFolder(folder)),
              icon: const Icon(
                Icons.folder_open_outlined,
                size: IconSize.control,
              ),
              label: Text(showInFileManagerLabel),
            ),
        ],
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(dialogInset, 0, dialogInset, Gap.sm),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '反馈问题时附上相关的几条，更容易找到原因；登录信息不会写进日志',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            const SizedBox(width: Gap.lg),
            MelonChoiceMenu<LogLevel?>(
              tooltip: '按等级筛选',
              options: {
                null: '全部等级',
                for (final level in LogLevel.values.reversed)
                  level: level.label,
              },
              value: _level,
              onSelected: (level) => setState(() => _level = level),
            ),
          ],
        ),
      ),
      if (appLog.issue case final issue?)
        Padding(
          padding: const EdgeInsets.fromLTRB(
            dialogInset,
            0,
            dialogInset,
            Gap.sm,
          ),
          child: InlineIssue('日志没能写入文件，退出后不会保留：$issue'),
        ),
      Expanded(
        child: FutureBuilder(
          future: _entries,
          builder: (context, snapshot) => switch (snapshot) {
            AsyncSnapshot(:final error?) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: dialogInset),
              child: Align(
                alignment: Alignment.topLeft,
                child: InlineIssue('读取失败：${appLog.failed('读取软件日志', error)}'),
              ),
            ),
            AsyncSnapshot(:final data?) => _list(data),
            _ => const SizedBox.shrink(),
          },
        ),
      ),
    ],
  );

  Widget _list(List<LogEntry> all) {
    final entries = [
      for (final entry in all)
        if (_level == null || entry.level == _level) entry,
    ];
    if (entries.isEmpty) {
      return EmptyState.compact(
        text: _level == null ? '还没有记录' : '没有「${_level!.label}」等级的记录',
      );
    }
    return ScrollEdgeFade(
      child: ListView.builder(
        // Another level starts from its latest entry.
        key: ValueKey(_level),
        padding: const EdgeInsets.fromLTRB(Gap.sm, 0, Gap.sm, dialogInset),
        itemCount: entries.length,
        itemBuilder: (context, index) {
          final entry = entries[index];
          final row = _EntryRow(
            entry,
            open: _open.contains(entry),
            onTap: entry.detail.isEmpty
                ? null
                : () => setState(() {
                    if (!_open.remove(entry)) _open.add(entry);
                  }),
          );
          final day = _day(entry.time);
          if (index > 0 && _day(entries[index - 1].time) == day) return row;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  _inset,
                  Gap.md,
                  _inset,
                  Gap.xs,
                ),
                child: Text(day, style: TextRole.bodyStrong),
              ),
              row,
            ],
          );
        },
      ),
    );
  }

  static String _day(DateTime time) =>
      '${time.year} 年 ${time.month} 月 ${time.day} 日';
}

/// From a row's edge to its content, which lines up with the header's title.
const double _inset = dialogInset - Gap.sm;

/// One entry: when, how much it matters and what happened, with its detail
/// under it when [open].
class _EntryRow extends StatelessWidget {
  const _EntryRow(this.entry, {required this.open, required this.onTap});
  final LogEntry entry;
  final bool open;

  /// Null when there is no more to show.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final tone = switch (entry.level) {
      LogLevel.info => NoticeTone.info,
      LogLevel.warning => NoticeTone.warning,
      LogLevel.error => NoticeTone.failed,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: onTap,
          borderRadius: controlBorderRadius,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: _inset,
              vertical: Gap.sm,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  '${entry.time}'.substring(11, 19),
                  style: text.bodySmall?.copyWith(fontFeatures: tabularFigures),
                ),
                const SizedBox(width: Gap.sm),
                // Without a baseline it starts at the top; this centres it
                // on the first line.
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    toneIcon(tone),
                    size: IconSize.small,
                    color: toneColor(context, tone),
                    semanticLabel: entry.level.label,
                  ),
                ),
                const SizedBox(width: Gap.sm),
                Expanded(child: Text(entry.text, style: text.bodyMedium)),
                if (onTap != null) ...[
                  const SizedBox(width: Gap.sm),
                  AnimatedRotation(
                    turns: open ? .25 : 0,
                    duration: motionDuration(context, 200),
                    curve: MotionCurves.standard,
                    child: const Icon(
                      Icons.chevron_right,
                      size: IconSize.control,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        MotionReveal(
          visible: open,
          childBuilder: (context) => _EntryDetail(entry),
        ),
      ],
    );
  }
}

class _EntryDetail extends StatelessWidget {
  const _EntryDetail(this.entry);
  final LogEntry entry;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(_inset, 0, _inset, Gap.sm),
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        borderRadius: controlBorderRadius,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(Gap.md),
              child: SelectableText(
                entry.detail,
                style: Theme.of(context).textTheme.bodySmall?.merge(monospace),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(Gap.xs),
            child: CopyButton(
              text: () => '${AppUpdate.description}\n$entry',
              style: compactTextButtonStyle,
            ),
          ),
        ],
      ),
    ),
  );
}
