import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/cancellation.dart';
import '../../core/notices.dart';
import '../../domain/danmaku.dart';
import '../../domain/sources.dart';
import '../../features/acquisition/source_registry.dart';
import '../../features/danmaku/danmaku_controller.dart';
import '../../features/network/connectivity.dart';
import '../../integrations/sources/bilibili_account.dart';
import '../../integrations/transfer/pikpak.dart';
import '../acquisition/resource_labels.dart' show resourceDateLabel;
import '../core/action_feedback.dart';
import '../core/back_to_top.dart';
import '../core/external_link.dart';
import '../core/help_hint.dart';
import '../core/melon_switch.dart';
import '../core/motion.dart';
import '../core/page_widgets.dart';
import '../core/selection_controls.dart';
import '../core/theme.dart';
import '../core/tone.dart';
import '../settings/network_settings.dart' show ProbeStatus;

/// The page width that holds a source's details beside the list.
const _splitWidth = 820.0;

/// Every source of data the app reads, by kind: online video sites, BT
/// indexes, the PikPak drive and danmaku providers. Built for many of each:
/// the list searches, filters by kind or by problems and folds its groups,
/// and each source has its own details and connection test.
class SourcesPage extends StatefulWidget {
  const SourcesPage({
    super.key,
    required this.registry,
    required this.danmaku,
    required this.connectivity,
    required this.pikpak,
    required this.bilibili,
    required this.onPlay,
    required this.onOpenUpdates,
    required this.onOpenAccounts,
  });
  final SourceRegistry registry;
  final DanmakuController danmaku;
  final ConnectivityCheck connectivity;

  /// The accounts some sources use; signing in is in Settings › 账户与同步.
  final PikPakTransfer pikpak;
  final BilibiliAccount bilibili;
  final Future<void> Function(ResolvedStream) onPlay;

  final VoidCallback onOpenUpdates;

  /// Opens Settings › 账户与同步.
  final VoidCallback onOpenAccounts;
  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  final _update = ActionFeedback();

  /// Trying a source out: a search, then a subject's episodes, then an
  /// episode's stream. Each shows its own progress and failure, and doing
  /// one again replaces the one under way.
  var _search = _Step();
  var _reading = _Step();
  var _resolve = _Step();

  final _query = TextEditingController();
  String? _selected;
  bool _narrowDetail = false;
  bool _searched = false;
  List<SourceSubject> _subjects = [];

  /// What a BT index's manual search found; null before one.
  List<TorrentRelease>? _releases;

  /// The subject chosen and its episodes; null until read.
  SourceSubject? _subject;
  List<SourceEpisode>? _episodes;
  SourceEpisode? _episode;
  ResolvedStream? _resolved;
  final _filter = TextEditingController();
  _Kind? _kind;
  bool _problemsOnly = false;

  /// Folded groups; all start folded, keeping a list of several sources of
  /// each kind short.
  final Set<_Kind> _folded = {..._Kind.values};
  SourceRegistry get registry => widget.registry;
  DanmakuController get danmaku => widget.danmaku;

  List<_Entry> get entries => [
    for (final instance in registry.instances)
      _registryEntry(
        instance.id,
        instance.name,
        instance.kind == SourceKind.torrent ? _Kind.torrent : _Kind.online,
        instance: instance,
      ),
    _registryEntry('pikpak', 'PikPak', _Kind.drive),
    for (final provider in danmaku.repository.matchers) _danmakuEntry(provider),
  ];

  _Entry _registryEntry(
    String id,
    String name,
    _Kind kind, {
    SourceInstance? instance,
  }) {
    final status = registry.status(id);
    return _Entry(
      id,
      name,
      kind,
      // The switch cannot turn it back on, so say who turned it off.
      status: instance?.disabled == true ? '维护者已停用' : _label(status),
      tone: _tone(status),
      problem: switch (status) {
        SourceHealth.error ||
        SourceHealth.verification ||
        SourceHealth.update => true,
        _ => false,
      },
      enabled: registry.isEnabled(id) && instance?.disabled != true,
      onToggle: instance?.disabled == true
          ? null
          : (value) => registry.setEnabled(id, value),
      probe: instance == null ? 'pikpak' : 'source:$id',
      instance: instance,
    );
  }

  _Entry _danmakuEntry(DanmakuMatcher provider) {
    final unconfigured = provider.unconfigured;
    final enabled =
        unconfigured == null && danmaku.preferences.sourceEnabled(provider.id);
    return _Entry(
      provider.id,
      provider.label,
      _Kind.danmaku,
      status: unconfigured != null
          ? '未配置'
          : enabled
          ? '已启用'
          : '已停用',
      enabled: enabled,
      onToggle: unconfigured != null
          ? null
          : (value) => danmaku.setDefault(provider.id, value),
      probe: provider.id == 'melon' ? 'melon-api' : provider.id,
      danmaku: provider,
    );
  }

  late Listenable _changes = _mergeChanges();

  Listenable _mergeChanges() => Listenable.merge([
    registry,
    danmaku,
    danmaku.preferences,
    widget.connectivity,
    _search.feedback,
    _reading.feedback,
    _resolve.feedback,
  ]);

  late StreamSubscription<String> _tests;

  /// Does again what failed here once a network test reaches its site.
  StreamSubscription<String> _watchTests() =>
      widget.connectivity.reached.listen((target) {
        final entry = _shownEntry;
        if (target == 'melon-api' && _update.issue != null) _updateRules();
        if (entry != null && target == entry.probe) _retryTrial(entry);
      });

  _Entry? get _shownEntry {
    final all = entries;
    return all
        .where((entry) => entry.id == (_selected ?? all.first.id))
        .firstOrNull;
  }

  void _updateRules() => unawaited(
    _update.run('更新规则', () async {
      await registry.refreshRules();
      return null;
    }),
  );

  /// Does the step of trying [entry] out that failed again, if one did.
  void _retryTrial(_Entry entry) {
    if (_resolve.feedback.issue != null) {
      _resolveEpisode(_episode!);
    } else if (_reading.feedback.issue != null) {
      _loadEpisodes(entry.id, _subject!);
    } else if (_search.feedback.issue != null) {
      entry.kind == _Kind.torrent
          ? _torrentSearch(entry.id)
          : _manualSearch(entry.id);
    }
  }

  @override
  void initState() {
    super.initState();
    _tests = _watchTests();
    // A failed refresh shows as the registry's updateIssue under the title.
    unawaited(
      registry.refreshRules().catchError((Object _) {
        // Error is reported via registry.updateIssue.
        return;
      }),
    );
  }

  @override
  void didUpdateWidget(SourcesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.registry != oldWidget.registry ||
        widget.danmaku != oldWidget.danmaku ||
        widget.connectivity != oldWidget.connectivity) {
      _changes = _mergeChanges();
    }
    if (widget.connectivity != oldWidget.connectivity) {
      unawaited(_tests.cancel());
      _tests = _watchTests();
    }
  }

  @override
  void dispose() {
    unawaited(_tests.cancel());
    _update.dispose();
    for (final step in [_search, _reading, _resolve]) {
      step.stop();
    }
    _query.dispose();
    _filter.dispose();
    super.dispose();
  }

  static String _label(SourceHealth status) => switch (status) {
    SourceHealth.enabled => '已启用',
    SourceHealth.error => '失效',
    SourceHealth.verification => '需要验证',
    SourceHealth.update => '需要更新应用',
    SourceHealth.disabled => '已停用',
  };

  /// Only a problem has a tone; a source simply on or off has none.
  static NoticeTone? _tone(SourceHealth status) => switch (status) {
    SourceHealth.error => NoticeTone.failed,
    SourceHealth.verification || SourceHealth.update => NoticeTone.warning,
    SourceHealth.enabled || SourceHealth.disabled => null,
  };

  void _select(String id) {
    if (id == 'melon') unawaited(danmaku.refreshQuota());
    setState(() {
      _search.stop();
      _search = _Step();
      _selected = id;
      _narrowDetail = true;
      _searched = false;
      _subjects = [];
      _releases = null;
      _choose(null);
    });
  }

  /// Turns to [site] of the subjects found, or to none.
  void _choose(SourceSubject? site) {
    _reading.stop();
    _reading = _Step();
    _subject = site;
    _episodes = null;
    _open(null);
  }

  /// Turns to [episode] of those read, or to none.
  void _open(SourceEpisode? episode) {
    _resolve.stop();
    _resolve = _Step();
    _episode = episode;
    _resolved = null;
    _changes = _mergeChanges();
  }

  /// Runs [read] of the keyword as the search, replacing one under way, and
  /// shows its result with [show].
  void _startSearch<T>(
    String missing,
    Future<T> Function(String query, RequestCancellation cancel) read,
    void Function(T rows) show,
  ) {
    _search.stop();
    final step = _Step();
    setState(() {
      _search = step;
      _changes = _mergeChanges();
    });
    step.run('试搜数据源', () async {
      final query = _query.text.trim();
      if (query.isEmpty) return missing;
      final rows = await read(query, step.cancel);
      if (mounted && step.current) setState(() => show(rows));
      return null;
    });
  }

  /// Searches BT index [id] as resource search would, to try it out.
  void _torrentSearch(String id) => _startSearch(
    '请输入关键词',
    (query, cancel) => registry.searchTorrents(id, query, cancel: cancel),
    (rows) => _releases = rows,
  );

  void _manualSearch(String id) => _startSearch(
    '请输入番名',
    (query, cancel) =>
        registry.searchSubjects(id, [query], refresh: true, cancel: cancel),
    (rows) {
      _searched = true;
      _subjects = rows;
      _choose(null);
    },
  );

  void _loadEpisodes(String id, SourceSubject site) {
    setState(() => _choose(site));
    final step = _reading;
    step.run('读取数据源的剧集', () async {
      final rows = await registry.episodes(id, site, cancel: step.cancel);
      if (mounted && step.current) setState(() => _episodes = rows);
      return null;
    });
  }

  void _resolveEpisode(SourceEpisode episode) {
    setState(() => _open(episode));
    final step = _resolve;
    step.run('读取播放地址', () async {
      final value = await registry.resolve(episode.ref, cancel: step.cancel);
      if (mounted && step.current) setState(() => _resolved = value);
      return null;
    });
  }

  @override
  Widget build(BuildContext context) => ShownListenableBuilder(
    listenable: _changes,
    builder: (context) {
      final all = entries;
      final selected = _shownEntry;
      return LayoutBuilder(
        builder: (context, constraints) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                pageGutter,
                Gap.lg,
                pageGutter,
                Gap.md,
              ),
              child: _heading(context),
            ),
            Expanded(
              child: MotionReflow(
                widths: const [_splitWidth],
                child: _body(
                  all,
                  selected,
                  narrow: constraints.maxWidth < _splitWidth,
                ),
              ),
            ),
          ],
        ),
      );
    },
  );

  /// The title with the rule update and what it last found.
  Widget _heading(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          Expanded(
            child: Text('数据源', style: Theme.of(context).textTheme.titleLarge),
          ),
          FeedbackButton(
            feedback: _update,
            label: '更新规则',
            runningLabel: '检查中',
            successLabel: '已更新',
            icon: Icons.refresh,
            onPressed: _updateRules,
          ),
        ],
      ),
      Tooltip(
        message: '在线源与 BT 索引规则 ${registry.version}',
        child: Text(
          '规则更新于 ${_snapshotDate(registry.snapshot.updatedAt)}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
      FeedbackIssue(
        feedback: _update,
        margin: IssueBanner.below,
        onRetry: _updateRules,
      ),
      if (registry.updateIssue != null && _update.issue == null)
        Padding(
          padding: const EdgeInsets.only(top: Gap.sm),
          child: InlineIssue(registry.updateIssue!),
        ),
      IssueBanner(
        issue: registry.needsUpdate ? '部分来源需要更新应用后才能使用' : null,
        margin: IssueBanner.below,
        tone: NoticeTone.warning,
        actions: [NoticeAction('检查更新', widget.onOpenUpdates)],
      ),
    ],
  );

  /// The list beside the selected source's details, or, when narrow, one
  /// of them.
  Widget _body(List<_Entry> all, _Entry? selected, {required bool narrow}) {
    if (narrow) {
      return _narrowDetail && selected != null
          ? _details(selected, narrow: true)
          : _list(all, selected, right: pageGutter);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 296, child: _list(all, selected, right: Gap.md)),
        Expanded(
          child: MotionSwap(
            value: selected?.id,
            scale: 1,
            milliseconds: 160,
            alignment: Alignment.topLeft,
            child: SizedBox.expand(
              child: selected == null ? null : _details(selected),
            ),
          ),
        ),
      ],
    );
  }

  /// Search, kind and problem filters over the folding groups, [right] away
  /// from what is beside them.
  Widget _list(List<_Entry> all, _Entry? selected, {required double right}) =>
      ListenableBuilder(
        listenable: _filter,
        builder: (context, _) => _filteredList(all, selected, right: right),
      );

  Widget _filteredList(
    List<_Entry> all,
    _Entry? selected, {
    required double right,
  }) {
    final query = _filter.text.trim().toLowerCase();
    final problems = all.where((entry) => entry.problem).length;
    if (problems == 0) _problemsOnly = false;
    final shown = [
      for (final entry in all)
        if ((_kind == null || entry.kind == _kind) &&
            (!_problemsOnly || entry.problem) &&
            (query.isEmpty ||
                entry.name.toLowerCase().contains(query) ||
                entry.id.toLowerCase().contains(query)))
          entry,
    ];
    // Searching or filtering shows every match, folded or not.
    final filtering = query.isNotEmpty || _problemsOnly;
    final rows = [
      for (final kind in _Kind.values)
        if (shown.where((entry) => entry.kind == kind).toList()
            case final members when members.isNotEmpty)
          ..._group(kind, members, selected, filtering: filtering),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(pageGutter, 0, right, Gap.sm),
          child: _filters(all, query: query, problems: problems),
        ),
        Expanded(
          child: rows.isEmpty
              ? const Padding(
                  padding: EdgeInsets.symmetric(horizontal: pageGutter),
                  child: EmptyState.compact(text: '没有匹配的数据源', center: false),
                )
              : BackToTop(
                  child: ListView(
                    // Each scrolling area keeps its own offset; without keys
                    // the list and the details would share one.
                    key: const PageStorageKey('data-source-list'),
                    padding: EdgeInsets.fromLTRB(
                      pageGutter - Gap.xs,
                      0,
                      right,
                      Gap.lg,
                    ),
                    children: rows,
                  ),
                ),
        ),
      ],
    );
  }

  /// A kind's folding header and its sources.
  List<Widget> _group(
    _Kind kind,
    List<_Entry> members,
    _Entry? selected, {
    required bool filtering,
  }) {
    final theme = Theme.of(context);
    final folded = !filtering && _folded.contains(kind);
    final issues = members.where((entry) => entry.problem).toList();
    return [
      FoldHeader(
        title: kind.label,
        count: members.length,
        open: !folded,
        borderRadius: controlBorderRadius,
        chevronColor: theme.colorScheme.onSurfaceVariant,
        onTap: filtering
            ? null
            : () => setState(
                () => folded ? _folded.remove(kind) : _folded.add(kind),
              ),
        padding: const EdgeInsets.fromLTRB(Gap.xs, Gap.md, Gap.sm, Gap.xs),
        trailing: issues.isEmpty
            ? null
            : Text(
                '${issues.length} 个异常',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: toneColor(
                    context,
                    issues.any((entry) => entry.tone == NoticeTone.failed)
                        ? NoticeTone.failed
                        : NoticeTone.warning,
                  ),
                ),
              ),
      ),
      MotionReveal(
        visible: !folded,
        childBuilder: (_) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final entry in members)
              _SourceRow(
                entry: entry,
                selected: selected?.id == entry.id,
                onTap: () => _select(entry.id),
              ),
          ],
        ),
      ),
    ];
  }

  /// The search field and the kind and problem chips.
  Widget _filters(
    List<_Entry> all, {
    required String query,
    required int problems,
  }) {
    int count(_Kind kind) => all.where((entry) => entry.kind == kind).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _filter,
          decoration: InputDecoration(
            isDense: true,
            hintText: '搜索数据源',
            prefixIcon: const Icon(Icons.search, size: IconSize.control),
            suffixIcon: query.isEmpty
                ? null
                : IconButton(
                    tooltip: '清除',
                    onPressed: _filter.clear,
                    icon: const Icon(Icons.close, size: IconSize.small),
                  ),
          ),
        ),
        const SizedBox(height: Gap.sm),
        Wrap(
          spacing: Gap.sm,
          runSpacing: Gap.sm,
          children: [
            MelonChip(
              tinted: true,
              label: '全部',
              count: '${all.length}',
              selected: _kind == null,
              onPressed: () => setState(() => _kind = null),
            ),
            for (final kind in _Kind.values)
              if (count(kind) > 0)
                MelonChip(
                  tinted: true,
                  label: kind.label,
                  count: '${count(kind)}',
                  selected: _kind == kind,
                  onPressed: () =>
                      setState(() => _kind = _kind == kind ? null : kind),
                ),
            if (problems > 0)
              MelonChip(
                tinted: true,
                label: '异常',
                count: '$problems',
                selected: _problemsOnly,
                onPressed: () => setState(() => _problemsOnly = !_problemsOnly),
              ),
          ],
        ),
      ],
    );
  }

  /// The source's address with a link and a connection test of its own.
  Widget _connection(_Entry entry, String address, String? website) {
    final probe = widget.connectivity;
    final result = probe.results[entry.probe];
    final testable = probe.target(entry.probe) != null;
    return Row(
      children: [
        Expanded(child: SelectableText(address)),
        const SizedBox(width: Gap.sm),
        if (testable) ...[
          if (result != null) Flexible(child: ProbeStatus(result)),
          TextButton.icon(
            onPressed:
                result?.state == ProbeState.running ||
                    result?.state == ProbeState.waiting
                ? null
                : () => unawaited(probe.retest([entry.probe])),
            icon: const Icon(Icons.network_check, size: IconSize.small),
            label: const Text('测试连接'),
          ),
        ],
        if (website != null)
          TextButton.icon(
            onPressed: () => openExternal(context, website),
            icon: const Icon(Icons.open_in_new, size: IconSize.small),
            label: const Text('打开站点'),
          ),
      ],
    );
  }

  Widget _danmakuDetails(_Entry entry, DanmakuMatcher provider, bool narrow) {
    final theme = Theme.of(context);
    final address = switch (widget.connectivity.target(entry.probe)) {
      final target? => '${target.url.scheme}://${target.url.host}',
      null => '',
    };
    final quota = danmaku.quota;
    return ListView(
      key: PageStorageKey('data-source:${entry.id}'),
      padding: const EdgeInsets.fromLTRB(pageGutter, 0, pageGutter, pageFoot),
      children: [
        if (narrow) _back(),
        SectionTitle(title: entry.name, top: 0, trailing: _badge(entry)),
        MelonPanel(
          padding: const EdgeInsets.symmetric(
            horizontal: Gap.lg,
            vertical: Gap.md,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (address.isNotEmpty) _connection(entry, address, null),
              Padding(
                padding: EdgeInsets.only(top: address.isNotEmpty ? Gap.sm : 0),
                child: Text(
                  provider.description,
                  style: theme.textTheme.bodySmall,
                ),
              ),
              if (provider.unconfigured case final reason?)
                Padding(
                  padding: const EdgeInsets.only(top: Gap.sm),
                  child: Text(reason, style: theme.textTheme.bodySmall),
                ),
            ],
          ),
        ),
        if (provider.id == 'bilibili') ...[
          const SectionTitle(title: '账户', top: Gap.lg),
          _bilibiliAccount(),
        ],
        if (provider case final DanmakuSender sender) ...[
          const SectionTitle(title: '发送', top: Gap.lg),
          MelonPanel(
            padding: const EdgeInsets.symmetric(
              horizontal: Gap.lg,
              vertical: Gap.md,
            ),
            child: Text(switch (sender.unavailable) {
              final reason? => reason,
              null when quota != null =>
                '今天还能发送 ${quota.remaining} 条，共 ${quota.limit} 条',
              null => '每 3 秒一条，每天最多 200 条',
            }),
          ),
        ],
        Padding(
          padding: const EdgeInsets.only(top: Gap.md),
          child: Row(
            children: [
              Flexible(
                child: Text('对之后打开的视频生效', style: theme.textTheme.bodySmall),
              ),
              const SizedBox(width: Gap.xs),
              const HelpHint(message: '播放中可以在侧栏的弹幕页单独开关'),
            ],
          ),
        ),
      ],
    );
  }

  /// Who the source signs in as, and the way to Settings, where signing in
  /// and out happens.
  Widget _account(String status, {required bool signedIn, Widget? badge}) =>
      MelonPanel(
        padding: const EdgeInsets.fromLTRB(Gap.lg, Gap.md, Gap.xs, Gap.md),
        child: Row(
          children: [
            Expanded(
              child: Row(
                children: [
                  Flexible(child: Text(status)),
                  if (badge != null) ...[const SizedBox(width: Gap.sm), badge],
                ],
              ),
            ),
            const SizedBox(width: Gap.md),
            TextButton(
              onPressed: widget.onOpenAccounts,
              child: Text(signedIn ? '在设置中管理' : '在设置中登录'),
            ),
          ],
        ),
      );

  Widget _bilibiliAccount() => ListenableBuilder(
    listenable: widget.bilibili,
    builder: (context, _) {
      final account = widget.bilibili;
      return _account(
        account.signedIn
            ? account.name ?? 'B 站账号'
            : account.lapsed ?? '登录后可获取更多弹幕，大会员可播放会员剧集',
        signedIn: account.signedIn,
        badge: switch (account.membership) {
          final membership? when account.signedIn => MelonBadge(
            membership,
            color: coral,
          ),
          _ => null,
        },
      );
    },
  );

  /// Nothing while the source is simply on, or off by its own switch.
  Widget? _badge(_Entry entry) => entry.quiet
      ? null
      : MelonBadge(
          entry.status,
          color: toneColor(context, entry.tone ?? NoticeTone.info),
        );

  Widget _back() => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      onPressed: () => setState(() => _narrowDetail = false),
      icon: const Icon(Icons.arrow_back),
      label: const Text('返回数据源列表'),
    ),
  );

  Widget _details(_Entry entry, {bool narrow = false}) {
    if (entry.danmaku case final provider?) {
      return _danmakuDetails(entry, provider, narrow);
    }
    final id = entry.id;
    final instance = entry.instance;
    final manual = instance?.manualOnly == true;
    final domain = instance == null
        ? 'https://mypikpak.com'
        : registry.currentDomain(id);
    return ListView(
      key: PageStorageKey('data-source:$id'),
      padding: const EdgeInsets.fromLTRB(pageGutter, 0, pageGutter, pageFoot),
      children: [
        if (narrow) _back(),
        SectionTitle(title: entry.name, top: 0, trailing: _badge(entry)),
        if (registry.rechecking.contains(id))
          const IssueBanner(issue: '正在重试…', tone: NoticeTone.info)
        else
          IssueBanner(
            // What was just tried here says so beside it.
            issue:
                _search.feedback.issue == null &&
                    _reading.feedback.issue == null &&
                    _resolve.feedback.issue == null
                ? registry.errors[id]
                : null,
            actions: [
              NoticeAction('重试', () => unawaited(registry.recheck(id))),
            ],
          ),
        MelonPanel(
          padding: const EdgeInsets.symmetric(
            horizontal: Gap.lg,
            vertical: Gap.md,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _connection(entry, domain, instance?.website ?? domain),
              if (manual)
                Text('需要手动选择条目', style: Theme.of(context).textTheme.bodySmall),
              if (instance?.description case final description?)
                Padding(
                  padding: const EdgeInsets.only(top: Gap.sm),
                  child: Text(
                    description,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
            ],
          ),
        ),
        if (instance == null) ...[
          const SectionTitle(title: '账户', top: Gap.lg),
          _pikpakAccount(),
        ],
        if (instance?.engine == 'bilibili-web') ...[
          const SectionTitle(title: '账户', top: Gap.lg),
          _bilibiliAccount(),
        ],
        if (instance?.kind == SourceKind.torrent) ..._torrentTrial(id),
        if (instance?.kind == SourceKind.online)
          ..._onlineTrial(id, manual: manual),
      ],
    );
  }

  Widget _pikpakAccount() => _account(
    widget.pikpak.needsAuthorization
        ? 'PikPak 登录凭据待解锁'
        : switch (widget.pikpak.accountName) {
            final name? => '已登录 $name',
            null => '登录后可用云端离线下载',
          },
    signedIn: widget.pikpak.accountName != null,
  );

  /// A manual search on online source [id], down to the subject's episodes
  /// and the stream one resolves to.
  List<Widget> _onlineTrial(String id, {required bool manual}) => [
    const SectionTitle(title: '手动搜索', top: Gap.lg),
    Row(
      children: [
        Expanded(
          child: TextField(
            controller: _query,
            decoration: InputDecoration(
              hintText: manual ? '输入番名、BV 号或 B 站播放链接' : '输入番名',
            ),
            onSubmitted: (_) => _manualSearch(id),
          ),
        ),
        const SizedBox(width: Gap.sm),
        FeedbackButton(
          feedback: _search.feedback,
          label: '搜索',
          runningLabel: '读取中',
          successLabel: '已读取',
          icon: Icons.search,
          onPressed: () => _manualSearch(id),
        ),
      ],
    ),
    FeedbackIssue(
      feedback: _search.feedback,
      margin: IssueBanner.below,
      onRetry: () => _manualSearch(id),
    ),
    if (_searched &&
        _subjects.isEmpty &&
        !_search.feedback.busy &&
        _search.feedback.issue == null)
      const EmptyState.compact(text: '未找到结果', center: false),
    if (_subjects.isNotEmpty)
      Padding(
        padding: const EdgeInsets.only(top: Gap.sm),
        child: _subjectChoices(id),
      ),
    if (_episodes case final episodes?) ...[
      SectionTitle(
        title: '${_subject!.title}（${episodes.length}）',
        top: Gap.lg,
      ),
      if (episodes.isNotEmpty) _episodeChoices(episodes),
    ],
    FeedbackIssue(
      feedback: _resolve.feedback,
      margin: IssueBanner.below,
      onRetry: () {
        if (_episode != null) _resolveEpisode(_episode!);
      },
    ),
    if (_resolved != null)
      Padding(
        padding: const EdgeInsets.only(top: Gap.sm),
        child: _resolvedStream(_resolved!),
      ),
  ];

  Widget _subjectChoices(String id) => MelonPanel(
    padding: const EdgeInsets.all(Gap.xs),
    child: Column(
      children: [
        for (final site in _subjects) ...[
          ListTile(
            dense: true,
            minTileHeight: 44,
            title: Text(site.title),
            subtitle: site.description == null ? null : Text(site.description!),
            selected: _subject?.id == site.id,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${site.year ?? ''}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(width: Gap.sm),
                DelayedBusy(
                  busy: _subject == site && _reading.feedback.busy,
                  builder: (context, shown) => shown
                      ? const BusyIndicator(size: 18)
                      : const Icon(Icons.chevron_right, size: IconSize.control),
                ),
              ],
            ),
            onTap: () => _loadEpisodes(id, site),
          ),
          if (_reading.feedback.issue case final issue? when _subject == site)
            Container(
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.fromLTRB(Gap.md, 0, Gap.md, Gap.sm),
              child: InlineIssue(issue, onRetry: () => _loadEpisodes(id, site)),
            ),
        ],
      ],
    ),
  );

  Widget _resolvedStream(ResolvedStream resolved) => MelonPanel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectableText(
          resolved.url,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: Gap.sm),
        if (resolved.format == StreamFormat.hls && resolved.playlist != null)
          const Text('已去除插播广告'),
        FeedbackButton(
          feedback: _resolve.feedback,
          label: '试播',
          runningLabel: '打开中',
          successLabel: '已打开',
          icon: Icons.play_arrow,
          onPressed: () => _resolve.run('试播', () async {
            await widget.onPlay(resolved);
            return null;
          }),
        ),
      ],
    ),
  );

  /// A keyword searched on BT index [id]: how many releases it lists and
  /// the first few, each opening its page.
  List<Widget> _torrentTrial(String id) {
    final small = Theme.of(context).textTheme.bodySmall;
    final releases = _releases;
    return [
      const SectionTitle(title: '手动搜索', top: Gap.lg),
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: _query,
              decoration: const InputDecoration(hintText: '输入关键词，如番名和集数'),
              onSubmitted: (_) => _torrentSearch(id),
            ),
          ),
          const SizedBox(width: Gap.sm),
          FeedbackButton(
            feedback: _search.feedback,
            label: '搜索',
            runningLabel: '搜索中',
            successLabel: '已搜索',
            icon: Icons.search,
            onPressed: () => _torrentSearch(id),
          ),
        ],
      ),
      FeedbackIssue(
        feedback: _search.feedback,
        margin: IssueBanner.below,
        onRetry: () => _torrentSearch(id),
      ),
      if (releases != null &&
          !_search.feedback.busy &&
          _search.feedback.issue == null) ...[
        Padding(
          padding: const EdgeInsets.only(top: Gap.sm),
          child: Text(
            releases.isEmpty
                ? '未找到结果'
                : releases.length > 5
                ? '找到 ${releases.length} 条，下面是前 5 条'
                : '找到 ${releases.length} 条',
            style: small,
          ),
        ),
        if (releases.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: Gap.sm),
            child: MelonPanel(
              padding: const EdgeInsets.all(Gap.xs),
              child: Column(
                children: [
                  for (final release in releases.take(5))
                    ListTile(
                      dense: true,
                      minTileHeight: 44,
                      title: Text(
                        release.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        [
                          resourceDateLabel(release),
                          ?release.sizeLabel,
                        ].join('  '),
                      ),
                      trailing: release.detailUrl == null
                          ? null
                          : const Icon(Icons.open_in_new, size: IconSize.small),
                      onTap: switch (release.detailUrl) {
                        final url? => () => openExternal(context, url),
                        null => null,
                      },
                    ),
                ],
              ),
            ),
          ),
      ],
    ];
  }

  Widget _episodeChoices(List<SourceEpisode> episodes) => MelonPanel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, line)
            in episodes.map((e) => e.line).toSet().indexed) ...[
          if (i > 0) const SizedBox(height: Gap.lg),
          Padding(
            padding: const EdgeInsets.only(bottom: Gap.sm),
            child: Text(line, style: Theme.of(context).textTheme.titleSmall),
          ),
          Wrap(
            spacing: Gap.sm,
            runSpacing: Gap.sm,
            children: [
              for (final episode in episodes.where((e) => e.line == line))
                MelonChip(
                  tinted: true,
                  label: episode.label,
                  // An episode's own title, or a part's length.
                  tooltip: episode.description,
                  selected: _episode == episode,
                  onPressed: () => _resolveEpisode(episode),
                ),
            ],
          ),
        ],
      ],
    ),
  );
}

/// One step of trying a source out: its progress and what stops it.
class _Step {
  final feedback = ActionFeedback();
  final cancel = RequestCancellation();

  /// Whether nothing replaced it.
  bool get current => !cancel.isCancelled;

  void run(String doing, Future<String?> Function() action) =>
      unawaited(feedback.run(doing, action));

  void stop() {
    cancel.cancel();
    feedback.dispose();
  }
}

enum _Kind {
  online('在线源'),
  torrent('BT 索引'),
  drive('网盘'),
  danmaku('弹幕');

  const _Kind(this.label);
  final String label;
}

final class _Entry {
  const _Entry(
    this.id,
    this.name,
    this.kind, {
    required this.status,
    required this.enabled,
    required this.onToggle,
    required this.probe,
    this.tone,
    this.problem = false,
    this.instance,
    this.danmaku,
  });
  final String id;
  final String name;
  final _Kind kind;
  final String status;

  /// Set only for a problem.
  final NoticeTone? tone;
  final bool enabled;

  /// Needs attention: failing, asking for verification or for an update.
  final bool problem;

  /// Null while the switch cannot change, such as a source the maintainer
  /// disabled.
  final ValueChanged<bool>? onToggle;

  /// The connectivity target checking this source.
  final String probe;

  /// The rule behind an online source or BT index.
  final SourceInstance? instance;
  final DanmakuMatcher? danmaku;

  /// Simply on, or off by its own switch, which already shows it, so the
  /// list shows no status and the details no badge. A state the switch
  /// cannot change, such as a source the maintainer disabled or one not
  /// configured, still says so.
  bool get quiet => !problem && (enabled || onToggle != null);
}

/// A source in the list: status dot, name, status when its switch does not
/// already say it, and its switch.
class _SourceRow extends StatelessWidget {
  const _SourceRow({
    required this.entry,
    required this.selected,
    required this.onTap,
  });
  final _Entry entry;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = switch (entry.tone) {
      final tone? => toneColor(context, tone),
      null => null,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: Gap.xxs),
      child: AnimatedContainer(
        duration: motionDuration(context, 200),
        curve: MotionCurves.fade,
        decoration: BoxDecoration(
          color: selected
              ? theme.listTileTheme.selectedTileColor
              : theme.listTileTheme.selectedTileColor!.withValues(alpha: 0),
          borderRadius: controlBorderRadius,
        ),
        child: Material(
          type: MaterialType.transparency,
          borderRadius: controlBorderRadius,
          child: InkWell(
            borderRadius: controlBorderRadius,
            onTap: onTap,
            child: SizedBox(
              height: 44,
              child: Row(
                children: [
                  const SizedBox(width: Gap.md),
                  Tooltip(
                    message: entry.status,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: color == null
                          ? null
                          : BoxDecoration(color: color, shape: BoxShape.circle),
                    ),
                  ),
                  const SizedBox(width: Gap.md),
                  Expanded(
                    child: Text(
                      entry.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                  if (!entry.quiet)
                    Padding(
                      padding: const EdgeInsets.only(left: Gap.sm),
                      child: Text(
                        entry.status,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: color,
                        ),
                      ),
                    ),
                  MelonSwitch(value: entry.enabled, onChanged: entry.onToggle),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _snapshotDate(DateTime? value) {
  if (value == null) return '未知时间';
  return value
      .toLocal()
      .toIso8601String()
      .substring(0, 16)
      .replaceFirst('T', ' ');
}
