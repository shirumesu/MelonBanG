import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../domain/catalog.dart';
import '../../domain/episode_release.dart';
import '../../features/discovery/schedule_week.dart';
import '../core/help_hint.dart';
import '../core/motion.dart';
import '../core/page_widgets.dart';
import '../core/subject_cover.dart';
import '../core/subject_posters.dart';
import '../core/theme.dart';
import 'release_labels.dart';
import 'schedule_week_panel.dart';

const _panelTitle = TextStyle(
  fontSize: FontSize.emphasis,
  fontWeight: FontWeight.w700,
);

const _tabular = [FontFeature.tabularFigures()];

/// What the chart shows: the week the page shows and its chart, and how to
/// step to the weeks either side; the page keeps it current while the full
/// chart is open.
class ChartView {
  const ChartView({
    required this.monday,
    required this.entries,
    required this.comparable,
    required this.waiting,
    required this.error,
    required this.updatedAt,
    required this.onRetry,
    required this.onPrevious,
    required this.onNext,
  });
  final String monday;
  final List<ChartEntry> entries;

  /// Whether the week before has heat, so moves can be shown.
  final bool comparable;

  /// Whether the chart is still to come: the week or its heat is loading,
  /// or the Melon API is still fetching its shows.
  final bool waiting;

  /// Why the heat could not load, while there is none to show.
  final String? error;

  /// When the Melon API last computed this week's heat; null for other
  /// weeks, whose heat no longer moves much.
  final DateTime? updatedAt;
  final VoidCallback onRetry;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
}

/// The week's top ten shows by heat, with 完整榜单 for all of them. Rows
/// glide to their new places as the heat updates.
class WeeklyChartPanel extends StatelessWidget {
  const WeeklyChartPanel({
    super.key,
    required this.view,
    required this.full,
    required this.onOpen,
  });
  final ChartView view;

  /// [view] as the page keeps it, for the full chart.
  final ValueListenable<ChartView> full;
  final ValueChanged<Subject> onOpen;

  static const _shown = 10;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final entries = view.entries;
    return MelonPanel(
      // The rows' own 7 below the last cover makes up the 18 above.
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 28,
            child: Row(
              children: [
                const Text('热度周榜', style: _panelTitle),
                const SizedBox(width: Gap.sm),
                Expanded(
                  child: Text(
                    _range(view.monday, short: true),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall?.copyWith(fontFeatures: _tabular),
                  ),
                ),
                if (view.updatedAt case final at?)
                  _Updated(at: at, style: text.bodySmall),
                if (entries.isNotEmpty)
                  // Its label lines up with the rows' right edge.
                  Transform.translate(
                    offset: const Offset(Gap.sm, 0),
                    child: TextButton(
                      style: compactTextButtonStyle,
                      onPressed: () => showMelonDialog<void>(
                        context: context,
                        builder: (_) =>
                            _ChartDialog(view: full, onOpen: onOpen),
                      ),
                      child: const Text('完整榜单'),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: Gap.xs),
          _placeholder(view, const _ChartRowsSkeleton(rows: _shown)) ??
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, entry) in entries.take(_shown).indexed)
                    MotionSlide(
                      key: ValueKey(entry.slot.subject.id),
                      index: i,
                      enter: true,
                      delay: i * 30,
                      child: _ChartRow(
                        entry: entry,
                        comparable: view.comparable,
                        onOpen: onOpen,
                      ),
                    ),
                ],
              ),
        ],
      ),
    );
  }
}

/// What a chart shows in place of its rows, or null when it has rows: grey
/// rows while it is still to come, why it failed, or why it is empty.
Widget? _placeholder(ChartView view, Widget skeleton) {
  if (view.entries.isNotEmpty) return null;
  if (view.error case final error?) {
    return EmptyState.compact(
      text: '暂时无法加载热度周榜',
      detail: error,
      action: view.onRetry,
    );
  }
  if (view.waiting) {
    return DelayedBusy(
      busy: true,
      builder: (context, shown) =>
          SkeletonGroup(label: '正在加载热度周榜', shown: shown, child: skeleton),
    );
  }
  return EmptyState.compact(text: _emptyText(view.monday));
}

/// When the heat was last computed, as 10:15 更新.
class _Updated extends StatelessWidget {
  const _Updated({required this.at, required this.style});
  final DateTime at;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: '热度每 15 分钟更新一次',
    child: MotionSwap(
      value: at,
      scale: 1,
      child: Text(
        '${shanghaiClock(at)} 更新',
        style: style?.copyWith(fontFeatures: _tabular),
      ),
    ),
  );
}

const _chartHelp =
    '热度按这一周 Bangumi 上的新增收藏（35%）、\n'
    '本集吐槽（35%）和在看人数（30%）计算，\n'
    '每项先按这周最高的一部折算；名次变化对比上一周。\n'
    '本周的热度每 15 分钟更新一次';

/// The week starting [monday], as 11/23 – 11/29 or 11月23日 – 11月29日.
String _range(String monday, {bool short = false}) {
  final start = DateTime.parse('${monday}T00:00:00Z');
  final end = start.add(const Duration(days: 6));
  return short
      ? '${start.month}/${start.day} – ${end.month}/${end.day}'
      : '${start.month}月${start.day}日 – ${end.month}月${end.day}日';
}

/// Why the chart of the week starting [monday] is empty.
String _emptyText(String monday) =>
    DateTime.now().isBefore(
      DateTime.parse('${monday}T00:00:00Z').subtract(const Duration(hours: 8)),
    )
    ? '这一周还没开始'
    : '这一周还没有热度数据';

/// How a show's rank moved since the week before, and its colour.
(String, Color) _move(BuildContext context, ChartEntry entry, bool comparable) {
  final scheme = Theme.of(context).colorScheme;
  return switch (entry.move) {
    final m? when m > 0 => ('↑$m', scheme.primary),
    final m? when m < 0 => ('↓${-m}', scheme.onSurfaceVariant),
    0 => ('–', scheme.onSurfaceVariant),
    _ => (comparable ? '新' : '', scheme.primary),
  };
}

/// A show's episode in the chart's week and, unless [comments] is false,
/// the comments its heat counted; or that it took the week off.
String _episodeLine(ChartEntry entry, {bool comments = true}) => [
  if (entry.slot.episode case final episode?)
    '第 ${episode.round()} 话'
  else if (entry.slot.breakUntil != null)
    '本周停播',
  if (comments && entry.heat.comments > 0) '${entry.heat.comments} 条吐槽',
].join('  ');

/// Every show of the week's chart in a table, a week at a time: rank,
/// move, the show and its episode, then heat and what it is made of, and
/// the score.
class _ChartDialog extends StatelessWidget {
  const _ChartDialog({required this.view, required this.onOpen});
  final ValueListenable<ChartView> view;
  final ValueChanged<Subject> onOpen;

  static const _rank = 32.0;
  static const _moveWidth = 40.0;
  static const _heat = 56.0;
  static const _number = 80.0;
  static const _score = 48.0;
  static const _gap = SizedBox(width: Gap.lg);

  @override
  Widget build(BuildContext context) => Dialog(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 880, maxHeight: 760),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.xl, 20, Gap.lg, Gap.md),
        child: ValueListenableBuilder(
          valueListenable: view,
          builder: (_, view, _) => _content(view),
        ),
      ),
    ),
  );

  Widget _content(ChartView view) {
    final entries = view.entries;
    final body =
        _placeholder(view, const _DialogRowsSkeleton()) ??
        ListView.builder(
          shrinkWrap: true,
          padding: const EdgeInsets.only(top: Gap.xs),
          itemCount: entries.length,
          // Rows keep their place in the glide when the heat reorders them.
          findChildIndexCallback: (key) {
            final index = entries.indexWhere(
              (entry) => key == ValueKey(entry.slot.subject.id),
            );
            return index < 0 ? null : index;
          },
          itemBuilder: (context, index) => MotionSlide(
            key: ValueKey(entries[index].slot.subject.id),
            index: index,
            enter: true,
            delay: math.min(index, 12) * 25,
            child: _ChartDialogRow(
              entry: entries[index],
              comparable: view.comparable,
              onOpen: onOpen,
            ),
          ),
        );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ChartDialogTitle(view),
        const SizedBox(height: Gap.md),
        const _ChartDialogColumns(),
        Flexible(
          child: Padding(
            padding: const EdgeInsets.only(right: Gap.sm),
            child: body,
          ),
        ),
      ],
    );
  }
}

class _ChartDialogTitle extends StatelessWidget {
  const _ChartDialogTitle(this.view);
  final ChartView view;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return Row(
      children: [
        const Text(
          '热度周榜',
          style: TextStyle(
            fontSize: FontSize.title,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(width: Gap.md),
        Text(
          _range(view.monday),
          style: TextStyle(
            fontSize: FontSize.body,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontFeatures: _tabular,
          ),
        ),
        if (view.updatedAt case final at?) ...[
          const SizedBox(width: Gap.md),
          _Updated(at: at, style: small),
        ],
        const SizedBox(width: Gap.xs),
        const HelpHint(message: _chartHelp),
        const Spacer(),
        WeekStepper(onPrevious: view.onPrevious, onNext: view.onNext),
        const SizedBox(width: Gap.sm),
        IconButton(
          tooltip: '关闭',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close),
        ),
      ],
    );
  }
}

/// The names over the full chart's columns.
class _ChartDialogColumns extends StatelessWidget {
  const _ChartDialogColumns();

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    Widget head(String label, double width) => SizedBox(
      width: width,
      child: Text(label, textAlign: TextAlign.end, style: small),
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(Gap.sm, 0, Gap.sm, Gap.sm),
      margin: const EdgeInsets.only(right: Gap.sm),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: _ChartDialog._rank,
            child: Text('名次', style: small),
          ),
          _ChartDialog._gap,
          SizedBox(
            width: _ChartDialog._moveWidth,
            child: Text('变化', style: small),
          ),
          _ChartDialog._gap,
          Expanded(child: Text('番剧', style: small)),
          head('热度', _ChartDialog._heat),
          _ChartDialog._gap,
          head('新增收藏', _ChartDialog._number),
          head('本集吐槽', _ChartDialog._number),
          head('在看', _ChartDialog._number),
          _ChartDialog._gap,
          head('评分', _ChartDialog._score),
        ],
      ),
    );
  }
}

class _ChartDialogRow extends StatelessWidget {
  const _ChartDialogRow({
    required this.entry,
    required this.comparable,
    required this.onOpen,
  });
  final ChartEntry entry;
  final bool comparable;
  final ValueChanged<Subject> onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final item = entry.slot.subject;
    final heat = entry.heat;
    final score = item.score;
    return InkWell(
      borderRadius: controlBorderRadius,
      onTap: () {
        Navigator.pop(context);
        onOpen(item);
      },
      child: Padding(
        padding: const EdgeInsets.all(Gap.sm),
        child: Row(
          children: [
            SizedBox(
              width: _ChartDialog._rank,
              child: Text(
                '${entry.rank}',
                style: TextStyle(
                  fontSize: FontSize.title,
                  fontWeight: FontWeight.w700,
                  fontFeatures: _tabular,
                  color: entry.rank <= 3
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
            _ChartDialog._gap,
            _ChartDialogMove(entry: entry, comparable: comparable),
            _ChartDialog._gap,
            SizedBox(
              width: 30,
              height: 42,
              child: CoverFrame(
                radius: tightBorderRadius,
                child: SubjectCover(
                  url: item.coverUrl,
                  title: item.title,
                  id: item.id,
                ),
              ),
            ),
            const SizedBox(width: Gap.md),
            Expanded(child: _ChartDialogShow(entry)),
            _ChartHeat(heat.heat),
            _ChartDialog._gap,
            _ChartCount(heat.gain, quiet: false),
            _ChartCount(heat.comments, quiet: false),
            _ChartCount(heat.watching),
            _ChartDialog._gap,
            _ChartCell(
              _ChartDialog._score,
              Text(
                score == null || score <= 0 ? '—' : scoreLabel(score),
                style: _chartNumber(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// How a show's rank moved, switching as it changes.
class _ChartDialogMove extends StatelessWidget {
  const _ChartDialogMove({required this.entry, required this.comparable});
  final ChartEntry entry;
  final bool comparable;

  @override
  Widget build(BuildContext context) {
    final (move, moveColor) = _move(context, entry, comparable);
    return SizedBox(
      width: _ChartDialog._moveWidth,
      child: MotionSwap(
        value: move,
        alignment: Alignment.centerLeft,
        child: Text(
          move,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: moveColor, fontFeatures: _tabular),
        ),
      ),
    );
  }
}

/// A show's heat, gliding to its new value as it updates.
class _ChartHeat extends StatelessWidget {
  const _ChartHeat(this.heat);
  final double heat;

  @override
  Widget build(BuildContext context) => _ChartCell(
    _ChartDialog._heat,
    MotionValue(
      value: heat,
      builder: (context, value) => Text(
        '${value.round()}',
        style: _chartNumber(context, quiet: false, weight: FontWeight.w700),
      ),
    ),
  );
}

/// A show's title and episode in the full chart.
class _ChartDialogShow extends StatelessWidget {
  const _ChartDialogShow(this.entry);
  final ChartEntry entry;

  @override
  Widget build(BuildContext context) {
    final episode = _episodeLine(entry, comments: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          entry.slot.subject.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: FontSize.body,
            fontWeight: FontWeight.w700,
          ),
        ),
        if (episode.isNotEmpty)
          Text(episode, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }
}

TextStyle _chartNumber(
  BuildContext context, {
  bool quiet = true,
  FontWeight? weight,
}) => TextStyle(
  fontSize: FontSize.body,
  fontWeight: weight,
  color: quiet ? Theme.of(context).colorScheme.onSurfaceVariant : null,
  fontFeatures: _tabular,
);

/// A number in the full chart, right-aligned in its column.
class _ChartCell extends StatelessWidget {
  const _ChartCell(this.width, this.child);
  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: Align(alignment: Alignment.centerRight, child: child),
  );
}

/// A count in the full chart; it ticks to its new value as the heat
/// updates.
class _ChartCount extends StatelessWidget {
  const _ChartCount(this.value, {this.quiet = true});
  final int? value;
  final bool quiet;

  @override
  Widget build(BuildContext context) => _ChartCell(
    _ChartDialog._number,
    switch (value) {
      null => Text('—', style: _chartNumber(context, quiet: quiet)),
      final value => MotionCount(
        value: value,
        builder: (context, value) =>
            Text(thousands(value), style: _chartNumber(context, quiet: quiet)),
      ),
    },
  );
}

class _ChartRow extends StatelessWidget {
  const _ChartRow({
    required this.entry,
    required this.comparable,
    required this.onOpen,
  });
  final ChartEntry entry;
  final bool comparable;
  final ValueChanged<Subject> onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall;
    final item = entry.slot.subject;
    final (move, moveColor) = _move(context, entry, comparable);
    return _SideRow(
      onTap: () => onOpen(item),
      leading: SizedBox(
        width: 22,
        child: Text(
          '${entry.rank}',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: FontSize.emphasis,
            fontWeight: FontWeight.w700,
            fontFeatures: _tabular,
            color: entry.rank <= 3 ? scheme.primary : scheme.onSurfaceVariant,
          ),
        ),
      ),
      item: item,
      detail: _episodeLine(entry),
      trailing: SizedBox(
        width: 32,
        child: MotionSwap(
          value: move,
          alignment: Alignment.centerRight,
          child: Text(
            move,
            textAlign: TextAlign.end,
            style: small?.copyWith(color: moveColor, fontFeatures: _tabular),
          ),
        ),
      ),
    );
  }
}

/// [_ChartRow]s in grey while the chart is still to come.
class _ChartRowsSkeleton extends StatelessWidget {
  const _ChartRowsSkeleton({required this.rows});
  final int rows;

  static const _shares = [.8, .6, .9, .5, .7];

  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (var i = 0; i < rows; i++)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Row(
            children: [
              const SizedBox(
                width: 22,
                child: Center(child: SkeletonBlock(width: 12, height: 14)),
              ),
              const SizedBox(width: Gap.md),
              const SkeletonBlock(width: 34, height: 48),
              const SizedBox(width: Gap.md),
              Expanded(child: _SkeletonLines(share: _shares[i % 5])),
            ],
          ),
        ),
    ],
  );
}

/// The full chart's rows in grey while it is still to come.
class _DialogRowsSkeleton extends StatelessWidget {
  const _DialogRowsSkeleton();

  static const _shares = [.55, .4, .7, .35, .6, .45, .5, .65];

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: Gap.xs),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final share in _shares)
          Padding(
            padding: const EdgeInsets.all(Gap.sm),
            child: Row(
              children: [
                const SizedBox(
                  width: _ChartDialog._rank,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: SkeletonBlock(width: 16, height: 18),
                  ),
                ),
                const SizedBox(width: _ChartDialog._moveWidth + 2 * Gap.lg),
                const SkeletonBlock(
                  width: 30,
                  height: 42,
                  radius: tightBorderRadius,
                ),
                const SizedBox(width: Gap.md),
                Expanded(child: _SkeletonLines(share: share)),
                const _SkeletonNumber(width: _ChartDialog._heat),
                const SizedBox(width: Gap.lg),
                for (var i = 0; i < 3; i++)
                  const _SkeletonNumber(width: _ChartDialog._number),
                const SizedBox(width: Gap.lg + _ChartDialog._score),
              ],
            ),
          ),
      ],
    ),
  );
}

/// A table cell's number in grey, at its right edge.
class _SkeletonNumber extends StatelessWidget {
  const _SkeletonNumber({required this.width});
  final double width;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: const Align(
      alignment: Alignment.centerRight,
      child: SkeletonBlock(width: 28, height: 12),
    ),
  );
}

/// A show's title over its detail, in grey, the title [share] of the width.
class _SkeletonLines extends StatelessWidget {
  const _SkeletonLines({required this.share});
  final double share;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      FractionallySizedBox(
        widthFactor: share,
        child: const SkeletonBlock(height: 12),
      ),
      const SizedBox(height: Gap.sm),
      const SkeletonBlock(width: 72, height: 10),
    ],
  );
}

/// The week's final episodes, each with its day and time.
class WeekFinalesPanel extends StatelessWidget {
  const WeekFinalesPanel({
    super.key,
    required this.finales,
    required this.onOpen,
  });
  final List<ScheduleSlot> finales;
  final ValueChanged<Subject> onOpen;

  @override
  Widget build(BuildContext context) => MelonPanel(
    padding: const EdgeInsets.fromLTRB(20, 18, 20, Gap.md),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('本周最终话', style: _panelTitle),
        const SizedBox(height: Gap.sm),
        for (final slot in finales)
          _SideRow(
            onTap: () => onOpen(slot.subject),
            item: slot.subject,
            detail: [
              if (slot.subject.airingAt case final at?)
                '${weekdayLabels[shanghaiDay(at).weekday - 1]} ${shanghaiClock(at)}',
              if (slot.episode case final episode?) '第 ${episode.round()} 话',
            ].join('  '),
          ),
      ],
    ),
  );
}

/// A show in a side panel: [leading], its cover and title over [detail],
/// then [trailing].
class _SideRow extends StatelessWidget {
  const _SideRow({
    required this.onTap,
    required this.item,
    required this.detail,
    this.leading,
    this.trailing,
  });
  final VoidCallback onTap;
  final Subject item;
  final String detail;
  final Widget? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: controlBorderRadius,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: Gap.md)],
          SizedBox(
            width: 34,
            height: 48,
            child: CoverFrame(
              radius: badgeBorderRadius,
              child: SubjectCover(
                url: item.coverUrl,
                title: item.title,
                id: item.id,
              ),
            ),
          ),
          const SizedBox(width: Gap.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: FontSize.body,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    ),
  );
}
