import 'package:material_ui/material_ui.dart';

import '../../core/notices.dart';
import '../../domain/play_candidate.dart';
import '../../domain/resource_title.dart';
import '../../domain/sources.dart';
import '../../domain/transfer.dart';
import '../core/action_feedback.dart';
import '../core/byte_units.dart';
import '../core/cut_text.dart';
import '../core/external_link.dart';
import '../core/motion.dart';
import '../core/press.dart';
import '../core/progress_line.dart';
import '../core/selection_controls.dart';
import '../core/theme.dart';
import '../core/tone.dart';
import '../downloads/download_labels.dart';
import 'resource_labels.dart';

/// Width of the download and play columns; rows and the table header share
/// them.
double _downloadWidth({required bool labelled}) => labelled ? 84 : 36;
double _playWidth({required bool labelled}) => labelled ? 76 : 36;
const double _actionGap = Gap.sm;

/// Before a row's title; what stands under the title starts there too.
const double _chevronWidth = IconSize.small + Gap.xxs;

/// Left of what an expanded row holds. Its own rows add [Gap.sm] for their
/// highlight, which puts their text under the title.
const double resourceDetailInset = Gap.lg + _chevronWidth - Gap.sm;

/// A compact action of a result row: an icon, and a label when wide.
class _ResourceAction extends StatelessWidget {
  const _ResourceAction({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.width,
    required this.background,
    required this.foreground,
    this.onTap,
  });
  final Widget icon;
  final String? label;
  final String tooltip;
  final double width;
  final Color background;
  final Color foreground;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: PressScale(enabled: onTap != null, child: _face(context)),
  );

  Widget _face(BuildContext context) => AnimatedContainer(
    duration: motionDuration(context, 150),
    decoration: BoxDecoration(
      color: background,
      borderRadius: controlBorderRadius,
    ),
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: controlBorderRadius,
        onTap: onTap,
        child: SizedBox(
          width: width,
          height: 34,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox.square(
                dimension: 18,
                // A progress ring updates in place; a new state's symbol
                // replaces the old one.
                child: MotionSwap(
                  value: switch (icon) {
                    Icon(icon: final symbol) => symbol,
                    _ => icon.runtimeType,
                  },
                  child: icon,
                ),
              ),
              if (label != null) ...[
                const SizedBox(width: Gap.xs),
                Text(
                  label!,
                  style: TextStyle(
                    fontSize: FontSize.small,
                    color: foreground,
                    fontFeatures: tabularFigures,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

/// Downloads a torrent or online entry into the cache; one in the download
/// list follows its task.
class ResourceDownloadButton extends StatelessWidget {
  const ResourceDownloadButton({
    super.key,
    required this.onPressed,
    this.adding = false,
    this.failed = false,
    this.task,
    this.showLabel = false,
  });
  final VoidCallback onPressed;
  final bool adding;
  final bool failed;
  final bool showLabel;

  /// The task saving the result, while one exists.
  final DownloadTask? task;

  @override
  Widget build(BuildContext context) =>
      DelayedBusy(busy: adding, builder: _build);

  Widget _build(BuildContext context, bool spinning) {
    final scheme = Theme.of(context).colorScheme;
    final task = this.task;
    final foreground = failed
        ? toneColor(context, NoticeTone.failed)
        : task != null
        ? scheme.primary
        : scheme.onSurface;
    final percent = task == null ? 0 : (task.progress * 100).floor();
    final (Widget icon, String label, String tooltip) = switch (task) {
      _ when spinning => (
        Padding(
          padding: const EdgeInsets.all(Gap.xxs),
          child: BusyIndicator(size: 14, color: foreground),
        ),
        '加入中',
        '正在加入缓存',
      ),
      DownloadTask(complete: true) => (
        Icon(
          Icons.download_done_rounded,
          size: IconSize.control,
          color: foreground,
        ),
        '已下载',
        '已下载到本机，可在缓存页查看',
      ),
      final DownloadTask task => (
        Padding(
          padding: const EdgeInsets.all(Gap.xxs),
          child: MotionValue(
            value: task.progress,
            // The share downloaded, which the busy ring does not show.
            // ignore: use-design-system-item
            builder: (context, value) => CircularProgressIndicator(
              strokeWidth: 2,
              value: value,
              color: foreground,
              backgroundColor: foreground.withValues(alpha: .2),
            ),
          ),
        ),
        '$percent%',
        '${downloadStatus(task)} $percent%，可在缓存页查看',
      ),
      null when failed => (
        Icon(Icons.refresh_rounded, size: IconSize.control, color: foreground),
        '重试',
        '添加失败',
      ),
      null => (
        Icon(Icons.download_rounded, size: IconSize.control, color: foreground),
        '下载',
        '下载到本机',
      ),
    };
    return Semantics(
      liveRegion: adding || task != null,
      child: _ResourceAction(
        icon: icon,
        label: showLabel ? label : null,
        tooltip: tooltip,
        width: _downloadWidth(labelled: showLabel),
        background: scheme.surfaceContainerHigh,
        foreground: foreground,
        onTap: adding || spinning || task != null ? null : onPressed,
      ),
    );
  }
}

/// Plays a result as its chapter; a torrent is added to the cache first.
class ResourcePlayButton extends StatelessWidget {
  const ResourcePlayButton({
    super.key,
    required this.onPressed,
    required this.instant,
    this.playing = false,
    this.showLabel = false,
  });
  final VoidCallback? onPressed;
  final bool instant;
  final bool playing;
  final bool showLabel;

  @override
  Widget build(BuildContext context) =>
      DelayedBusy(busy: playing, builder: _build);

  Widget _build(BuildContext context, bool spinning) {
    final scheme = Theme.of(context).colorScheme;
    return _ResourceAction(
      icon: spinning
          ? Padding(
              padding: const EdgeInsets.all(Gap.xxs),
              child: BusyIndicator(size: 14, color: scheme.onPrimaryContainer),
            )
          : Icon(
              Icons.play_arrow_rounded,
              size: IconSize.control,
              color: scheme.onPrimaryContainer,
            ),
      label: showLabel ? (spinning ? '打开中' : '观看') : null,
      tooltip: instant || playing ? '观看' : '观看，同时下载到本机',
      width: _playWidth(labelled: showLabel),
      background: scheme.primaryContainer,
      foreground: scheme.onPrimaryContainer,
      onTap: onPressed,
    );
  }
}

/// Downloads a chosen range of a series' episodes.
class ResourceBatchButton extends StatelessWidget {
  const ResourceBatchButton({
    super.key,
    required this.onPressed,
    this.added = false,
    this.loading = false,
    this.showLabel = false,
  });

  /// Null when none of the episodes belongs to the subject.
  final VoidCallback? onPressed;

  /// Every episode is in the download list; [loading] reads the entries
  /// first.
  final bool added;
  final bool loading;
  final bool showLabel;

  @override
  Widget build(BuildContext context) =>
      DelayedBusy(busy: loading, builder: _build);

  Widget _build(BuildContext context, bool spinning) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = onPressed == null
        ? scheme.onSurface.withValues(alpha: Dim.disabled)
        : added
        ? scheme.primary
        : scheme.onSurface;
    return _ResourceAction(
      icon: spinning
          ? Padding(
              padding: const EdgeInsets.all(Gap.xxs),
              child: BusyIndicator(size: 14, color: foreground),
            )
          : Icon(
              added ? Icons.download_done_rounded : Icons.download_rounded,
              size: IconSize.control,
              color: foreground,
            ),
      label: showLabel ? (added ? '已添加' : '批量下载') : null,
      tooltip: loading
          ? '正在读取集数'
          : onPressed == null
          ? '没有对应本作的剧集'
          : added
          ? '已全部加入缓存'
          : '选择集数批量下载',
      width: resourceActionsWidth(wide: showLabel),
      background: scheme.surfaceContainerHigh,
      foreground: foreground,
      onTap: loading || spinning ? null : onPressed,
    );
  }
}

/// A running search's progress. Sites are waited on under a progress bar
/// until [settled]; then the sites still loading, and the PikPak and release
/// group lookups that only add to what shows, are a quiet line.
class ResourceSearchStatus extends StatelessWidget {
  const ResourceSearchStatus({
    super.key,
    required this.providers,
    required this.settled,
    this.cloud,
  });
  final List<SourceProgress> providers;
  final SourceProgress? cloud;

  /// Whether results show and the search has run past its patience, so a
  /// slow site no longer holds the page.
  final bool settled;

  @override
  Widget build(BuildContext context) {
    final pending = [
      for (final provider in providers)
        if (provider.status == SearchStatus.loading) provider.sourceName,
    ];
    // No site has reported yet while the subject's episodes load.
    final starting = providers.isEmpty;
    final waiting = starting || (pending.isNotEmpty && !settled);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (waiting)
          const ProgressLine(height: 2)
        else
          const SizedBox(height: Gap.xxs),
        const SizedBox(height: Gap.sm),
        Text(
          starting
              ? '正在准备搜索'
              : waiting
              ? '正在搜索 ${providers.length - pending.length}/${providers.length} 个资源站'
              : pending.isNotEmpty
              ? '${pending.take(3).join('、')}'
                    '${pending.length > 3 ? ' 等 ${pending.length} 个资源站' : ''}'
                    '响应较慢，找到的资源会自动加入'
              // PikPak stays loading until the sites' group pages finish too.
              : cloud?.status == SearchStatus.loading &&
                    cloud!.completed < cloud!.total
              ? '正在查询 PikPak ${cloud!.completed}/${cloud!.total}'
              : '正在补充字幕组信息',
          style: theme.textTheme.bodySmall?.copyWith(
            color: waiting ? null : theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

// Shared by the resource table header and its rows.
const resourceTableWidth = 760.0;
const resourceGroupColumnWidth = 120.0;
const resourceSizeColumnWidth = 76.0;
const resourceDateColumnWidth = 84.0;

double resourceActionsWidth({required bool wide}) =>
    _downloadWidth(labelled: wide) + _actionGap + _playWidth(labelled: wide);

class ResourceResultRow extends StatelessWidget {
  const ResourceResultRow({
    super.key,
    required this.candidate,
    required this.info,
    required this.expanded,
    required this.onExpand,
    this.notes = const [],
    this.warnings = const [],
    this.recommended = false,
    this.download,
    this.onPlay,
    this.playing = false,
    this.error,
  });
  final PlayCandidate candidate;
  final ResourceTitleInfo info;
  final bool expanded;
  final bool recommended;
  final bool playing;
  final VoidCallback onExpand;

  /// Annotations beside the title's own, such as 上次选择.
  final List<String> notes;

  /// Annotations that need attention, such as match certainty or health.
  final List<String> warnings;

  /// The download button, given whether the row is wide.
  final Widget Function(bool wide)? download;

  /// Null when the row cannot be played from here.
  final VoidCallback? onPlay;
  final String? error;

  /// The group, size and date columns.
  (String, String, String) _columns(BuildContext context) {
    final units = ByteUnitsScope.of(context);
    final groups = resourceGroupLabel(info);
    return switch (candidate.target) {
      ReleaseTarget(candidate: ReleaseCandidate(:final release)) => (
        groups,
        resourceSizeLabel(release, units),
        resourceDateLabel(release),
      ),
      DownloadTarget(:final task) => (
        groups,
        resourceBytesLabel(task.totalBytes, units),
        '—',
      ),
      OnlineTarget() => (candidate.line, '—', '—'),
    };
  }

  String get _kind => switch (candidate.target) {
    DownloadTarget() =>
      candidate.kind == PlayKind.local
          ? '本地'
          : '${candidate.providerLabel} 缓存中',
    OnlineTarget() => '在线',
    ReleaseTarget() => candidate.kind.label,
  };

  Widget _actions(bool wide) => Row(
    children: [
      SizedBox(
        width: _downloadWidth(labelled: wide),
        child: download?.call(wide),
      ),
      const SizedBox(width: _actionGap),
      SizedBox(
        width: _playWidth(labelled: wide),
        child: playing || onPlay != null
            ? ResourcePlayButton(
                onPressed: onPlay,
                instant: candidate.instant,
                playing: playing,
                showLabel: wide,
              )
            : null,
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final (group, size, date) = _columns(context);
    final detailUrl = switch (candidate.target) {
      ReleaseTarget(candidate: ReleaseCandidate(:final release)) =>
        release.detailUrl,
      DownloadTarget() || OnlineTarget() => null,
    };
    final episodeLabel = info.episodeLabel;
    return _ResourceRowFrame(
      title: info.displayTitle,
      wrapTitle: expanded,
      expanded: expanded,
      expandTooltip: '显示原标题',
      onExpand: onExpand,
      recommended: recommended,
      kind: _kind,
      span: episodeLabel == null
          ? null
          : info.batch
          ? '合集 $episodeLabel'
          : episodeLabel,
      spanConflict: info.episodeConflict,
      labels: info.labels,
      notes: [
        if (info.titleCredits.length > 1) info.titleCredits.join(' & '),
        ...notes,
      ],
      warnings: [...info.warnings, ...warnings],
      group: group,
      size: size,
      date: date,
      source: candidate.providerLabel ?? candidate.provider,
      details: [
        _OriginalTitle(
          title: expanded ? info.title : null,
          detailUrl: detailUrl,
          padding: const EdgeInsets.only(left: _chevronWidth, top: Gap.sm),
        ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(left: _chevronWidth, top: Gap.xs),
            child: InlineIssue(error!),
          ),
      ],
      actions: _actions,
    );
  }
}

/// The layout the resource rows share: the group, size and date in columns
/// on a wide row, else in a line under the tags.
class _ResourceRowFrame extends StatelessWidget {
  const _ResourceRowFrame({
    required this.title,
    required this.wrapTitle,
    required this.expanded,
    required this.expandTooltip,
    required this.onExpand,
    required this.recommended,
    required this.kind,
    required this.span,
    required this.labels,
    required this.notes,
    required this.warnings,
    required this.group,
    required this.size,
    required this.date,
    required this.source,
    required this.actions,
    this.spanConflict = false,
    this.details = const [],
  });
  final String title;
  final String expandTooltip;
  final String kind;
  final String group;
  final String size;
  final String date;
  final String source;
  final bool wrapTitle;
  final bool expanded;
  final bool recommended;
  final bool spanConflict;
  final VoidCallback onExpand;

  /// The episodes the row covers, highlighted; in error colours when they
  /// contradict the title.
  final String? span;
  final List<String> labels;
  final List<String> notes;
  final List<String> warnings;

  /// Shown under the tags.
  final List<Widget> details;

  /// The row's buttons, given whether the row is wide.
  final Widget? Function(bool wide) actions;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= resourceTableWidth;
      final small = Theme.of(context).textTheme.bodySmall;
      return InkWell(
        onTap: onExpand,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Gap.lg,
            vertical: Gap.md,
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _titleRow(),
                    const SizedBox(height: Gap.xs),
                    Padding(
                      padding: const EdgeInsets.only(left: _chevronWidth),
                      child: _RowTags(
                        recommended: recommended,
                        kind: kind,
                        span: span,
                        spanConflict: spanConflict,
                        labels: labels,
                        notes: notes,
                        warnings: warnings,
                      ),
                    ),
                    if (!wide)
                      Padding(
                        padding: const EdgeInsets.only(
                          left: _chevronWidth,
                          top: Gap.xs,
                        ),
                        child: Text(
                          [
                            group,
                            size,
                            date,
                            source,
                          ].where((e) => e.isNotEmpty && e != '—').join('  '),
                          style: small,
                        ),
                      ),
                    ...details,
                  ],
                ),
              ),
              if (wide) ..._columns(context),
              const SizedBox(width: Gap.sm),
              SizedBox(
                width: resourceActionsWidth(wide: wide),
                child: switch (actions(wide)) {
                  final actions? => RowActions(child: actions),
                  null => null,
                },
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _titleRow() => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 1, right: Gap.xxs),
        child: _RowChevron(expanded: expanded, tooltip: expandTooltip),
      ),
      Expanded(
        child: Text(
          title,
          maxLines: wrapTitle ? null : 1,
          overflow: wrapTitle ? null : TextOverflow.ellipsis,
          style: TextRole.bodyStrong,
        ),
      ),
    ],
  );

  /// The group, size and date columns of a wide row.
  List<Widget> _columns(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall;
    final figures = small?.copyWith(fontFeatures: tabularFigures);
    return [
      const SizedBox(width: Gap.md),
      SizedBox(
        width: resourceGroupColumnWidth,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CutText(
              group.isEmpty ? '—' : group,
              style: small?.copyWith(color: scheme.onSurface),
            ),
            CutText(source, style: small?.copyWith(fontSize: FontSize.small)),
          ],
        ),
      ),
      const SizedBox(width: Gap.md),
      SizedBox(
        width: resourceSizeColumnWidth,
        child: Text(size, style: figures),
      ),
      const SizedBox(width: Gap.md),
      SizedBox(
        width: resourceDateColumnWidth,
        child: Text(date, style: figures?.copyWith(fontSize: FontSize.small)),
      ),
    ];
  }
}

/// The tags of a resource row: whether it is recommended, its kind and
/// episodes, then its labels, notes and warnings.
class _RowTags extends StatelessWidget {
  const _RowTags({
    required this.recommended,
    required this.kind,
    required this.span,
    required this.spanConflict,
    required this.labels,
    required this.notes,
    required this.warnings,
  });
  final bool recommended;
  final String kind;
  final String? span;
  final bool spanConflict;
  final List<String> labels;
  final List<String> notes;
  final List<String> warnings;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: Gap.xs,
      runSpacing: Gap.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (recommended)
          Tooltip(
            message: '综合画质、字幕和大小推荐',
            child: _tag(
              context,
              '推荐',
              background: scheme.primary,
              foreground: scheme.onPrimary,
              bold: true,
            ),
          ),
        _tag(context, kind, background: scheme.secondaryContainer),
        if (span case final span?)
          _tag(
            context,
            span,
            background: spanConflict
                ? scheme.errorContainer
                : scheme.primaryContainer,
            foreground: spanConflict
                ? scheme.onErrorContainer
                : scheme.onPrimaryContainer,
          ),
        for (final label in labels) _tag(context, label),
        for (final note in notes)
          _tag(context, note, background: Colors.transparent),
        for (final warning in warnings)
          _tag(
            context,
            warning,
            background: scheme.tertiaryContainer,
            foreground: scheme.onTertiaryContainer,
          ),
      ],
    );
  }
}

/// A release's original [title] and a link to its page, unfolding when the
/// title is given.
class _OriginalTitle extends StatelessWidget {
  const _OriginalTitle({
    required this.title,
    required this.detailUrl,
    required this.padding,
  });
  final String? title;
  final String? detailUrl;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => AnimatedSize(
    duration: motionDuration(context),
    alignment: Alignment.topLeft,
    curve: MotionCurves.standard,
    child: title == null
        ? const SizedBox(width: double.infinity)
        : Padding(
            padding: padding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  title!,
                  style: const TextStyle(fontSize: FontSize.small),
                ),
                if (detailUrl case final url?)
                  TextButton.icon(
                    style: TextButton.styleFrom(padding: EdgeInsets.zero),
                    onPressed: () => openExternal(context, url),
                    icon: const Icon(Icons.open_in_new, size: IconSize.inline),
                    label: const Text('打开发布页'),
                  ),
              ],
            ),
          ),
  );
}

/// Turns down while its row is [expanded]; [tooltip] says what expanding
/// shows.
class _RowChevron extends StatelessWidget {
  const _RowChevron({required this.expanded, required this.tooltip});
  final bool expanded;
  final String tooltip;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: expanded ? '收起' : tooltip,
    child: AnimatedRotation(
      turns: expanded ? .25 : 0,
      duration: motionDuration(context, 150),
      child: Icon(
        Icons.chevron_right,
        size: IconSize.small,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

Widget _tag(
  BuildContext context,
  String text, {
  Color? background,
  Color? foreground,
  bool bold = false,
}) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: Gap.xxs),
  decoration: BoxDecoration(
    color: background ?? Theme.of(context).colorScheme.surfaceContainerLow,
    borderRadius: badgeBorderRadius,
  ),
  child: Text(
    text,
    style: Theme.of(context).textTheme.bodySmall?.copyWith(
      fontSize: FontSize.caption,
      color: foreground,
      fontWeight: bold ? FontWeight.w700 : null,
    ),
  ),
);

/// The heading of a series: one group's single-episode releases of it on
/// one site, or an online site subject. It shows the episodes it covers and
/// the tags they share, so its episodes list only what sets them apart.
/// Tapping it shows the episodes; its action downloads a range of them.
class ResourceSeriesRow extends StatelessWidget {
  const ResourceSeriesRow({
    super.key,
    required this.candidate,
    required this.info,
    required this.title,
    required this.group,
    required this.expanded,
    required this.onExpand,
    this.labels,
    this.coverage,
    this.size = '—',
    this.date = '—',
    this.notes = const [],
    this.warnings = const [],
    this.recommended = false,
    this.action,
  });

  /// The best release or the site subject, which supplies the kind, site
  /// and tags.
  final PlayCandidate candidate;
  final ResourceTitleInfo info;
  final String title;
  final String group;
  final String size;
  final String date;

  /// The episodes it covers, once known.
  final String? coverage;

  /// The tags, when not [info]'s own: a series in several subtitle
  /// versions names each.
  final List<String>? labels;
  final bool expanded;
  final bool recommended;
  final VoidCallback onExpand;
  final List<String> notes;
  final List<String> warnings;

  /// The batch download button, given whether the row is wide.
  final Widget Function(bool wide)? action;

  @override
  Widget build(BuildContext context) => _ResourceRowFrame(
    title: title,
    wrapTitle: false,
    expanded: expanded,
    expandTooltip: '展开各集',
    onExpand: onExpand,
    recommended: recommended,
    kind: candidate.kind.label,
    span: coverage,
    labels: labels ?? info.labels,
    notes: notes,
    warnings: warnings,
    group: group,
    size: size,
    date: date,
    source: candidate.providerLabel ?? candidate.provider,
    actions: (wide) => action?.call(wide),
  );
}

/// Switches between the versions of a series, such as 1080p and 4K.
class ResourceVersionPicker extends StatelessWidget {
  const ResourceVersionPicker({
    super.key,
    required this.versions,
    required this.value,
    required this.onChanged,
  });
  final Iterable<String> versions;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Text('版本', style: Theme.of(context).textTheme.bodySmall),
      const SizedBox(width: Gap.md),
      Flexible(
        child: SizedBox(
          width: 116.0 * versions.length,
          child: MelonSegmentedControl<String>(
            options: {for (final name in versions) name: name},
            value: value,
            onChanged: onChanged,
          ),
        ),
      ),
    ],
  );
}

/// The episodes of an expanded series, inset under its title on a tinted
/// panel whose rows keep the table's columns.
class ResourceEpisodePanel extends StatelessWidget {
  const ResourceEpisodePanel({super.key, this.versions, required this.rows});

  /// Above the rows, for a series in several versions.
  final ResourceVersionPicker? versions;

  /// The rows, given whether the table is wide.
  final List<Widget> Function(bool wide) rows;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => Padding(
      padding: const EdgeInsets.fromLTRB(
        resourceDetailInset,
        0,
        Gap.sm,
        Gap.sm,
      ),
      child: Material(
        color: insetSurface(context),
        borderRadius: controlBorderRadius,
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Gap.xs),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (versions case final versions?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    resourceDetailInset,
                    Gap.sm,
                    Gap.sm,
                    Gap.xs,
                  ),
                  child: versions,
                ),
              ...rows(constraints.maxWidth >= resourceTableWidth),
            ],
          ),
        ),
      ),
    ),
  );
}

/// One episode of an expanded series: its number and what sets it apart,
/// with the table's size and date columns and actions. Tapping it shows the
/// original title when it has one.
class ResourceEpisodeRow extends StatelessWidget {
  const ResourceEpisodeRow({
    super.key,
    required this.label,
    required this.wide,
    this.title,
    this.detailUrl,
    this.expanded = false,
    this.onExpand,
    this.notes = const [],
    this.warnings = const [],
    this.size = '',
    this.date = '',
    this.download,
    this.play,
    this.error,
  });
  final String label;
  final bool wide;
  final bool expanded;

  /// The original title and release page, shown when expanded.
  final String? title;
  final String? detailUrl;
  final VoidCallback? onExpand;
  final List<String> notes;
  final List<String> warnings;
  final String size;
  final String date;
  final Widget? download;
  final Widget? play;
  final String? error;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: title == null ? null : onExpand,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.sm, vertical: Gap.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 34),
                  child: _heading(context),
                ),
                _OriginalTitle(
                  title: expanded ? title : null,
                  detailUrl: detailUrl,
                  padding: const EdgeInsets.only(
                    left: _chevronWidth,
                    bottom: Gap.xs,
                  ),
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(
                      left: _chevronWidth,
                      bottom: Gap.xs,
                    ),
                    child: InlineIssue(error!),
                  ),
              ],
            ),
          ),
          if (wide) ...[
            const SizedBox(width: Gap.md + resourceGroupColumnWidth + Gap.md),
            _FigureCell(width: resourceSizeColumnWidth, text: size),
            const SizedBox(width: Gap.md),
            _FigureCell(width: resourceDateColumnWidth, text: date),
          ],
          const SizedBox(width: Gap.sm),
          SizedBox(
            width: _downloadWidth(labelled: wide),
            child: download,
          ),
          const SizedBox(width: _actionGap),
          SizedBox(
            width: _playWidth(labelled: wide),
            child: play,
          ),
        ],
      ),
    ),
  );

  /// The episode's label and tags, with its size and date when narrow.
  Widget _heading(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final meta = [size, date].where((e) => e.isNotEmpty && e != '—');
    return Row(
      children: [
        SizedBox(
          width: _chevronWidth,
          child: onExpand == null || title == null
              ? null
              : _RowChevron(expanded: expanded, tooltip: '显示原标题'),
        ),
        // An upload's part names run long.
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 280),
          child: CutText(
            label,
            style: const TextStyle(
              fontSize: FontSize.body,
              fontWeight: FontWeight.w700,
              fontFeatures: tabularFigures,
            ),
          ),
        ),
        const SizedBox(width: Gap.md),
        Expanded(
          child: Wrap(
            spacing: Gap.xs,
            runSpacing: Gap.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final note in notes)
                _tag(context, note, background: Colors.transparent),
              for (final warning in warnings)
                _tag(
                  context,
                  warning,
                  background: scheme.tertiaryContainer,
                  foreground: scheme.onTertiaryContainer,
                ),
              if (!wide && meta.isNotEmpty)
                Text(
                  meta.join('  '),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A size or date in its table column, beside the episode's label.
class _FigureCell extends StatelessWidget {
  const _FigureCell({required this.width, required this.text});
  final double width;
  final String text;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: 34,
    child: Align(
      alignment: Alignment.centerLeft,
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(fontFeatures: tabularFigures),
      ),
    ),
  );
}
