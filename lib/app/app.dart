import 'dart:async';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoTheme;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import '../core/app_log.dart';
import '../core/background.dart';
import '../core/launch_at_login.dart';
import '../core/network.dart';
import '../core/notices.dart';
import '../core/settings.dart';
import '../core/window_placement.dart';
import '../domain/catalog.dart';
import '../domain/episode_release.dart';
import '../domain/play_candidate.dart';
import '../features/acquisition/resource_metadata.dart';
import '../features/appearance/appearance.dart';
import '../features/discovery/airing_reminders.dart';
import '../features/discovery/continue_range.dart';
import '../features/discovery/discovery_controller.dart';
import '../features/discovery/schedule_filter.dart';
import '../features/downloads/downloads_controller.dart';
import '../features/playback/next_episode.dart';
import '../features/playback/playback.dart';
import '../features/playback/playback_coordinator.dart';
import '../features/playback/resource_search.dart';
import '../features/playback/resume_controller.dart';
import '../features/subscriptions/subscription_controller.dart';
import '../features/sync/settings_sync.dart';
import '../features/tracking/subject_controller.dart';
import '../features/tracking/tracking_controller.dart';
import '../features/update/app_update.dart';
import '../skins/skins.dart';
import '../ui/acquisition/resource_search_view.dart';
import '../ui/core/action_feedback.dart';
import '../ui/core/byte_units.dart';
import '../ui/core/cached_image.dart';
import '../ui/core/dialogs.dart';
import '../ui/core/motion.dart';
import '../ui/core/notice_cards.dart';
import '../ui/core/page_widgets.dart';
import '../ui/core/pointer_lamp.dart';
import '../ui/core/poster_zoom.dart';
import '../ui/core/progress_line.dart';
import '../ui/core/skin.dart';
import '../ui/core/subject_cover.dart';
import '../ui/core/subject_posters.dart';
import '../ui/core/theme.dart';
import '../ui/discovery/calendar_page.dart';
import '../ui/discovery/home_page.dart';
import '../ui/discovery/search_page.dart';
import '../ui/downloads/downloads_page.dart';
import '../ui/player/player_page.dart';
import '../ui/settings/about_settings.dart';
import '../ui/settings/account_settings.dart';
import '../ui/settings/app_log_dialog.dart';
import '../ui/settings/downloads_settings.dart';
import '../ui/settings/general_settings.dart';
import '../ui/settings/network_settings.dart';
import '../ui/settings/setting_rows.dart';
import '../ui/settings/settings_page.dart';
import '../ui/settings/settings_sections.dart';
import '../ui/settings/storage_settings.dart';
import '../ui/settings/sync_conflicts.dart';
import '../ui/sources/sources_page.dart';
import '../ui/subscriptions/subscription_dialogs.dart';
import '../ui/tracking/collection_menu.dart';
import '../ui/tracking/subject_page.dart';
import '../ui/tracking/tracking_page.dart';
import 'app_services.dart';
import 'app_sidebar.dart';
import 'app_tray.dart';
import 'cleanup_catalog.dart';
import 'cover_colors.dart';
import 'network_recovery.dart';
import 'settings_catalog.dart';
import 'theme_reveal.dart';
import 'title_bar.dart';

class MelonApp extends StatefulWidget {
  const MelonApp({
    super.key,
    required this.window,
    required this.placement,
    required this.service,
    required this.settings,
    this.startHidden = false,
  });
  final Window window;
  final WindowPlacement placement;
  final AppServices service;
  final Settings settings;

  /// Started at sign-in: stays hidden if subscriptions keep it in the tray.
  final bool startHidden;
  @override
  State<MelonApp> createState() => _MelonAppState();
}

/// The window and navigation. Page state belongs to the feature controllers.
class _MelonAppState extends State<MelonApp>
    with WidgetsBindingObserver
    implements PlaybackShell {
  final navigation = GlobalKey<NavigatorState>();
  final playerPageKey = GlobalKey<PlayerPageState>();

  /// Null until the player picks a default.
  final playerPanel = ValueNotifier<bool?>(null);
  final search = TextEditingController();
  final searchFocus = FocusNode(debugLabel: 'Catalogue search');
  final pageStorage = PageStorageBucket();

  /// Sidebar pages shown so far; they stay built.
  final kept = <String>{};
  final List<_PageLocation> history = [];
  final subscriptions = <StreamSubscription<dynamic>>[];
  final homeFeedback = ActionFeedback();
  String _route = 'home';
  String selectedSection = 'home';
  String get route => _route;

  set route(String value) {
    _route = value;
    if (ready) discovery.followHeat(value == 'calendar');
  }

  bool ready = false;
  bool fullScreen = false;
  bool closing = false;
  late bool sidebarVisible = widget.settings.get(sidebarVisibleSetting);
  bool windowFullScreen = false;

  bool miniPlayer = false;
  Rect? _miniRestore;
  bool _miniMaximized = false;

  late final appearance = Appearance(widget.settings);

  final launchAtLogin = LaunchAtLogin();

  late final continueRange = ContinuePreference(widget.settings);
  late final scheduleFilter = SchedulePreference(widget.settings);

  late final trackingZoom = PosterZoom(
    widget.settings,
    trackingPosterZoomSetting,
  );

  /// The window's close quits rather than going to the background.
  bool quitting = false;

  bool askingClose = false;

  /// Everything is shut down, so the window's close may pass.
  bool exiting = false;
  ListenerId? windowListener;

  AppTray? tray;
  AiringReminders? reminders;
  NetworkRecovery? recovery;
  bool? keptAwake;
  CoverColors? covers;

  String? coverSeedUrl;
  Color? coverSeed;

  bool uninstalling = false;

  bool get dark => appearance.dark(
    WidgetsBinding.instance.platformDispatcher.platformBrightness,
  );

  bool restartForUpdate = false;

  bool relaunching = false;
  String? startError;

  Completer<void>? storageSetup;
  List<String> recentSearches = [];
  Listenable? _coverWatch;
  late final Listenable _sidebarWatch;
  late final Listenable _busyWatch;
  late final Listenable _homeWatch;
  late final Listenable _calendarWatch;
  late final Listenable _subjectWatch;
  Future<void> _fullScreenOperations = Future.value();
  Completer<void>? _fullScreenTransition;

  /// Apart from the other pages' sidebar, and collapsed so the video gets the
  /// width.
  bool playerSidebarVisible = false;

  Window get window => widget.window;
  AppServices get service => widget.service;
  Playback get playback => service.playback;
  PlaybackCoordinator get coordinator => service.coordinator;
  DiscoveryController get discovery => service.discovery;
  TrackingController get personal => service.personal;
  SubjectController get subjects => service.subjects;
  ResourceSearchController get resources => service.resources;
  DownloadsController get downloads => service.downloadList;
  ResumeController get resume => service.resume;

  bool get showSidebar =>
      route == 'player' ? playerSidebarVisible : sidebarVisible;

  bool get loading =>
      ready &&
      switch (route) {
        'subject' => subjects.loading,
        'search' => discovery.searching,
        'resources' => resources.busy,
        _ => false,
      };

  bool get loadFailed =>
      ready &&
      switch (route) {
        'subject' => switch (subjects.subject) {
          final subject? => subject.pending?.isNotEmpty ?? !subject.detailed,
          null => false,
        },
        'search' => discovery.search.error != null,
        'resources' => resources.state.failed,
        _ => false,
      };

  /// Whether the title bar shows progress; a page that shows its own does not.
  bool get busy =>
      loading &&
      route != 'resources' &&
      (route != 'subject' || subjects.subject == null);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    appearance.addListener(servicesChanged);
    unawaited(appearance.refreshSystemAccent());
    unawaited(appearance.refreshSystemMotion());
    recentSearches = widget.settings.get(recentSearchesSetting);
    windowListener = window.addListener(windowEvent);
    Background.listen(onQuit: quit, onEndSession: endSession);
    unawaited(boot());
  }

  Future<void> boot() async {
    try {
      if (!await awaitStorageSetup()) return;
      await service.start();
      if (!mounted || closing) return;
      connectServices();
      setState(() => ready = true);
      syncTray();
      if (!service.subscriptions.active) {
        revealStartedAtLogin();
      } else if (widget.startHidden) {
        Background.yieldResources(true);
      }
      syncProgress();
      if (service.update.autoCheck) {
        unawaited(perform('检查更新', service.update.check));
      }
      unawaited(discovery.loadCalendar());
      await Future.wait([
        discovery.loadHome().then((issue) {
          // An empty feed names its failure on the home page itself.
          if (issue != null && discovery.homeShowsStale) showError(issue);
        }),
        personal.refresh(),
        refreshPlaybackAvailability(),
      ]);
    } on Object catch (e, stack) {
      if (ready) {
        showError(appLog.failed('首次读取', e, stack));
      } else {
        final issue = appLog.failed('启动', e, stack);
        if (!mounted) return;
        setState(() => startError = issue);
        revealStartedAtLogin();
      }
    }
  }

  void revealStartedAtLogin() {
    if (widget.startHidden) showWindow();
  }

  /// On a first launch; false when the window closed meanwhile.
  Future<bool> awaitStorageSetup() async {
    if (!((await service.locate())?.fresh ?? false)) return true;
    if (!mounted || closing) return false;
    revealStartedAtLogin();
    setState(() => storageSetup = Completer());
    await storageSetup!.future;
    if (!mounted || closing) return false;
    setState(() => storageSetup = null);
    return true;
  }

  void connectServices() {
    covers = CoverColors(service.cache);
    coordinator.shell = this;
    _coverWatch = Listenable.merge([subjects, coordinator])
      ..addListener(_coverChanged);
    _sidebarWatch = Listenable.merge([
      personal,
      service.sources,
      service.subscriptions,
      downloads.active,
    ]);
    _busyWatch = Listenable.merge([subjects, discovery, resources]);
    _homeWatch = Listenable.merge([continueRange, service.subscriptions]);
    _calendarWatch = Listenable.merge([discovery, personal]);
    _subjectWatch = Listenable.merge([discovery, subjects]);
    downloads.availability.addListener(availabilityChanged);
    announceSubscriptions();
    updatePhase = service.update.phase;
    service.update.addListener(updateChanged);
    reminders = airingReminders()..start();
    service.subscriptions.addListener(syncTray);
    downloads.active.addListener(syncTray);
    service.sync.addListener(syncChanged);
    service.sync.onFailed = (message) => service.notices.show(
      Notice(
        '设置已保存在这台设备，没能同步到云端',
        detail: message,
        tone: NoticeTone.failed,
        key: 'sync-failed',
      ),
    );
    recovery = NetworkRecovery(service, recoverHome: recoverHome);
    service.librarySync.onPlacesArrived = availabilityChanged;
    subscriptions.add(
      service.tracking.changes.stream.listen((_) {
        if (!mounted) return;
        unawaited(perform('读取追番列表', personal.refresh));
        refreshAvailability();
      }),
    );
  }

  void announceSubscriptions() {
    final showCache = NoticeAction('查看缓存', openDownloads);
    service.subscriptions.onCached = (subscription, episode) =>
        service.notices.show(
          Notice(
            '${episode?.label ?? '新一话'}已缓存',
            detail: [
              subscription.title,
              ?subscription.ledger[episode?.id]?.title,
            ].join('\n'),
            tone: NoticeTone.done,
            actions: [showCache],
          ),
        );
    service.subscriptions.onEnded = (subscription, reason) =>
        service.notices.show(
          Notice('已取消订阅', detail: '${subscription.title}\n$reason，已缓存的文件不会删除'),
        );
    service.subscriptions.onCheckedAll = (found) {
      if (found.isEmpty) return;
      final lines = [
        for (final MapEntry(key: subscription, value: text)
            in found.entries.take(4))
          '${subscription.title}：$text',
        if (found.length > 4) '另有 ${found.length - 4} 部，在各自的订阅动态里',
      ];
      service.notices.show(
        Notice(
          '检查完 ${found.length} 部订阅',
          detail: lines.join('\n'),
          actions: [showCache],
          key: 'subscriptions-checked',
        ),
      );
    };
  }

  AiringReminders airingReminders() => AiringReminders(
    calendar: () => discovery.calendar,
    watching: () => personal.watching,
    subscribed: (id) => switch (service.subscriptions.subscriptions[id]) {
      final subscription? =>
        subscription.finishedAt == null && !subscription.paused,
      null => false,
    },
    episodes: (id) => resume.watching[id]?.episodes,
    enabled: () => service.subscriptions.preferences.airingReminder,
    reloadCalendar: discovery.loadCalendar,
    notices: service.notices,
    onOpen: (subject) {
      closeDialogs();
      unawaited(openSubject(subject));
    },
  );

  void servicesChanged() {
    if (mounted && !closing) {
      setState(() {
        return;
      });
    }
  }

  void _coverChanged() {
    if (!mounted || closing || !appearance.coverColor) return;
    if (themeCover != coverSeedUrl) {
      setState(() {
        return;
      });
    }
  }

  /// The conflicts last asked about, so one waiting choice asks only once.
  List<SettingConflict>? askedConflicts;

  /// A notice, since a dialog would cover whatever the user is doing.
  void syncChanged() {
    const key = 'sync-conflict';
    final sync = service.sync;
    if (sync.error == null && sync.status != SettingsSyncStatus.syncing) {
      service.notices.withdraw('sync-failed');
    }
    final conflicts = sync.conflicts;
    if (conflicts.isEmpty) {
      askedConflicts = null;
      service.notices.withdraw(key);
      return;
    }
    if (closing || identical(conflicts, askedConflicts)) return;
    askedConflicts = conflicts;
    service.notices.show(
      Notice(
        '${conflicts.length} 项设置在两台设备上改得不一样',
        detail: '选好保留哪边后同步，其余内容已同步',
        tone: NoticeTone.warning,
        key: key,
        sticky: true,
        actions: [
          NoticeAction('选择', () {
            final target = navigation.currentState?.overlay?.context;
            if (target == null) return;
            unawaited(perform('处理同步冲突', () => showSyncConflicts(target, sync)));
          }),
        ],
      ),
    );
  }

  void availabilityChanged() {
    if (mounted && ready && ['home', 'subject'].contains(route)) {
      refreshAvailability();
    }
  }

  Future<void> refreshHome() {
    syncProgress();
    return homeFeedback.run('刷新首页', () => discovery.loadHome(refresh: true));
  }

  void recoverHome() {
    if (homeFeedback.issue != null ||
        discovery.trendingError != null ||
        discovery.todayError != null) {
      unawaited(refreshHome());
    }
  }

  Future<void> pullProgress() async {
    await personal.pull();
    await resume.pull();
  }

  Future<void> refreshPlaybackAvailability() => resume.refresh(subjects.id);

  _PageLocation get location => _PageLocation(
    route: route,
    accountId: personal.userId,
    section: selectedSection,
    subject: route == 'subject' ? subjects.subject : null,
    query: search.text,
    search: route == 'search' ? discovery.search : null,
    resources: route == 'resources' ? resources.state : null,
    pending: loading || loadFailed,
  );

  void rememberLocation() {
    history.add(location);
    // Each location holds its page's results.
    if (history.length > 50) history.removeAt(0);
  }

  void nextNavigation() {
    resources.cancel();
    discovery.cancelSearch();
    subjects.cancel();
  }

  void leavePlayer() {
    // Navigation can happen before startup has created the coordinator.
    if (ready) coordinator.leave();
    if (route != 'player') return;
    if (fullScreen) unawaited(setFullScreen(false));
    if (miniPlayer) unawaited(setMiniPlayer(false));
    windowFullScreen = false;
    coordinator.stop(refreshPlaybackAvailability);
  }

  void goBack() {
    final leavingPlayer = route == 'player';
    // From the keyboard, back from a subject lands on its poster again.
    if (route == 'subject' &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional) {
      if (subjects.subject?.id case final id?) PosterFocus.returnTo(id);
    }
    leavePlayer();
    // Leaving the player unloads its video, so there is nothing to return to.
    while (history.lastOrNull?.route == 'player') {
      history.removeLast();
    }
    if (history.isEmpty) {
      navigate('home');
      return;
    }
    final previous = history.removeLast();
    nextNavigation();
    final switched = previous.accountId != personal.userId;
    final subject = _subjectForReturn(previous.subject, switched: switched);
    setState(() {
      route = previous.route;
      selectedSection = previous.section;
      search.text = previous.query;
    });
    _restorePrevious(
      previous,
      subject,
      switched: switched,
      leavingPlayer: leavingPlayer,
    );
  }

  Subject? _subjectForReturn(Subject? subject, {required bool switched}) {
    if (!switched || subject == null) return subject;
    return subject.copyWith(
      clearCollection: true,
      episodes: [
        for (final episode in subject.episodes)
          episode.withStatus(EpisodeStatus.unwatched),
      ],
    );
  }

  void _restorePrevious(
    _PageLocation previous,
    Subject? subject, {
    required bool switched,
    required bool leavingPlayer,
  }) {
    subjects.show(subject);
    if (previous.search case final savedSearch?) {
      discovery.restoreSearch(
        savedSearch,
        reload: previous.pending && route == 'search',
      );
    }
    if (previous.resources case final savedResources?) {
      resources.restore(savedResources);
    }
    if (ready && ['home', 'subject'].contains(route)) {
      refreshAvailability();
    }
    if (route == 'subject' &&
        subject != null &&
        (previous.pending || switched)) {
      unawaited(openSubject(subject));
    } else if (route == 'subject' && leavingPlayer) {
      unawaited(perform('刷新番剧详情', subjects.reload));
    } else if (route == 'resources' && previous.pending) {
      unawaited(
        perform('搜索资源', () => resources.search(previous.resources!.terms!)),
      );
    }
  }

  String get pageIdentity => switch (route) {
    'subject' => 'subject:${subjects.id}',
    'resources' =>
      'resources:${resources.state.subject?.id}:${resources.state.episode?.id}',
    // Filters change in place; a new keyword or tag is another page.
    'search' => 'search:${discovery.search.query.text}',
    _ => route,
  };

  void focusSearch() {
    if (fullScreen) unawaited(setFullScreen(false));
    // The title-bar search is hidden only while the player fills the window.
    final needsNavigation =
        route == 'player' && (windowFullScreen || miniPlayer);
    void focus() {
      if (!mounted) return;
      searchFocus.requestFocus();
      search.selection = TextSelection(
        baseOffset: 0,
        extentOffset: search.text.length,
      );
    }

    if (needsNavigation) {
      navigate('home');
      WidgetsBinding.instance.addPostFrameCallback((_) => focus());
    } else {
      focus();
    }
  }

  @override
  void showError(String issue) =>
      showMessage(service.notices, issue, tone: NoticeTone.failed);

  UpdatePhase? updatePhase;

  /// Nothing shows on the settings page, which says the same in place.
  void updateChanged() {
    final update = service.update;
    final previous = updatePhase;
    updatePhase = update.phase;
    if (previous == update.phase) return;
    final notices = service.notices;
    if (update.phase == UpdatePhase.downloading) notices.withdraw('update');
    if (route == 'settings') return;
    switch (update.phase) {
      case UpdatePhase.ready:
        notices.show(
          Notice(
            '新版本 ${update.readyVersion} 已下载',
            detail: '重启后生效',
            tone: NoticeTone.done,
            sticky: true,
            key: 'update',
            actions: [
              NoticeAction('重启以更新', restartToUpdate),
              NoticeAction('更新内容', () => openSettings('about')),
            ],
          ),
        );
      case UpdatePhase.available when !update.autoDownload:
        notices.show(
          Notice(
            '发现新版本 ${update.release!.version}',
            key: 'update',
            actions: [
              NoticeAction('下载', () => unawaited(update.download())),
              NoticeAction('更新内容', () => openSettings('about')),
            ],
          ),
        );
      case UpdatePhase.failed when previous == UpdatePhase.downloading:
        notices.show(
          Notice(
            '新版本没能下载',
            detail: update.error,
            tone: NoticeTone.failed,
            key: 'update',
            actions: [
              NoticeAction(
                update.resumes ? '继续下载' : '重试',
                () => unawaited(update.retry()),
              ),
            ],
          ),
        );
      case UpdatePhase.idle ||
          UpdatePhase.checking ||
          UpdatePhase.available ||
          UpdatePhase.downloading ||
          UpdatePhase.failed:
        break;
    }
  }

  Future<void> perform(String doing, Future<void> Function() action) async {
    try {
      await action();
    } on RequestCancelled {
      return;
    } on Object catch (e, stack) {
      showError(appLog.failed(doing, e, stack));
    }
  }

  void refreshAvailability() =>
      unawaited(perform('读取可播放的剧集', refreshPlaybackAvailability));

  void syncProgress() => unawaited(perform('同步观看进度', pullProgress));

  Future<void> openSubject(Subject item, {bool remember = true}) async {
    if (item.id <= 0) {
      showError('这部番暂时没有详情');
      return;
    }
    leavePlayer();
    if (remember && (route != 'subject' || subjects.id != item.id)) {
      rememberLocation();
    }
    nextNavigation();
    setState(() => route = 'subject');
    final opening = subjects.open(item);
    refreshAvailability();
    if (discovery.calendar.isEmpty) unawaited(discovery.loadCalendar());
    await perform('读取番剧详情', () => opening);
  }

  /// Goes back to the detail page the player was opened from, if it was.
  void openPlayerSubject(Subject item) {
    final previous = history.lastOrNull;
    if (previous?.route == 'subject' && previous?.subject?.id == item.id) {
      goBack();
      return;
    }
    unawaited(openSubject(item, remember: false));
  }

  @override
  bool get showingPlayer => route == 'player';

  @override
  void enterPlayer() {
    if (route != 'player') rememberLocation();
    nextNavigation();
    setState(() => route = 'player');
  }

  /// Waits for a frame without the video texture, so its native rendering
  /// context can be disposed. A hidden window draws no frames.
  @override
  Future<void> videoDetached() async {
    if (!window.isVisible) return;
    await WidgetsBinding.instance.endOfFrame.timeout(
      const Duration(seconds: 1),
      onTimeout: () {
        return;
      },
    );
  }

  @override
  Future<void> openResources(Subject subject, Episode episode) async {
    final player = playerPageKey.currentState;
    if (route == 'player' &&
        player != null &&
        coordinator.preparing == null &&
        playback.uri != null) {
      player.findResources(episode);
    } else {
      findResources(subject, episode: episode);
    }
  }

  @override
  Future<PlayCandidate?> chooseCandidate(Subject item, Episode episode) async {
    final target = navigation.currentState?.overlay?.context;
    if (target == null) return null;
    final search = service.newResourceSearch()..open(item, episode: episode);
    try {
      return await showMelonDialog<PlayCandidate>(
        context: target,
        builder: (context) => _DisposingScope(
          onDispose: search.dispose,
          child: Dialog(
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: 960,
              height: 620,
              child: PageStorage(
                bucket: pageStorage,
                child: KeyedSubtree(
                  key: const PageStorageKey('resource-dialog'),
                  child: ResourceSearchView(
                    search: search,
                    onPlay: (candidate, _) async =>
                        Navigator.pop(context, candidate),
                    onOpenSources: () {
                      Navigator.pop(context);
                      navigate('sources');
                    },
                    onOpenDownloads: openDownloads,
                    actions: [
                      TextButton(
                        onPressed: () {
                          Navigator.pop(context);
                          openResourcePage(search);
                        },
                        child: const Text('在页面中打开'),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    } finally {
      // [_DisposingScope] disposes [search] once the exit transition ends.
      search.cancel();
    }
  }

  /// Plays what the subject page's play button would.
  void watchNext(Subject item) =>
      unawaited(coordinator.prepareNext(item, () => _nextToWatch(item)));

  Future<(Subject, Episode)> _nextToWatch(Subject item) async {
    final detail = await service.tracking.subject(item.id, forPlayback: true);
    final left = await resume.resumeFor(item.id);
    final episode = nextEpisode(
      detail.episodes,
      watched: detail.watchedIds(item.watchedEpisodes ?? 0),
      resume: left,
    );
    if (episode == null) throw StateError('「${item.title}」还没有剧集信息');
    final airings = [
      for (final day in discovery.calendar)
        for (final entry in day.items)
          if (entry.id == item.id) ?entry.airingAt,
    ];
    if (!resumesAt(left, episode) && !episodeAired(episode, airings)) {
      throw StateError('${episode.label}还没有播出');
    }
    return (detail, episode);
  }

  void findResources(Subject? subject, {Episode? episode}) {
    leavePlayer();
    if (route != 'resources') rememberLocation();
    final formId = ResourceSearchView.formStorageId(subject?.id, episode?.id);
    final savedForm = pageStorage.readState(context, identifier: formId);
    pageStorage.writeState(context, {
      ...?savedForm as Map?,
      'keyword': subject?.title ?? '未命名',
      'episode': resourceEpisodeKeyword(episode),
    }, identifier: formId);
    nextNavigation();
    resources.open(subject, episode: episode);
    setState(() => route = 'resources');
  }

  /// Continues [search] from the resource sheet or picker on the page.
  void openResourcePage(ResourceSearchController search) {
    final state = search.state;
    final pending = search.busy;
    leavePlayer();
    if (route != 'resources') rememberLocation();
    nextNavigation();
    resources.restore(state);
    setState(() => route = 'resources');
    if (pending) {
      unawaited(perform('搜索资源', () => resources.search(state.terms!)));
    }
  }

  void rememberSearch(String query) {
    setState(() {
      recentSearches = [
        query,
        ...recentSearches.where((item) => item != query),
      ].take(8).toList();
    });
    unawaited(widget.settings.set(recentSearchesSetting, recentSearches));
  }

  void clearRecentSearches() {
    setState(() => recentSearches = []);
    unawaited(widget.settings.remove(recentSearchesSetting));
  }

  void removeRecentSearch(String query) {
    setState(
      () => recentSearches = [
        for (final item in recentSearches)
          if (item != query) item,
      ],
    );
    unawaited(widget.settings.set(recentSearchesSetting, recentSearches));
  }

  Future<List<Subject>> suggestSubjects(String keyword) async =>
      (await service.catalog.search(SubjectQuery(keyword: keyword))).items;

  void openSuggestedSubject(Subject subject) {
    searchFocus.unfocus();
    unawaited(openSubject(subject));
  }

  /// On the search page the filters stay, so empty text searches by them
  /// alone; elsewhere it lists every anime.
  Future<void> searchSubjects({String? query}) async {
    final typed = SubjectQuery.parse(query ?? search.text);
    await searchCatalogue(
      route == 'search'
          ? discovery.search.query.copyWith(
              keyword: typed.keyword,
              tag: typed.tag,
            )
          : typed,
    );
  }

  Future<void> searchCatalogue(SubjectQuery query) async {
    if (!ready) return;
    search.text = query.text;
    searchFocus.unfocus();
    if (query.text.isNotEmpty) rememberSearch(query.text);
    leavePlayer();
    if (route != 'search') rememberLocation();
    nextNavigation();
    setState(() => route = 'search');
    await discovery.searchSubjects(query);
  }

  Future<void> refineSearch(SubjectQuery query) {
    search.text = query.text;
    return discovery.searchSubjects(query, keepShown: true);
  }

  SettingsTarget? settingsTarget;

  void openSettings(String section) {
    closeDialogs();
    setState(() => settingsTarget = SettingsTarget(section));
    navigate('settings');
  }

  /// Notices lie over dialogs, so a page one leads to would open underneath.
  void closeDialogs() =>
      navigation.currentState!.popUntil((route) => route.isFirst);

  @override
  void openDownloads() {
    closeDialogs();
    navigate('downloads');
  }

  void navigate(String target) {
    if (target == route) return;
    leavePlayer();
    rememberLocation();
    nextNavigation();
    setState(() {
      route = target;
      if (_sections.contains(target)) {
        selectedSection = target;
      } else if (target == 'calendar') {
        selectedSection = 'home';
      }
    });
    if (!ready) return;
    switch (target) {
      case 'home':
        loadHomePage();
      case 'tracking':
        unawaited(personal.pull());
        unawaited(discovery.loadCalendar());
      case 'calendar':
        unawaited(discovery.loadWeek());
    }
  }

  void loadHomePage() {
    if (homeFeedback.issue == null) {
      unawaited(discovery.loadHome());
      syncProgress();
    } else {
      // Also takes down the failure still on the page.
      unawaited(refreshHome());
    }
    refreshAvailability();
    // Continue watching times the next episodes by the schedule.
    if (discovery.calendar.isEmpty) unawaited(discovery.loadCalendar());
  }

  void toggleSidebar() {
    if (route == 'player') {
      setState(() => playerSidebarVisible = !playerSidebarVisible);
      return;
    }
    setState(() => sidebarVisible = !sidebarVisible);
    unawaited(widget.settings.set(sidebarVisibleSetting, sidebarVisible));
  }

  void showWindow() {
    if (window.isMinimized) window.restore();
    window
      ..show()
      ..focus();
  }

  void syncTray() {
    if (!ready || closing) return;
    final subscriptions = service.subscriptions;
    final active = subscriptions.active;
    if (keptAwake != active) {
      keptAwake = active;
      unawaited(perform('保持后台运行', () => Background.keepAwake(active)));
    }
    if (subscriptions.subscriptions.isEmpty) {
      tray?.hide();
      return;
    }
    final icon = tray ??= AppTray(
      onOpen: showWindow,
      onCheck: subscriptions.checkNow,
      onQuit: quit,
    );
    icon.show(
      subscribed: subscriptions.subscriptions.length,
      caching: downloads.active.value,
      checking: subscriptions.checkingAll,
    );
  }

  void quit() {
    quitting = true;
    unawaited(closeWindow());
  }

  void windowEvent(WindowEvent event) {
    if (event case WindowCloseRequestedEvent(:final request)) {
      // Every way to close ends in [closeWindow]; only its final close passes.
      if (exiting) return;
      request.cancel();
      unawaited(closeWindow());
    } else if (event is WindowFocusedEvent) {
      // The system's settings can change while the app runs.
      unawaited(appearance.refreshSystemAccent());
      unawaited(appearance.refreshSystemMotion());
      unawaited(service.proxy.refresh(probeLocal: false));
      // Left open overnight, the home page still lists the day before.
      if (ready && route == 'home' && discovery.dayPassed) loadHomePage();
    } else if (event is WindowMovedEvent || event is WindowResizedEvent) {
      if (!miniPlayer) widget.placement.follow();
    } else if (event is WindowEnteredFullScreenEvent) {
      fullScreenChanged(true);
    } else if (event is WindowExitedFullScreenEvent) {
      fullScreenChanged(false);
    }
  }

  /// Goes to the background while subscriptions run, once asked. A quit goes
  /// past the open question, since macOS waits on it to log out or shut down.
  Future<void> closeWindow() async {
    if (closing || (askingClose && !quitting)) return;
    if (!quitting && ready && service.subscriptions.active) {
      final action = await closeAction();
      if (action == null) return;
      if (action == CloseAction.background) {
        await toBackground();
        return;
      }
    }
    if (mounted) {
      setState(() => closing = true);
    } else {
      closing = true;
    }
    Background.yieldResources(false);
    await closingStep('等待画面关闭', videoDetached);
    await closingStep('保存窗口位置', keepPlace);
    await closeServices();
    await exitProcess();
  }

  /// A step that fails or passes [limit] only goes to the log: a window that
  /// stayed would be blank, and keep macOS from logging out or shutting down.
  Future<bool> closingStep(
    String doing,
    Future<void> Function() step, {
    Duration? limit,
  }) async {
    try {
      final done = step();
      await (limit == null
          ? done
          : done.timeout(
              limit,
              onTimeout: () => throw TimeoutException('用时太久，已不再等待', limit),
            ));
      return true;
    } on Object catch (e, stack) {
      appLog.ignored(doing, e, stack);
      return false;
    }
  }

  Future<void> keepPlace() async {
    if (!miniPlayer) widget.placement.follow();
    await widget.placement.settle();
  }

  /// Null when the question could not be asked or went unanswered.
  Future<CloseAction?> closeAction() async {
    final preferences = service.subscriptions.preferences;
    if (preferences.closeAction case final saved?) return saved;
    final target = navigation.currentState?.overlay?.context;
    if (target == null) return null;
    askingClose = true;
    final CloseAction? action;
    try {
      action = await askCloseAction(
        target,
        shows: service.subscriptions.subscriptions.length,
      );
    } finally {
      askingClose = false;
    }
    // A quit while asking has closed already.
    if (action == null || closing) return null;
    await preferences.setCloseAction(action);
    return action;
  }

  /// A waiting update is not applied over services still running.
  Future<void> closeServices() async {
    final closed = await closingStep('关闭服务', () async {
      if (ready) await closingStep('关闭播放器', coordinator.close);
      await service.close(upload: const Duration(seconds: 2));
    }, limit: const Duration(seconds: 20));
    if (closed && ready && !uninstalling) {
      await closingStep(
        '安装更新',
        () => service.update.applyOnExit(restart: restartForUpdate),
      );
    }
  }

  Future<void> exitProcess() async {
    if (relaunching) await closingStep('重新启动', relaunchAfterExit);
    await closingStep('移除托盘图标', () async => tray?.hide());
    exiting = true;
    if (Platform.isLinux) {
      window.close();
    } else {
      // window.close() would hang the engine, see [Background.quit].
      await Background.quit();
    }
  }

  /// Windows is logging out or shutting down; the runner waits four seconds at
  /// most, hence the limits.
  Future<void> endSession() async {
    Background.yieldResources(false);
    if (mounted && !closing) setState(() => closing = true);
    await closingStep(
      '关闭播放器',
      () => Future.wait([keepPlace(), if (ready) coordinator.close()]),
      limit: const Duration(seconds: 1),
    );
    await closingStep(
      '关闭服务',
      service.close,
      limit: const Duration(milliseconds: 2500),
    );
    tray?.hide();
    exiting = true;
  }

  /// Linux desktops may have no tray to come back from, so it minimizes there.
  Future<void> toBackground() async {
    if (route == 'player') goBack();
    if (fullScreen) await setFullScreen(false);
    if (Platform.isLinux) {
      window.minimize();
    } else {
      window.hide();
      // Covers decoded for pages no longer on screen decode again on return.
      PaintingBinding.instance.imageCache.clear();
    }
  }

  void restartToUpdate() {
    restartForUpdate = true;
    quit();
  }

  /// A move that could not be cancelled would fail the next start as well, so
  /// the page says why instead.
  Future<void> cancelMigrationAndRelaunch() async {
    try {
      await service.storage!.cancel();
    } on Object catch (e, stack) {
      final issue = appLog.failed('取消迁移', e, stack);
      if (mounted) setState(() => startError = '没能取消迁移：$issue');
      return;
    }
    relaunch();
  }

  /// Partly started services cannot be started again in this process.
  void relaunch() {
    relaunching = true;
    quit();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Inactive is still on screen behind another app, as the small window often
    // is, so notices' time runs there.
    service.notices.away = switch (state) {
      AppLifecycleState.resumed || AppLifecycleState.inactive => false,
      AppLifecycleState.hidden ||
      AppLifecycleState.paused ||
      AppLifecycleState.detached => true,
    };
    Background.yieldResources(
      (state == AppLifecycleState.hidden ||
              state == AppLifecycleState.paused) &&
          !(ready && playback.playing),
    );
  }

  @override
  void didChangePlatformBrightness() {
    if (appearance.mode == ThemeChoice.system) {
      setState(() {
        return;
      });
    }
  }

  String? get themeCover {
    if (!ready || !appearance.coverColor) return null;
    return switch (route) {
      'subject' => subjects.subject?.coverUrl,
      // Kept while the player loads the subject between sessions.
      'player' =>
        coordinator.subject?.coverUrl ??
            coordinator.preparing?.coverUrl ??
            coverSeedUrl,
      _ => null,
    };
  }

  /// A skin is chosen in place of a theme colour.
  SkinLook? get skin =>
      skins.where((skin) => skin.id == appearance.accent).firstOrNull;

  Color get themeAccent {
    final cover = themeCover;
    if (cover != coverSeedUrl) {
      coverSeedUrl = cover;
      // The previous cover's colour stays until the new one is read, so
      // moving between subjects changes colour once.
      if (cover == null) coverSeed = null;
      if (cover != null) {
        unawaited(
          covers!.seed(cover).then((value) {
            if (mounted && coverSeedUrl == cover) {
              setState(() => coverSeed = value);
            }
          }),
        );
      }
    }
    if (cover != null && coverSeed != null) return coverSeed!;
    return skin?.light.accent ?? appearance.seed;
  }

  Future<void> uninstallApp(bool wipe) async {
    try {
      await service.uninstall.start(wipe: wipe);
    } on Object catch (e) {
      showError('无法开始卸载：${appLog.failed('开始卸载', e)}');
      return;
    }
    uninstalling = true;
    quit();
  }

  void fullScreenChanged(bool value) {
    if (mounted) setState(() => fullScreen = value);
    _fullScreenTransition?.complete();
    _fullScreenTransition = null;
  }

  Future<void> setFullScreen(bool value) async {
    if (value && miniPlayer) await setMiniPlayer(false);
    final operation = _fullScreenOperations = _fullScreenOperations.then(
      (_) => perform('切换全屏', () async {
        if (!mounted || closing) return;
        if (window.isFullScreen != value) {
          // AppKit updates its style mask before the fullscreen animation ends.
          // Wait for its completion event before allowing a reverse transition.
          final transition = Platform.isMacOS ? Completer<void>() : null;
          _fullScreenTransition = transition;
          try {
            window.isFullScreen = value;
            await transition?.future.timeout(const Duration(seconds: 5));
          } finally {
            _fullScreenTransition = null;
          }
        }
        // Windows can resize to fullscreen without emitting enter/leave events.
        final actual = window.isFullScreen;
        if (mounted && !closing) setState(() => fullScreen = actual);
      }),
    );
    await operation;
  }

  Future<void> setWindowFullScreen(bool value) async {
    if (value && miniPlayer) await setMiniPlayer(false);
    if (fullScreen) {
      await setFullScreen(false);
      if (fullScreen) return;
    }
    if (mounted) setState(() => windowFullScreen = value);
  }

  static const _miniWidth = 480.0;

  /// A small window above every other one, at the bottom right of where the
  /// window was; leaving puts the window back where and as it was.
  Future<void> setMiniPlayer(bool value) async {
    if (value == miniPlayer || closing) return;
    if (value) {
      if (fullScreen) {
        await setFullScreen(false);
        if (fullScreen || !mounted) return;
      }
      final area = window.contentBounds.toRect();
      _miniMaximized = window.isMaximized;
      if (_miniMaximized) window.unmaximize();
      _miniRestore = window.bounds.toRect();
      final state = playback.player.state;
      final aspect = switch ((state.width, state.height)) {
        (final width?, final height?) when width > 0 && height > 0 =>
          width / height,
        _ => 16 / 9,
      };
      final size = Size(_miniWidth, (_miniWidth / aspect).roundToDouble());
      setState(() {
        miniPlayer = true;
        windowFullScreen = false;
      });
      window
        ..isWindowControlButtonsVisible = false
        ..minimumSize = Size(320, 320 / aspect).toNative()
        ..aspectRatio = aspect
        ..isAlwaysOnTop = true
        ..isVisibleOnAllWorkspaces = true
        ..contentBounds =
            (Offset(
                      area.right - size.width - Gap.lg,
                      area.bottom - size.height - Gap.lg,
                    ) &
                    size)
                .toNative();
    } else {
      setState(() => miniPlayer = false);
      window
        ..isAlwaysOnTop = false
        ..isVisibleOnAllWorkspaces = false
        ..aspectRatio = 0;
      if (_miniRestore case final bounds?) window.bounds = bounds.toNative();
      window
        ..minimumSize = WindowPlacement.minimumSize.toNative()
        ..isWindowControlButtonsVisible = true;
      if (_miniMaximized) window.maximize();
      _miniRestore = null;
    }
  }

  @override
  void dispose() {
    closing = true;
    if (ready) {
      _coverWatch?.removeListener(_coverChanged);
      downloads.availability.removeListener(availabilityChanged);
      service.subscriptions.removeListener(syncTray);
      downloads.active.removeListener(syncTray);
      service.sync.removeListener(syncChanged);
      service.update.removeListener(updateChanged);
    }
    unawaited(
      (ready ? coordinator.close() : Future<void>.value()).whenComplete(
        service.close,
      ),
    );
    for (final subscription in subscriptions) {
      unawaited(subscription.cancel());
    }
    reminders?.dispose();
    unawaited(recovery?.close());
    homeFeedback.dispose();
    playerPanel.dispose();
    appearance.removeListener(servicesChanged);
    continueRange.dispose();
    scheduleFilter.dispose();
    trackingZoom.dispose();
    launchAtLogin.dispose();
    widget.placement.dispose();
    tray?.hide();
    search.dispose();
    searchFocus.dispose();
    appearance.dispose();
    WidgetsBinding.instance.removeObserver(this);
    if (windowListener case final listener?) window.removeListener(listener);
    super.dispose();
  }

  Color? windowBackground;

  /// A resize runs ahead of the next frame and bares the native window at the
  /// edges, where any other colour reads as flicker.
  void followWindowBackground(Color color) {
    if (color == windowBackground) return;
    windowBackground = color;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && windowBackground == color) {
        window.backgroundColor = color.toNative();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (closing) {
      return const MaterialApp(home: Scaffold(body: SizedBox.shrink()));
    }
    final theme = appTheme(dark, accent: themeAccent, skin: skin);
    final reducedMotion = appearance.reducesMotion(
      MediaQuery.disableAnimationsOf(context),
    );
    followWindowBackground(
      route == 'player' ? Colors.black : theme.scaffoldBackgroundColor,
    );
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'MelonBanG',
      themeAnimationDuration: instantTheme || reducedMotion
          ? Duration.zero
          : const Duration(milliseconds: 300),
      themeAnimationCurve: MotionCurves.fade,
      // Flutter leaves this unset on Windows and macOS.
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reducedMotion),
        child: SkinWearer(
          look: skin,
          settings: widget.settings,
          child: _app(child!),
        ),
      ),
      navigatorKey: navigation,
      theme: theme,
      home: _home(),
    );
  }

  /// Wraps every page and dialog.
  Widget _app(Widget child) => LampTracker(
    child: ThemeReveal(
      key: themeReveal,
      child: ByteUnitsScope(
        units: appearance.byteUnits,
        child: NoticesScope(
          notices: service.notices,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (ready)
                ContentCacheScope(
                  cache: service.cache,
                  child: SubjectCoverScope(
                    covers: service.catalog,
                    child: child,
                  ),
                )
              else
                child,
              // The player shows them on the video instead.
              if (route != 'player')
                Positioned(
                  right: Gap.lg,
                  bottom: Gap.lg,
                  child: NoticeStack(notices: service.notices),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _home() => CallbackShortcuts(
    bindings: {
      // A Mac's text fields move the caret with Control F and Option ←.
      if (Platform.isMacOS) ...{
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): focusSearch,
        const SingleActivator(LogicalKeyboardKey.bracketLeft, meta: true):
            goBack,
        const SingleActivator(LogicalKeyboardKey.comma, meta: true): () =>
            navigate('settings'),
      } else ...{
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            focusSearch,
        const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): goBack,
      },
    },
    child: Listener(
      onPointerDown: (event) {
        if (event.buttons & kBackMouseButton != 0 && history.isNotEmpty) {
          goBack();
        }
      },
      child: Scaffold(
        body: Column(
          children: [
            if (!fullScreen && !miniPlayer) _titleBar(),
            Expanded(
              child: Row(
                children: [
                  if (!fullScreen &&
                      !miniPlayer &&
                      !(route == 'player' && windowFullScreen))
                    MotionReveal(
                      visible: showSidebar,
                      axis: Axis.horizontal,
                      child: SizedBox(width: sidebarWidth, child: sidebar()),
                    ),
                  Expanded(
                    child: SkinStage(
                      bare: route == 'player',
                      child: Column(
                        children: [
                          _busyIndicator(),
                          Expanded(
                            child: PageStorage(
                              bucket: pageStorage,
                              child: pages(),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _titleBar() => AppTitleBar(
    window: window,
    immersive: route == 'player' && windowFullScreen,
    dark: dark,
    sidebarVisible: showSidebar,
    onBack: history.isEmpty ? null : goBack,
    onToggleSidebar: toggleSidebar,
    onToggleTheme: revealTheme,
    search: search,
    searchFocusNode: searchFocus,
    onSearch: (query) => searchSubjects(query: query),
    recentSearches: recentSearches,
    onClearRecentSearches: clearRecentSearches,
    onRemoveRecentSearch: removeRecentSearch,
    suggest: ready ? suggestSubjects : null,
    onOpenSubject: openSuggestedSubject,
    update: ready ? service.update : null,
    onRestartToUpdate: restartToUpdate,
  );

  Widget _busyIndicator() {
    if (!ready) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: _busyWatch,
      builder: (_, _) => MotionReveal(
        visible: busy && !fullScreen,
        child: const SkinSlot(
          SkinSpot.windowBusy,
          child: ProgressLine(height: 2),
        ),
      ),
    );
  }

  Widget sidebar() {
    Widget build() {
      final account = ready ? personal.profile : null;
      return AppSidebar(
        route: route,
        selectedRoute: selectedSection,
        sourcesWarning: ready && service.sources.warning,
        nickname: account?.nickname ?? '未登录',
        username: account?.username,
        avatarUrl: account?.avatarUrl,
        accountIssue: account == null
            ? null
            : personal.sessionExpired
            ? '登录已过期'
            : personal.needsAuthorization
            ? '钥匙串未授权'
            : personal.credentialsUnsaved
            ? '登录没能保存到钥匙串'
            : null,
        watchingCount: ready ? personal.watching.length : 0,
        attentionCount: ready ? service.subscriptions.attention : 0,
        attentionFailed: ready && service.subscriptions.failing,
        downloadCount: ready ? downloads.active.value : 0,
        onNavigate: navigate,
        onOpenAccount: () => openSettings('account'),
      );
    }

    if (!ready) return build();
    return ListenableBuilder(
      listenable: _sidebarWatch,
      builder: (context, _) => build(),
    );
  }

  Future<void> playDownload(String id, String? fileId) {
    final task = downloads.snapshot.value.task(id);
    return coordinator.play(
      () => service.library.fromDownload(id, fileId: fileId),
      title: task?.title ?? '缓存视频',
      coverUrl: task?.coverUrl,
      downloadId: id,
    );
  }

  Widget player() => ListenableBuilder(
    listenable: coordinator,
    builder: (context, _) => PlayerPage(
      key: playerPageKey,
      playback: playback,
      newResourceSearch: service.newResourceSearch,
      onError: showError,
      onBack: goBack,
      fullScreen: fullScreen,
      windowFullScreen: windowFullScreen,
      onWindowFullScreenChanged: setWindowFullScreen,
      downloads: downloads,
      onPlayFile: (id, fileId) => unawaited(playDownload(id, fileId)),
      onFullScreenChanged: setFullScreen,
      panelOpen: playerPanel,
      community: service.community,
      source: coordinator.activeCandidate,
      remembered: playback.settings.rememberSource
          ? coordinator.remembered
          : null,
      onForgetSource: () => perform('清除记住的来源', coordinator.forgetSource),
      failure: coordinator.failure,
      onRetryFailure: coordinator.retryFailure,
      onMarkEpisode: coordinator.markEpisode,
      onOpenSubject: openPlayerSubject,
      mini: miniPlayer,
      onMiniChanged: setMiniPlayer,
      onDragWindow: window.startDragging,
      subject: coordinator.subject,
      preparing: coordinator.preparing,
      onRetryPreparing: coordinator.retryPreparing,
      onChoosePreparing: coordinator.choosePreparing,
      onEpisode: coordinator.playEpisode,
      onPlayCandidate: (candidate, episode) =>
          coordinator.playCandidate(candidate, coordinator.subject!, episode),
      onOpenResources: openResourcePage,
      onOpenSources: () => navigate('sources'),
      onOpenDownloads: openDownloads,
    ),
  );

  final themeReveal = GlobalKey<ThemeRevealState>();

  /// Skips the fade between themes while a reveal opens the new one.
  bool instantTheme = false;

  void revealTheme() {
    final reveal = themeReveal.currentState;
    final next = dark ? ThemeChoice.light : ThemeChoice.dark;
    if (reveal == null) return unawaited(appearance.setMode(next));
    unawaited(
      reveal
          .run(() {
            setState(() => instantTheme = true);
            return appearance.setMode(next);
          })
          .whenComplete(() {
            if (mounted) setState(() => instantTheme = false);
          }),
    );
  }

  List<SettingsSection> settingsSections() => [
    generalSection(
      launchAtLogin: launchAtLogin,
      onLaunchAtLogin: (value) =>
          perform('更改开机启动', () async => launchAtLogin.set(value)),
      placement: widget.placement,
      subscriptions: service.subscriptions.preferences,
    ),
    accountSection(
      bangumi: BangumiAccountControls(
        personal: personal,
        onAccountAction: () => perform('登录或退出 Bangumi', personal.toggleAccount),
        onCancelSignIn: () => perform('取消登录 Bangumi', personal.cancelSignIn),
        onUnlock: () => perform('读取登录信息', personal.unlock),
        onSaveCredentials: () => perform('保存登录信息', personal.saveCredentials),
      ),
      sync: service.sync,
      library: service.librarySync,
      onSubscriptionSync: (value) => perform(
        '更改订阅同步',
        () => service.librarySync.setSubscriptionSync(value),
      ),
      pikpak: service.pikpakTransfer,
      bilibili: service.bilibili,
    ),
    appearanceSection(appearance, continueRange, skins),
    playbackSection(playback.settings),
    danmakuSection(playback.danmaku.preferences),
    sourcesSection(
      playback.settings,
      cachedGroups: () => [
        for (final task in service.downloads.snapshot().tasks)
          ...task.releaseGroups,
      ],
    ),
    subscriptionSection(service.subscriptions.preferences, playback.settings),
    downloadsSection(
      available: service.downloadsAvailable,
      issue: service.downloadIssue,
      settings: service.bt.settingsListenable,
      onSave: service.bt.saveSettings,
    ),
    networkSection(proxy: service.proxy, connectivity: service.connectivity),
    storageSection(
      cleanup: () => cleanupOf(service),
      onRelaunch: relaunch,
      storage: service.storage,
      folders: (data: service.dataDirectory!, media: service.bt.directory),
      readTasks: () => downloads.snapshot.value.tasks,
    ),
    shortcutsSection(),
    aboutSection(
      update: service.update,
      onRestart: restartToUpdate,
      uninstall: service.uninstall,
      onUninstall: uninstallApp,
    ),
  ];

  Widget restoredDownloads(Widget Function() content) => ListenableBuilder(
    listenable: Listenable.merge([
      service.downloadsAvailable,
      service.downloadIssue,
    ]),
    builder: (context, _) {
      if (service.downloadsAvailable.value) return content();
      return switch (service.downloadIssue.value) {
        null => const DownloadsSkeleton(),
        final issue => Padding(
          padding: const EdgeInsets.all(pageGutter),
          // Restoring runs once per process, so a retry starts the app again.
          child: EmptyState(
            text: '缓存任务恢复失败',
            detail: issue,
            action: relaunch,
            actionLabel: '重新启动',
          ),
        ),
      };
    },
  );

  Widget pages() {
    if (_sections.contains(route)) kept.add(route);
    return Stack(
      fit: StackFit.expand,
      children: [
        for (final section in kept)
          _KeptPage(
            key: PageStorageKey(section),
            shown: route == section,
            builder: () => page(section),
          ),
        if (route == 'player')
          player()
        else if (!_sections.contains(route))
          PageEntrance(key: PageStorageKey(pageIdentity), child: page(route)),
      ],
    );
  }

  Widget page(String target) {
    if (storageSetup case final setup?) {
      return StorageSetup(storage: service.storage!, onDone: setup.complete);
    }
    if (!ready) {
      return startError == null
          ? _StartingPage(
              home: target == 'home',
              status: service.startupStatus,
              onOpenTracking: () => navigate('tracking'),
              onCalendar: () => navigate('calendar'),
            )
          : EmptyState(
              text: '应用服务未能启动',
              detail: startError,
              action: relaunch,
              actionLabel: '重新启动',
              others: [
                if (service.storage?.pending != null)
                  (
                    label: '取消迁移并重启',
                    onPressed: () => unawaited(cancelMigrationAndRelaunch()),
                  ),
                (
                  label: '软件日志',
                  onPressed: () => showAppLog(navigation.currentContext!),
                ),
              ],
            );
    }
    return switch (target) {
      'home' => homePage(),
      'search' => SearchPage(
        discovery: discovery,
        onOpenSubject: (subject) => unawaited(openSubject(subject)),
        onQuery: (query) => unawaited(refineSearch(query)),
      ),
      'calendar' => calendarPage(),
      'tracking' => trackingPage(),
      'subject' => subjectPage(),
      'resources' => resourcesPage(),
      'downloads' => restoredDownloads(downloadsPage),
      'sources' => sourcesPage(),
      'settings' => SettingsPage(
        sections: settingsSections(),
        target: settingsTarget,
      ),
      _ => const EmptyState(text: '打开一部喜欢的作品'),
    };
  }

  Widget homePage() => ShownListenableBuilder(
    listenable: _homeWatch,
    builder: (context) => HomePage(
      discovery: discovery,
      personal: personal,
      resume: resume,
      onOpenTracking: () => navigate('tracking'),
      onAccountAction: () => perform('登录或退出 Bangumi', personal.toggleAccount),
      onExplore: focusSearch,
      feedback: homeFeedback,
      onCalendar: () => navigate('calendar'),
      onRefresh: () => unawaited(refreshHome()),
      onOpenSubject: (subject) => unawaited(openSubject(subject)),
      scheduleFilter: scheduleFilter,
      range: continueRange.value,
      subscriptions: {
        for (final subscription in service.subscriptions.subscriptions.values)
          subscription.subjectId: switch (service.subscriptions.issueOf(
            subscription,
          )) {
            final issue? => (lateEpisode: issue.episode?.id, late: issue.late),
            null => (lateEpisode: null, late: null),
          },
      },
      onPlayEpisode: (subject, episode) => unawaited(
        coordinator.prepare(
          subject,
          episode,
          () => coordinator.selectEpisode(subject, episode),
        ),
      ),
    ),
  );

  Widget calendarPage() => ListenableBuilder(
    listenable: _calendarWatch,
    builder: (context, _) => CalendarPage(
      week: discovery.week,
      monday: discovery.weekMonday,
      thisMonday: DiscoveryController.mondayOf(service.catalog.scheduleDate),
      loading: discovery.weekLoading,
      error: discovery.weekError,
      heat: discovery.heat,
      heatError: discovery.heatError,
      onWeek: (monday) => unawaited(discovery.loadWeek(monday)),
      onOpenSubject: (subject) => unawaited(openSubject(subject)),
      onRetry: () => unawaited(discovery.loadWeek()),
      onRetryHeat: () => unawaited(discovery.loadHeat()),
      filter: scheduleFilter,
      watchingIds: {for (final item in personal.watching) item.id},
      collectedIds: {for (final item in personal.collection) item.id},
    ),
  );

  Widget trackingPage() => ShownListenableBuilder(
    listenable: discovery,
    builder: (context) => TrackingPage(
      personal: personal,
      resume: resume,
      airing: {
        for (final day in discovery.calendar)
          for (final item in day.items) item.id,
      },
      onOpenSubject: (subject) => unawaited(openSubject(subject)),
      onAccountAction: () => perform('登录或退出 Bangumi', personal.toggleAccount),
      onUnlock: () => perform('读取登录信息', personal.unlock),
      onSaveCredentials: () => perform('保存登录信息', personal.saveCredentials),
      onExplore: focusSearch,
      zoom: trackingZoom,
      menu: CollectionMenu(
        personal: personal,
        subscriptions: service.subscriptions,
        preferredGroups: () => playback.settings.preferredGroups,
        played: (id) => resume.played.containsKey(id),
        onWatch: watchNext,
        onFindResources: findResources,
        onError: showError,
      ),
    ),
  );

  Widget subjectPage() => ListenableBuilder(
    listenable: _subjectWatch,
    builder: (context, _) => SubjectPage(
      subjects: subjects,
      coverTint: themeCover != null && coverSeed != null,
      personal: personal,
      resume: resume,
      airings: [
        for (final day in discovery.calendar)
          for (final item in day.items)
            if (item.id == subjects.id) ?item.airingAt,
      ],
      community: service.community,
      catalog: service.catalog,
      onFindResources: (episode) {
        final item = subjects.subject;
        if (episode == null) {
          findResources(item);
        } else if (item != null) {
          unawaited(coordinator.chooseSource(item, episode));
        }
      },
      onPlayEpisode: (episode) {
        final item = subjects.subject!;
        unawaited(
          coordinator.prepare(
            item,
            episode,
            () => coordinator.selectEpisode(item, episode),
          ),
        );
      },
      onOpenEpisode: (episode) => unawaited(
        perform(
          '打开剧集',
          () => coordinator.openEpisode(subjects.subject!, episode),
        ),
      ),
      onOpenSubject: (subject) => unawaited(openSubject(subject)),
      onSearch: (query) => unawaited(searchCatalogue(query)),
      onError: showError,
      subscribeButton: (subject) => SubscribeButton(
        controller: service.subscriptions,
        subject: subject,
        preferredGroups: () => playback.settings.preferredGroups,
        onError: showError,
        markWatching: markWatchingFor(personal),
      ),
    ),
  );

  Widget resourcesPage() => ListenableBuilder(
    listenable: resources,
    builder: (context, _) {
      final subject = resources.state.subject;
      return ResourceSearchView(
        key: ValueKey(
          'resources:${subject?.id}:${resources.state.episode?.id}',
        ),
        search: resources,
        onOpenDownloads: openDownloads,
        onOpenSources: () => navigate('sources'),
        onPlay: (candidate, episode) => coordinator.prepare(
          subject!,
          episode,
          () => coordinator.playCandidate(candidate, subject, episode),
        ),
      );
    },
  );

  Widget downloadsPage() => DownloadsPage(
    downloads: downloads,
    onExplore: () => navigate('home'),
    onError: showError,
    onPlay: (id, fileId) => unawaited(playDownload(id, fileId)),
    subjectOf: (id) async =>
        await service.catalog.cached(id) ??
        await service.catalog.subject(id, forPlayback: true),
    onPlaySubject: coordinator.continueCache,
    hasProgress: (id) async => await service.library.lastPlayed(id) != null,
    subscriptions: service.subscriptions,
    preferredGroups: () => playback.settings.preferredGroups,
    onOpenNetworkSettings: () => openSettings('network'),
    onOpenSubject: (id) => unawaited(
      perform('打开番剧详情', () async {
        await openSubject(await service.catalog.cached(id) ?? Subject(id: id));
      }),
    ),
  );

  Widget sourcesPage() => SourcesPage(
    registry: service.sources,
    danmaku: service.danmaku,
    connectivity: service.connectivity,
    pikpak: service.pikpakTransfer,
    bilibili: service.bilibili,
    onOpenAccounts: () => openSettings('account'),
    onPlay: (stream) => coordinator.play(
      () async => service.library.online(stream),
      title: '在线视频',
    ),
    onOpenUpdates: () => openSettings('about'),
  );
}

/// Names what the start is doing only once it takes a while, such as moving
/// the data to a new folder.
class _StartingPage extends StatelessWidget {
  const _StartingPage({
    required this.home,
    required this.status,
    required this.onOpenTracking,
    required this.onCalendar,
  });
  final bool home;
  final ValueListenable<String> status;
  final VoidCallback onOpenTracking;
  final VoidCallback onCalendar;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      if (home)
        HomeSkeleton(onOpenTracking: onOpenTracking, onCalendar: onCalendar),
      Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.only(bottom: Gap.xl),
          child: MotionAppear(
            delay: 1000,
            child: ValueListenableBuilder<String>(
              valueListenable: status,
              builder: (context, status, _) => Semantics(
                liveRegion: true,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const BusyIndicator(size: 12),
                    const SizedBox(width: Gap.sm),
                    Text(status, style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

// The pages the sidebar leads to.
const _sections = ['home', 'tracking', 'downloads', 'sources', 'settings'];

/// Hidden, a page keeps what it last built, without animations or focus. Its
/// [PageEntrance] plays on the first showing only: fading in on each switch
/// read as a stall.
class _KeptPage extends StatefulWidget {
  const _KeptPage({
    required super.key,
    required this.shown,
    required this.builder,
  });
  final bool shown;
  final Widget Function() builder;

  @override
  State<_KeptPage> createState() => _KeptPageState();
}

class _KeptPageState extends State<_KeptPage> {
  Widget? page;

  /// Only tells whether the keyboard is in the page.
  final _area = FocusNode(skipTraversal: true, canRequestFocus: false);

  /// Given back when the page shows again; a pointer user's focus stays put.
  FocusNode? _lastFocus;

  @override
  void didUpdateWidget(_KeptPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.shown && !widget.shown) {
      final focus = FocusManager.instance.primaryFocus;
      _lastFocus = focus != null && focus.ancestors.contains(_area)
          ? focus
          : null;
    } else if (!oldWidget.shown && widget.shown) {
      final last = _lastFocus;
      _lastFocus = null;
      if (last == null ||
          FocusManager.instance.highlightMode !=
              FocusHighlightMode.traditional) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && (last.context?.mounted ?? false)) last.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _area.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.shown || page == null) page = widget.builder();
    return Visibility(
      visible: widget.shown,
      maintainState: true,
      child: Focus(
        focusNode: _area,
        child: ExcludeFocus(
          excluding: !widget.shown,
          child: _ThemeWhileShown(
            shown: widget.shown,
            child: PageEntrance(child: page!),
          ),
        ),
      ),
    );
  }
}

/// Holds the last shown theme while hidden, so the window's fades between
/// themes rebuild only the page in front.
class _ThemeWhileShown extends StatefulWidget {
  const _ThemeWhileShown({required this.shown, required this.child});
  final bool shown;
  final Widget child;

  @override
  State<_ThemeWhileShown> createState() => _ThemeWhileShownState();
}

class _ThemeWhileShownState extends State<_ThemeWhileShown> {
  ThemeData? _held;

  // Theme passes on the Cupertino theme above it, which follows the window's
  // fading theme, and Theme.of depends on that too; hold both.
  @override
  Widget build(BuildContext context) {
    final live = Theme.of(context);
    if (widget.shown || _held == null) _held = live;
    return CupertinoTheme(
      data: MaterialBasedCupertinoThemeData(materialTheme: _held!),
      child: Theme(data: _held!, child: widget.child),
    );
  }
}

/// Disposes a dialog's controller after its exit animation, not at the pop.
class _DisposingScope extends StatefulWidget {
  const _DisposingScope({required this.onDispose, required this.child});
  final VoidCallback onDispose;
  final Widget child;

  @override
  State<_DisposingScope> createState() => _DisposingScopeState();
}

class _DisposingScopeState extends State<_DisposingScope> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _PageLocation {
  const _PageLocation({
    required this.route,
    required this.accountId,
    required this.section,
    required this.subject,
    required this.query,
    required this.search,
    required this.resources,
    required this.pending,
  });
  final String route;
  final String accountId;
  final String section;
  final String query;
  final Subject? subject;
  final SearchResults? search;
  final ResourceSearchState? resources;

  /// Still loading when left, or failed to; loaded again on return.
  final bool pending;
}
