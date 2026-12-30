import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_log.dart';
import '../../core/cancellation.dart';
import '../../core/error_message.dart';
import '../../core/notices.dart';
import '../../domain/catalog.dart';
import '../../domain/play_candidate.dart';
import '../../domain/release_traits.dart';
import '../../domain/resource_title.dart';
import '../../domain/sources.dart';
import '../../domain/transfer.dart';
import '../../features/acquisition/online_candidates.dart';
import '../../features/acquisition/resource_metadata.dart';
import '../../features/acquisition/resource_results.dart';
import '../../features/acquisition/saved_results.dart';
import '../../features/acquisition/title_matching.dart';
import '../../features/playback/play_ranking.dart';
import '../../features/playback/resource_search.dart';
import '../core/action_feedback.dart';
import '../core/back_to_top.dart';
import '../core/byte_units.dart';
import '../core/external_link.dart';
import '../core/motion.dart';
import '../core/notice_cards.dart';
import '../core/page_widgets.dart';
import '../core/progress_line.dart';
import '../core/scroll_edge_fade.dart';
import '../core/selection_controls.dart';
import '../core/subject_cover.dart';
import '../core/theme.dart';
import '../core/tone.dart';
import 'group_filter.dart';
import 'resource_batch_dialog.dart';
import 'resource_labels.dart';
import 'resource_widgets.dart';
import 'series_releases.dart';

/// The resource search shared by the resources page, the player's resource
/// sheet and the source picker: a search form, pinned local filters and one
/// table of online, BT and PikPak candidates. Hosts key it by subject and
/// chapter.
class ResourceSearchView extends StatefulWidget {
  static String formStorageId(int? subjectId, int? episodeId) =>
      'resource-form:$subjectId:$episodeId';

  const ResourceSearchView({
    super.key,
    required this.search,
    required this.onPlay,
    required this.onOpenSources,
    this.active = true,
    this.actions = const [],
    this.onOpenDownloads,
  });
  final ResourceSearchController search;

  /// Plays a candidate as the episode given.
  final Future<void> Function(PlayCandidate candidate, Episode episode) onPlay;

  /// Opens the Sources page, where a search with none enabled leads.
  final VoidCallback onOpenSources;

  /// While active, a context that was never searched is searched with the
  /// form.
  final bool active;

  /// Trailing actions of the heading row, such as open-in-page and close.
  final List<Widget> actions;

  /// Opens the cache page; given, what became of a download offers it.
  final VoidCallback? onOpenDownloads;
  @override
  State<ResourceSearchView> createState() => _ResourceSearchViewState();
}

class _ResourceSearchViewState extends State<ResourceSearchView> {
  final keyword = TextEditingController();
  final episodeQuery = TextEditingController();
  final queryFocus = FocusNode();
  final episodeFocus = FocusNode();
  final excluded = <String>{};
  final expandedTitles = <String>{};
  final excludedProviders = <String>{};
  final qualities = <String>{};
  final groups = <String>{};
  final languages = <String>{};
  final subtitleForms = <String>{};

  /// Downloads started here, by candidate id.
  final adding = <String>{};
  final downloadErrors = <String, String>{};

  /// The download list by what its tasks save, and what each result looked
  /// up in it would save, by candidate id.
  late Map<SavedContent, DownloadTask> saved = tasksByContent(
    controller.downloads.snapshot(),
  );
  final contents = <String, SavedContent?>{};
  late final StreamSubscription<TransferSnapshot> downloadChanges;
  final annotations = <String, ResourceTitleInfo>{};
  late Listenable _changes = _mergeChanges();
  int _filterVersion = 0;
  ResourceSearchState? _resultsState;
  int _resultsVersion = -1;
  ResourceResults? _resultsCache;

  /// Entries of online subjects, by candidate id.
  final parts = <String, Future<List<SourceEpisode>>>{};

  /// Result rows the list showed when last built, by entry id.
  Set<String> shownEntries = <String>{};

  /// The version a series in several shows, by entry key.
  final versionOf = <String, String>{};

  ResourceFamily kind = ResourceFamily.all;

  /// Whether results not stating a selected filter show, after the rest.
  bool showUnstated = false;

  /// The result last played, while it opens.
  String? opening;
  int _plays = 0;
  PageStorageBucket? storage;

  /// Kept for a batch still being added once the page is left.
  late final Notices notices;
  bool formRestored = false;
  bool restoringForm = false;
  late final String storageId;
  ResourceSearchController get controller => widget.search;
  ResourceSearchState get state => controller.state;
  Subject? get subject => state.subject;
  Episode? get episode => state.episode;
  Episode? get searched => state.searched;
  bool get searchBusy => controller.busy;

  Listenable _mergeChanges() => Listenable.merge([
    controller,
    controller.sources,
    controller.playback.settings,
  ]);

  @override
  void initState() {
    super.initState();
    notices = NoticesScope.of(context);
    storageId = ResourceSearchView.formStorageId(subject?.id, episode?.id);
    keyword.addListener(saveForm);
    episodeQuery.addListener(saveForm);
    downloadChanges = controller.downloads.changes.stream.listen(
      _onDownloadSnapshot,
    );
  }

  /// Tasks change every second while one runs, so only a change to one of
  /// the results looked up rebuilds them.
  void _onDownloadSnapshot(TransferSnapshot snapshot) {
    (DownloadStatus, double, String?)? shown(DownloadTask? task) =>
        task == null ? null : (task.status, task.progress, task.errorMessage);
    final before = saved;
    final now = tasksByContent(snapshot);
    if (contents.values.any(
      (content) => shown(before[content]) != shown(now[content]),
    )) {
      setState(() => saved = now);
    } else {
      saved = now;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    storage = PageStorage.maybeOf(context);
    if (!formRestored) {
      restoreForm();
      if (widget.active) searchIfNew();
    }
  }

  @override
  void didUpdateWidget(ResourceSearchView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.search != oldWidget.search) {
      _changes = _mergeChanges();
      _resultsCache = null;
    }
    if (widget.active && !oldWidget.active) searchIfNew();
  }

  void searchIfNew() {
    if (state.terms != null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && state.terms == null) unawaited(search());
    });
  }

  void restoreForm() {
    formRestored = true;
    final saved = storage?.readState(context, identifier: storageId);
    final form = saved is Map<Object?, Object?>
        ? saved
        : const <Object?, Object?>{};
    final terms = state.terms;
    restoringForm = true;
    keyword.text =
        form['keyword'] as String? ?? terms?.keyword ?? subject?.title ?? '';
    episodeQuery.text =
        form['episode'] as String? ??
        terms?.episodeKeyword ??
        resourceEpisodeKeyword(episode);
    Iterable<String> strings(Object? value) =>
        value is List ? value.whereType<String>() : const [];
    kind =
        ResourceFamily.values.asNameMap()[form['kind']] ?? ResourceFamily.all;
    qualities.addAll(strings(form['qualities']));
    final settings = controller.playback.settings;
    groups.addAll(
      form['sourceGroups'] == null && settings.onlyPreferredGroups
          ? settings.preferredGroups
          : strings(form['sourceGroups']),
    );
    final subtitles = resourceSubtitleSelection([
      ...strings(form['languages']),
      ...strings(form['subtitleForms']),
    ]);
    languages.addAll(
      subtitles.where((e) => !resourceSubtitleForms.contains(e)),
    );
    subtitleForms.addAll(subtitles.where(resourceSubtitleForms.contains));
    excluded.addAll(strings(form['excluded']));
    excludedProviders.addAll(strings(form['excludedProviders']));
    expandedTitles.addAll(strings(form['expandedTitles']));
    _filterVersion++;
    restoringForm = false;
  }

  void saveForm() {
    if (restoringForm) return;
    storage?.writeState(context, {
      'keyword': keyword.text,
      'episode': episodeQuery.text,
      'kind': kind.name,
      'qualities': qualities.toList(),
      'sourceGroups': groups.toList(),
      'languages': languages.toList(),
      'subtitleForms': subtitleForms.toList(),
      'excluded': excluded.toList(),
      'excludedProviders': excludedProviders.toList(),
      'expandedTitles': expandedTitles.toList(),
    }, identifier: storageId);
  }

  void changeForm(VoidCallback update, {bool refilter = true}) {
    setState(() {
      update();
      if (refilter) _filterVersion++;
    });
    saveForm();
  }

  @override
  void dispose() {
    unawaited(downloadChanges.cancel());
    keyword.dispose();
    episodeQuery.dispose();
    queryFocus.dispose();
    episodeFocus.dispose();
    super.dispose();
  }

  /// Starts a search with the form's terms, replacing one still running.
  Future<void> search() async {
    setState(() {
      parts.clear();
      annotations.clear();
      contents.clear();
      _resultsCache = null;
    });
    try {
      await controller.search(
        ResourceTerms(
          keyword: keyword.text,
          names: [
            if (subject != null)
              for (final name in resourceNames(subject!))
                if (!excluded.contains(name)) name,
          ],
          episodeKeyword: episodeQuery.text,
        ),
      );
    } on RequestCancelled {
      // A newer search replaced this one.
    } on Object catch (error) {
      if (mounted) {
        showMessage(
          notices,
          '搜索失败：${appLog.failed('搜索资源', error)}',
          tone: NoticeTone.failed,
        );
      }
    }
  }

  void clearFilters() => changeForm(() {
    for (final set in [qualities, groups, languages, subtitleForms]) {
      set.clear();
    }
    excludedProviders.clear();
    kind = ResourceFamily.all;
    showUnstated = false;
  });

  void toggle(Set<String> set, String value, bool selected) =>
      changeForm(() => selected ? set.add(value) : set.remove(value));

  /// Clearing group [name] clears every name selected that the filter takes
  /// for it, as any of them shows it as selected.
  void toggleGroup(String name, bool selected) => changeForm(
    () => selected
        ? groups.add(name)
        : groups.removeWhere((group) => groupsMatch([group], [name])),
  );

  void toggleExpanded(String id) => changeForm(() {
    if (!expandedTitles.remove(id)) expandedTitles.add(id);
  }, refilter: false);

  static String summary(Set<String> selected, List<String> order) {
    if (selected.length == 1) return selected.single;
    final ordered = order.where(selected.contains).toList();
    return ordered.length == selected.length && selected.length <= 2
        ? ordered.join(' / ')
        : '${selected.length} 项';
  }

  /// The task saving [candidate], whichever page or run added it.
  DownloadTask? taskOf(PlayCandidate candidate) =>
      saved[contents[candidate.id] ??= savedContent(candidate)];

  /// Downloads [candidate] as [episode] of [subject], by default the searched
  /// one; why it could not be added, or null once it is in the download list.
  Future<String?> download(
    PlayCandidate candidate,
    Subject subject, {
    Episode? episode,
  }) async {
    if (taskOf(candidate) != null) return null;
    final id = candidate.id;
    if (mounted) {
      setState(() {
        adding.add(id);
        downloadErrors.remove(id);
      });
    }
    try {
      final task = await switch (candidate.target) {
        ReleaseTarget(candidate: final release) => controller.enqueue(
          release,
          method: releaseMethod(candidate),
          episode: episode,
        ),
        OnlineTarget() || DownloadTarget() => controller.saveOnline(
          candidate,
          subject,
          episode: episode,
        ),
      };
      if (mounted) setState(() => saved[savedContent(candidate)!] = task);
      return null;
    } on Object catch (error) {
      final reason = appLog.failed('添加「${candidate.title}」', error);
      if (mounted) setState(() => downloadErrors[id] = '添加失败：$reason');
      return reason;
    } finally {
      if (mounted) setState(() => adding.remove(id));
    }
  }

  /// A single download failing says so on its own row.
  Future<void> downloadOne(PlayCandidate candidate, {Episode? episode}) async {
    final subject = this.subject!;
    final label = (episode ?? searched)?.label ?? '';
    if (await download(candidate, subject, episode: episode) == null) {
      tellDownloads('${subject.title} $label已加入缓存');
    }
  }

  /// Says what became of a download, with the way to the cache page where
  /// the host has one.
  void tellDownloads(
    String text, {
    NoticeTone tone = NoticeTone.done,
    String? detail,
  }) => notices.show(
    Notice(
      text,
      detail: detail,
      tone: tone,
      actions: [
        if (widget.onOpenDownloads case final open?) NoticeAction('查看缓存', open),
      ],
    ),
  );

  /// How many of [candidates] could not be added, for the row of their
  /// series: their own rows, which say why, may be folded away.
  List<String> failedNote(Iterable<PlayCandidate> candidates) => [
    if (candidates.where((e) => downloadErrors.containsKey(e.id)).length
        case final count when count > 0)
      '$count 话添加失败',
  ];

  bool playable(PlayCandidate candidate, Episode? target) =>
      target != null &&
      switch (candidate.target) {
        DownloadTarget() => false,
        OnlineTarget(:final chooseFrom) => chooseFrom == null,
        ReleaseTarget() => true,
      };

  Future<void> play(PlayCandidate candidate, Episode target) async {
    // A possible match plays without asking: its row is marked, and a
    // wrong episode is one step back. One picked while another opens
    // replaces it, so what becomes of the other no longer shows.
    final play = ++_plays;
    setState(() => opening = candidate.id);
    try {
      await widget.onPlay(candidate, target);
    } on Object catch (error) {
      if (mounted && play == _plays) {
        showMessage(
          notices,
          appLog.failed('播放「${candidate.title}」', error),
          tone: NoticeTone.failed,
        );
      }
    } finally {
      if (mounted && play == _plays) setState(() => opening = null);
    }
  }

  /// Lets the user choose one of [versions], each the episode ids of the
  /// subject with the result that holds each, starting at [version], and a
  /// range of it, and downloads them in order; [onVersion] learns the
  /// version chosen.
  Future<void> downloadRange(
    Map<String, Map<int, PlayCandidate>> versions, {
    required String title,
    required String source,
    String? version,
    ValueChanged<String>? onVersion,
  }) async {
    final subject = this.subject!;
    final chosen = await showResourceBatchDialog(
      context,
      ResourceBatch(
        title: title,
        source: source,
        episodes: subject.episodes,
        versions: {
          for (final MapEntry(key: name, value: options) in versions.entries)
            name: (
              available: options.keys.toSet(),
              added: {
                for (final MapEntry(key: id, value: candidate)
                    in options.entries)
                  if (adding.contains(candidate.id) ||
                      taskOf(candidate) != null)
                    id,
              },
            ),
        },
        version: version,
        cached: {
          for (final task in controller.downloads.snapshot().forSubject(
            subject.id,
          ))
            ...taskEpisodeIds(subject, task),
        },
      ),
    );
    if (chosen == null || !mounted) return;
    final (picked, episodes) = chosen;
    onVersion?.call(picked);
    final options = versions[picked]!;
    // A batch holding several of the episodes is added once, as a whole.
    final releases = <PlayCandidate, List<Episode>>{};
    for (final episode in episodes) {
      (releases[options[episode.id]!] ??= []).add(episode);
    }
    var added = 0;
    var failed = 0;
    String? reason;
    // Goes on once the page is left, as to watch the downloads.
    for (final MapEntry(key: candidate, value: held) in releases.entries) {
      final failure = await download(
        candidate,
        subject,
        episode: annotate(candidate).batch ? null : held.single,
      );
      if (failure == null) {
        added += held.length;
      } else {
        failed += held.length;
        reason ??= failure;
      }
    }
    final name = subject.title;
    tellDownloads(
      switch ((added, failed)) {
        (_, 0) => '已将$name $added 话加入缓存',
        (0, _) => '$name $failed 话加入缓存失败',
        _ => '$name 已加入 $added 话，$failed 话失败',
      },
      tone: failed == 0
          ? NoticeTone.done
          : added == 0
          ? NoticeTone.failed
          : NoticeTone.warning,
      detail: reason,
    );
  }

  /// Cached annotations, renewed when site metadata adds release groups.
  ResourceTitleInfo annotate(PlayCandidate candidate) {
    final previous = annotations[candidate.id];
    final releaseGroups = switch (candidate.target) {
      ReleaseTarget(candidate: ReleaseCandidate(:final release)) =>
        release.releaseGroups,
      DownloadTarget(:final task) => task.releaseGroups,
      OnlineTarget() => const <String>[],
    };
    if (previous != null && listEquals(previous.sourceGroups, releaseGroups)) {
      return previous;
    }
    return annotations[candidate.id] = describeCandidate(candidate);
  }

  List<String> notesOf(PlayCandidate candidate) => [
    if (controller.state.remembered?.affinity(candidate) == 2) '上次选择',
    if (candidate.target case OnlineTarget(:final description?)) description,
  ];

  List<String> warningsOf(PlayCandidate candidate) => [
    if (candidate.kind == PlayKind.online)
      ?switch (controller.sources.status(candidate.provider)) {
        SourceHealth.error => '站点失效',
        SourceHealth.verification => '站点需要验证',
        _ => null,
      },
    if (candidate.possibleMatch) '可能匹配',
    if (candidate.health < 0) '最近播放失败',
  ];

  /// Reads an online subject's entries and downloads a range of the line
  /// holding the most episodes; a failed read shows in its expanded row.
  Future<void> downloadOnline(PlayCandidate parent) async {
    final id = parent.id;
    late final Future<List<SourceEpisode>> future;
    setState(() {
      future = parts[id] ??= controller.entries(parent);
    });
    final List<SourceEpisode> rows;
    try {
      rows = await future;
    } on Object catch (_) {
      if (mounted) changeForm(() => expandedTitles.add(id));
      return;
    }
    if (!mounted) return;
    final lines =
        onlineLines(
          parent,
          rows,
          subject: subject,
          searched: searched,
        ).entries.toList()..sort(
          (a, b) =>
              onlineLineOptions(b.value).length -
              onlineLineOptions(a.value).length,
        );
    final options = lines.isEmpty
        ? const <int, PlayCandidate>{}
        : onlineLineOptions(lines.first.value);
    if (options.isEmpty) {
      changeForm(() => expandedTitles.add(id));
      return;
    }
    await downloadRange(
      {'': options},
      title: parent.title,
      source: [
        parent.sourceLabel,
        if (lines.length > 1) lines.first.key,
      ].join('  '),
    );
  }

  @override
  Widget build(BuildContext context) => MotionReflow(
    widths: const [resourceTableWidth + 2 * pageGutter],
    child: ShownListenableBuilder(listenable: _changes, builder: _page),
  );

  ResourceResults _results() {
    if (_resultsCache != null &&
        identical(_resultsState, state) &&
        _resultsVersion == _filterVersion) {
      return _resultsCache!;
    }
    _resultsState = state;
    _resultsVersion = _filterVersion;
    return _resultsCache = ResourceResults(
      [
        for (final candidate in state.candidates)
          (candidate, annotate(candidate)),
      ],
      excludedProviders: excludedProviders,
      qualities: qualities,
      groups: groups,
      languages: languages,
      subtitleForms: subtitleForms,
      kind: kind,
      subject: subject,
      grouping: state.terms != null && searched == null,
      unstated: showUnstated,
    );
  }

  Widget _page(BuildContext context) {
    final results = _results();
    final entries = results.entries;
    final entryIndexByKey = <Key, int>{
      for (final (i, entry) in entries.indexed) ValueKey(entry.id): i + 1,
    };
    final arriving = _arrivals(entries);
    final scheme = Theme.of(context).colorScheme;
    return BackToTop(
      child: CustomScrollView(
        key: const PageStorageKey('page-scroll'),
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              pageGutter,
              Gap.lg,
              pageGutter,
              Gap.md,
            ),
            sliver: SliverToBoxAdapter(child: _form()),
          ),
          SliverPersistentHeader(
            pinned: true,
            delegate: _PinnedBar(
              height: 104,
              child: _filterBar(context, results),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              pageGutter,
              0,
              pageGutter,
              pageFoot,
            ),
            sliver: SliverList.builder(
              itemCount: entries.length + 2,
              // Rows keep their state when new results reorder the list.
              findChildIndexCallback: (key) => entryIndexByKey[key],
              itemBuilder: (context, index) {
                if (index == 0) {
                  return results.visible.isEmpty
                      ? const SizedBox.shrink()
                      : _tableHeader(context);
                }
                if (index == entries.length + 1) {
                  return _emptyResults(results);
                }
                return _entryTile(
                  results,
                  index - 1,
                  arriving: arriving,
                  scheme: scheme,
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Rows joining the list, the first results and those a filter brings
  /// back included, rise in one after another while the rows already there
  /// glide to their new places, so a burst of results reads as it loads.
  Map<String, int> _arrivals(List<ResourceEntry> entries) {
    final arriving = <String, int>{};
    for (final entry in entries) {
      if (!shownEntries.contains(entry.id)) {
        arriving[entry.id] = arriving.length;
      }
    }
    shownEntries = {for (final entry in entries) entry.id};
    return arriving;
  }

  Widget _entryTile(
    ResourceResults results,
    int i, {
    required Map<String, int> arriving,
    required ColorScheme scheme,
  }) {
    final entries = results.entries;
    final entry = entries[i];
    return MotionSlide(
      key: ValueKey(entry.id),
      index: i,
      enter: arriving.containsKey(entry.id),
      delay: motionStaggerDelay(arriving[entry.id] ?? 0),
      child: LayoutBuilder(
        builder: (context, constraints) => Material(
          color: scheme.surface,
          borderRadius: BorderRadius.vertical(
            top: i == 0 && constraints.maxWidth < resourceTableWidth
                ? panelBorderRadius.topLeft
                : Radius.zero,
            bottom: i == entries.length - 1
                ? panelBorderRadius.bottomLeft
                : Radius.zero,
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (i > 0) const InsetDivider(),
              _entryRow(results, entry),
            ],
          ),
        ),
      ),
    );
  }

  Widget _entryRow(ResourceResults results, ResourceEntry entry) {
    if (entry.series) return _seriesRow(results, entry);
    return switch (entry.members.single) {
      final member &&
          (PlayCandidate(target: OnlineTarget(chooseFrom: _?)), _, _) =>
        _onlineRow(results, member),
      final member => _resultRow(results, member),
    };
  }

  Widget _form() {
    final shownEpisode = state.terms == null ? episode : searched;
    final aliasMenu = _aliasMenu();
    final failingSites = _failingSites();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SubjectHeading(
          subject: subject,
          episode: shownEpisode,
          actions: widget.actions,
        ),
        const SizedBox(height: Gap.md),
        _searchFields(aliasMenu),
        MotionReveal(
          visible: searchBusy,
          childBuilder: (_) => Padding(
            padding: const EdgeInsets.only(top: Gap.md),
            child: ResourceSearchStatus(
              providers: state.sites,
              cloud: state.cloud,
              settled: controller.slow && state.candidates.isNotEmpty,
            ),
          ),
        ),
        ..._failures(failingSites),
      ],
    );
  }

  MelonFilterMenu<String> _aliasMenu() {
    final names = subject == null ? const <String>[] : resourceNames(subject!);
    final aliases = names.where((name) => name != keyword.text.trim()).toList();
    final includedAliases = aliases.where((name) => !excluded.contains(name));
    return MelonFilterMenu<String>(
      key: const ValueKey('resource-aliases-toggle'),
      compact: true,
      label: '别名',
      active: includedAliases.isNotEmpty,
      summary: '${includedAliases.length}',
      tooltip: '同时搜索勾选的别名',
      sections: [
        MelonFilterSection(
          [for (final name in aliases) MelonFilterOption(name, name)],
          title: switch (subject?.pending?.contains('aliases')) {
            true => 'Melon 服务暂时没有返回其他名称，只用番名搜索',
            _ when aliases.isEmpty => '没有其他名称',
            _ => '同时搜索这些名称',
          },
        ),
      ],
      selected: includedAliases.toSet(),
      onToggle: (name, selected) => changeForm(
        () => selected ? excluded.remove(name) : excluded.add(name),
      ),
      actions: [
        if (aliases.isNotEmpty)
          if (includedAliases.isEmpty)
            ('全部勾选', () => changeForm(() => excluded.removeAll(aliases)))
          else
            ('全部取消', () => changeForm(() => excluded.addAll(aliases))),
      ],
    );
  }

  List<SourceInstance> _failingSites() {
    final sourceRegistry = controller.sources;
    return [
      if (state.terms != null &&
          (kind == ResourceFamily.all || kind == ResourceFamily.online))
        for (final rule in sourceRegistry.instancesOf(SourceKind.online))
          if (sourceRegistry.isEnabled(rule.id) &&
              !excludedProviders.contains(rule.id) &&
              (sourceRegistry.errors.containsKey(rule.id) ||
                  sourceRegistry.status(rule.id) == SourceHealth.update))
            rule,
      // A BT index waiting on verification is left out of searches, so
      // nothing else on the page says so; its other failures show among
      // the sources searched.
      if (state.terms != null && kind != ResourceFamily.online)
        for (final rule in sourceRegistry.instancesOf(SourceKind.torrent))
          if (sourceRegistry.isEnabled(rule.id) &&
              sourceRegistry.status(rule.id) == SourceHealth.verification)
            rule,
    ];
  }

  Widget _failingSite(SourceInstance rule) {
    final sourceRegistry = controller.sources;
    return Padding(
      padding: const EdgeInsets.only(top: Gap.sm),
      child: Row(
        children: [
          Expanded(
            child: InlineIssue(
              '${rule.name}：${sourceRegistry.errors[rule.id] ?? '需要更新应用'}',
              maxLines: 3,
            ),
          ),
          TextButton.icon(
            onPressed: () => openExternal(
              context,
              rule.website ?? sourceRegistry.currentDomain(rule.id),
            ),
            icon: const Icon(Icons.open_in_new, size: IconSize.small),
            label: const Text('打开站点'),
          ),
          // Left out of searches until retried, so it stays failed.
          if (sourceRegistry.status(rule.id) == SourceHealth.verification)
            TextButton(
              onPressed: () {
                sourceRegistry.retry(rule.id);
                unawaited(search());
              },
              child: const Text('重试'),
            ),
        ],
      ),
    );
  }

  /// Several failing sites share one line that opens to each.
  List<Widget> _failures(List<SourceInstance> failingSites) => [
    if (failingSites.length == 1)
      _failingSite(failingSites.single)
    else if (failingSites.length > 1) ...[
      Padding(
        padding: const EdgeInsets.only(top: Gap.sm),
        child: Row(
          children: [
            Expanded(
              child: InlineIssue(
                '${failingSites.length} 个'
                '${failingSites.every((rule) => rule.kind == SourceKind.online) ? '在线源' : '资源站'}'
                '暂时不可用：'
                '${failingSites.take(2).map((rule) => rule.name).join('、')}'
                '${failingSites.length > 2 ? ' 等' : ''}',
                maxLines: 2,
              ),
            ),
            TextButton(
              onPressed: () => setState(() => failuresOpen = !failuresOpen),
              child: Text(failuresOpen ? '收起' : '查看'),
            ),
          ],
        ),
      ),
      if (failuresOpen) ...failingSites.map(_failingSite),
    ],
  ];

  /// Whether each failing site shows on its own line.
  bool failuresOpen = false;

  Widget _searchFields(Widget aliasMenu) => LayoutBuilder(
    builder: (context, constraints) {
      final keywordField = _keywordField(aliasMenu);
      final episodeField = _episodeField();
      final button = _searchButton();
      if (constraints.maxWidth < 490) {
        return Column(
          children: [
            keywordField,
            const SizedBox(height: Gap.md),
            Row(
              children: [
                Expanded(child: episodeField),
                const SizedBox(width: Gap.md),
                button,
              ],
            ),
          ],
        );
      }
      return Row(
        children: [
          Expanded(child: keywordField),
          const SizedBox(width: Gap.md),
          SizedBox(width: 168, child: episodeField),
          const SizedBox(width: Gap.md),
          button,
        ],
      );
    },
  );

  Widget _keywordField(Widget aliasMenu) => TextField(
    controller: keyword,
    focusNode: queryFocus,
    onChanged: (_) => setState(() {
      // Recompute alias list against the updated keyword.
      return;
    }),
    onSubmitted: (_) => search(),
    decoration: InputDecoration(
      hintText: '资源关键词',
      prefixIcon: const Icon(Icons.search, size: IconSize.control),
      suffixIcon: Padding(
        padding: const EdgeInsets.only(right: Gap.xs),
        child: aliasMenu,
      ),
    ),
  );

  Widget _episodeField() => TextField(
    controller: episodeQuery,
    focusNode: episodeFocus,
    onChanged: (_) => setState(() {
      // Refresh button labels against the updated episode query.
      return;
    }),
    onSubmitted: (_) => search(),
    decoration: const InputDecoration(
      hintText: '如 01 / S01E01',
      prefixText: '集数  ',
      // Without it the prefix hides while the field is empty and unfocused.
      floatingLabelBehavior: FloatingLabelBehavior.always,
    ),
  );

  /// Searching again stops the running search, so a mistyped keyword or
  /// episode never has to wait it out.
  Widget _searchButton() => Tooltip(
    message: searchBusy ? '停止当前搜索，按新的关键词重新搜索' : '搜索资源',
    child: FilledButton(
      onPressed: () => unawaited(search()),
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Keeps the fields still when the label changes.
          const Opacity(opacity: 0, child: Text('重新搜索')),
          Text(searchBusy ? '重新搜索' : '搜索'),
        ],
      ),
    ),
  );

  bool get filtered =>
      [qualities, groups, languages, subtitleForms].any((e) => e.isNotEmpty) ||
      excludedProviders.isNotEmpty;

  Widget _filterBar(BuildContext context, ResourceResults results) {
    final background = Material.of(context).color!;
    return ColoredBox(
      color: background,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: pageGutter),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _filterHeading(context, results),
            const SizedBox(height: Gap.sm),
            // What undoes the filters stays in reach when the menus are too
            // wide to show at once.
            Row(
              children: [
                Flexible(
                  child: ScrollEdgeFade(
                    axis: Axis.horizontal,
                    color: background,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        spacing: Gap.sm,
                        children: [
                          _providerMenu(context),
                          _qualityMenu(results),
                          _groupMenu(results),
                          _subtitleMenu(results),
                        ],
                      ),
                    ),
                  ),
                ),
                if (filtered) ..._filterResets(results),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// The kind switch, the filtered count and batch download.
  Widget _filterHeading(BuildContext context, ResourceResults results) {
    final small = Theme.of(context).textTheme.bodySmall;
    return Row(
      children: [
        SizedBox(
          width: 4 * 96,
          child: MelonSegmentedControl<ResourceFamily>(
            key: const ValueKey('resource-filter-kind'),
            semanticLabel: '资源类型',
            options: {
              for (final value in ResourceFamily.values)
                value: '${value.label} ${results.kindCounts[value]}',
            },
            value: kind,
            onChanged: (value) => changeForm(() => kind = value),
          ),
        ),
        const Spacer(),
        if (filtered)
          Text(
            '筛选后 ${results.visible.length} 条',
            style: small?.copyWith(fontFeatures: tabularFigures),
          ),
        if (state.terms != null && !results.grouping) ...[
          const SizedBox(width: Gap.sm),
          Tooltip(
            message: '搜索全部集数，按字幕组选择要下载的集数',
            child: TextButton.icon(
              onPressed: () {
                episodeQuery.clear();
                unawaited(search());
              },
              icon: const Icon(Icons.download_rounded, size: IconSize.control),
              label: const Text('批量下载'),
            ),
          ),
        ],
      ],
    );
  }

  Widget _providerMenu(BuildContext context) {
    final sources = state.sites;
    final providerWarning = sources.any(
      (provider) => const [
        SearchStatus.error,
        SearchStatus.partial,
      ].contains(provider.status),
    );
    final shownProviders = sources
        .where((provider) => !excludedProviders.contains(provider.sourceId))
        .length;
    return MelonFilterMenu<String>(
      key: const ValueKey('resource-filter-providers'),
      label: '资源站',
      icon: Icons.public_rounded,
      active: excludedProviders.isNotEmpty,
      summary: '$shownProviders / ${sources.length}',
      warning: providerWarning,
      tooltip: providerWarning ? '有资源站搜索失败，打开查看' : '显示或隐藏资源站的结果',
      sections: [
        MelonFilterSection([
          for (final provider in sources)
            MelonFilterOption(
              provider.sourceId,
              provider.sourceName,
              detail: resourceProviderStatus(provider),
              detailColor: switch (provider.status) {
                SearchStatus.error => toneColor(context, NoticeTone.failed),
                SearchStatus.partial => toneColor(context, NoticeTone.warning),
                _ => null,
              },
            ),
        ], title: sources.isEmpty ? '搜索后显示资源站' : null),
      ],
      selected: {
        for (final provider in sources)
          if (!excludedProviders.contains(provider.sourceId)) provider.sourceId,
      },
      onToggle: (id, selected) => changeForm(
        () =>
            selected ? excludedProviders.remove(id) : excludedProviders.add(id),
      ),
      actions: [
        if (excludedProviders.isNotEmpty)
          ('全部显示', () => changeForm(excludedProviders.clear)),
      ],
    );
  }

  Widget _qualityMenu(ResourceResults results) => MelonFilterMenu<String>(
    key: const ValueKey('resource-filter-quality'),
    label: '画质',
    icon: Icons.high_quality_outlined,
    summary: summary(qualities, resourceQualities),
    tooltip: '按画质筛选',
    sections: [
      MelonFilterSection([
        for (final value in resourceQualities)
          _countedOption(value, results.qualityCounts),
      ]),
    ],
    selected: qualities,
    onToggle: (value, on) => toggle(qualities, value, on),
    actions: [
      if (qualities.isNotEmpty) ('清除', () => changeForm(qualities.clear)),
    ],
  );

  Widget _groupMenu(ResourceResults results) => MelonFilterMenu<String>(
    key: const ValueKey('resource-filter-groups'),
    label: '字幕组',
    icon: Icons.groups_outlined,
    summary: summary(groups, results.groupNames),
    tooltip: '按字幕组筛选，拖动设置偏好字幕组',
    sections: const [],
    panel: GroupFilterPanel(
      prefs: controller.playback.settings,
      names: results.groupNames,
      counts: results.groupCounts,
      selected: groups,
      onToggle: toggleGroup,
      onSelect: (names) => changeForm(
        () => groups
          ..clear()
          ..addAll(names),
      ),
    ),
    selected: groups,
    onToggle: toggleGroup,
    actions: [if (groups.isNotEmpty) ('清除', () => changeForm(groups.clear))],
  );

  Widget _subtitleMenu(ResourceResults results) => MelonFilterMenu<String>(
    key: const ValueKey('resource-filter-language'),
    label: '字幕',
    icon: Icons.subtitles_outlined,
    active: languages.isNotEmpty || subtitleForms.isNotEmpty,
    summary: summary({...languages, ...subtitleForms}, resourceSubtitleChoices),
    tooltip: '按字幕语言和能否关闭筛选',
    sections: subtitleFilterSections(
      (value, label, help) => MelonFilterOption(
        value,
        label,
        help: help,
        detail: '${results.subtitleCounts[value] ?? 0}',
        enabled: (results.subtitleCounts[value] ?? 0) > 0,
      ),
    ),
    selected: {...languages, ...subtitleForms},
    onToggle: (value, on) => toggle(
      resourceSubtitleForms.contains(value) ? subtitleForms : languages,
      value,
      on,
    ),
    actions: [
      if (languages.isNotEmpty || subtitleForms.isNotEmpty)
        (
          '清除',
          () => changeForm(() {
            languages.clear();
            subtitleForms.clear();
          }),
        ),
    ],
  );

  List<Widget> _filterResets(ResourceResults results) => [
    const SizedBox(width: Gap.md),
    TextButton(onPressed: clearFilters, child: const Text('清除筛选')),
    if (results.unstatedCount > 0)
      Tooltip(
        message: '标题里没写所选的画质、字幕组或字幕，不确定是否符合',
        child: TextButton(
          onPressed: () => changeForm(() => showUnstated = !showUnstated),
          child: Text(
            showUnstated ? '隐藏未标明的' : '显示 ${results.unstatedCount} 个未标明的',
          ),
        ),
      ),
  ];

  /// The column headings of the result table, shown when it is wide.
  Widget _tableHeader(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall;
    return LayoutBuilder(
      builder: (context, constraints) =>
          constraints.maxWidth < resourceTableWidth
          ? const SizedBox.shrink()
          : Material(
              color: scheme.surface,
              borderRadius: BorderRadius.vertical(
                top: panelBorderRadius.topLeft,
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  Gap.lg,
                  Gap.md,
                  Gap.lg,
                  Gap.sm,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '资源',
                        style: small?.copyWith(fontSize: FontSize.small),
                      ),
                    ),
                    for (final (label, width) in [
                      ('来源', resourceGroupColumnWidth),
                      ('大小', resourceSizeColumnWidth),
                      ('发布', resourceDateColumnWidth),
                    ]) ...[
                      const SizedBox(width: Gap.md),
                      SizedBox(
                        width: width,
                        child: Text(
                          label,
                          style: small?.copyWith(fontSize: FontSize.small),
                        ),
                      ),
                    ],
                    SizedBox(width: Gap.sm + resourceActionsWidth(wide: true)),
                  ],
                ),
              ),
            ),
    );
  }

  /// Why no result shows, with the action that brings some back.
  Widget _emptyResults(ResourceResults results) {
    final candidates = state.candidates;
    final sources = state.sites;
    final allProvidersExcluded =
        sources.isNotEmpty &&
        sources.every(
          (provider) => excludedProviders.contains(provider.sourceId),
        );
    if (_noSources) {
      return EmptyState(
        text: '没有可用的资源站',
        detail: '启用在线源或资源站后再搜索',
        action: widget.onOpenSources,
        actionLabel: '打开数据源',
      );
    }
    if (results.visible.isEmpty &&
        (allProvidersExcluded || !searchBusy || candidates.isNotEmpty)) {
      return _noResults(results, allProvidersExcluded: allProvidersExcluded);
    }
    // Rows in the table's shape hold the place of results to come.
    if (results.visible.isEmpty && candidates.isEmpty) {
      return DelayedBusy(
        busy: true,
        builder: (context, shown) => SkeletonGroup(
          label: '正在搜索资源',
          shown: shown,
          child: const _ResultsSkeleton(),
        ),
      );
    }
    return const SizedBox.shrink();
  }

  /// Every site turned off on the Sources page: nothing was searched. A
  /// site waiting on verification or an update is on, and shows its own
  /// row above.
  bool get _noSources =>
      state.terms != null &&
      !searchBusy &&
      state.candidates.isEmpty &&
      controller.sources.instances.every(
        (rule) => controller.sources.status(rule.id) == SourceHealth.disabled,
      );

  EmptyState _noResults(
    ResourceResults results, {
    required bool allProvidersExcluded,
  }) {
    final unstated = results.unstatedCount;
    if (allProvidersExcluded) {
      return EmptyState(
        text: '已隐藏全部资源站的结果',
        action: () => changeForm(excludedProviders.clear),
        actionLabel: '显示全部资源站',
      );
    }
    if (results.matching.isNotEmpty) {
      return EmptyState(
        text: '此分类暂无资源',
        action: () => changeForm(() => kind = ResourceFamily.all),
        actionLabel: '查看全部',
      );
    }
    if (unstated > 0) {
      return EmptyState(
        text: '没有标明符合筛选的资源',
        action: () => changeForm(() => showUnstated = true),
        actionLabel: '显示 $unstated 个未标明的',
      );
    }
    if (state.candidates.isNotEmpty) {
      return EmptyState(
        text: '没有符合筛选条件的资源',
        action: clearFilters,
        actionLabel: '清除筛选',
      );
    }
    final sources = state.sites;
    final providersFailed =
        sources.isNotEmpty &&
        sources.every((e) => e.status == SearchStatus.error);
    final byEpisode = !providersFailed && episodeQuery.text.isNotEmpty;
    return EmptyState(
      text: providersFailed
          ? '资源站暂时无法连接'
          : byEpisode
          ? '没有找到资源，试试其他名称或清空集数关键词'
          : '没有找到资源，试试其他名称',
      action: () {
        if (byEpisode) episodeQuery.clear();
        unawaited(search());
      },
      actionLabel: byEpisode ? '清空集数并搜索' : '重新搜索',
    );
  }

  Widget _resultRow(ResourceResults results, ResourceMember member) {
    final (candidate, info, target) = member;
    final expanded = expandedTitles.contains(candidate.id);
    final chapter = target ?? searched;
    return ResourceResultRow(
      candidate: candidate,
      info: info,
      expanded: expanded,
      onExpand: () => toggleExpanded(candidate.id),
      notes: [
        ...notesOf(candidate),
        ...results.unstated(candidate),
        if (target != null && target.sort != info.episode) '对应${target.label}',
      ],
      warnings: [
        ...warningsOf(candidate),
        if (!results.belongs(member)) '未对应本作剧集',
      ],
      recommended: candidate.id == results.recommendedId,
      playing: opening == candidate.id,
      onPlay: playable(candidate, chapter) && opening != candidate.id
          ? () => play(candidate, chapter!)
          : null,
      error: downloadErrors[candidate.id],
      download: switch (candidate.target) {
        ReleaseTarget() ||
        OnlineTarget(ref: _?) => (wide) => ResourceDownloadButton(
          adding: adding.contains(candidate.id),
          task: taskOf(candidate),
          failed: downloadErrors.containsKey(candidate.id),
          showLabel: wide,
          onPressed: () => downloadOne(candidate, episode: target),
        ),
        OnlineTarget(ref: null) || DownloadTarget() => null,
      },
    );
  }

  /// A release of an expanded series, showing what sets it apart.
  Widget _memberRow(ResourceMember member, bool wide) {
    final (candidate, info, target) = member;
    final release = (candidate.target as ReleaseTarget).candidate.release;
    final expanded = expandedTitles.contains(candidate.id);
    return ResourceEpisodeRow(
      label: target == null
          ? info.batch
                ? '合集 ${info.episodeLabel}'
                : info.episodeLabel!
          : target.numberedApart
          ? target.label
          : '第 ${target.number.padLeft(2, '0')} 话',
      wide: wide,
      title: info.title,
      detailUrl: release.detailUrl,
      expanded: expanded,
      onExpand: () => toggleExpanded(candidate.id),
      notes: [
        if (target != null && target.sort != info.episode)
          '标题为${info.episodeLabel}',
      ],
      warnings: [...info.warnings, ...warningsOf(candidate)],
      size: resourceSizeLabel(release, ByteUnitsScope.of(context)),
      date: resourceDateLabel(release),
      error: downloadErrors[candidate.id],
      download: ResourceDownloadButton(
        adding: adding.contains(candidate.id),
        task: taskOf(candidate),
        failed: downloadErrors.containsKey(candidate.id),
        showLabel: wide,
        onPressed: () => downloadOne(candidate, episode: target),
      ),
      play: playable(candidate, target)
          ? ResourcePlayButton(
              onPressed: opening == candidate.id
                  ? null
                  : () => play(candidate, target!),
              instant: candidate.instant,
              playing: opening == candidate.id,
              showLabel: wide,
            )
          : null,
    );
  }

  Widget _seriesRow(ResourceResults results, ResourceEntry entry) {
    // A series in several versions shows one at a time, the best-ranked
    // first.
    final versions = entry.versions;
    final version = versions.containsKey(versionOf[entry.key])
        ? versionOf[entry.key]!
        : versions.keys.first;
    final shown = versions[version]!;
    final (best, info, _) = shown.first;
    final options = results.downloadOptions(shown);
    final each = results.releasesByEpisode(shown);
    final bytes = totalReleaseBytes([for (final (c, _) in each.values) c]);
    final expanded = expandedTitles.contains(entry.key);
    final several = versions.length > 1;
    void choose(String name) =>
        changeForm(() => versionOf[entry.key] = name, refilter: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ResourceSeriesRow(
          candidate: best,
          info: info,
          labels: several ? seriesVersionLabels(info, versions.keys) : null,
          title: resourceSeriesTitle(info),
          group: resourceGroupLabel(info),
          coverage: '第 ${episodeSpans(each.keys)} 话',
          size: bytes == null
              ? '—'
              : resourceBytesLabel(bytes, ByteUnitsScope.of(context)),
          date: latestReleaseDate(shown) ?? '—',
          expanded: expanded,
          onExpand: () => toggleExpanded(entry.key),
          recommended: entry.members.first.$1.id == results.recommendedId,
          notes: [
            if (controller.state.remembered?.affinity(best) == 2) '上次选择',
            if (several) '${versions.length} 个版本',
            ...results.unstated(best),
          ],
          warnings: [
            if (options.isEmpty) '未对应本作剧集',
            ...failedNote(options.values),
          ],
          action: (wide) => ResourceBatchButton(
            showLabel: wide,
            added:
                options.isNotEmpty &&
                options.values.every((candidate) => taskOf(candidate) != null),
            onPressed: options.isEmpty
                ? null
                : () => _downloadSeries(
                    results,
                    entry,
                    version: version,
                    onVersion: choose,
                  ),
          ),
        ),
        MotionReveal(
          visible: expanded,
          childBuilder: (_) {
            final members = results.inEpisodeOrder(shown);
            return ResourceEpisodePanel(
              rows: (wide) => [
                if (several)
                  _VersionPicker(
                    versions: versions.keys,
                    value: version,
                    onChanged: choose,
                  ),
                for (final member in members) _memberRow(member, wide),
              ],
            );
          },
        ),
      ],
    );
  }

  /// Lets the user download a range of [entry], starting at [version].
  Future<void> _downloadSeries(
    ResourceResults results,
    ResourceEntry entry, {
    required String version,
    required ValueChanged<String> onVersion,
  }) {
    final versions = entry.versions;
    final (best, info, _) = versions[version]!.first;
    final several = versions.length > 1;
    final qualities = {for (final member in entry.members) member.$2.quality};
    return downloadRange(
      {
        for (final MapEntry(key: name, value: members) in versions.entries)
          if (results.downloadOptions(members) case final options
              when options.isNotEmpty)
            name: options,
      },
      version: version,
      onVersion: onVersion,
      title: [
        resourceGroupLabel(info),
        resourceSeriesTitle(info),
      ].where((e) => e.isNotEmpty).join('  '),
      source: [
        best.providerLabel ?? best.provider,
        if (qualities.length == 1) ?info.quality,
        if (!several) ...[...info.languages, ...info.subtitleForms],
      ].join('  '),
    );
  }

  /// An online subject: its entries, read when first needed, are its
  /// episodes, by line.
  Widget _onlineRow(ResourceResults results, ResourceMember member) {
    final candidate = member.$1;
    final id = candidate.id;
    final expanded = expandedTitles.contains(id);
    final future = expanded
        ? parts[id] ??= controller.entries(candidate)
        : parts[id];
    return FutureBuilder<List<SourceEpisode>>(
      future: future,
      builder: (context, snapshot) => _onlineSeries(
        results,
        member,
        snapshot,
        expanded: expanded,
        loading:
            future != null && snapshot.connectionState != ConnectionState.done,
      ),
    );
  }

  Widget _onlineSeries(
    ResourceResults results,
    ResourceMember member,
    AsyncSnapshot<List<SourceEpisode>> snapshot, {
    required bool expanded,
    required bool loading,
  }) {
    final (candidate, info, _) = member;
    final id = candidate.id;
    final rows = snapshot.data;
    final lines = rows == null
        ? null
        : onlineLines(candidate, rows, subject: subject, searched: searched);
    final matched = {
      for (final items in lines?.values ?? const <List<OnlinePart>>[])
        for (final (_, _, target) in items) ?target?.sort,
    };
    final options = lines?.values
        .map(onlineLineOptions)
        .fold(<int, PlayCandidate>{}, (a, b) => b.length > a.length ? b : a);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ResourceSeriesRow(
          candidate: candidate,
          info: info,
          title: info.displayTitle,
          group: candidate.line,
          coverage: rows == null
              ? null
              : searched == null && matched.isNotEmpty
              ? '第 ${episodeSpans(matched)} 话'
              : '${rows.length} 个条目',
          notes: [...notesOf(candidate), ...results.unstated(candidate)],
          warnings: [
            ...warningsOf(candidate),
            ...failedNote([
              for (final items in lines?.values ?? const <List<OnlinePart>>[])
                for (final (entry, _, _) in items) entry,
            ]),
          ],
          recommended: id == results.recommendedId,
          expanded: expanded,
          onExpand: () => toggleExpanded(id),
          action: searched != null
              ? null
              : (wide) => ResourceBatchButton(
                  showLabel: wide,
                  loading: loading,
                  added:
                      options != null &&
                      options.isNotEmpty &&
                      options.values.every((part) => taskOf(part) != null),
                  onPressed: options != null && options.isEmpty
                      ? null
                      : () => downloadOnline(candidate),
                ),
        ),
        MotionReveal(
          visible: expanded,
          childBuilder: (_) => ResourceEpisodePanel(
            rows: (wide) => _onlineEntries(candidate, snapshot, lines, wide),
          ),
        ),
      ],
    );
  }

  /// The expanded rows of an online subject: why it has none yet, or its
  /// entries under each line's name.
  List<Widget> _onlineEntries(
    PlayCandidate candidate,
    AsyncSnapshot<List<SourceEpisode>> snapshot,
    Map<String, List<OnlinePart>>? lines,
    bool wide,
  ) {
    final rows = snapshot.data;
    if (snapshot.hasError) {
      return [
        _onlineNotice(
          InlineIssue(
            '读取失败：${errorMessage(snapshot.error!)}',
            onRetry: () => setState(() => parts.remove(candidate.id)),
          ),
        ),
      ];
    }
    if (rows == null) {
      return [
        _onlineNotice(
          const Align(
            alignment: Alignment.centerLeft,
            child: SizedBox(width: 160, child: ProgressLine(height: 2)),
          ),
        ),
      ];
    }
    if (rows.isEmpty) {
      return const [
        Padding(
          padding: EdgeInsets.fromLTRB(resourceDetailInset, 0, Gap.sm, 0),
          child: EmptyState.compact(text: '没有可播放的条目', center: false),
        ),
      ];
    }
    return [
      for (final MapEntry(key: name, value: items) in lines!.entries) ...[
        if (lines.length > 1) _onlineLine(candidate, name, items),
        for (final item in items) _onlinePart(item, wide),
      ],
    ];
  }

  Widget _onlineNotice(Widget child) => Padding(
    padding: const EdgeInsets.fromLTRB(
      resourceDetailInset,
      Gap.sm,
      Gap.sm,
      Gap.sm,
    ),
    child: child,
  );

  Widget _onlineLine(
    PlayCandidate candidate,
    String name,
    List<OnlinePart> items,
  ) {
    final theme = Theme.of(context);
    final options = onlineLineOptions(items);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        resourceDetailInset,
        Gap.xs,
        Gap.sm,
        0,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              name.isEmpty ? '默认线路' : name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
          if (searched == null && options.length > 1)
            TextButton.icon(
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              onPressed: () => downloadRange(
                {'': options},
                title: candidate.title,
                source: [candidate.sourceLabel, name].join('  '),
              ),
              icon: const Icon(Icons.download_rounded, size: IconSize.small),
              label: const Text('批量下载'),
            ),
        ],
      ),
    );
  }

  Widget _onlinePart(OnlinePart part, bool wide) {
    final (entry, item, target) = part;
    return ResourceEpisodeRow(
      label: item.label,
      wide: wide,
      notes: [if (searched != null) '作为${searched!.label}', ?item.description],
      warnings: [if (target == null) '未对应本作剧集'],
      error: downloadErrors[entry.id],
      download: target == null
          ? null
          : ResourceDownloadButton(
              adding: adding.contains(entry.id),
              task: taskOf(entry),
              failed: downloadErrors.containsKey(entry.id),
              showLabel: wide,
              onPressed: () => downloadOne(entry, episode: target),
            ),
      play: target == null
          ? null
          : ResourcePlayButton(
              onPressed: opening == entry.id ? null : () => play(entry, target),
              instant: true,
              playing: opening == entry.id,
              showLabel: wide,
            ),
    );
  }
}

MelonFilterOption<String> _countedOption(
  String value,
  Map<String, int> counts,
) => MelonFilterOption(
  value,
  value,
  detail: '${counts[value] ?? 0}',
  enabled: (counts[value] ?? 0) > 0,
);

/// The subject's cover and title with the episode searched, then the
/// host's actions.
class _SubjectHeading extends StatelessWidget {
  const _SubjectHeading({
    required this.subject,
    required this.episode,
    required this.actions,
  });
  final Subject? subject;
  final Episode? episode;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final subject = this.subject;
    final episode = this.episode;
    return Row(
      children: [
        CoverFrame(
          radius: badgeBorderRadius,
          child: SizedBox.fromSize(
            size: CoverSize.compact,
            child: SubjectCover(
              url: subject?.coverUrl,
              title: subject?.title ?? '未命名',
              id: subject?.id ?? 0,
            ),
          ),
        ),
        const SizedBox(width: Gap.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                subject?.title ?? '未命名',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (episode != null) ...[
                const SizedBox(height: Gap.xxs),
                Text(
                  episode.label,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
        ...actions,
      ],
    );
  }
}

/// Switches the version of a series shown.
class _VersionPicker extends StatelessWidget {
  const _VersionPicker({
    required this.versions,
    required this.value,
    required this.onChanged,
  });
  final Iterable<String> versions;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      resourceDetailInset,
      Gap.sm,
      Gap.sm,
      Gap.xs,
    ),
    child: Row(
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
    ),
  );
}

class _PinnedBar extends SliverPersistentHeaderDelegate {
  const _PinnedBar({required this.height, required this.child});
  final double height;
  final Widget child;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  /// Results scrolled under the bar draw a line and a soft shadow under it.
  /// A pinned header only reports [overlaps] under another pinned header, so
  /// its own scrolled-past offset tells too.
  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlaps) {
    final under = overlaps || shrinkOffset > 0;
    final scheme = Theme.of(context).colorScheme;
    final shadow = Theme.of(context).shadowColor;
    return AnimatedContainer(
      duration: motionDuration(context, 150),
      curve: MotionCurves.fade,
      // Behind the bar's own background, so only the part below it shows.
      decoration: BoxDecoration(
        boxShadow: [
          BoxShadow(
            color: shadow.withValues(alpha: under ? shadow.a * 2 : 0),
            blurRadius: 10,
            offset: const Offset(0, 6),
            spreadRadius: -8,
          ),
        ],
      ),
      foregroundDecoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: under
                ? scheme.outlineVariant
                : scheme.outlineVariant.withValues(alpha: 0),
          ),
        ),
      ),
      child: SizedBox.expand(child: child),
    );
  }

  @override
  bool shouldRebuild(_PinnedBar oldDelegate) =>
      height != oldDelegate.height || child != oldDelegate.child;
}

/// Result rows still loading: title, tags and the table's columns in grey.
class _ResultsSkeleton extends StatelessWidget {
  const _ResultsSkeleton();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= resourceTableWidth;
      final title = (constraints.maxWidth - 360).clamp(120.0, 420.0);
      return Material(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: panelBorderRadius,
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (final (i, share) in const [1.0, .8, .9, .65, .75].indexed) ...[
              if (i > 0) const InsetDivider(),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  Gap.lg,
                  Gap.md,
                  Gap.lg,
                  Gap.md,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SkeletonBlock(width: title * share, height: 14),
                          const SizedBox(height: Gap.sm),
                          const Row(
                            children: [
                              SkeletonBlock(width: 28, height: 16),
                              SizedBox(width: Gap.xs),
                              SkeletonBlock(width: 52, height: 16),
                              SizedBox(width: Gap.xs),
                              SkeletonBlock(width: 40, height: 16),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (wide)
                      for (final width in [
                        resourceGroupColumnWidth,
                        resourceSizeColumnWidth,
                        resourceDateColumnWidth,
                      ]) ...[
                        const SizedBox(width: Gap.md),
                        SizedBox(
                          width: width,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: SkeletonBlock(width: width * .6, height: 12),
                          ),
                        ),
                      ],
                    SizedBox(width: Gap.sm + resourceActionsWidth(wide: wide)),
                  ],
                ),
              ),
            ],
          ],
        ),
      );
    },
  );
}
