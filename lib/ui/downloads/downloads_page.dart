import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_log.dart';
import '../../core/file_manager.dart';
import '../../core/notices.dart';
import '../../domain/catalog.dart';
import '../../domain/transfer.dart';
import '../../features/acquisition/title_matching.dart';
import '../../features/downloads/cache_selection.dart';
import '../../features/downloads/downloads_controller.dart';
import '../../features/subscriptions/subscription_controller.dart';
import '../core/action_feedback.dart';
import '../core/byte_units.dart';
import '../core/context_menu.dart';
import '../core/cut_text.dart';
import '../core/dialogs.dart';
import '../core/motion.dart';
import '../core/overlay_glass.dart';
import '../core/page_widgets.dart';
import '../core/press.dart';
import '../core/rolling_text.dart';
import '../core/selection_controls.dart';
import '../core/subject_cover.dart';
import '../core/theme.dart';
import '../core/tone.dart';
import '../subscriptions/open_subscription.dart';
import '../subscriptions/subscription_dialogs.dart';
import 'cache_rows.dart';
import 'cache_selection_bar.dart';
import 'download_labels.dart';
import 'download_task_widgets.dart';

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({
    super.key,
    required this.downloads,
    required this.onExplore,
    required this.onPlay,
    required this.onError,
    required this.subjectOf,
    required this.onPlaySubject,
    required this.hasProgress,
    required this.onOpenSubject,
    required this.subscriptions,
    required this.preferredGroups,
    required this.onOpenNetworkSettings,
  });
  final DownloadsController downloads;
  final VoidCallback onExplore;
  final void Function(String, String?) onPlay;
  final ValueChanged<String> onError;

  /// The subject a group of tasks belongs to, for its title and episodes.
  final Future<Subject> Function(int id) subjectOf;

  /// Watches a subject's cache from where it was left.
  final Future<void> Function(Subject) onPlaySubject;

  /// Whether an episode of the subject was played before.
  final Future<bool> Function(int id) hasProgress;
  final ValueChanged<int> onOpenSubject;

  /// Subscribed shows show their state on their entry, and a show waiting
  /// for its first episode has an entry of its own.
  final SubscriptionController subscriptions;
  final List<String> Function() preferredGroups;

  /// Settings › 网络, offered when a BT download finds no peer.
  final VoidCallback onOpenNetworkSettings;
  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  late final _changes = Listenable.merge([
    widget.downloads.snapshot,
    widget.subscriptions,
  ]);
  String filter = '全部';
  String statusFilter = '全部状态';

  /// The entries opened to their rows, by [_entryOf].
  final expanded = <String>{};
  final subjects = <int, Subject>{};
  final played = <int>{};
  final _requested = <int>{};
  final _retryTimers = <int, Timer>{};
  final _episodeFileCache =
      <(int, String, int?, int), Map<int, DownloadFile>>{};

  /// The entries each group of the list showed last, by id.
  final shown = <String, Set<String>>{};

  /// Rows picked to delete together; only rows of open entries stay picked.
  final selection = CacheSelection();

  /// Takes the keyboard for the picks made with the pointer.
  final _keys = FocusNode(skipTraversal: true);

  /// Tasks being deleted, dimmed until they go.
  final _deleting = <String>{};

  /// The entries each group showed last, in order.
  final _lastShown = <String, List<List<DownloadTask>>>{};

  /// Entries just deleted, by id, with where they stood: kept folding away
  /// until their timer ends, so the ones below close up behind them instead
  /// of jumping.
  final _leaving =
      <
        String,
        ({String group, List<DownloadTask> tasks, int index, Timer timer})
      >{};

  @override
  void dispose() {
    for (final timer in [
      ..._retryTimers.values,
      ..._leaving.values.map((entry) => entry.timer),
    ]) {
      timer.cancel();
    }
    _keys.dispose();
    super.dispose();
  }

  Map<int, DownloadFile> _episodeFilesFor(Subject subject, DownloadTask task) {
    final key = (subject.id, task.id, task.episodeId, task.files.length);
    return _episodeFileCache[key] ??= episodeFiles(subject, task);
  }

  void _loadSubject(int id) {
    if (!_requested.add(id)) return;
    unawaited(
      widget
          .subjectOf(id)
          .then(
            (subject) {
              _retryTimers.remove(id)?.cancel();
              if (mounted) setState(() => subjects[id] = subject);
            },
            onError: (Object error, StackTrace stack) {
              appLog.ignored('读取缓存页的番剧信息', error, stack);
              if (!mounted) return;
              // Offline: a rebuild a minute on asks again.
              _retryTimers[id]?.cancel();
              _retryTimers[id] = Timer(const Duration(minutes: 1), () {
                _retryTimers.remove(id);
                _requested.remove(id);
              });
            },
          ),
    );
    unawaited(
      widget
          .hasProgress(id)
          .then(
            (value) {
              if (value && mounted) setState(() => played.add(id));
            },
            onError: (Object error, StackTrace stack) {
              widget.onError(appLog.failed('读取观看进度', error, stack));
            },
          ),
    );
  }

  /// Runs [action], which the log calls [doing], and reports its failure.
  Future<void> _perform(String doing, Future<void> Function() action) async {
    try {
      await action();
    } on Object catch (e, stack) {
      widget.onError(appLog.failed(doing, e, stack));
    }
  }

  /// How much the confirmation says goes: [bytes] of files, in [count]
  /// videos when there are several.
  String _scope(int bytes, {int count = 1}) {
    final size = ByteUnitsScope.of(context).format(bytes);
    if (bytes <= 0) return count > 1 ? '共 $count 个视频' : '';
    return count > 1 ? '共 $count 个视频，$size' : '共 $size';
  }

  Future<void> _remove(DownloadTask task) async {
    final scope = _scope(task.totalBytes, count: task.videos.length);
    final remove = await ConfirmDialog(
      title: '删除缓存？',
      message: [
        '将删除下载任务及本机缓存文件：${task.title}',
        if (scope.isNotEmpty) scope,
      ].join('\n'),
      confirmLabel: '删除',
      destructive: true,
    ).show(context);
    if (remove) await _removeAll([task.id], const {});
  }

  /// Deletes one video of a finished batch.
  Future<void> _removeFile(DownloadTask task, DownloadFile file) async {
    final remove = await ConfirmDialog(
      title: '删除这个视频？',
      message: [
        '将删除本机文件：${file.name}',
        if (file.size > 0) _scope(file.size),
        if (task.seeds) '删除后这个合集不再做种，其余视频仍可观看',
      ].join('\n'),
      confirmLabel: '删除',
      destructive: true,
    ).show(context);
    if (remove) {
      await _removeAll(const [], {
        task.id: {file.id},
      });
    }
  }

  /// Deletes every cache of an entry.
  Future<void> _removeEntry(String title, List<DownloadTask> tasks) async {
    final bytes = tasks.fold<int>(0, (sum, task) => sum + task.totalBytes);
    final remove = await ConfirmDialog(
      title: '删除这部番的全部缓存？',
      message: [
        '将删除「$title」的 ${tasks.length} 项缓存及其本机文件',
        if (bytes > 0) _scope(bytes),
      ].join('\n'),
      confirmLabel: '删除',
      destructive: true,
    ).show(context);
    if (remove) await _removeAll(tasks.map((task) => task.id), const {});
  }

  /// Deletes the picked rows; a batch whose videos are all picked goes as
  /// a whole.
  Future<void> _removeSelected(TransferSnapshot snapshot) async {
    final tasks = {for (final task in snapshot.tasks) task.id: task};
    final (tasks: whole, :files) = selection.resolve(tasks);
    final bytes = selection.bytes(tasks);
    final remove = await ConfirmDialog(
      title: '删除所选缓存？',
      message: [
        '将删除所选的 ${selection.length} 项及其本机缓存文件',
        if (bytes > 0) _scope(bytes),
        if (files.keys.any((id) => tasks[id]!.seeds)) '删除合集中的部分视频后，该合集不再做种',
      ].join('\n'),
      confirmLabel: '删除',
      destructive: true,
    ).show(context);
    if (!remove || !mounted) return;
    setState(selection.clear);
    await _removeAll(whole, files);
  }

  /// Dims what is being deleted until it goes. One that fails leaves the
  /// others to be deleted, and is reported.
  Future<void> _removeAll(
    Iterable<String> tasks,
    Map<String, Set<String>> files,
  ) async {
    if (!mounted) return;
    final whole = tasks.toSet();
    setState(() => _deleting.addAll({...whole, ...files.keys}));
    String? failure;
    void failed(Object error, StackTrace stack) {
      final issue = appLog.failed('删除缓存', error, stack);
      failure ??= issue;
    }

    for (final id in whole) {
      try {
        await widget.downloads.remove(id);
      } on Object catch (e, stack) {
        failed(e, stack);
        _deleting.remove(id);
      }
    }
    // A batch keeps its other videos, so it shows again in full.
    for (final MapEntry(key: id, value: fileIds) in files.entries) {
      try {
        await widget.downloads.removeFiles(id, fileIds);
      } on Object catch (e, stack) {
        failed(e, stack);
      }
      _deleting.remove(id);
    }
    if (!mounted) return;
    setState(() {
      // Undims what failed or stays.
      return;
    });
    if (failure case final issue?) widget.onError(issue);
  }

  void _toggle(DownloadTask task) =>
      _perform('暂停或继续缓存', () => widget.downloads.toggle(task));

  Future<void> _openSubscription(int id) => switch (subjects[id]) {
    final subject? => showSubscription(
      context,
      controller: widget.subscriptions,
      subject: subject,
      preferredGroups: widget.preferredGroups(),
      onError: widget.onError,
    ),
    null => openSubscription(
      context,
      controller: widget.subscriptions,
      id: id,
      preferredGroups: widget.preferredGroups(),
      onError: widget.onError,
    ),
  };

  /// The subscription's state under the title, and its button beside the
  /// watch button; nothing for a show without one.
  (Widget, Widget)? _subscription(int? id) {
    final subscription = widget.subscriptions.subscriptions[id];
    if (id == null || subscription == null) return null;
    final (:text, :warn, :late) = subscriptionStatus(
      widget.subscriptions,
      subscription,
    );
    // An episode out late is something to know; failures need the user.
    final tone = !warn
        ? null
        : toneColor(context, late ? NoticeTone.warning : NoticeTone.failed);
    return (
      Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: tone),
      ),
      IconButton(
        tooltip: '订阅设置',
        onPressed: () => _openSubscription(id),
        color: tone ?? Theme.of(context).colorScheme.primary,
        icon: const Icon(
          Icons.notifications_active_rounded,
          size: IconSize.row,
        ),
      ),
    );
  }

  /// A click on a row: Ctrl or Cmd adds or removes it, Shift picks the rows
  /// from the last clicked one.
  void _click(String entry, List<CachePick> rows, CachePick pick) {
    final keys = HardwareKeyboard.instance;
    _pick(
      () => selection.click(
        entry,
        rows,
        pick,
        toggle: keys.isControlPressed || keys.isMetaPressed,
        range: keys.isShiftPressed,
      ),
    );
  }

  /// Changes the picks, which Esc and Delete then act on.
  void _pick(VoidCallback change) {
    setState(change);
    if (!_keys.hasFocus) _keys.requestFocus();
  }

  /// The menu of a row, a task or one video of a batch. On a row outside
  /// the picks it picks that row alone first; on one of several picks it
  /// acts on them all.
  Future<void> _rowMenu(
    Offset position,
    TransferSnapshot snapshot,
    String entry,
    DownloadTask task, [
    DownloadFile? file,
  ]) async {
    final pick = (task: task.id, file: file?.id);
    final pickable = file == null || task.complete;
    if (pickable && !selection.contains(pick)) {
      _pick(() => selection.only(entry, pick));
    }
    if (pickable && selection.length > 1) {
      final choice = await showContextMenu<String>(
        context,
        position: position,
        items: [
          contextMenuItem(
            'delete',
            '删除所选 ${selection.length} 项',
            destructive: true,
          ),
          contextMenuItem('clear', '取消选择'),
        ],
      );
      if (!mounted) return;
      switch (choice) {
        case 'clear':
          setState(selection.clear);
        case 'delete':
          await _removeSelected(snapshot);
      }
      return;
    }
    final batch = task.videos.length > 1;
    final blocked = playBlocked(task);
    final toggle = file == null ? task.toggle : null;
    final choice = await showContextMenu<String>(
      context,
      position: position,
      items: [
        if (file != null || !batch)
          contextMenuItem('play', '观看', enabled: blocked == null),
        if (toggle != null) contextMenuItem('toggle', toggleLabel(toggle)),
        if (task.files.isNotEmpty)
          contextMenuItem('reveal', showInFileManagerLabel),
        if (file == null || task.complete) ...[
          contextMenuDivider,
          contextMenuItem(
            'delete',
            file != null
                ? '删除这个视频'
                : batch
                ? '删除整个合集'
                : '删除',
            destructive: true,
          ),
        ],
      ],
    );
    if (!mounted) return;
    switch (choice) {
      case 'play':
        widget.onPlay(task.id, (file ?? task.videos.single).id);
      case 'toggle':
        _toggle(task);
      case 'reveal':
        await _perform('打开缓存所在的文件夹', () => widget.downloads.reveal(task));
      case 'delete' when file != null:
        await _removeFile(task, file);
      case 'delete':
        await _remove(task);
    }
  }

  /// The menu of an entry's card.
  Future<void> _entryMenu(
    Offset position,
    TransferSnapshot snapshot,
    String title,
    List<DownloadTask> tasks,
  ) async {
    final subjectId = tasks.first.subjectId;
    final subscribed = widget.subscriptions.subscriptions.containsKey(
      subjectId,
    );
    final choice = await showContextMenu<String>(
      context,
      position: position,
      items: [
        if (subjectId != null) contextMenuItem('subject', '番剧详情'),
        if (subscribed) contextMenuItem('subscription', '订阅设置'),
        if (subjectId != null) contextMenuDivider,
        contextMenuItem('delete', '删除全部缓存', destructive: true),
      ],
    );
    if (!mounted) return;
    switch (choice) {
      case 'subject':
        widget.onOpenSubject(subjectId!);
      case 'subscription':
        await _openSubscription(subjectId!);
      case 'delete':
        // Every cache of the show, also those the filters hide.
        await _removeEntry(
          title,
          subjectId == null ? tasks : snapshot.forSubject(subjectId),
        );
    }
  }

  /// The tasks the filters show.
  List<DownloadTask> _visible(List<DownloadTask> tasks) => tasks.where((t) {
    final category = switch (filter) {
      '进行中' => !t.complete,
      '已缓存' => t.complete,
      '订阅中' => widget.subscriptions.subscriptions.containsKey(t.subjectId),
      _ => true,
    };
    final status = switch (statusFilter) {
      '已暂停' => t.status == DownloadStatus.paused,
      '失败' => t.status == DownloadStatus.failed,
      '做种中' => t.status == DownloadStatus.seeding,
      _ => true,
    };
    return category && status;
  }).toList();

  /// Picks stay while their row shows: deleted rows, rows the filters hide
  /// and rows of closed entries are let go.
  void _prune(TransferSnapshot snapshot, List<DownloadTask> visible) {
    final activeSubjects = {
      for (final task in snapshot.tasks) ?task.subjectId,
      ...widget.subscriptions.subscriptions.keys,
    };
    subjects.removeWhere((id, _) => !activeSubjects.contains(id));
    played.removeWhere((id) => !activeSubjects.contains(id));
    _requested.removeWhere((id) => !activeSubjects.contains(id));
    _retryTimers.removeWhere((id, timer) {
      if (activeSubjects.contains(id)) return false;
      timer.cancel();
      return true;
    });
    if (_episodeFileCache.length > 256) _episodeFileCache.clear();
    final shownTasks = {
      for (final task in visible)
        if (expanded.contains(_entryOf(task))) task.id: task,
    };
    selection.retain((pick) {
      final task = shownTasks[pick.task];
      if (task == null) return false;
      return pick.file == null ||
          (task.complete && task.videos.any((video) => video.id == pick.file));
    });
  }

  @override
  Widget build(BuildContext context) => ShownListenableBuilder(
    listenable: _changes,
    builder: (context) {
      final snapshot = widget.downloads.snapshot.value;
      final visible = _visible(snapshot.tasks);
      _prune(snapshot, visible);
      final tasks = {for (final task in snapshot.tasks) task.id: task};
      void delete() => unawaited(_removeSelected(snapshot));
      void clear() => setState(selection.clear);
      return CallbackShortcuts(
        bindings: {
          if (!selection.isEmpty) ...{
            const SingleActivator(LogicalKeyboardKey.escape): clear,
            const SingleActivator(LogicalKeyboardKey.delete): delete,
            const SingleActivator(LogicalKeyboardKey.backspace): delete,
          },
        },
        child: Focus(
          focusNode: _keys,
          child: Stack(
            children: [
              Positioned.fill(child: _page(context, snapshot, visible)),
              Positioned(
                left: pageGutter,
                right: pageGutter,
                bottom: Gap.lg,
                child: Center(
                  child: CacheSelectionBar(
                    count: selection.length,
                    bytes: selection.bytes(tasks),
                    onDelete: delete,
                    onClear: clear,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _page(
    BuildContext context,
    TransferSnapshot snapshot,
    List<DownloadTask> visible,
  ) {
    final tasks = snapshot.tasks;
    final (:active, :cached) = _entries(visible);
    // Subscribed shows yet to cache anything have a group of their own;
    // the 订阅中 filter shows them with the subscribed shows' caches.
    final waiting = [
      if ((filter == '全部' || filter == '订阅中') && statusFilter == '全部状态')
        for (final subscription in widget.subscriptions.subscriptions.values)
          if (!tasks.any((task) => task.subjectId == subscription.subjectId))
            subscription,
    ];
    _noteLeaving({'进行中': active, '已缓存': cached});
    // Tasks deleted and gone need no dimming any more.
    _deleting.removeWhere((id) => !tasks.any((task) => task.id == id));
    // Each group's count leaves out entries folding away.
    final groups = [
      ('进行中', _withLeaving('进行中', active), const <Subscription>[], active),
      (
        '订阅中',
        const <List<DownloadTask>>[],
        waiting,
        const <List<DownloadTask>>[],
      ),
      ('已缓存', _withLeaving('已缓存', cached), const <Subscription>[], cached),
    ].where((group) => group.$2.isNotEmpty || group.$3.isNotEmpty).toList();
    final arriving = _arrivals(active: active, cached: cached);
    return PageScroll(
      // Clear of the selection bar.
      lift: CacheSelectionBar.shows(selection.length)
          ? ControlHeight.regular + Gap.md
          : 0,
      children: [
        const SectionTitle.page(title: '缓存'),
        _filters(context, tasks),
        // A transfer that could not start; the others work on.
        for (final issue in widget.downloads.downloads.failures.values)
          Padding(
            padding: const EdgeInsets.only(top: Gap.md),
            child: InlineIssue('$issue，这类缓存暂时不能下载或播放，重新启动应用后再试'),
          ),
        // The groups' titles bring their own.
        if (filter != '全部' || groups.isEmpty) const SizedBox(height: Gap.lg),
        for (final (name, entries, subscriptions, counted) in groups) ...[
          if (filter == '全部')
            SectionTitle(
              title: name,
              count: counted.length + subscriptions.length,
            ),
          for (final subscription in subscriptions)
            Padding(
              key: ValueKey('subscription:${subscription.subjectId}'),
              padding: const EdgeInsets.only(bottom: Gap.lg),
              child: _waiting(subscription),
            ),
          if (entries.isNotEmpty) _entryList(snapshot, entries, arriving),
        ],
        if (visible.isEmpty && waiting.isEmpty)
          EmptyState(
            text: tasks.isEmpty ? '还没有缓存' : '没有符合条件的任务',
            action: tasks.isEmpty
                ? widget.onExplore
                : () => setState(() {
                    filter = '全部';
                    statusFilter = '全部状态';
                  }),
            actionLabel: tasks.isEmpty ? '去探索' : '清除筛选',
          ),
        // Room to scroll the last rows out from under the selection bar.
        if (CacheSelectionBar.shows(selection.length))
          const SizedBox(height: 56),
      ],
    );
  }

  /// The [visible] tasks as entries, unfinished ones apart from those all
  /// cached.
  ({List<List<DownloadTask>> active, List<List<DownloadTask>> cached}) _entries(
    List<DownloadTask> visible,
  ) {
    // A subject's tasks, however they were cached, form one entry.
    final entries = <List<DownloadTask>>[];
    final bySubject = <int, List<DownloadTask>>{};
    for (final task in visible) {
      if (task.subjectId case final id?) {
        if (bySubject[id] case final entry?) {
          entry.add(task);
          continue;
        }
        entries.add(bySubject[id] = [task]);
      } else {
        entries.add([task]);
      }
    }
    final subscriptions = widget.subscriptions;
    bool complete(List<DownloadTask> entry) => entry.every((t) => t.complete);
    // Subscriptions needing the user lead their group.
    final warned = <int?, bool>{};
    bool warns(List<DownloadTask> entry) => warned[entry.first.subjectId] ??=
        switch (subscriptions.subscriptions[entry.first.subjectId]) {
          final subscription? => subscriptions.issueOf(subscription) != null,
          null => false,
        };
    List<List<DownloadTask>> leading(Iterable<List<DownloadTask>> group) => [
      ...group.where(warns),
      ...group.where((entry) => !warns(entry)),
    ];
    return (
      active: leading(entries.where((e) => !complete(e))),
      cached: leading(entries.where(complete)),
    );
  }

  /// Entries joining a group once the page shows some fade in, such as a
  /// task that finished moving to 已缓存.
  Set<String> _arrivals({
    required List<List<DownloadTask>> active,
    required List<List<DownloadTask>> cached,
  }) {
    final hadEntries = shown.values.any((ids) => ids.isNotEmpty);
    final arriving = <String>{};
    for (final (name, group) in [('进行中', active), ('已缓存', cached)]) {
      final ids = shown.putIfAbsent(name, () => {});
      final current = group.map(_entryId).toSet();
      if (hadEntries) arriving.addAll(current.difference(ids));
      ids
        ..clear()
        ..addAll(current);
    }
    return arriving;
  }

  /// The group and state filters, with the total speeds.
  Widget _filters(BuildContext context, List<DownloadTask> tasks) {
    final rates = transferRates(tasks, ByteUnitsScope.of(context));
    return Wrap(
      spacing: Gap.md,
      runSpacing: Gap.md,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        SizedBox(
          width: 386,
          child: MelonSegmentedControl<String>(
            options: const {
              '全部': '全部',
              '进行中': '进行中',
              '订阅中': '订阅中',
              '已缓存': '已缓存',
            },
            value: filter,
            onChanged: (value) => setState(() => filter = value),
          ),
        ),
        MelonChoiceMenu<String>(
          options: const {
            '全部状态': '全部状态',
            '已暂停': '已暂停',
            '失败': '需要重试',
            '做种中': '做种中',
          },
          value: statusFilter,
          onSelected: (value) => setState(() => statusFilter = value),
        ),
        for (final rate in rates)
          Text(
            rate,
            style: TextStyle(
              color: Theme.of(context).colorScheme.primary,
              fontSize: FontSize.small,
            ),
          ),
      ],
    );
  }

  /// Starts folding away the entries of each group in [groups] gone since
  /// the last build because they were deleted here; entries that left
  /// otherwise, such as by a filter, just go.
  void _noteLeaving(Map<String, List<List<DownloadTask>>> groups) {
    for (final MapEntry(key: group, value: entries) in groups.entries) {
      final ids = {for (final entry in entries) _entryId(entry)};
      for (final (index, entry) in (_lastShown[group] ?? const []).indexed) {
        final id = _entryId(entry);
        if (ids.contains(id) ||
            _leaving.containsKey(id) ||
            !entry.every((task) => _deleting.contains(task.id))) {
          continue;
        }
        _leaving[id] = (
          group: group,
          tasks: entry,
          index: index,
          timer: Timer(
            motionDuration(context, 260),
            () => setState(() => _leaving.remove(id)),
          ),
        );
      }
      _lastShown[group] = entries;
    }
  }

  /// [entries] with those of [group] folding away back in their places.
  List<List<DownloadTask>> _withLeaving(
    String group,
    List<List<DownloadTask>> entries,
  ) {
    final ids = {for (final entry in entries) _entryId(entry)};
    final leaving = [
      for (final MapEntry(key: id, :value) in _leaving.entries)
        if (value.group == group && !ids.contains(id)) value,
    ]..sort((a, b) => a.index.compareTo(b.index));
    final all = [...entries];
    for (final (group: _, :tasks, :index, timer: _) in leaving) {
      all.insert(index.clamp(0, all.length), tasks);
    }
    return all;
  }

  Widget _entryList(
    TransferSnapshot snapshot,
    List<List<DownloadTask>> entries,
    Set<String> arriving,
  ) {
    final indexByKey = <Key, int>{
      for (final (i, entry) in entries.indexed) ValueKey(_entryId(entry)): i,
    };
    return PageSliver(
      child: SliverList.builder(
        itemCount: entries.length,
        // Entries keep their state when others join or leave.
        findChildIndexCallback: (key) => indexByKey[key],
        itemBuilder: (context, index) {
          final entry = entries[index];
          final id = _entryId(entry);
          final leaving = _leaving.containsKey(id);
          final deleting =
              leaving || entry.any((task) => _deleting.contains(task.id));
          return MotionSlide(
            key: ValueKey(id),
            index: index,
            enter: arriving.contains(id),
            delay: motionStaggerDelay(index),
            child: MotionReveal(
              visible: !leaving,
              child: IgnorePointer(
                ignoring: deleting,
                child: AnimatedOpacity(
                  opacity: deleting ? Dim.stale : 1,
                  duration: motionOpacityDuration(context, 160),
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: Gap.lg),
                    child: _entry(snapshot, entry),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// A subject's entry keeps its subject's key as tasks join it.
  static String _entryOf(DownloadTask task) => switch (task.subjectId) {
    final id? => 'subject:$id',
    null => task.id,
  };

  static String _entryId(List<DownloadTask> tasks) => _entryOf(tasks.first);

  Widget _entry(TransferSnapshot snapshot, List<DownloadTask> tasks) {
    final subjectId = tasks.first.subjectId;
    if (subjectId != null) _loadSubject(subjectId);
    return _group(snapshot, subjects[subjectId], tasks);
  }

  /// Starts or continues watching an entry: the subject's cache from where
  /// it was left when the videos hold known episodes, else the only video or
  /// a choice of several.
  Widget _watchButton(Subject? subject, List<DownloadTask> tasks) {
    final ready = tasks.where((task) => playBlocked(task) == null).toList();
    final first = ready.firstOrNull;
    final episodic =
        subject != null &&
        ready.any((task) => _episodeFilesFor(subject, task).isNotEmpty);
    final choose = !episodic && first != null && first.videos.length > 1;
    final onPressed = first == null
        ? null
        : episodic
        ? () => _perform('播放缓存', () => widget.onPlaySubject(subject))
        : choose
        ? () => chooseDownloadVideo(context, first, widget.onPlay)
        : () => widget.onPlay(first.id, first.videos.single.id);
    final resume = subject != null && played.contains(subject.id);
    return Tooltip(
      message: first != null
          ? ''
          : tasks.length == 1
          ? playBlocked(tasks.single)!
          : '还没有可以观看的视频',
      child: FilledButton.icon(
        onPressed: onPressed,
        icon: const Icon(Icons.play_arrow_rounded, size: IconSize.control),
        label: Text(
          choose
              ? '选择视频'
              : resume
              ? '继续观看'
              : '开始观看',
        ),
      ),
    );
  }

  /// [tasks] in episode order; tasks of unknown episodes keep their order
  /// at the end.
  List<DownloadTask> _ordered(Subject? subject, List<DownloadTask> tasks) {
    if (subject == null) return tasks;
    final order = {
      for (final (index, episode) in subject.episodes.indexed)
        episode.id: index,
    };
    final indexed = tasks.indexed.toList()
      ..sort((a, b) {
        final byEpisode = (order[a.$2.episodeId] ?? order.length).compareTo(
          order[b.$2.episodeId] ?? order.length,
        );
        return byEpisode != 0 ? byEpisode : a.$1.compareTo(b.$1);
      });
    return [for (final (_, task) in indexed) task];
  }

  /// The episode a task holds, `合集` for a batch, `—` when unknown.
  static String _episodeLabel(Subject? subject, DownloadTask task) {
    final episode = switch (task.episodeId) {
      final id? => subject?.episode(id),
      null => null,
    };
    return episode?.label ?? (task.videos.length > 1 ? '合集' : '—');
  }

  /// A batch's videos in episode order, each with its episode's label.
  List<(DownloadFile, String)> _batchVideos(
    Subject? subject,
    DownloadTask task,
  ) {
    final episodes = <String, Episode>{
      if (subject != null)
        for (final MapEntry(key: id, value: file) in _episodeFilesFor(
          subject,
          task,
        ).entries)
          file.id: subject.episode(id)!,
    };
    final videos = [...task.videos]
      ..sort((a, b) {
        final byEpisode = (episodes[a.id]?.sort ?? double.infinity).compareTo(
          episodes[b.id]?.sort ?? double.infinity,
        );
        return byEpisode != 0 ? byEpisode : a.name.compareTo(b.name);
      });
    return [for (final file in videos) (file, episodes[file.id]?.label ?? '—')];
  }

  /// An entry: a show's tasks, or a task of no known show. Clicking the card
  /// opens a row per task and per video of a batch, which can be picked; a
  /// lone task's card also shows that task's state and its pause button.
  Widget _group(
    TransferSnapshot snapshot,
    Subject? subject,
    List<DownloadTask> tasks,
  ) {
    final key = _entryId(tasks);
    final open = expanded.contains(key);
    final ordered = _ordered(subject, tasks);
    final title = subject?.title ?? ordered.first.title;
    void toggleOpen() =>
        setState(() => open ? expanded.remove(key) : expanded.add(key));
    void menu(Offset position) =>
        unawaited(_entryMenu(position, snapshot, title, tasks));
    return MelonPanel(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MenuKeys(
            onMenu: menu,
            child: InkWell(
              onTap: toggleOpen,
              onSecondaryTapUp: (details) => menu(details.globalPosition),
              child: Padding(
                padding: const EdgeInsets.all(panelInset),
                child: _entryCard(
                  subject,
                  ordered,
                  title: title,
                  open: open,
                  onToggleOpen: toggleOpen,
                ),
              ),
            ),
          ),
          MotionReveal(
            visible: open,
            childBuilder: (context) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Divider(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    Gap.sm,
                    Gap.xs,
                    Gap.sm,
                    Gap.sm,
                  ),
                  child: _entryRows(snapshot, subject, key, ordered),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The entry's cover, title and state with its buttons, and a lone task's
  /// issues while the entry is closed.
  Widget _entryCard(
    Subject? subject,
    List<DownloadTask> ordered, {
    required String title,
    required bool open,
    required VoidCallback onToggleOpen,
  }) {
    final subjectId = ordered.first.subjectId;
    final lone = ordered.length == 1 ? ordered.single : null;
    final subscription = _subscription(subjectId);
    void openSubject() => widget.onOpenSubject(subjectId!);
    final loneIssues = [
      if (lone != null && !open) ...[
        if (lone.errorMessage ?? lone.persistenceError case final issue?)
          InlineIssue(issue),
        if (stalledHint(lone) case final hint?)
          InlineIssue(
            hint,
            tone: NoticeTone.warning,
            onRetry: widget.onOpenNetworkSettings,
            actionLabel: '网络设置',
          ),
      ],
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SubjectCoverLink(
              url: subject?.coverUrl ?? ordered.first.coverUrl,
              title: title,
              id: subjectId ?? 0,
              onOpen: subjectId == null ? null : openSubject,
            ),
            const SizedBox(width: Gap.lg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SubjectTitleLink(
                    title: title,
                    onOpen: subjectId == null ? null : openSubject,
                  ),
                  const SizedBox(height: Gap.sm),
                  if (lone != null)
                    DownloadTaskStatus(task: lone, details: true, size: true)
                  else
                    _EntryCounts(subject: subject, tasks: ordered),
                  if (subscription case (final status, _)) ...[
                    const SizedBox(height: Gap.xs),
                    status,
                  ],
                ],
              ),
            ),
            const SizedBox(width: Gap.md),
            _entryActions(
              subject,
              ordered,
              subscribe: subscription?.$2,
              open: open,
              onToggleOpen: onToggleOpen,
            ),
          ],
        ),
        for (final issue in loneIssues)
          Padding(
            padding: const EdgeInsets.only(top: Gap.md),
            child: issue,
          ),
      ],
    );
  }

  /// The buttons at the end of an entry's card.
  Widget _entryActions(
    Subject? subject,
    List<DownloadTask> ordered, {
    required Widget? subscribe,
    required bool open,
    required VoidCallback onToggleOpen,
  }) {
    final lone = ordered.length == 1 ? ordered.single : null;
    return RowActions(
      // Buttons of different heights centre on one line.
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?subscribe,
          _watchButton(subject, ordered),
          if (lone?.toggle != null) ...[
            const SizedBox(width: Gap.sm),
            DownloadToggleButton(
              task: lone!,
              onToggle: _toggle,
              labelled: true,
            ),
          ],
          IconButton(
            tooltip: open ? '收起' : '展开剧集',
            onPressed: onToggleOpen,
            icon: ExpandChevron(open: open),
          ),
        ],
      ),
    );
  }

  /// An open entry's rows: each task, then the videos of a batch.
  Widget _entryRows(
    TransferSnapshot snapshot,
    Subject? subject,
    String key,
    List<DownloadTask> ordered,
  ) {
    final videos = {
      for (final task in ordered)
        if (task.videos.length > 1) task.id: _batchVideos(subject, task),
    };
    // The rows a Shift click ranges over, in the order they show.
    final rows = <CachePick>[
      for (final task in ordered) ...[
        (task: task.id, file: null),
        if (task.complete)
          for (final (file, _)
              in videos[task.id] ?? const <(DownloadFile, String)>[])
            (task: task.id, file: file.id),
      ],
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final task in ordered) ...[
          CacheTaskRow(
            task: task,
            label: _episodeLabel(subject, task),
            selected: selection.contains((task: task.id, file: null)),
            onTap: () => _click(key, rows, (task: task.id, file: null)),
            onMenu: (position) => _rowMenu(position, snapshot, key, task),
            onToggle: _toggle,
            onPlay: widget.onPlay,
            onRemove: () => _remove(task),
            onOpenNetworkSettings: widget.onOpenNetworkSettings,
          ),
          for (final (file, label)
              in videos[task.id] ?? const <(DownloadFile, String)>[])
            CacheVideoRow(
              task: task,
              file: file,
              label: label,
              selected: selection.contains((task: task.id, file: file.id)),
              onTap: task.complete
                  ? () => _click(key, rows, (task: task.id, file: file.id))
                  : null,
              onMenu: (position) =>
                  _rowMenu(position, snapshot, key, task, file),
              onPlay: widget.onPlay,
              onRemove: task.complete ? () => _removeFile(task, file) : null,
            ),
        ],
      ],
    );
  }

  /// A subscribed show with nothing cached yet: its state and the way to
  /// its subscription.
  Widget _waiting(Subscription subscription) {
    final id = subscription.subjectId;
    final (status, button) = _subscription(id)!;
    return MelonPanel(
      child: Row(
        children: [
          _SubjectCoverLink(
            url: subscription.coverUrl,
            title: subscription.title,
            id: id,
            onOpen: () => widget.onOpenSubject(id),
          ),
          const SizedBox(width: Gap.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _SubjectTitleLink(
                  title: subscription.title,
                  onOpen: () => widget.onOpenSubject(id),
                ),
                const SizedBox(height: Gap.sm),
                status,
              ],
            ),
          ),
          const SizedBox(width: Gap.md),
          button,
        ],
      ),
    );
  }
}

/// How far an entry of several tasks is: the episodes cached, the tasks
/// still going or failed, the size cached and the speed.
class _EntryCounts extends StatelessWidget {
  const _EntryCounts({required this.subject, required this.tasks});
  final Subject? subject;
  final List<DownloadTask> tasks;

  /// How many episodes [tasks] hold: two files of one episode count once,
  /// and a batch counts the episodes its videos hold. Videos of no known
  /// episode count one each.
  static int _episodeCount(Subject? subject, Iterable<DownloadTask> tasks) {
    final known = <int>{};
    var unknown = 0;
    for (final task in tasks) {
      final episodes = subject == null
          ? const <int>{}
          : taskEpisodeIds(subject, task);
      if (episodes.isEmpty) {
        unknown += task.videos.length > 1 ? task.videos.length : 1;
      }
      known.addAll(episodes);
    }
    return known.length + unknown;
  }

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    final units = ByteUnitsScope.of(context);
    final complete = tasks.where((t) => t.complete);
    final done = complete.length;
    final failed = tasks.where((t) => t.status == DownloadStatus.failed).length;
    final ongoing = tasks.length - done - failed;
    final episodes = _episodeCount(subject, complete);
    final size = complete.fold<int>(0, (sum, t) => sum + t.totalBytes);
    return Wrap(
      spacing: Gap.sm,
      runSpacing: Gap.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (done == tasks.length)
          RollingText('$episodes 话', style: small)
        else if (done > 0)
          MelonBadge('已缓存 $episodes 话', color: sky),
        if (ongoing > 0) MelonBadge('进行中 $ongoing'),
        if (failed > 0)
          MelonBadge(
            '需要重试 $failed',
            color: toneColor(context, NoticeTone.failed),
          ),
        if (size > 0) Text(units.format(size), style: small),
        for (final rate in transferRates(tasks, units))
          Text(rate, style: small),
      ],
    );
  }
}

/// A cache entry's cover; with a subject it opens the detail page, showing
/// so on hover inside the cover.
class _SubjectCoverLink extends StatefulWidget {
  const _SubjectCoverLink({
    required this.url,
    required this.title,
    required this.id,
    required this.onOpen,
  });
  final String? url;
  final String title;
  final int id;
  final VoidCallback? onOpen;

  @override
  State<_SubjectCoverLink> createState() => _SubjectCoverLinkState();
}

class _SubjectCoverLinkState extends State<_SubjectCoverLink> {
  bool hovered = false;
  bool focused = false;

  @override
  Widget build(BuildContext context) {
    final cover = SizedBox(
      width: 58,
      height: 78,
      child: CoverFrame(
        child: Stack(
          fit: StackFit.expand,
          children: [
            SubjectCover(url: widget.url, title: widget.title, id: widget.id),
            if (widget.onOpen != null)
              AnimatedOpacity(
                opacity: hovered || focused ? 1 : 0,
                duration: motionOpacityDuration(context, 150),
                child: const ColoredBox(
                  color: overlayScrim,
                  child: Icon(
                    Icons.info_outline_rounded,
                    size: 22,
                    color: Colors.white,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    if (widget.onOpen == null) return cover;
    // Reached from the keyboard as well; the wash shows it, so the ink
    // draws nothing of its own.
    return Tooltip(
      message: '番剧详情',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: widget.onOpen,
          onHover: (value) => setState(() => hovered = value),
          onFocusChange: (value) => setState(() => focused = value),
          overlayColor: const WidgetStatePropertyAll(Colors.transparent),
          child: cover,
        ),
      ),
    );
  }
}

/// A cache entry's title; with a subject it opens the detail page and is
/// underlined on hover.
class _SubjectTitleLink extends StatefulWidget {
  const _SubjectTitleLink({required this.title, required this.onOpen});
  final String title;
  final VoidCallback? onOpen;

  @override
  State<_SubjectTitleLink> createState() => _SubjectTitleLinkState();
}

class _SubjectTitleLinkState extends State<_SubjectTitleLink> {
  bool hovered = false;
  bool focused = false;

  @override
  Widget build(BuildContext context) {
    final lit = hovered || focused;
    final text = CutText(
      widget.title,
      maxLines: 2,
      style: TextStyle(
        fontSize: FontSize.emphasis,
        fontWeight: FontWeight.w700,
        color: lit ? Theme.of(context).colorScheme.primary : null,
        decoration: lit ? TextDecoration.underline : null,
      ),
    );
    if (widget.onOpen == null) return text;
    // Reached from the keyboard as well, underlined there too.
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: widget.onOpen,
        onHover: (value) => setState(() => hovered = value),
        onFocusChange: (value) => setState(() => focused = value),
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
        child: Semantics(link: true, child: text),
      ),
    );
  }
}

/// The cache page in grey while its tasks are restored, once that has taken
/// [busyDelay]: the title, the filters and entries in the cards' shape.
class DownloadsSkeleton extends StatelessWidget {
  const DownloadsSkeleton({super.key});

  @override
  Widget build(BuildContext context) => DelayedBusy(
    busy: true,
    builder: (context, shown) => PageScroll(
      children: [
        const SectionTitle.page(title: '缓存'),
        if (shown) SkeletonGroup(label: '正在恢复缓存任务', child: _body()),
      ],
    ),
  );

  Widget _body() {
    const title = TextRole.emphasis;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Wrap(
          spacing: Gap.md,
          runSpacing: Gap.md,
          children: [
            SkeletonBlock(width: 386, height: 44, radius: controlBorderRadius),
            SkeletonBlock(
              width: 108,
              height: ControlHeight.regular,
              radius: controlBorderRadius,
            ),
          ],
        ),
        const SizedBox(height: Gap.lg),
        for (final share in const [.45, .62, .38])
          Padding(
            padding: const EdgeInsets.only(bottom: Gap.lg),
            child: MelonPanel(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SkeletonBlock(
                    width: 58,
                    height: 78,
                    radius: posterBorderRadius,
                  ),
                  const SizedBox(width: Gap.lg),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SkeletonLine(style: title, widthFactor: share),
                        const SizedBox(height: Gap.sm),
                        const SkeletonBlock(width: 64, height: 24),
                      ],
                    ),
                  ),
                  const SizedBox(width: Gap.md),
                  const SkeletonBlock(
                    width: 112,
                    height: ControlHeight.regular,
                    radius: controlBorderRadius,
                  ),
                  const SizedBox(width: Gap.sm),
                  const SkeletonBlock(
                    width: 24,
                    height: 24,
                    radius: controlBorderRadius,
                  ),
                  const SizedBox(width: Gap.sm),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
