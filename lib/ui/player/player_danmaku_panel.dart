import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/app_log.dart';
import '../../core/cancellation.dart';
import '../../core/notices.dart';
import '../../domain/danmaku.dart';
import '../../features/danmaku/danmaku_controller.dart';
import '../../features/playback/playback.dart';
import '../core/action_feedback.dart';
import '../core/melon_switch.dart';
import '../core/page_widgets.dart';
import '../core/progress_line.dart';
import '../core/theme.dart';
import '../core/tone.dart';
import 'danmaku_filter_editor.dart';

/// The side panel's 弹幕 tab: each source with its match, a place to change
/// that match, and blocking rules. Display options are in the
/// transport's popover.
class PlayerDanmakuPane extends StatefulWidget {
  const PlayerDanmakuPane({super.key, required this.playback, this.title});
  final Playback playback;

  /// The subject's title, searched when a source's matching opens.
  final String? title;

  @override
  State<PlayerDanmakuPane> createState() => _PlayerDanmakuPaneState();
}

class _PlayerDanmakuPaneState extends State<PlayerDanmakuPane> {
  final query = TextEditingController();

  /// The source whose match is being changed.
  String? editing;

  /// What the open matching waits for: a search, a group being opened or a
  /// pick being loaded. The next one asked for replaces it.
  RequestCancellation? _request;
  bool searching = false;
  String? searchError;

  /// Search results, then each opened group, as (group title, rows).
  List<(String, List<DanmakuCandidate>)> levels = [];
  String? _sessionId;
  Playback get playback => widget.playback;
  DanmakuController get danmaku => playback.danmaku;

  @override
  void initState() {
    super.initState();
    _sessionId = playback.session?.id;
    // Playback passes on the danmaku controller's changes.
    playback.addListener(refresh);
  }

  void refresh() {
    setState(() {
      final sessionId = playback.session?.id;
      if (sessionId != _sessionId) {
        _sessionId = sessionId;
        _stop();
        editing = null;
        levels = [];
      }
    });
  }

  @override
  void dispose() {
    _request?.cancel();
    playback.removeListener(refresh);
    query.dispose();
    super.dispose();
  }

  /// Lets go of what the open matching waits for. A pick goes on loading,
  /// and only no longer closes the matching.
  void _stop() {
    _request?.cancel();
    searching = false;
    searchError = null;
  }

  RequestCancellation _begin() {
    setState(_stop);
    return _request = RequestCancellation();
  }

  void edit(String source) {
    final opening = editing != source;
    setState(() {
      _stop();
      editing = opening ? source : null;
      query.text = opening ? widget.title ?? '' : '';
      levels = [];
    });
    if (opening && danmaku.searchable(source)) unawaited(search(source));
  }

  /// Loads [locator], which closes the matching once its comments are in;
  /// it stays open to pick another when they cannot be loaded.
  Future<void> pick(String provider, String locator) async {
    final request = _begin();
    await danmaku.load(provider, locator);
    if (!mounted || request.isCancelled) return;
    final loaded = danmaku.sources.any(
      (source) => source.id == provider && source.status == DanmakuStatus.ready,
    );
    if (loaded) setState(() => editing = null);
  }

  Future<void> search(String provider) async {
    final keyword = query.text.trim();
    if (keyword.isEmpty) return;
    await reveal(provider, null, () => danmaku.search(provider, keyword));
  }

  /// Shows [fetch]'s rows as search results ([group] null) or as the opened
  /// [group]. A lone group opens at once, and an opened group holding a
  /// single episode loads it.
  Future<void> reveal(
    String provider,
    String? group,
    Future<List<DanmakuCandidate>> Function() fetch,
  ) async {
    final request = _begin();
    var currentGroup = group;
    setState(() {
      searching = true;
      if (currentGroup == null) levels = [];
    });
    List<DanmakuCandidate> rows;
    try {
      rows = await request.race(fetch());
      while (rows.length == 1 && rows.single.open != null) {
        currentGroup = rows.single.title;
        rows = await request.race(rows.single.open!());
      }
    } on Object catch (error) {
      if (!mounted || request.isCancelled) return;
      setState(() {
        searching = false;
        searchError = '搜索失败：${appLog.failed('搜索弹幕', error)}';
      });
      return;
    }
    if (!mounted || request.isCancelled) return;
    setState(() {
      searching = false;
      levels = [...levels, (currentGroup ?? '', rows)];
    });
    if (currentGroup != null && rows.length == 1) {
      await pick(provider, rows.single.locator!);
    }
  }

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    final sources = playback.session == null
        ? const <DanmakuSourceState>[]
        : danmaku.sources;
    // The rows of sources stand further out for their highlight, their words
    // level with the rest.
    Widget inset(Widget child) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.sm),
      child: child,
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(Gap.sm, Gap.md, Gap.sm, Gap.xl),
      children: [
        Padding(
          // The button's words end at the inset.
          padding: const EdgeInsets.only(left: Gap.sm),
          child: Row(
            children: [
              Text('来源', style: Theme.of(context).textTheme.titleSmall),
              const Spacer(),
              TextButton(
                onPressed: sources.isEmpty
                    ? null
                    : () => unawaited(
                        danmaku.autoMatch(
                          playback.player.state.duration.inMilliseconds / 1000,
                        ),
                      ),
                child: const Text('重新匹配'),
              ),
            ],
          ),
        ),
        // Its own line: with copies and the limit counted, it outgrows the
        // panel's width beside the title.
        inset(
          sources.isEmpty
              ? const EmptyState.compact(
                  text: '播放视频后在这里查看和更换弹幕来源',
                  center: false,
                )
              : Text(
                  [
                    '共 ${danmaku.comments.length} 条',
                    if (danmaku.duplicates > 0) '已去重 ${danmaku.duplicates} 条',
                    if (danmaku.thinned > 0) '按上限少显示 ${danmaku.thinned} 条',
                  ].join('，'),
                  style: small,
                ),
        ),
        if (sources.isNotEmpty && !danmaku.preferences.enabled)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.sm, Gap.xs, Gap.sm, 0),
            child: Text('弹幕已隐藏，按 D 键重新显示', style: small),
          ),
        if (sources.any(
          (source) => source.enabled && source.status == DanmakuStatus.loading,
        ))
          const Padding(
            padding: EdgeInsets.fromLTRB(Gap.sm, Gap.xs, Gap.sm, 0),
            child: ProgressLine(height: 2),
          ),
        for (final source in sources) sourceRow(source),
        const SizedBox(height: Gap.md),
        inset(DanmakuFilterEditor(preferences: danmaku.preferences)),
      ],
    );
  }

  Widget sourceRow(DanmakuSourceState source) {
    final scheme = Theme.of(context).colorScheme;
    // A source matched by the playing chapters has nothing to choose.
    final searchable = danmaku.searchable(source.id);
    final open = editing == source.id && searchable;
    return Padding(
      // The lines above come and go; the field being typed in stays.
      key: ValueKey(source.id),
      padding: const EdgeInsets.only(top: Gap.xs),
      // The rows of matches draw their ink on it.
      child: Material(
        color: open ? scheme.surfaceContainerLow : Colors.transparent,
        borderRadius: controlBorderRadius,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: Gap.sm,
                vertical: Gap.xs,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: _SourceLabel(source: source, searchable: searchable),
                  ),
                  if (searchable)
                    TextButton(
                      onPressed: () => edit(source.id),
                      child: Text(
                        open
                            ? '收起'
                            : source.status == DanmakuStatus.ready
                            ? '更换'
                            : '匹配',
                      ),
                    ),
                  MelonSwitch(
                    value: source.enabled,
                    onChanged: (value) => danmaku.setDefault(source.id, value),
                  ),
                ],
              ),
            ),
            if (open) matching(source),
          ],
        ),
      ),
    );
  }

  /// The opened group's [title], with a way back while one is open.
  Widget levelHeader(String title) => Padding(
    padding: const EdgeInsets.only(top: Gap.sm),
    child: Row(
      children: [
        if (levels.length > 1)
          IconButton(
            tooltip: '返回',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.arrow_back, size: IconSize.control),
            onPressed: () => setState(() {
              _stop();
              levels.removeLast();
            }),
          ),
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    ),
  );

  /// Suggested episodes and a manual search, for one source.
  Widget matching(DanmakuSourceState source) {
    Widget choice(DanmakuCandidate match) => ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: Gap.sm),
      shape: const RoundedRectangleBorder(borderRadius: badgeBorderRadius),
      title: Text(match.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: match.subtitle == null || match.subtitle!.isEmpty
          ? null
          : Text(match.subtitle!, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: match.open == null
          ? null
          : const Icon(Icons.chevron_right, size: IconSize.control),
      onTap: match.open == null
          ? () => pick(source.id, match.locator!)
          : () => reveal(source.id, match.title, match.open!),
    );
    final level = levels.lastOrNull;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.sm, 0, Gap.sm, Gap.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final match in source.candidates) choice(match),
          const SizedBox(height: Gap.xs),
          _SearchBar(query: query, onSearch: () => search(source.id)),
          if (searching)
            const Padding(
              padding: EdgeInsets.only(top: Gap.sm),
              child: ProgressLine(height: 2),
            ),
          if (searchError != null)
            Padding(
              padding: const EdgeInsets.only(top: Gap.sm),
              child: InlineIssue(searchError!),
            ),
          if (level != null && (levels.length > 1 || level.$1.isNotEmpty))
            levelHeader(level.$1),
          if (level != null && level.$2.isEmpty)
            EmptyState.compact(
              text: levels.length == 1 && level.$1.isEmpty
                  ? '没有找到，试试原名或其他关键词'
                  : '这里没有可加载的弹幕',
              center: false,
            ),
          if (level != null) const SizedBox(height: Gap.xs),
          for (final match in level?.$2 ?? const <DanmakuCandidate>[])
            choice(match),
        ],
      ),
    );
  }
}

/// A source's name over how its match stands.
class _SourceLabel extends StatelessWidget {
  const _SourceLabel({required this.source, required this.searchable});
  final DanmakuSourceState source;
  final bool searchable;

  String get _status => !source.enabled
      ? ''
      : switch (source.status) {
          DanmakuStatus.idle => searchable ? '等待匹配' : '自动匹配',
          DanmakuStatus.loading => '匹配中',
          DanmakuStatus.ready => switch (source.followed) {
            final title? => '${source.count} 条  来自 $title',
            null when !searchable => '${source.count} 条  自动匹配',
            null => '${source.count} 条',
          },
          DanmakuStatus.unmatched =>
            source.candidates.isEmpty
                ? source.message ?? '未匹配'
                : '有 ${source.candidates.length} 个可能的匹配',
          DanmakuStatus.error => source.error ?? '加载失败',
        };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall;
    final status = _status;
    final statusColor = switch (source.status) {
      DanmakuStatus.error => toneColor(context, NoticeTone.failed),
      DanmakuStatus.unmatched => toneColor(context, NoticeTone.warning),
      _ => null,
    };
    final statusText = Text(
      status,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: small?.copyWith(color: statusColor),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          source.label,
          style: TextStyle(
            fontSize: FontSize.body,
            color: source.enabled ? null : scheme.onSurfaceVariant,
          ),
        ),
        if (status.isNotEmpty) ...[
          const SizedBox(height: Gap.xxs),
          if (searchable)
            statusText
          else
            Tooltip(message: '随播放的章节自动匹配，无需手动选择', child: statusText),
        ],
      ],
    );
  }
}

class _SearchBar extends StatelessWidget {
  const _SearchBar({required this.query, required this.onSearch});
  final TextEditingController query;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: SizedBox(
          height: ControlHeight.regular,
          child: TextField(
            controller: query,
            style: TextRole.body,
            decoration: const InputDecoration(
              isDense: true,
              hintText: '搜索番剧名称或粘贴链接',
            ),
            onSubmitted: (_) => onSearch(),
          ),
        ),
      ),
      const SizedBox(width: Gap.sm),
      SizedBox(
        height: ControlHeight.regular,
        child: FilledButton.tonal(onPressed: onSearch, child: const Text('搜索')),
      ),
    ],
  );
}
