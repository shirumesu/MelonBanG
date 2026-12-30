import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:melon_libtorrent/melon_libtorrent.dart' as lt;
import 'package:path/path.dart' as p;

import '../../core/app_log.dart';
import '../../core/error_message.dart';
import '../../core/json.dart';
import '../../core/settings.dart';
import '../../core/store.dart';
import '../../domain/bittorrent_settings.dart';
import '../../domain/torrent_identity.dart';
import '../../domain/transfer.dart';
import 'records.dart';

/// BT through libtorrent: queueing, seeding policy and streaming of
/// incomplete files.
class LibtorrentTransfer implements TorrentTransfer, PreparedTransfer {
  LibtorrentTransfer(this.store, this.preferences, String directory)
    : directory = p.normalize(p.absolute(directory)) {
    // Seeding changed on another device.
    preferences.watch([settingsSetting.key], () {
      if (!preferences.changedBySync || _closed) return;
      // A failed save shows on its task, and a failed restore reaches the
      // caller of [initialize].
      unawaited(
        _apply(
          BitTorrentSettings.fromJson(object(preferences.get(settingsSetting))),
        ).catchError(
          // Errors surface on affected tasks or initialize().
          (Object error) => appLog.ignored('应用 BT 设置', error),
        ),
      );
    });
  }
  final AppStore store;
  final Settings preferences;

  /// The download policy. Seeding follows the account; speeds, queues and
  /// the network side fit this computer and its connection, so they stay.
  static const settingsSetting = JsonSetting(
    'bittorrent',
    fallback: <String, dynamic>{},
    sync: SettingSync.synced,
    label: 'BT 设置',
    localFields: {
      'downloadKiB',
      'uploadKiB',
      'activeDownloads',
      'activeSeeds',
      'connectionsPerTask',
      'listenPort',
      'resumeOnStartup',
      'dht',
      'upnp',
      'ipv6',
      'forceEncryption',
    },
    fieldLabels: {
      'seedMode': '下载与做种 › 做种',
      'seedRatio': '下载与做种 › 分享率',
      'seedMinutes': '下载与做种 › 做种时长',
    },
  );
  @override
  final String directory;
  @override
  CacheMethod get method => CacheMethod.bt;
  final _changes = StreamController<void>.broadcast();
  @override
  Stream<void> get changes => _changes.stream;
  final _tasks = <String, Json>{};
  final _handles = <String, int>{};
  final _files = <String, List<Json>>{};
  final _adding = <String, Future<Json>>{};
  final _removing = <String, Future<void>>{};
  StreamSubscription<dynamic>? _subscription;
  Future<void>? _initializing;
  Future<void>? _restoring;
  Future<void>? _loadingPreferences;
  Future<void> get ready => _restoring ?? initialize();
  final _fileReadAt = <String, int>{};
  final _pendingWrites = <String, Json>{};
  final _writeWaiters = <Completer<void>>[];
  Future<void>? _writes;
  Future<void>? _closing;
  bool _closed = false;

  /// How BT runs; a change made here or synced from another device tells.
  ValueListenable<BitTorrentSettings> get settingsListenable => _settings;
  final ValueNotifier<BitTorrentSettings> _settings = ValueNotifier(
    const BitTorrentSettings(),
  );
  BitTorrentSettings get settings => _settings.value;
  final _verifying = <String>{};
  final _checkingFiles = <String>{};
  final _running = <String>{};
  final _uploaded = <String, int>{};
  final _streams = <int, String>{};
  final _clock = Stopwatch()..start();
  int _lastTick = 0;
  int _lastSaved = 0;

  Future<void> saveSettings(BitTorrentSettings value) async {
    _requireOpen();
    await preferences.set(settingsSetting, value.toJson());
    await _apply(value);
  }

  /// Runs the engine and the tasks by [value].
  Future<void> _apply(BitTorrentSettings value) async {
    // Before restoring, the tasks read the value as they start.
    if (_restoring == null) {
      _settings.value = value;
      return;
    }
    // One that failed is for the caller of [initialize]; the settings still
    // take effect.
    await settleAll([?_restoring]);
    if (_closed) return;
    _settings.value = value;
    if (_initializing != null) {
      await _initializing;
      // Closing disposes the engine meanwhile.
      if (_closed) return;
      lt.MelonLibtorrent.instance.configureSession(_engineConfig(settings));
      _schedule();
    }
    await Future.wait([
      for (final task in _tasks.values) _persist('${task['id']}', task),
    ]);
    _emit();
  }

  @override
  Future<void> initialize() => _restoring ??= _restore();

  Future<void> loadPreferences() => _loadingPreferences ??= _loadPreferences();

  Future<void> _loadPreferences() async {
    // Kept in the database before settings had one home; moved once.
    if (!preferences.isSet(settingsSetting)) {
      if (await store.get('settings', 'bittorrent') case final saved?) {
        await preferences.set(settingsSetting, saved);
        await store.remove('settings', 'bittorrent');
      }
    }
    _settings.value = BitTorrentSettings.fromJson(
      object(preferences.get(settingsSetting)),
    );
  }

  Future<void> _restore() async {
    await loadPreferences();
    final restored = await store.list('downloads');
    restored.sort(
      (a, b) => number(a['createdAt']).compareTo(number(b['createdAt'])),
    );
    for (final task in restored) {
      if (await taskDeletedOutside(task, directory)) {
        await _discard(task);
        try {
          await _deleteFolder('${task['id']}', '${task['savePath']}');
        } on Object catch (_) {
          // In the log; an emptied folder left behind stops no other task.
        }
        continue;
      }
      task['coverUrl'] ??= await cachedCover(store, task['subjectId'] as int?);
      task['manualPaused'] ??= task['status'] == 'paused';
      if (!settings.resumeOnStartup) task['manualPaused'] = true;
      task['peerCount'] = 0;
      const [
        'knownPeerCount',
        'trackerCount',
        'workingTrackers',
        'failedTrackers',
        'dhtNodes',
      ].forEach(task.remove);
      task['downloadSpeedBytesPerSecond'] = 0;
      task['uploadSpeedBytesPerSecond'] = 0;
      _files['${task['id']}'] = objects(task['files']);
      final existingFingerprint = task['fingerprint'];
      if (existingFingerprint is! String || existingFingerprint.isEmpty) {
        try {
          task['fingerprint'] = task['kind'] == 'magnet'
              ? magnetInfoHash(Uri.parse('${task['input']}'))
              : torrentInfoHash(await File('${task['input']}').readAsBytes());
        } on FormatException {
          // An invalid magnet or torrent: attaching below fails the task.
        } on FileSystemException {
          // A torrent file that is gone: attaching below fails the task unless
          // its resume data stands in.
        }
      }
      _tasks['${task['id']}'] = task;
    }
    // Without a task to seed or download, the engine waits for [prepare] or
    // the first magnet instead of loading at startup.
    final toAttach = [
      for (final task in _tasks.values)
        if (task['detached'] != true) task,
    ];
    if (toAttach.isNotEmpty) {
      await _engine();
      var attached = 0;
      for (final task in toAttach) {
        if (attached++ % 8 == 0) await Future<void>.delayed(Duration.zero);
        try {
          _attach(task, restoring: true);
        } on Object catch (e) {
          task['status'] = 'failed';
          task['errorMessage'] = appLog.failed('恢复「${task['title']}」', e);
        }
      }
      _schedule();
    }
    _emit();
  }

  /// A cold DHT takes tens of seconds to find peers: started by a release
  /// search, it is warm by the time the magnet it finds is added. After a
  /// failed start that add starts it again, and reports a second failure.
  @override
  void prepare() {
    if (!_closed) _engine().ignore();
  }

  /// Starts the engine once; a start that failed, as on a disk not plugged
  /// in, leaves the next caller to try again.
  Future<void> _engine() =>
      _initializing ??= _startEngine().onError<Object>((error, stack) {
        _initializing = null;
        Error.throwWithStackTrace(error, stack);
      });

  Future<void> _startEngine() async {
    await Directory(directory).create(recursive: true);
    await Directory(p.join(directory, 'metadata')).create(recursive: true);
    await lt.MelonLibtorrent.init(
      defaultSavePath: directory,
      userAgent: 'Melonbang/1.0',
      peerFingerprint: '-MB1000-',
      handshakeClientVersion: 'Melonbang/1.0',
    );
    lt.MelonLibtorrent.instance.configureSession(_engineConfig(settings));
    _lastTick = _clock.elapsedMilliseconds;
    _subscription = lt.MelonLibtorrent.instance.torrentUpdates.listen(_update);
  }

  void _update(Map<int, lt.TorrentInfo> snapshot) {
    if (_closed) return;
    final now = _clock.elapsedMilliseconds;
    final elapsed = (now - _lastTick) / 1000;
    _lastTick = now;
    final before = {for (final t in _tasks.values) '${t['id']}': t['status']};
    final shown = {for (final t in _tasks.values) t['id']: _shown(t)};
    var filesRead = false;
    for (final MapEntry(key: id, value: handle) in _handles.entries.toList()) {
      final info = snapshot[handle];
      final task = _tasks[id];
      if (info == null || task == null) continue;
      if (task['status'] == 'seeding' && info.isFinished && !info.isPaused) {
        task['seedSeconds'] = number(task['seedSeconds']) + elapsed;
      }
      if (_updateTask(id, handle, task, info, now: now)) filesRead = true;
    }
    _schedule();
    _persistChanged(before, now);
    // The engine reports every poll; a seeding task with no peers changes
    // nothing anyone sees.
    if (filesRead ||
        shown.length != _tasks.length ||
        _tasks.values.any((t) => !_sameShown(shown[t['id']], _shown(t)))) {
      _emit();
    }
  }

  /// Takes [info], the engine's report on [task], into it; true when its
  /// files were read again.
  bool _updateTask(
    String id,
    int handle,
    Json task,
    lt.TorrentInfo info, {
    required int now,
  }) {
    final wasComplete = task['complete'] == true;
    final checking =
        info.state == lt.TorrentState.checkingFiles ||
        info.state == lt.TorrentState.checkingResume;
    final wasChecking = _checkingFiles.contains(id);
    if (checking) {
      _checkingFiles.add(id);
    } else {
      _checkingFiles.remove(id);
    }
    final previousUpload = _uploaded[id] ?? 0;
    task['uploadedBytes'] =
        number(task['uploadedBytes']).toInt() +
        (info.totalUploaded - previousUpload).clamp(0, info.totalUploaded);
    _uploaded[id] = info.totalUploaded;
    task.addAll(_reported(task, info, checking: checking));
    if (!wasComplete && task['complete'] == true) {
      lt.MelonLibtorrent.instance.saveResume(handle, _resumePath(task));
    }
    _updateStatus(id, task, info, checking: checking);
    final refreshFiles =
        wasChecking != checking ||
        wasComplete != (!checking && info.isFinished) ||
        _filesStale(id, info, now, checking: checking);
    if (!info.hasMetadata || !refreshFiles) return false;
    _fileReadAt[id] = now;
    _readFiles(id, handle, task, checking: checking);
    return true;
  }

  /// Whether [id]'s files were never read, or were read 3 s ago while it
  /// downloads.
  bool _filesStale(
    String id,
    lt.TorrentInfo info,
    int now, {
    required bool checking,
  }) =>
      !_fileReadAt.containsKey(id) ||
      !_files.containsKey(id) ||
      _files[id]!.isEmpty ||
      (!info.isPaused &&
          !info.isFinished &&
          !checking &&
          now - (_fileReadAt[id] ?? 0) >= 3000);

  static Json _reported(
    Json task,
    lt.TorrentInfo info, {
    required bool checking,
  }) => {
    'title': info.name.isEmpty ? task['title'] : info.name,
    'progress': checking ? 0.0 : info.progress,
    'downloadSpeedBytesPerSecond': info.downloadRate,
    'uploadSpeedBytesPerSecond': info.uploadRate,
    'peerCount': info.numPeers,
    'knownPeerCount': info.knownPeers,
    'trackerCount': info.trackerCount,
    'workingTrackers': info.workingTrackers,
    'failedTrackers': info.failedTrackers,
    'dhtNodes': info.dhtNodes,
    'errorMessage': info.errorMsg.isEmpty
        ? null
        : torrentFailure(info.errorMsg),
    'totalBytes': info.totalWanted,
    'downloadedBytes': info.totalDone,
    'complete': !checking && info.isFinished,
  };

  void _updateStatus(
    String id,
    Json task,
    lt.TorrentInfo info, {
    required bool checking,
  }) {
    if (info.errorMsg.isNotEmpty) {
      if (task['status'] != 'failed') {
        appLog.warn('BT 引擎报告「${task['title']}」出错：${info.errorMsg}');
      }
      task['status'] = 'failed';
      _verifying.remove(id);
      task['manualPaused'] = true;
    } else if (checking || (_verifying.contains(id) && !info.hasMetadata)) {
      task['status'] = 'checking';
    } else {
      _verifying.remove(id);
      task['status'] = info.isFinished
          ? 'seeding'
          : info.hasMetadata
          ? 'downloading'
          : 'metadata';
    }
  }

  void _readFiles(String id, int handle, Json task, {required bool checking}) {
    _files[id] = lt.MelonLibtorrent.instance
        .getFiles(handle)
        .map(
          (file) => <String, dynamic>{
            'id': '${file.index}',
            'downloadId': id,
            'name': file.name,
            'path': p.join('${task['savePath']}', file.path),
            'size': file.size,
            'progress': checking
                ? 0.0
                : file.size == 0
                ? 1.0
                : (file.downloadedBytes / file.size).clamp(0.0, 1.0),
            'mediaKind':
                !p.split(file.path).contains('.pad') &&
                    mayBeVideo(file.name, file.size)
                ? 'video'
                : 'other',
          },
        )
        .toList();
    task['files'] = _files[id];
    if (task['kind'] == 'magnet' && task['metadataPath'] == null) {
      final path = p.join(
        directory,
        'metadata',
        '${task['fingerprint']}.torrent',
      );
      if (lt.MelonLibtorrent.instance.saveMetadata(handle, path)) {
        task['metadataPath'] = path;
      }
    }
  }

  /// Saves each task whose status changed since [before], and every 30 s
  /// those still changing.
  void _persistChanged(Map<String, Object?> before, int now) {
    final periodic = now - _lastSaved >= 30000;
    for (final task in _tasks.values) {
      final changing = switch (task['status']) {
        'downloading' || 'metadata' || 'seeding' || 'checking' => true,
        _ => false,
      };
      if ((periodic && (changing || task['persistenceError'] != null)) ||
          before['${task['id']}'] != task['status']) {
        unawaited(
          _persist('${task['id']}', task).catchError((Object _) {
            // The error is visible on the task; the next snapshot retries saving.
            _emit();
          }),
        );
      }
    }
    if (periodic) _lastSaved = now;
  }

  static const _shownKeys = [
    'status',
    'title',
    'progress',
    'downloadSpeedBytesPerSecond',
    'uploadSpeedBytesPerSecond',
    'peerCount',
    'errorMessage',
    'totalBytes',
    'downloadedBytes',
    'uploadedBytes',
    'complete',
    'seedStopReason',
  ];

  /// What the downloads page shows of [task], seeding time in minutes.
  /// Swarm diagnostics (DHT nodes, trackers) count only while a task fetches
  /// metadata or downloads, where its hints read them; a seeding or paused
  /// task would otherwise redraw every second as the DHT fluctuates.
  static List<Object?> _shown(Json task) {
    final active =
        task['status'] == 'metadata' || task['status'] == 'downloading';
    return [
      for (final key in _shownKeys) task[key],
      if (active) ...[
        task['knownPeerCount'],
        task['trackerCount'],
        task['workingTrackers'],
        task['failedTrackers'],
        task['dhtNodes'],
      ],
      (number(task['seedSeconds']) / 60).floor(),
    ];
  }

  static bool _sameShown(List<Object?>? a, List<Object?> b) {
    if (a == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _schedule() {
    if (_handles.isEmpty) return;
    final engine = lt.MelonLibtorrent.instance;
    var downloading = 0;
    var seeding = 0;
    bool seedSlot() =>
        settings.activeSeeds == 0 || seeding++ < settings.activeSeeds;
    bool downloadSlot() =>
        settings.activeDownloads == 0 ||
        downloading++ < settings.activeDownloads;
    final ordered = [
      ..._tasks.values.where((task) => _streams.containsValue('${task['id']}')),
      ..._tasks.values.where(
        (task) => !_streams.containsValue('${task['id']}'),
      ),
    ];
    for (final task in ordered) {
      final id = '${task['id']}';
      final handle = _handles[id];
      if (handle == null || _verifying.contains(id)) continue;
      final run = _settleStatus(
        task,
        seedSlot: seedSlot,
        downloadSlot: downloadSlot,
      );
      if (run && !_running.contains(id)) {
        engine.resumeTorrent(handle);
        _running.add(id);
      } else if (!run && _running.remove(id)) {
        engine.pauseTorrent(handle);
      }
      if (!run) {
        task['downloadSpeedBytesPerSecond'] = 0;
        task['uploadSpeedBytesPerSecond'] = 0;
        task['peerCount'] = 0;
      }
    }
  }

  /// Sets [task]'s status by its state and the settings, taking a seeding
  /// or download slot when it would run; whether it runs.
  bool _settleStatus(
    Json task, {
    required bool Function() seedSlot,
    required bool Function() downloadSlot,
  }) {
    if (task['errorMessage'] != null) {
      task['status'] = 'failed';
    } else if (task['seedingStopped'] == true && task['complete'] == true) {
      task['status'] = 'completed';
      task['seedStopReason'] = SeedStop.manual.name;
    } else if (task['manualPaused'] == true) {
      task['status'] = 'paused';
    } else if (task['complete'] == true) {
      final reason = settings.stopReason(
        number(task['totalBytes']).toInt(),
        number(task['uploadedBytes']).toInt(),
        number(task['seedSeconds']),
      );
      task['seedStopReason'] = reason?.name;
      if (reason != null) {
        task['status'] = 'completed';
      } else {
        final run = seedSlot();
        task['status'] = run ? 'seeding' : 'queued';
        return run;
      }
    } else {
      task['seedStopReason'] = null;
      final run = downloadSlot();
      if (!run) {
        task['status'] = 'queued';
      } else if (task['status']
          case 'queued' || 'paused' || 'failed' || 'completed') {
        task['status'] = 'metadata';
      }
      return run;
    }
    return false;
  }

  void _attach(Json task, {bool restoring = false}) {
    final id = '${task['id']}';
    final engine = lt.MelonLibtorrent.instance;
    final metadata = task['metadataPath'];
    final localMetadata = metadata != null && File('$metadata').existsSync();
    final resume = restoring && File(_resumePath(task)).existsSync();
    // Verify restored local data without entering a network transfer state;
    // with resume data that only compares file sizes.
    final verify =
        restoring && (task['kind'] == 'torrent' || localMetadata || resume);
    final handle = resume
        ? engine.addResume(
            _resumePath(task),
            '${task['savePath']}',
            !verify,
            verify,
          )
        : task['kind'] == 'magnet' && !localMetadata
        ? engine.addMagnet(
            '${task['input']}',
            '${task['savePath']}',
            false,
            !verify,
            verify,
          )
        : engine.addTorrentFile(
            localMetadata ? '$metadata' : '${task['input']}',
            '${task['savePath']}',
            false,
            !verify,
            verify,
          );
    _handles[id] = handle;
    if (verify) {
      _verifying.add(id);
      task['status'] = 'checking';
      task['progress'] = 0.0;
      for (final file in _files[id] ?? <Json>[]) {
        file['progress'] = 0.0;
      }
    }
  }

  /// Where the task's fast-resume data is kept: written once it finishes
  /// and at close, so a restart does not hash its files again.
  String _resumePath(Json task) =>
      p.join(directory, 'metadata', '${task['fingerprint']}.resume');

  @override
  List<DownloadTask> tasks() => [
    for (final task in _tasks.values)
      downloadTask({
        ...task,
        'files': _files['${task['id']}'] ?? const <Json>[],
      }, CacheMethod.bt),
  ];

  @override
  Future<DownloadTask> addMagnet(
    Uri magnet, {
    String? title,
    int? subjectId,
    int? episodeId,
    String? coverUrl,
    List<String> releaseGroups = const [],
  }) async {
    return downloadTask(
      await _add(
        'magnet',
        magnet.toString(),
        magnetInfoHash(magnet),
        title ?? magnet.queryParameters['dn'] ?? '正在获取种子信息',
        (
          subjectId: subjectId,
          episodeId: episodeId,
          coverUrl: coverUrl,
          releaseGroups: releaseGroups,
        ),
      ),
      CacheMethod.bt,
    );
  }

  @override
  Future<DownloadTask> addTorrent(
    Uint8List bytes,
    String name, {
    int? subjectId,
    int? episodeId,
    String? coverUrl,
    List<String> releaseGroups = const [],
  }) async {
    final fingerprint = torrentInfoHash(bytes);
    return downloadTask(
      await _add(
        'torrent',
        p.join(directory, 'metadata', '$fingerprint.torrent'),
        fingerprint,
        name,
        (
          subjectId: subjectId,
          episodeId: episodeId,
          coverUrl: coverUrl,
          releaseGroups: releaseGroups,
        ),
        metadataBytes: bytes,
      ),
      CacheMethod.bt,
    );
  }

  Future<Json> _add(
    String kind,
    String input,
    String fingerprint,
    String title,
    ReleasePlace place, {
    Uint8List? metadataBytes,
  }) => _adding.putIfAbsent(
    fingerprint,
    () =>
        _create(
          kind,
          input,
          fingerprint,
          title,
          place,
          metadataBytes: metadataBytes,
        ).whenComplete(() {
          unawaited(_adding.remove(fingerprint));
        }),
  );

  Future<Json> _create(
    String kind,
    String input,
    String fingerprint,
    String title,
    ReleasePlace place, {
    Uint8List? metadataBytes,
  }) async {
    final (:subjectId, :episodeId, :coverUrl, :releaseGroups) = place;
    await ready;
    final resolvedCover = coverUrl ?? await cachedCover(store, subjectId);
    await _removing[fingerprint];
    _requireOpen();
    final existing = _tasks.values
        .where((t) => t['fingerprint'] == fingerprint)
        .firstOrNull;
    if (existing != null) {
      var changed = backfillPlace(
        existing,
        subjectId,
        episodeId,
        resolvedCover,
      );
      // Adding a torrent some files of which were deleted fetches them again.
      if (existing['detached'] == true) {
        await _engine();
        _requireOpen();
        existing.remove('detached');
        existing['seedStopReason'] = null;
        _attach(existing, restoring: true);
        _schedule();
        await _persist('${existing['id']}', existing);
        _emit();
      }
      if (releaseGroups.isNotEmpty &&
          ((existing['releaseGroups'] as List?)?.isEmpty ?? true)) {
        existing['releaseGroups'] = List<String>.of(releaseGroups);
        changed = true;
      }
      if (changed) {
        await _persist('${existing['id']}', existing);
        _emit();
      }
      return existing;
    }
    await _engine();
    if (metadataBytes != null) {
      final pending = File('$input.pending');
      await pending.writeAsBytes(metadataBytes, flush: true);
      await pending.rename(input);
    }
    final id = newId();
    final savePath = p.join(directory, id);
    await Directory(savePath).create(recursive: true);
    // Closing waits for this add, then saves and disposes what it attached.
    final task = <String, dynamic>{
      'id': id,
      'createdAt': DateTime.now().millisecondsSinceEpoch,
      'kind': kind,
      'input': input,
      'fingerprint': fingerprint,
      'title': title,
      if (releaseGroups.isNotEmpty)
        'releaseGroups': List<String>.of(releaseGroups),
      'savePath': savePath,
      'subjectId': subjectId,
      'episodeId': episodeId,
      'coverUrl': resolvedCover,
      'status': 'metadata',
      'progress': 0.0,
      'peerCount': 0,
      'downloadSpeedBytesPerSecond': 0,
    };
    _attach(task);
    _tasks[id] = task;
    _schedule();
    await _persist(id, task);
    _emit();
    return task;
  }

  Future<void> stopSeeding(String id) async {
    await ready;
    _requireOpen();
    final task = _task(id);
    if (task['complete'] != true) throw StateError('文件尚未下载完成');
    task['seedingStopped'] = true;
    task['manualPaused'] = false;
    _schedule();
    await _persist(id, task);
    _emit();
  }

  /// Deletes [fileIds] of a finished task. Its torrent leaves the session
  /// for good, since it cannot seed without them: the other files stay as
  /// plain cached files.
  @override
  Future<void> removeFiles(String id, Set<String> fileIds) async {
    await ready;
    _requireOpen();
    final task = _task(id);
    if (task['complete'] != true) throw StateError('文件尚未下载完成');
    _stopStreams(id);
    if (_handles.remove(id) case final handle?) {
      lt.MelonLibtorrent.instance.removeTorrent(handle);
    }
    _forget(id);
    final files = _files[id]!;
    _files[id] = task['files'] = [
      for (final file in files)
        if (!fileIds.contains('${file['id']}')) file,
    ];
    task.addAll({
      'detached': true,
      'status': 'completed',
      'seedingStopped': false,
      'seedStopReason': SeedStop.trimmed.name,
      'downloadSpeedBytesPerSecond': 0,
      'uploadSpeedBytesPerSecond': 0,
      'peerCount': 0,
    });
    final resume = File(_resumePath(task));
    if (resume.existsSync()) await resume.delete();
    _schedule();
    await _persist(id, task);
    _emit();
    for (final file in files) {
      if (fileIds.contains('${file['id']}')) {
        await _deleteReleased('${file['path']}');
      }
    }
  }

  /// Deletes a file of a torrent that just left the session; the engine
  /// closes its files shortly after, and Windows refuses to delete them until
  /// it has.
  Future<void> _deleteReleased(String path) async {
    final file = File(path);
    for (var attempt = 1; ; attempt++) {
      try {
        if (file.existsSync()) await file.delete();
        return;
      } on FileSystemException {
        if (attempt == 20) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
    }
  }

  @override
  Future<void> pause(String id) async {
    await ready;
    _requireOpen();
    final task = _task(id);
    task['manualPaused'] = true;
    _schedule();
    await _persist(id, task);
    _emit();
  }

  @override
  Future<void> resume(String id) async {
    await ready;
    _requireOpen();
    final task = _task(id);
    await _engine();
    _requireOpen();
    if (!_handles.containsKey(id)) _attach(task, restoring: true);
    task['manualPaused'] = false;
    task['seedingStopped'] = false;
    task['errorMessage'] = null;
    _schedule();
    await _persist(id, task);
    _emit();
  }

  @override
  Future<void> remove(String id) async {
    await ready;
    _requireOpen();
    final task = _tasks[id];
    if (task == null) return;
    final fingerprint = '${task['fingerprint']}';
    await _removing.putIfAbsent(
      fingerprint,
      () => _remove(id).whenComplete(() {
        unawaited(_removing.remove(fingerprint));
      }),
    );
  }

  Future<void> _remove(String id) async {
    final task = _tasks.remove(id);
    if (task == null) return;
    _stopStreams(id);
    final handle = _handles.remove(id);
    if (handle != null) {
      lt.MelonLibtorrent.instance.removeTorrent(handle, deleteFiles: true);
    }
    _files.remove(id);
    _forget(id);
    _schedule();
    await _discard(task);
    _emit();
    await _deleteFolder(id, '${task['savePath']}');
  }

  /// Deletes the folder of task [id], which the engine leaves behind, with
  /// the files of a task whose torrent already left the session, as after
  /// [removeFiles]. The engine lets go of files a moment after removing a
  /// torrent, so the delete is retried; a folder still held, as by another
  /// program, fails the removal with its path for the user to delete.
  Future<void> _deleteFolder(String id, String path) async {
    if (!p.isWithin(directory, path) || p.basename(path) != id) return;
    final folder = Directory(path);
    for (var attempt = 1; ; attempt++) {
      try {
        if (folder.existsSync()) await folder.delete(recursive: true);
        return;
      } on FileSystemException catch (error, stackTrace) {
        if (attempt == 10) {
          Error.throwWithStackTrace(
            StateError(
              '任务已删除，但文件夹没能删除（${appLog.failed('删除缓存文件夹', error)}），'
              '可以手动删除：$path',
            ),
            stackTrace,
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
  }

  /// Deletes a task's record, metadata and resume data.
  Future<void> _discard(Json task) async {
    await _writes;
    await store.remove('downloads', '${task['id']}');
    final metadata =
        task['metadataPath'] ??
        (task['kind'] == 'torrent' ? task['input'] : null);
    if (metadata != null && File('$metadata').existsSync()) {
      await File('$metadata').delete();
    }
    final resume = File(_resumePath(task));
    if (resume.existsSync()) await resume.delete();
  }

  void _requireOpen() {
    if (_closed) throw StateError('下载器已关闭');
  }

  @override
  bool contains(String id) => _tasks.containsKey(id);

  Json _task(String id) => _tasks[id] ?? (throw StateError('下载任务不存在'));

  /// Stops the player's streams of task [id], whose torrent is about to
  /// leave the session: they cannot read on without it.
  void _stopStreams(String id) {
    for (final stream in _streams.keys.toList()) {
      if (_streams[stream] != id) continue;
      lt.MelonLibtorrent.instance.stopStream(stream);
      _streams.remove(stream);
    }
  }

  /// Drops the running state kept for task [id].
  void _forget(String id) {
    _running.remove(id);
    _verifying.remove(id);
    _checkingFiles.remove(id);
    _uploaded.remove(id);
    _fileReadAt.remove(id);
  }

  @override
  TransferMedia media(String id, {String? fileId}) {
    final task = _task(id);
    final videos = (_files[id] ?? [])
        .where((f) => f['mediaKind'] == 'video')
        .toList();
    if (fileId == null && videos.length > 1) {
      throw MultipleVideos();
    }
    final files =
        (_files[id] ?? [])
            .where(
              (f) =>
                  f['mediaKind'] == 'video' &&
                  (fileId == null || f['id'] == fileId),
            )
            .toList()
          ..sort((a, b) => number(b['size']).compareTo(number(a['size'])));
    if (files.isEmpty) throw StateError('尚未获取到视频文件');
    if (task['status'] == 'checking') throw StateError('正在校验文件，请稍后播放');
    if (task['status'] == 'failed') throw StateError('下载任务异常，请先重试');
    final file = downloadFile(files.first);
    return TransferMedia(
      file: file,
      incomplete: file.progress < 1,
      subjectId: task['subjectId'] as int?,
      episodeId: videos.length == 1 ? task['episodeId'] as int? : null,
    );
  }

  @override
  Future<TransferMedia> openMedia(String id, {String? fileId}) async {
    await ready;
    final selected = media(id, fileId: fileId);
    if (!selected.incomplete) return selected;
    await resume(id);
    final handle = _handles[id];
    if (handle == null || _closed) throw StateError('下载任务不存在');
    final stream = lt.MelonLibtorrent.instance.startStream(
      handle,
      fileIndex: int.parse(selected.file.id),
    );
    _streams[stream.id] = id;
    _schedule();
    return selected.streaming(stream.url, id: stream.id);
  }

  @override
  void releaseStreamsExcept(int? keep) {
    // The engine may be disposed already, or being disposed.
    if (_closed) return;
    for (final id in _streams.keys.toList()) {
      if (id == keep) continue;
      lt.MelonLibtorrent.instance.stopStream(id);
      _streams.remove(id);
    }
    _schedule();
  }

  /// libtorrent reports only the run of whole pieces from where the player
  /// last read. Its nominal readahead is 16 MiB of pieces, which gives their
  /// size; pieces larger than that leave the run unknown.
  @override
  List<(int, int)>? streamedRanges(int streamId) {
    if (_closed || !_streams.containsKey(streamId)) return null;
    final info = lt.MelonLibtorrent.instance.getStreamInfo(streamId);
    if (info == null) return null;
    if (info.readaheadWindow == 0 || info.bufferPieces == 0) return const [];
    final piece = (16 << 20) ~/ info.readaheadWindow;
    final end = info.readHead + info.bufferPieces * piece;
    return [(info.readHead, end < info.fileSize ? end : info.fileSize)];
  }

  void _emit() {
    if (!_closed) _changes.add(null);
  }

  Future<void> _persist(String id, Json task) {
    _pendingWrites[id] = {
      ...task,
      if (task['files'] is List)
        'files': [
          for (final file in objects(task['files'])) {...file},
        ],
    }..remove('persistenceError');
    final completion = Completer<void>();
    _writeWaiters.add(completion);
    _writes ??= Future<void>.microtask(_flushWrites);
    return completion.future;
  }

  Future<void> _flushWrites() async {
    try {
      while (_pendingWrites.isNotEmpty) {
        final values = Map<String, Json>.of(_pendingWrites);
        final waiters = List<Completer<void>>.of(_writeWaiters);
        _pendingWrites.clear();
        _writeWaiters.clear();
        try {
          await store.putAll('downloads', values);
          for (final id in values.keys) {
            _tasks[id]?.remove('persistenceError');
          }
          for (final waiter in waiters) {
            waiter.complete();
          }
        } catch (error, stack) {
          final reason = appLog.failed('保存下载记录', error, stack);
          for (final id in values.keys) {
            _tasks[id]?['persistenceError'] = '下载记录保存失败，将自动重试：$reason';
          }
          for (final waiter in waiters) {
            waiter.completeError(error, stack);
          }
        }
      }
    } finally {
      _writes = null;
    }
  }

  @override
  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    await settleAll([?_loadingPreferences, ?_restoring]);
    await settleAll(_adding.values);
    await settleAll(_removing.values);
    // Started by [prepare], it may be under way still.
    await settleAll([?_initializing]);
    try {
      if (_initializing != null) {
        await _subscription?.cancel();
        for (final MapEntry(key: id, value: handle) in _handles.entries) {
          final task = _tasks[id]!;
          if (task['status'] != 'checking') {
            lt.MelonLibtorrent.instance.saveResume(handle, _resumePath(task));
          }
        }
        await Future.wait([
          for (final task in _tasks.values) _persist('${task['id']}', task),
        ]);
      }
      await _writes;
    } finally {
      await _subscription?.cancel();
      // Also a session whose start failed after it opened.
      if (lt.MelonLibtorrent.isInitialized) {
        _handles.clear();
        await lt.MelonLibtorrent.instance.dispose();
      }
      await _changes.close();
    }
  }
}

lt.BtConfig _engineConfig(BitTorrentSettings settings) => lt.BtConfig(
  downloadRateLimit: settings.downloadKiB,
  uploadRateLimit: settings.uploadKiB,
  connectionsLimit: settings.connectionsPerTask,
  peersListenPort: settings.listenPort,
  disableDht: !settings.dht,
  disableUpnp: !settings.upnp,
  enableIpv6: settings.ipv6,
  forceEncrypt: settings.forceEncryption,
);
