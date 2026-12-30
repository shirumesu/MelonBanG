import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/app_log.dart';
import '../core/content_cache.dart';
import '../core/credentials.dart';
import '../core/network.dart';
import '../core/notices.dart';
import '../core/proxy.dart';
import '../core/service_configuration.dart';
import '../core/settings.dart';
import '../core/storage_locations.dart';
import '../core/store.dart';
import '../features/acquisition/release_search.dart';
import '../features/acquisition/source_registry.dart';
import '../features/danmaku/danmaku_controller.dart';
import '../features/danmaku/danmaku_preferences.dart';
import '../features/danmaku/danmaku_repository.dart';
import '../features/discovery/discovery_controller.dart';
import '../features/downloads/download_repository.dart';
import '../features/downloads/downloads_controller.dart';
import '../features/network/connectivity.dart';
import '../features/playback/play_ranking.dart';
import '../features/playback/play_selection.dart';
import '../features/playback/playback.dart';
import '../features/playback/playback_coordinator.dart';
import '../features/playback/playback_library.dart';
import '../features/playback/resource_search.dart';
import '../features/playback/resume_controller.dart';
import '../features/subscriptions/subscription_controller.dart';
import '../features/sync/library_sync.dart';
import '../features/sync/settings_sync.dart';
import '../features/tracking/subject_controller.dart';
import '../features/tracking/tracking_controller.dart';
import '../features/tracking/tracking_repository.dart';
import '../features/update/app_update.dart';
import '../features/update/uninstall.dart';
import '../integrations/bangumi/account.dart';
import '../integrations/bangumi/collection.dart';
import '../integrations/bangumi/community.dart';
import '../integrations/bangumi/servers.dart';
import '../integrations/catalog.dart';
import '../integrations/danmaku/bahamut.dart';
import '../integrations/danmaku/bilibili.dart';
import '../integrations/danmaku/dandanplay.dart';
import '../integrations/danmaku/iqiyi.dart';
import '../integrations/danmaku/melon.dart';
import '../integrations/danmaku/tencent.dart';
import '../integrations/melon_api/source_rules.dart';
import '../integrations/sources/bilibili_account.dart';
import '../integrations/sources/engines.dart';
import '../integrations/transfer/libtorrent.dart';
import '../integrations/transfer/online.dart';
import '../integrations/transfer/pikpak.dart';
import '../integrations/transfer/pikpak_client.dart';
import 'retry_notice.dart';

/// The services the window uses: [start] builds them in dependency order,
/// [close] closes them in reverse.
class AppServices {
  AppServices({
    required this.configuration,
    required this.proxy,
    required this.settings,
    required this.locations,
  });

  /// Routes HTTP and online playback; installed before any client exists.
  final NetworkProxy proxy;
  final ServiceConfiguration configuration;

  /// Every saved setting; see the catalog.
  final Settings settings;

  /// For what the user waits on: a notice tells of a request sent again.
  late final api = ApiClient(
    onRetry: (uri, recovered) => unawaited(_retryNotice.watch(uri, recovered)),
  );
  late final _retryNotice = RetryNotice(notices);

  /// For what runs unasked or shows its own progress, such as covers,
  /// sources and syncing.
  final quietApi = ApiClient();

  /// The cards in the window's corner; services post to it, the window
  /// shows it.
  final notices = Notices();
  late final Credentials credentials;

  /// A data directory set for the process, which skips storage locations.
  static final String? _dataOverride =
      Platform.environment['MELONBANG_DATA_DIR'];

  /// Where the data and media are, null with [_dataOverride]. What kept it
  /// from being read fails [start].
  final Future<StorageLocations?> locations;
  String? dataDirectory;
  StorageLocations? storage;
  final startupStatus = ValueNotifier<String>('正在启动…');
  final downloadsAvailable = ValueNotifier<bool>(false);
  final downloadIssue = ValueNotifier<String?>(null);
  Future<void>? _restoringDownloads;

  late final AppStore store;
  late final AccountRepository account;
  late final CatalogRepository catalog;
  late final ContentCache cache;
  late final TrackingRepository tracking;
  late final BangumiPrivateClient community;
  late final DownloadRepository downloads;
  late final LibtorrentTransfer bt;
  late final PikPakTransfer pikpakTransfer;

  /// The Bilibili account the Bilibili video source and danmaku read as.
  late final BilibiliAccount bilibili;
  late final ReleaseSearch releases;
  late final SubscriptionController subscriptions;
  late final DanmakuController danmaku;
  late final PlaybackLibrary library;
  late final SourceRegistry sources;
  late final PlaySelectionRepository selection;
  late final Playback playback;
  late final PlaybackCoordinator coordinator;
  late final DiscoveryController discovery;
  late final TrackingController personal;
  late final SubjectController subjects;
  late final AppUpdate update;
  late final ConnectivityCheck connectivity;
  late final AppUninstall uninstall;

  /// Keeps the synced settings the same on the account's other devices.
  late final SettingsSync sync;

  /// The subscriptions and per-show records, when their sync is on.
  late final LibrarySync librarySync;

  /// The search shown on the resources page.
  late final ResourceSearchController resources;
  late final DownloadsController downloadList;
  late final ResumeController resume;
  Future<void>? _starting;
  Future<void>? _closing;
  final _dispose = <Future<void> Function()>[];
  Future<void> start() {
    if (_closing != null) return Future.error(StateError('应用服务已关闭'));
    return _starting ??= _start();
  }

  /// Finds [locations] before the services exist: the settings, which the
  /// window opens with, are in the data folder.
  static Future<StorageLocations?> findLocations() async =>
      _dataOverride == null ? await StorageLocations.open() : null;

  /// The data folder of [locations], which a pending move changes.
  static String dataFolderOf(StorageLocations? locations) =>
      locations?.data ?? _dataOverride!;

  Future<StorageLocations?> locate() async => storage = await locations;

  Future<void> _start() async {
    await _openDataDirectory();
    final credentialIdentity = _buildAccounts();
    final (mediaDirectory, pikpak) = _buildDownloads();
    _buildSources();
    _openSubscriptions();
    _openPlayback();
    // Independent reads of their own state; a failure reaches the start
    // screen as itself, not wrapped.
    await Future.wait([
      bilibili.initialize(),
      pikpak.initialize(),
      bt.loadPreferences(),
      update.initialize(),
      sources.initialize(),
      account.initialize(),
      _prepareUninstall(mediaDirectory, credentialIdentity),
    ]);
    _bindSourceNames();
    await _startSync();
    _restoreDownloads();
  }

  Future<void> _openDataDirectory() async {
    final storage = await locate();
    settings.storage.onFailed = (issue) {
      notices.show(
        Notice(issue, tone: NoticeTone.failed, key: 'settings-unsaved'),
      );
    };
    try {
      settings.storage.ensureRead();
      if (storage != null) {
        storage.onProgress = (message) => startupStatus.value = message;
        await settings.storage.between(storage.migrate);
        _tellUndeleted(storage.undeleted);
      }
    } finally {
      // After the move, which takes the folder along. What stopped it, or
      // kept the settings from being read, goes to the log too.
      dataDirectory = dataFolderOf(storage);
      appLog.open(p.join(dataDirectory!, 'logs'));
    }
    if (storage != null) unawaited(storage.prepare());
    await Directory(dataDirectory!).create(recursive: true);
    store = await AppStore.open(p.join(dataDirectory!, AppStore.fileName));
    _dispose.add(store.close);
    cache = ContentCache(quietApi, store);
    _dispose.add(cache.close);
    cache.initialize();
  }

  void _tellUndeleted(List<String> paths) {
    if (paths.isEmpty) return;
    final more = paths.length > 1 ? '等 ${paths.length} 个文件' : '';
    notices.show(
      Notice(
        '数据已迁移，原位置还有旧文件没能删除',
        detail: '「${paths.first}」$more可能正被其他程序使用，之后可以手动删除',
        tone: NoticeTone.warning,
        sticky: true,
      ),
    );
  }

  /// Builds the Bangumi and Bilibili accounts and what reads through them;
  /// returns the identity the credentials are kept under.
  String _buildAccounts() {
    final credentialFolder = p.join(dataDirectory!, 'credentials');
    // A keyring entry (macOS, Linux) outlives a moved data folder.
    final credentialIdentity = storage?.credentialIdentity ?? credentialFolder;
    credentials = platformCredentials(
      Platform.isWindows ? credentialFolder : credentialIdentity,
    );
    final servers = BangumiServers();
    account = AccountRepository(
      api,
      servers,
      credentials,
      store: store,
      configuration: configuration,
    );
    _dispose.add(account.close);
    catalog = CatalogRepository(
      api,
      store,
      cache,
      servers,
      isSignedIn: _bangumiSignedIn,
      authToken: _bangumiToken,
    );
    _dispose.add(catalog.close);
    tracking = TrackingRepository(
      store,
      account,
      BangumiCollection(account),
      catalog,
    );
    community = BangumiPrivateClient(account);
    _dispose.add(tracking.close);
    bilibili = BilibiliAccount(api, credentials);
    _dispose.add(() async => bilibili.dispose());
    return credentialIdentity;
  }

  bool _bangumiSignedIn() =>
      account.session != null &&
      !account.needsAuthorization &&
      !account.sessionExpired;

  Future<String?> _bangumiToken() async {
    if (!_bangumiSignedIn()) return null;
    try {
      return await account.accessToken();
    } on CredentialInteractionRequired {
      return null;
    } on Object catch (error) {
      if (error is StateError) return null;
      rethrow;
    }
  }

  /// Builds the download transfers; returns the folder they save to and the
  /// PikPak client to initialize concurrently.
  (String, PikPakClient) _buildDownloads() {
    final pikpak = PikPakClient(credentials);
    _dispose.add(() async => pikpak.close());
    final mediaDirectory =
        storage?.media ?? p.join(dataDirectory!, 'downloads');
    bt = LibtorrentTransfer(store, settings, mediaDirectory);
    pikpakTransfer = PikPakTransfer(store, mediaDirectory, pikpak, notices);
    // Sources are set up below; tasks resolve entries only once running.
    final online = OnlineDownloads(
      store,
      mediaDirectory,
      quietApi,
      (ref) => sources.resolve(ref),
    );
    downloads = DownloadRepository([bt, pikpakTransfer, online]);
    _dispose.add(downloads.close);
    return (mediaDirectory, pikpak);
  }

  void _buildSources() {
    library = PlaybackLibrary(store, downloads, catalog);
    update = AppUpdate(quietApi, settings);
    danmaku = DanmakuController(
      DanmakuRepository(store, catalog, [
        MelonDanmaku(
          api,
          token: account.accessToken,
          signedIn: () => account.profile != null,
        ),
        DandanplayDanmaku(quietApi, configuration),
        BilibiliDanmaku(quietApi, bilibili),
        BahamutDanmaku(quietApi),
        TencentDanmaku(quietApi),
        IqiyiDanmaku(quietApi),
      ]),
      DanmakuPreferences(settings),
    );
    _dispose.add(() {
      danmaku.dispose();
      danmaku.preferences.dispose();
      return Future<void>.value();
    });
    sources = SourceRegistry(
      quietApi,
      settings,
      SourceRulesClient(quietApi),
      sourceEngines(quietApi, bilibili: bilibili),
    );
    _dispose.add(() async => sources.dispose());
    connectivity = ConnectivityCheck(sources, proxy);
    _dispose.add(() async => connectivity.dispose());
  }

  void _bindSourceNames() {
    // Sync conflicts name a source as the Sources page does; one no longer
    // offered keeps its id.
    settings.sourceName = (id) =>
        [
          for (final instance in sources.instances)
            if (instance.id == id) instance.name,
          for (final provider in danmaku.repository.matchers)
            if (provider.id == id) provider.label,
          if (id == 'pikpak') 'PikPak',
        ].firstOrNull ??
        id;
  }

  Future<void> _prepareUninstall(
    String mediaDirectory,
    String credentialIdentity,
  ) async {
    final support = (await getApplicationSupportDirectory()).path;
    final folders = <String>[];
    for (final folder in [support, dataDirectory!, mediaDirectory]) {
      if (folders.any(
        (kept) => p.equals(kept, folder) || p.isWithin(kept, folder),
      )) {
        continue;
      }
      folders.removeWhere((kept) => p.isWithin(folder, kept));
      folders.add(folder);
    }
    uninstall = AppUninstall(
      dataFolders: folders,
      keychainService: Platform.isMacOS
          ? KeyringCredentials.serviceFor(credentialIdentity)
          : null,
    );
  }

  void _openSubscriptions() {
    releases = ReleaseSearch(quietApi, sources, downloads);
    // Closed before the downloads it adds to.
    subscriptions = SubscriptionController(
      store: store,
      catalog: catalog,
      releases: releases,
      downloads: downloads,
      tracking: tracking,
      library: library,
      preferences: SubscriptionPreferences(
        settings,
        subtitleLanguage: () => playback.settings.subtitleLanguage,
      ),
      preferredGroups: () => playback.settings.preferredGroups,
    );
    _dispose.add(subscriptions.close);
  }

  void _openPlayback() {
    selection = PlaySelectionRepository(
      store,
      library,
      downloads,
      releases,
      sources,
      pikpakTransfer,
    );
    playback = Playback(
      library,
      downloads,
      danmaku,
      settings,
      api.client,
      notices,
    )..shaderFolder = p.join(dataDirectory!, 'shaders');
    selection.remember = () => playback.settings.rememberSource;
    // A subscribed show picks as its subscription does; others as a new
    // subscription would start, the preferred groups after the named ones.
    selection.taste = (subjectId) {
      final preferred = playback.settings.preferredGroups;
      final filter =
          subscriptions.subscriptions[subjectId]?.filter ??
          subscriptions.preferences.defaultFilter(preferred);
      return ReleaseTaste(
        groups: {...filter.groupNames(preferred), ...preferred}.toList(),
        qualities: filter.qualities,
        languages: filter.languages,
        forms: filter.forms,
      );
    };
    coordinator = PlaybackCoordinator(
      playback,
      selection,
      library,
      tracking,
      downloads,
    );
    _dispose.add(coordinator.close);
    discovery = DiscoveryController(catalog);
    personal = TrackingController(account, tracking);
    subjects = SubjectController(tracking);
    resources = newResourceSearch();
    downloadList = DownloadsController(downloads, stopSeeding: bt.stopSeeding);
    _dispose.add(downloadList.close);
    resume = ResumeController(library, tracking);
  }

  Future<void> _startSync() async {
    librarySync = LibrarySync(
      settings: settings,
      store: store,
      subscriptions: subscriptions,
      selection: selection,
      danmaku: danmaku.repository,
      playback: library,
    );
    sync = SettingsSync(
      api: quietApi,
      settings: settings,
      token: account.accessToken,
      // An expired login waits for a sign-in as a signed-out one does: the
      // sign-in then reads as an account change, and syncs.
      userId: () => account.profile == null || account.sessionExpired
          ? null
          : account.userId,
      accountChanges: account.changes,
      parts: [librarySync],
    );
    librarySync.forgetBase = sync.forgetBase;
    _flushSync = sync.flush;
    _dispose.add(() async {
      sync.dispose();
      await librarySync.dispose();
    });
    tracking.start();
    await subscriptions.start();
    if (!settings.get(LibrarySync.joinedSetting)) {
      await sync.forgetBaseOf(librarySync);
      await settings.set(LibrarySync.joinedSetting, true);
    }
    // After the subscriptions are read: before, there would seem to be none.
    sync.start();
  }

  void _restoreDownloads() {
    _restoringDownloads = downloads.initialize();
    unawaited(
      _restoringDownloads!.then(
        (_) {
          downloadsAvailable.value = true;
        },
        onError: (Object error, StackTrace stack) {
          downloadIssue.value = appLog.failed('恢复缓存任务', error, stack);
        },
      ),
    );
  }

  /// A separate search, e.g. for the player's resource sheet.
  ResourceSearchController newResourceSearch() =>
      ResourceSearchController(selection, playback);

  /// [SettingsSync.flush], once sync is built.
  Future<void> Function(Duration limit)? _flushSync;

  void _closeNetwork() {
    api.close();
    quietApi.close();
  }

  /// Closes the services. With [upload], a synced change still waiting to
  /// go up first gets that long to: the place an episode was just left at
  /// goes up only after a pause in playing, so quitting right after
  /// watching would leave the account's other devices an older place until
  /// this one starts again. A caller with little time, such as the end of
  /// the system session, leaves it out.
  Future<void> close({Duration upload = Duration.zero}) =>
      _closing ??= _close(upload);
  Future<void> _close(Duration upload) async {
    if (_starting == null) {
      _closeNetwork();
      await proxy.close();
      return;
    }
    try {
      await _starting;
    } on Object catch (_) {
      // The failed start already shows; what it did start still needs closing.
    }
    if (upload > Duration.zero) await _flushSync?.call(upload);
    _closeNetwork();
    try {
      await _restoringDownloads;
    } on Object catch (_) {
      // The failure already shows on the downloads page, as [downloadIssue].
    }
    (Object, StackTrace)? failure;
    for (final close in [
      ..._dispose.reversed,
      settings.storage.between,
      proxy.close,
    ]) {
      try {
        await close();
      } on Object catch (e, stack) {
        appLog.ignored('关闭服务', e, stack);
        failure ??= (e, stack);
      }
    }
    if (failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  }
}
