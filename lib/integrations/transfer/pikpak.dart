import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/app_log.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../core/notices.dart';
import '../../core/store.dart';
import '../../domain/sources.dart';
import '../../domain/torrent_identity.dart';
import '../../domain/transfer.dart';
import 'pikpak_client.dart';
import 'records.dart';

/// A file of a resource: leased by its hash, or read from the drive copy.
typedef _ListedFile = ({String path, int size, String? gcid, String? cloudId});

/// PikPak as a download accelerator: files are read from its CDN over
/// several connections into the media cache and served to the player as
/// they arrive. Content PikPak already stores is leased without a drive
/// file; anything else PikPak's servers download into the drive first, and
/// that copy is deleted once the local one is complete. A resource PikPak
/// refuses fails with the reason; switching to BT is the user's choice.
class PikPakTransfer implements TorrentTransfer, CloudIndex {
  PikPakTransfer(this.store, String directory, this.client, this.notices)
    : directory = p.normalize(p.absolute(directory));

  final AppStore store;
  @override
  final String directory;
  final PikPakClient client;
  final Notices notices;
  // A signed link takes at most [_Fetch.connections] at once.
  final _http = RoutedClient(
    idleTimeout: const Duration(minutes: 5),
    race: false,
  );
  @override
  CacheMethod get method => CacheMethod.pikpak;
  final _changes = StreamController<void>.broadcast();
  @override
  Stream<void> get changes => _changes.stream;
  final _tasks = <String, Json>{};
  late final _saved = TaskRecords(store, 'pikpak_downloads', directory);
  final _adding = <String, Future<Json>>{};
  final _removing = <String, Future<void>>{};
  final _fetches = <String, _Fetch>{};
  final _streams = <int, _Fetch>{};
  final _links = <String, Future<String>>{};
  final _held = <String, Future<bool>>{};
  final _received = <String, int>{};
  Future<void>? _worker;
  Future<void>? _closing;
  Future<HttpServer>? _server;
  String? _runningId;
  Completer<void>? _halt;
  Timer? _ticker;
  int _ticks = 0;
  // Distinct from libtorrent's stream ids: the player releases streams by id
  // across transfers.
  int _nextStream = 1 << 40;
  bool _closed = false;

  @override
  Future<void> initialize() async {
    _requireOpen();
    final present = _saved.present;
    for (final task in await _saved.restore()) {
      for (final file in _files(task)) {
        file['mediaKind'] =
            mayBeVideo('${file['name']}', pikPakInt(file['size']))
            ? 'video'
            : 'other';
      }
      if (present) await _reconcile(task);
      _tasks['${task['id']}'] = task;
    }
    _schedule();
    _emit();
  }

  @override
  List<DownloadTask> tasks() => [
    for (final task in _tasks.values) downloadTask(task, CacheMethod.pikpak),
  ];

  @override
  bool contains(String id) => _tasks.containsKey(id);

  @override
  Future<DownloadTask> addMagnet(
    Uri magnet, {
    String? title,
    int? subjectId,
    int? episodeId,
    String? coverUrl,
    List<String> releaseGroups = const [],
  }) async {
    _requireOpen();
    if (!client.isSignedIn) throw StateError('请先在数据源页面登录 PikPak');
    final fingerprint = magnetInfoHash(magnet);
    return downloadTask(
      await _adding.putIfAbsent(
        fingerprint,
        () =>
            _create(
              magnet.toString(),
              fingerprint,
              title ?? magnet.queryParameters['dn'],
              (
                subjectId: subjectId,
                episodeId: episodeId,
                coverUrl: coverUrl,
                releaseGroups: releaseGroups,
              ),
            ).whenComplete(() {
              unawaited(_adding.remove(fingerprint));
            }),
      ),
      CacheMethod.pikpak,
    );
  }

  /// PikPak resolves magnets only; the torrent is reduced to its info hash
  /// and its own name, which PikPak gives a single-file download.
  @override
  Future<DownloadTask> addTorrent(
    Uint8List bytes,
    String name, {
    int? subjectId,
    int? episodeId,
    String? coverUrl,
    List<String> releaseGroups = const [],
  }) => addMagnet(
    Uri(
      scheme: 'magnet',
      queryParameters: {
        'xt': 'urn:btih:${torrentInfoHash(bytes)}',
        'dn': torrentName(bytes),
      },
    ),
    title: name,
    subjectId: subjectId,
    episodeId: episodeId,
    coverUrl: coverUrl,
    releaseGroups: releaseGroups,
  );

  Future<Json> _create(
    String input,
    String fingerprint,
    String? title,
    ReleasePlace place,
  ) async {
    final (:subjectId, :episodeId, :coverUrl, :releaseGroups) = place;
    final resolvedCover = coverUrl ?? await cachedCover(store, subjectId);
    await _removing[fingerprint];
    _requireOpen();
    final existing = _tasks.values
        .where((task) => task['fingerprint'] == fingerprint)
        .firstOrNull;
    if (existing != null) {
      var changed = backfillPlace(
        existing,
        subjectId,
        episodeId,
        resolvedCover,
      );
      if (releaseGroups.isNotEmpty &&
          ((existing['releaseGroups'] as List?)?.isEmpty ?? true)) {
        existing['releaseGroups'] = List<String>.of(releaseGroups);
        changed = true;
      }
      if (changed) {
        await _persist(existing);
        _emit();
      }
      if (existing['trimmed'] == true && existing['complete'] == true) {
        await _refetch(existing);
      }
      return existing;
    }
    final (files, cloudTaskId) = await _locate(input);
    _requireOpen();
    final id = newId();
    final savePath = p.join(directory, id);
    final task = <String, dynamic>{
      'id': id,
      'provider': 'pikpak',
      'createdAt': DateTime.now().millisecondsSinceEpoch,
      'kind': 'magnet',
      'input': input,
      'fingerprint': fingerprint,
      'title': title ?? files?.first.path.split('/').first ?? fingerprint,
      if (releaseGroups.isNotEmpty)
        'releaseGroups': List<String>.of(releaseGroups),
      'savePath': savePath,
      'subjectId': subjectId,
      'episodeId': episodeId,
      'coverUrl': resolvedCover,
      'status': 'queued',
      'progress': 0.0,
      'complete': false,
      'manualPaused': false,
      'downloadSpeedBytesPerSecond': 0,
      'cloudTaskId': ?cloudTaskId,
      'files': <Json>[],
    };
    if (files != null) _list(task, files.map(_indexedFile));
    _tasks[id] = task;
    await _persist(task);
    _schedule();
    _emit();
    return task;
  }

  /// Fetches the files deleted from finished [task] again. When PikPak's
  /// servers have to download the resource first, [_acquire] lists them.
  Future<void> _refetch(Json task) async {
    final (files, cloudTaskId) = await _locate('${task['input']}');
    _requireOpen();
    if (!identical(_tasks['${task['id']}'], task)) {
      if (cloudTaskId != null) _dropDriveCopy(cloudTaskId);
      throw StateError('下载任务已删除');
    }
    if (files != null) {
      _list(task, files.map(_indexedFile));
    } else {
      task['cloudTaskId'] = cloudTaskId;
    }
    task['complete'] = false;
    task['manualPaused'] = false;
    task['status'] = 'queued';
    _updateProgress(task);
    await _persist(task);
    _schedule();
    _emit();
  }

  /// The files of [input] PikPak can lease now, or else the cloud task its
  /// servers download the resource with.
  Future<(List<PikPakIndexedFile>?, String?)> _locate(String input) async {
    if (await _indexed(input) case final files?) return (files, null);
    try {
      return (null, await client.offline(input));
    } on PikPakCaptchaRequired {
      rethrow;
    } on PikPakException catch (error, stackTrace) {
      // Out of drive space or offline downloads for the day.
      Error.throwWithStackTrace(TransferUnavailable(error.message), stackTrace);
    }
  }

  /// The files of [input] PikPak can lease now; null when its servers have
  /// to download the resource first.
  Future<List<PikPakIndexedFile>?> _indexed(String input) async {
    final indexed = await client.resolveMagnet(input);
    if (indexed == null ||
        indexed.any(
          (file) => mayBeVideo(file.name, file.size) && file.gcid == null,
        )) {
      return null;
    }
    final files = [
      for (final file in indexed)
        if (file.gcid != null && file.size > 0) file,
    ];
    final video = files
        .where((file) => mayBeVideo(file.name, file.size))
        .firstOrNull;
    if (video == null) throw const TransferUnavailable('该资源没有视频文件');
    // A lease briefly takes the file's size of drive space.
    final free = await client.freeSpace();
    final largest = files.map((file) => file.size).reduce(max);
    if (free != null && free < largest) {
      throw const TransferUnavailable('PikPak 剩余空间不足以中转该资源');
    }
    try {
      await _lease(video);
    } on PikPakContentMissing {
      return null;
    }
    return files;
  }

  /// Sets the files of [task] to [listed]. One it has already stays as it
  /// is, as after others were deleted: the index and the drive may order and
  /// nest the same files differently, so its name and size tell it.
  void _list(Json task, Iterable<_ListedFile> listed) {
    final had = [..._files(task)];
    final used = {for (final file in had) _pathKey('${file['relativePath']}')};
    var lastId = had
        .map((file) => int.parse('${file['id']}'))
        .fold(-1, (last, id) => max(last, id));
    task['files'] = [
      for (final file in listed)
        _taken(had, file) ?? _record(task, '${++lastId}', file, used),
      ...had,
    ];
    task.remove('trimmed');
  }

  /// Takes the record of [file] out of [had], now read from where [file] is;
  /// null when it is not there.
  static Json? _taken(List<Json> had, _ListedFile file) {
    final name = file.path.split('/').last;
    final index = had.indexWhere(
      (record) => record['name'] == name && record['size'] == file.size,
    );
    if (index < 0) return null;
    return had.removeAt(index)
      ..addAll({'gcid': ?file.gcid, 'cloudFileId': ?file.cloudId});
  }

  /// A record of [file], not fetched yet, at a path none of [used] takes.
  Json _record(Json task, String id, _ListedFile file, Set<String> used) {
    var relative = _relativePath(file.path);
    if (!used.add(_pathKey(relative))) {
      relative = p.join(id, relative);
      used.add(_pathKey(relative));
    }
    final name = file.path.split('/').last;
    return <String, dynamic>{
      'id': id,
      'downloadId': '${task['id']}',
      'name': name,
      'relativePath': relative,
      'path': p.join('${task['savePath']}', relative),
      'size': file.size,
      'gcid': ?file.gcid,
      'cloudFileId': ?file.cloudId,
      'ranges': <List<int>>[],
      'downloadedBytes': 0,
      'progress': 0.0,
      'complete': false,
      'mediaKind': mayBeVideo(name, file.size) ? 'video' : 'other',
    };
  }

  static String _pathKey(String relative) => relative.toLowerCase();

  static _ListedFile _indexedFile(PikPakIndexedFile file) =>
      (path: file.path, size: file.size, gcid: file.gcid, cloudId: null);

  Future<String> _lease(PikPakIndexedFile file) =>
      _cached(file.gcid!, () => client.lease(file));

  Future<String> _cached(String key, Future<String> Function() link) =>
      _links[key] ?? _keep(_links, key, link());

  /// Keeps [value] in [cache] under [key] unless it fails; the cache is
  /// cleared when the account changes, so another may have its place by then.
  static Future<T> _keep<T>(
    Map<String, Future<T>> cache,
    String key,
    Future<T> value,
  ) {
    late final Future<T> kept;
    kept = value.onError<Object>((error, stack) {
      if (identical(cache[key], kept)) unawaited(cache.remove(key));
      Error.throwWithStackTrace(error, stack);
    });
    return cache[key] = kept;
  }

  /// Files of the drive copy read their own link; leased files share one
  /// per content hash.
  Future<String> _link(_Fetch fetch) => switch (fetch.file['cloudFileId']) {
    final String id => _cached(id, () => client.link(id)),
    _ => _lease(
      PikPakIndexedFile(
        '${fetch.file['name']}',
        fetch.size,
        '${fetch.file['gcid']}',
      ),
    ),
  };

  /// Drops [link] once the CDN rejects it, so the next request reads anew.
  void _expire(_Fetch fetch, Future<String> link) {
    final key = '${fetch.file['cloudFileId'] ?? fetch.file['gcid']}';
    if (identical(_links[key], link)) unawaited(_links.remove(key));
  }

  bool _active(Json task) =>
      !_closed &&
      identical(_tasks['${task['id']}'], task) &&
      task['manualPaused'] != true &&
      client.isSignedIn;

  /// Whether the run [halt] stops goes on: a task paused and resumed before
  /// it ended waits for a run of its own.
  bool _runs(Json task, Completer<void> halt) =>
      !halt.isCompleted && _active(task);

  void _schedule() {
    if (_closed || _worker != null) return;
    for (final task in _tasks.values) {
      if (task['complete'] == true ||
          task['manualPaused'] == true ||
          task['status'] == 'failed' ||
          _fetched(task)) {
        continue;
      }
      if (client.isSignedIn) {
        task['status'] = 'queued';
        task['errorMessage'] = null;
      } else {
        task['status'] = 'paused';
        task['errorMessage'] = '登录 PikPak 后可继续';
      }
    }
    final next = _tasks.values
        .where((task) => _active(task) && task['status'] == 'queued')
        .firstOrNull;
    if (next == null) return;
    _runningId = '${next['id']}';
    final halt = _halt = Completer<void>();
    _startTicker();
    _worker = _run(next, halt).whenComplete(() {
      _worker = null;
      _runningId = null;
      _halt = null;
      _schedule();
      _emit();
    });
  }

  Future<void> _run(Json task, Completer<void> halt) async {
    try {
      task['errorMessage'] = null;
      if (_unlisted(task)) {
        await _acquire(task, halt);
        if (!_runs(task, halt)) return;
      }
      task['status'] = 'downloading';
      _emit();
      for (final file in _files(task)) {
        if (!_runs(task, halt)) return;
        if (file['complete'] == true) continue;
        final fetch = _fetch(task, file);
        fetch.hold();
        try {
          await Future.any([
            fetch.running ?? Future<void>.value(),
            halt.future,
          ]);
        } finally {
          fetch.release();
        }
        if (fetch.error case final error?) {
          Error.throwWithStackTrace(error, fetch.errorStack!);
        }
      }
      if (!_runs(task, halt)) return;
      _checkComplete(task);
      await _persist(task);
    } on Object catch (error) {
      if (!_runs(task, halt)) return;
      if (error is PikPakException && error.notFound) _releaseDriveCopy(task);
      task['status'] = 'failed';
      task['errorMessage'] = appLog.failed('缓存「${task['title']}」', error);
      task['downloadSpeedBytesPerSecond'] = 0;
      await _persist(task);
    } finally {
      _emit();
    }
  }

  /// Waits for PikPak's servers to download the resource into the drive,
  /// then records the drive copy's files.
  Future<void> _acquire(Json task, Completer<void> halt) async {
    task['status'] = 'metadata';
    task['cloudProgress'] = 0.0;
    _emit();
    // A failed cloud download is submitted again when the task resumes.
    final cloudTaskId =
        '${task['cloudTaskId'] ??= await client.offline('${task['input']}')}';
    await _persist(task);
    Json remote;
    while (true) {
      try {
        remote = await client.offlineTask(cloudTaskId);
      } on PikPakException catch (error) {
        // Deleted in PikPak, so there is no drive copy to release.
        if (error.notFound) task.remove('cloudTaskId');
        rethrow;
      }
      if (!_runs(task, halt)) return;
      if (remote['phase'] == 'PHASE_TYPE_ERROR') {
        _releaseDriveCopy(task);
        throw StateError(
          'PikPak 云端下载失败：${remote['message'] ?? remote['phase']}',
        );
      }
      final nextProgress = (pikPakInt(remote['progress']) / 100).clamp(
        0.0,
        1.0,
      );
      if (task['cloudProgress'] != nextProgress) {
        task['cloudProgress'] = nextProgress;
        _emit();
      }
      if (remote['phase'] == 'PHASE_TYPE_COMPLETE') break;
      await Future.any([
        Future<void>.delayed(const Duration(seconds: 3)),
        halt.future,
      ]);
      if (!_runs(task, halt)) return;
    }
    var files = await client.files('${remote['file_id']}');
    // A magnet without a display name leaves a single file named after the
    // link; the index knows the torrent's own name once PikPak stores it.
    if (files case [final file] when !_namedVideo(file.name)) {
      if (await client.resolveMagnet('${task['input']}') case [final named]) {
        files = [PikPakDriveFile(file.id, named.name, file.size)];
      }
    }
    if (!_runs(task, halt)) return;
    task.remove('cloudProgress');
    final listed = <_ListedFile>[
      for (final file in files)
        if (file.size > 0)
          (path: file.path, size: file.size, gcid: null, cloudId: file.id),
    ];
    if (listed.isEmpty) throw StateError('PikPak 云端下载没有可缓存的文件');
    _list(task, listed);
    _updateProgress(task);
    await _persist(task);
  }

  /// Whether [_acquire] has to list the files of [task] before it can fetch
  /// them.
  static bool _unlisted(Json task) {
    final files = _files(task);
    return files.isEmpty || _relisting(task) || files.any(_sourceless);
  }

  /// Whether [file] is still to be fetched, but the drive copy it came from
  /// is gone.
  static bool _sourceless(Json file) =>
      file['complete'] != true &&
      file['gcid'] == null &&
      file['cloudFileId'] == null;

  /// Whether files deleted from [task] are being fetched again and are yet to
  /// be listed: until then it holds only the ones that stayed.
  static bool _relisting(Json task) =>
      task['trimmed'] == true && task['complete'] != true;

  /// The task's own file records, which fetches update in place.
  static List<Json> _files(Json task) => (task['files'] as List).cast<Json>();

  /// Every byte is local; files the player still reads are renamed later.
  bool _fetched(Json task) {
    final files = _files(task);
    return files.isNotEmpty &&
        !_relisting(task) &&
        files.every(
          (file) =>
              file['complete'] == true ||
              _fetches['${task['id']}/${file['id']}']?.done == true,
        );
  }

  _Fetch _fetch(Json task, Json file) => _fetches.putIfAbsent(
    '${task['id']}/${file['id']}',
    () => _Fetch(this, task, file),
  );

  /// Renames a fully fetched file once no player connection reads it; an
  /// open file cannot be renamed on Windows.
  Future<void> _finish(_Fetch fetch) async {
    final task = fetch.task;
    // A removed task's folder is being deleted, and its record must not
    // come back.
    bool kept() => !_closed && identical(_tasks['${task['id']}'], task);
    if (!kept() ||
        !fetch.done ||
        fetch.running != null ||
        fetch.readers.isNotEmpty ||
        fetch.file['complete'] == true ||
        fetch.finishing != null) {
      return;
    }
    final finishing = File(fetch.partPath).rename(fetch.path);
    fetch.finishing = finishing;
    try {
      await finishing;
    } on FileSystemException catch (error) {
      appLog.ignored('完成「${task['title']}」的缓存文件', error);
      // Another program holds the file. It still plays from the part file,
      // and playing it again or the next start renames it.
      if (!kept()) return;
      task['errorMessage'] = '文件正被其他程序使用，关闭后重新播放即可完成缓存';
      await _persist(task);
      _emit();
      return;
    } finally {
      fetch.finishing = null;
    }
    if (!kept()) return;
    fetch.file['complete'] = true;
    fetch.file['ranges'] = fetch.have.toJson();
    _checkComplete(task);
    await _persist(task);
    _emit();
  }

  void _checkComplete(Json task) {
    _updateProgress(task);
    final files = _files(task);
    if (files.isEmpty || files.any((file) => file['complete'] != true)) return;
    task['complete'] = true;
    task['status'] = 'completed';
    task['errorMessage'] = null;
    task['progress'] = 1.0;
    task['downloadSpeedBytesPerSecond'] = 0;
    // The drive copy only fed the local one.
    _releaseDriveCopy(task);
  }

  /// Deletes the drive copy of [task]. What is still to be fetched from it
  /// is downloaded into the drive again when the task runs.
  void _releaseDriveCopy(Json task) {
    task.remove('cloudProgress');
    for (final file in _files(task)) {
      file.remove('cloudFileId');
    }
    if (task.remove('cloudTaskId') case final String cloud) {
      _dropDriveCopy(cloud);
    }
  }

  /// Deletes the drive copy of cloud task [id]. One left behind keeps using
  /// the drive's quota and nothing else removes it, so a failure says so.
  void _dropDriveCopy(String id) {
    unawaited(
      client.deleteOffline(id).catchError((Object error) {
        notices.show(
          Notice(
            'PikPak 网盘里的副本没能删除',
            detail:
                '仍占用网盘空间，可在 PikPak 里手动删除（${appLog.failed('删除 PikPak 网盘里的副本', error)}）',
            tone: NoticeTone.warning,
            key: 'pikpak-drive-copy',
          ),
        );
      }),
    );
  }

  /// Counts speeds once a second while anything downloads.
  void _startTicker() {
    if (_closed) return;
    _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  void _tick() {
    if (_closed) return;
    final active = {
      for (final fetch in _fetches.values)
        if (fetch.running != null) fetch.task,
    };
    var changed = false;
    for (final task in _tasks.values) {
      final speed = _received['${task['id']}'] ?? 0;
      if (task['downloadSpeedBytesPerSecond'] != speed) {
        task['downloadSpeedBytesPerSecond'] = speed;
        changed = true;
      }
    }
    _received.clear();
    for (final task in active) {
      final prevBytes = task['downloadedBytes'];
      _updateProgress(task);
      if (task['downloadedBytes'] != prevBytes) changed = true;
    }
    if (active.isNotEmpty && ++_ticks % 5 == 0) {
      for (final task in active) {
        unawaited(savedInPassing(_persist(task)));
      }
    }
    if (!changed) {
      // Idle: no wakeups until the next download starts.
      if (_worker == null && active.isEmpty) {
        _ticker?.cancel();
        _ticker = null;
      }
      return;
    }
    _emit();
  }

  /// Has [task] say what is on disk: a file deleted outside the app is
  /// fetched again, and so is what its part file no longer holds.
  Future<void> _reconcile(Json task) async {
    final files = _files(task);
    for (final file in files) {
      // Tasks completed before this was removed with the drive copy.
      if (task['cloudTaskId'] == null) file.remove('cloudFileId');
      final size = pikPakInt(file['size']);
      if (File('${file['path']}').existsSync() &&
          await File('${file['path']}').length() == size) {
        file['complete'] = true;
        file['ranges'] = [
          [0, size],
        ];
        continue;
      }
      final partial = File('${file['path']}.part');
      final length = partial.existsSync() ? await partial.length() : 0;
      file['complete'] = false;
      file['ranges'] = (_Ranges.fromJson(
        file['ranges'],
      )..clip(length)).toJson();
    }
    // PikPak's servers are still to bring back what was deleted.
    final refetching = task['trimmed'] == true && task['cloudTaskId'] != null;
    task['complete'] =
        files.isNotEmpty &&
        !refetching &&
        files.every((file) => file['complete'] == true);
    if (task['complete'] == true) {
      task['status'] = 'completed';
      task['errorMessage'] = null;
    }
    _updateProgress(task);
  }

  static int _rangesTotal(Object? value) {
    if (value is! List) return 0;
    var sum = 0;
    for (final range in value) {
      if (range case [final int start, final int end]) sum += end - start;
    }
    return sum;
  }

  void _updateProgress(Json task, {bool writeRanges = false}) {
    var total = 0;
    var bytes = 0;
    for (final file in _files(task)) {
      final fetch = _fetches['${task['id']}/${file['id']}'];
      if (fetch != null && writeRanges) file['ranges'] = fetch.have.toJson();
      final size = pikPakInt(file['size']);
      final have = fetch != null
          ? fetch.have.total
          : _rangesTotal(file['ranges']);
      file['downloadedBytes'] = have;
      file['progress'] = file['complete'] == true
          ? 1.0
          : size > 0
          ? have / size
          : 0.0;
      total += size;
      bytes += have;
    }
    task['totalBytes'] = total;
    task['downloadedBytes'] = bytes;
    task['progress'] = task['complete'] == true
        ? 1.0
        : total > 0 && !_relisting(task)
        ? bytes / total
        : 0.0;
  }

  @override
  Future<void> pause(String id) async {
    _requireOpen();
    final task = _task(id);
    task['manualPaused'] = true;
    if (task['complete'] != true) task['status'] = 'paused';
    task['downloadSpeedBytesPerSecond'] = 0;
    _received.remove(id);
    _emit();
    // Saved before the run ends, which can take until a request does.
    await Future.wait([_persist(task), _stopWorker(id)]);
    // What it still wrote; a task removed meanwhile must not come back.
    if (identical(_tasks[id], task)) await _persist(task);
    _schedule();
    _emit();
  }

  @override
  Future<void> resume(String id) async {
    _requireOpen();
    final task = _task(id);
    if (task['complete'] == true) return;
    // One still stopping or just failed is queued again, and runs once its
    // last run has ended.
    if (_runningId == id && task['status'] != 'failed' && _runs(task, _halt!)) {
      return;
    }
    task['manualPaused'] = false;
    task['errorMessage'] = null;
    task['status'] = 'queued';
    await _persist(task);
    _schedule();
    _emit();
  }

  @override
  bool get available => client.isSignedIn && !client.needsAuthorization;

  @override
  Future<bool> holds(String infoHash) {
    if (_held.remove(infoHash) case final cached?) {
      return _held[infoHash] = cached;
    }
    if (_held.length >= 1024) unawaited(_held.remove(_held.keys.first));
    return _keep(
      _held,
      infoHash,
      client
          .resolveMagnet('magnet:?xt=urn:btih:$infoHash')
          .then(
            (files) =>
                files?.any(
                  (file) =>
                      mayBeVideo(file.name, file.size) && file.gcid != null,
                ) ??
                false,
          ),
    );
  }

  /// The signed-in account's name; null when signed out.
  String? get accountName =>
      client.isSignedIn ? client.account ?? 'PikPak' : null;
  bool get needsAuthorization => client.needsAuthorization;
  Uri? get verificationUrl => client.verificationUrl;

  /// Releases credentials held behind system authorization.
  Future<void> unlock() => _changeAccount(client.unlock);
  Future<void> signIn(String username, String password) =>
      _changeAccount(() => client.signIn(username, password));
  Future<void> signOut() => _changeAccount(client.signOut);

  Future<void> _changeAccount(Future<void> Function() change) async {
    try {
      await change();
    } on PikPakCaptchaRequired catch (error, stackTrace) {
      Error.throwWithStackTrace(
        SourceVerificationRequired(error.url.toString()),
        stackTrace,
      );
    }
    _requireOpen();
    _links.clear();
    _held.clear();
    if (_runningId case final running? when !client.isSignedIn) {
      await _stopWorker(running);
    }
    _schedule();
    _emit();
  }

  /// Deletes [fileIds] of a finished task; its other files stay, and adding
  /// the resource again fetches the deleted ones.
  @override
  Future<void> removeFiles(String id, Set<String> fileIds) async {
    _requireOpen();
    final task = _task(id);
    if (task['complete'] != true) throw StateError('文件尚未下载完成');
    final files = _files(task);
    for (final file in files) {
      if (!fileIds.contains('${file['id']}')) continue;
      if (_fetches.remove('$id/${file['id']}') case final fetch?) {
        _streams.removeWhere((_, value) => value == fetch);
        await fetch.close();
      }
      final local = File('${file['path']}');
      if (local.existsSync()) await local.delete();
    }
    task['files'] = [
      for (final file in files)
        if (!fileIds.contains('${file['id']}')) file,
    ];
    task['trimmed'] = true;
    _updateProgress(task);
    await _persist(task);
    _emit();
  }

  Future<void> _stopWorker(String id) async {
    if (_runningId != id) return;
    if (_halt?.isCompleted == false) _halt!.complete();
    await _worker;
  }

  @override
  Future<void> remove(String id) {
    _requireOpen();
    final task = _tasks[id];
    if (task == null) return Future.value();
    final key = '${task['fingerprint']}';
    return _removing.putIfAbsent(
      key,
      () => _remove(task).whenComplete(() {
        unawaited(_removing.remove(key));
      }),
    );
  }

  Future<void> _remove(Json task) async {
    final id = '${task['id']}';
    _tasks.remove(id);
    await _stopWorker(id);
    final fetches = [
      for (final entry in _fetches.entries.toList())
        if (entry.key.startsWith('$id/')) entry.value,
    ];
    _streams.removeWhere((_, fetch) => fetches.contains(fetch));
    for (final fetch in fetches) {
      _fetches.remove('$id/${fetch.file['id']}');
      await fetch.close();
    }
    try {
      await _saved.discard(id);
    } on TaskFilesInUse {
      // Nothing was deleted: the task stays, its drive copy too.
      _tasks[id] = task;
      _schedule();
      _emit();
      rethrow;
    }
    if (task['cloudTaskId'] case final String cloud when client.isSignedIn) {
      // Also cancels a cloud download still running.
      _dropDriveCopy(cloud);
    }
    _emit();
  }

  (Json, Json, int) _video(String id, String? fileId) {
    final task = _task(id);
    if (fileId == null && _relisting(task)) {
      throw StateError('正在读取资源的文件列表');
    }
    final videos = _files(task).where((file) => file['mediaKind'] == 'video');
    if (fileId == null && videos.length > 1) {
      throw MultipleVideos();
    }
    final file = videos
        .where((file) => fileId == null || file['id'] == fileId)
        .firstOrNull;
    if (file == null) throw StateError('资源没有可播放的视频');
    if (_sourceless(file)) throw StateError('正在读取资源的文件列表');
    return (task, file, videos.length);
  }

  @override
  TransferMedia media(String id, {String? fileId}) {
    final (task, file, videos) = _video(id, fileId);
    return TransferMedia(
      file: downloadFile(file),
      incomplete: file['complete'] != true,
      subjectId: task['subjectId'] as int?,
      episodeId: videos == 1 ? task['episodeId'] as int? : null,
    );
  }

  @override
  Future<TransferMedia> openMedia(String id, {String? fileId}) async {
    final selected = media(id, fileId: fileId);
    if (!selected.incomplete) return selected;
    final (task, file, _) = _video(id, fileId);
    final fetch = _fetch(task, file);
    if (!fetch.done && !client.isSignedIn) {
      throw StateError('请先在数据源页面登录 PikPak');
    }
    final server = await (_server ??= _bind());
    final stream = _nextStream++;
    _streams[stream] = fetch;
    fetch.hold();
    try {
      await resume(id);
    } catch (_) {
      if (_streams.remove(stream) != null) fetch.release();
      rethrow;
    }
    return selected.streaming(
      'http://127.0.0.1:${server.port}/stream/$stream',
      id: stream,
    );
  }

  Future<HttpServer> _bind() => HttpServer.bind(InternetAddress.loopbackIPv4, 0)
      .then((server) => server..listen((request) => unawaited(_serve(request))))
      .onError<Object>((error, stack) {
        _server = null;
        Error.throwWithStackTrace(error, stack);
      });

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    final stream = int.tryParse(request.uri.pathSegments.lastOrNull ?? '');
    final fetch = _streams[stream];
    if (fetch == null) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    final size = fetch.size;
    final range = _rangeHeader.firstMatch(
      request.headers.value(HttpHeaders.rangeHeader) ?? '',
    );
    var start = 0;
    var end = size - 1;
    if (range != null) {
      // A number too large to parse lies past the end of any file.
      int offset(String digits) => int.tryParse(digits) ?? size;
      if (range[3] case final last?) {
        start = max(0, size - offset(last));
      } else {
        start = offset(range[1]!);
        if (range[2]!.isNotEmpty) end = min(offset(range[2]!), size - 1);
      }
    }
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    if (start >= size || end < start) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
      await response.close();
      return;
    }
    response.headers.contentType = ContentType.binary;
    response.contentLength = end - start + 1;
    if (range != null) {
      response.statusCode = HttpStatus.partialContent;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$size',
      );
    }
    if (request.method == 'HEAD') {
      await response.close();
      return;
    }
    // The body is written to the socket itself, so a released stream can
    // drop it even while the player has stopped reading.
    response.persistentConnection = false;
    final socket = await response.detachSocket();
    final reader = _Reader(stream!, start, socket);
    fetch.readers.add(reader);
    socket.listen(
      null,
      onDone: () => fetch.closeReader(reader),
      onError: (Object _) => fetch.closeReader(reader),
      cancelOnError: true,
    );
    try {
      await fetch.send(reader, end + 1);
    } on FileSystemException catch (error, stack) {
      // The player finds its connection cut, and says that it cannot play.
      appLog.ignored('读取正在播放的缓存文件', error, stack);
    } on IOException {
      // The player dropped the connection, as it does on a seek.
    } finally {
      socket.destroy();
      fetch.readers.remove(reader);
      fetch.arrived();
      unawaited(_finish(fetch));
    }
  }

  @override
  void releaseStreamsExcept(int? keep) {
    for (final id in _streams.keys.toList()) {
      if (id == keep) continue;
      final fetch = _streams.remove(id)!;
      for (final reader in fetch.readers.toList()) {
        if (reader.stream == id) fetch.closeReader(reader);
      }
      fetch.release();
    }
  }

  @override
  List<(int, int)>? streamedRanges(int streamId) =>
      _streams[streamId]?.have.spans;

  Future<void> _persist(Json task) {
    _updateProgress(task, writeRanges: true);
    return _saved.put(task);
  }

  Json _task(String id) => _tasks[id] ?? (throw StateError('下载任务不存在'));
  void _requireOpen() {
    if (_closed) throw StateError('下载器已关闭');
  }

  void _emit() {
    if (!_closed) _changes.add(null);
  }

  @override
  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    _ticker?.cancel();
    if (_runningId != null) await _stopWorker(_runningId!);
    await settleAll([..._adding.values, ..._removing.values]);
    _streams.clear();
    for (final fetch in _fetches.values) {
      await fetch.close();
    }
    for (final task in _tasks.values) {
      task['downloadSpeedBytesPerSecond'] = 0;
      await _persist(task);
    }
    await _saved.settled;
    await (await _server)?.close(force: true);
    _http.close();
    await _changes.close();
  }

  static final _rangeHeader = RegExp(r'^bytes=(?:(\d+)-(\d*)|-(\d+))');
  static final _invalidPathChars = RegExp(r'[<>:"|?*\x00-\x1f]');

  static bool _namedVideo(String name) => const {
    '.mkv',
    '.mp4',
    '.avi',
    '.webm',
    '.mov',
    '.m4v',
    '.ts',
    '.wmv',
    '.flv',
    '.rmvb',
  }.contains(p.extension(name).toLowerCase());
  static String _relativePath(String raw) => p.joinAll(
    raw
        .replaceAll(r'\', '/')
        .split('/')
        .where((part) => part.isNotEmpty && part != '.' && part != '..')
        .map((part) => part.replaceAll(_invalidPathChars, '_')),
  );
}

/// One file's transfer from the CDN into its `.part` file. Up to eight
/// connections fetch ranges, chosen from where player connections read and
/// otherwise in file order; the background download and playback share it.
class _Fetch {
  _Fetch(this.transfer, this.task, this.file)
    : size = pikPakInt(file['size']),
      have = _Ranges.fromJson(file['ranges']);

  /// PikPak refuses a ninth simultaneous connection to one signed link.
  static const connections = 8;

  /// Requests inside a reader's window stay small, so contiguous data ahead
  /// of the player grows at the speed of every connection together.
  static const int near = 1 << 20;
  static const int far = 4 << 20;
  static const int window = 32 << 20;
  static const idle = Duration(seconds: 20);

  final PikPakTransfer transfer;
  final Json task;
  final Json file;
  final int size;
  final _Ranges have;
  final claims = <_Claim>{};
  final readers = <_Reader>[];
  int _holders = 0;
  Future<void>? running;

  /// Completes once the part file is there and [have] is what it holds.
  Future<void>? _preparing;
  Future<void>? finishing;
  Object? error;
  StackTrace? errorStack;
  var _work = Completer<void>();
  var _data = Completer<void>();

  /// Completes once nobody holds the fetch or it failed, which a connection
  /// waiting to try again need not sit out.
  var _stopped = Completer<void>();

  bool get done => have.covers(size);
  bool get _wanted => _holders > 0 && !transfer._closed;
  String get path => '${file['path']}';
  String get partPath => '$path.part';

  void hold() {
    _holders++;
    if (_stopped.isCompleted) _stopped = Completer<void>();
    if (running != null) return;
    if (done) {
      unawaited(transfer._finish(this));
      return;
    }
    error = null;
    errorStack = null;
    transfer._startTicker();
    running = _run().whenComplete(() {
      running = null;
      arrived();
      unawaited(transfer._finish(this));
    });
  }

  void release() {
    if (--_holders == 0) _stop();
  }

  void _stop() {
    if (!_stopped.isCompleted) _stopped.complete();
    for (final claim in claims) {
      claim.abort();
    }
    _wake();
  }

  /// Stops fetching and drops every player connection.
  Future<void> close() async {
    _holders = 0;
    readers.toList().forEach(closeReader);
    _stop();
    await running;
    while (readers.isNotEmpty) {
      await _data.future;
    }
  }

  void closeReader(_Reader reader) {
    reader.closed = true;
    reader.socket.destroy();
    arrived();
  }

  void _fail(Object failure, StackTrace stackTrace) {
    if (error == null) {
      error = failure;
      errorStack = stackTrace;
    }
    _stop();
    arrived();
  }

  void _wake() {
    final work = _work;
    _work = Completer<void>();
    work.complete();
  }

  /// Wakes readers waiting for data, a stop or a failure.
  void arrived() {
    final data = _data;
    _data = Completer<void>();
    data.complete();
  }

  Future<void> _run() async {
    await (_preparing = _prepare());
    await Future.wait([for (var i = 0; i < connections; i++) _worker()]);
  }

  Future<void> _prepare() async {
    await Directory(p.dirname(path)).create(recursive: true);
    final part = await File(partPath).create();
    // Deleted outside the app since, it starts over instead of with a hole.
    have.clip(await part.length());
  }

  /// One connection. A connection that keeps failing for about fifteen
  /// seconds without receiving data fails the fetch; a refusal from the API
  /// fails it at once.
  Future<void> _worker() async {
    var failures = 0;
    RandomAccessFile? output;
    try {
      while (_wanted && !done && error == null) {
        final claim = _pick();
        if (claim == null) {
          await _work.future;
          continue;
        }
        claims.add(claim);
        final start = claim.cursor;
        try {
          output ??= await File(partPath).open(mode: FileMode.append);
          await _download(claim, output);
          failures = 0;
        } on http.RequestAbortedException {
          // Stopped, or handed to a reader that seeked elsewhere.
        } on PikPakException catch (failure, stackTrace) {
          _fail(failure, stackTrace);
        } on Object catch (failure, stackTrace) {
          if (claim.cursor > start) failures = 0;
          if (!_wanted || error != null) break;
          if (++failures >= 6) {
            _fail(failure, stackTrace);
            break;
          }
          await Future.any([
            Future<void>.delayed(Duration(seconds: min(failures, 4))),
            _stopped.future,
          ]);
        } finally {
          claims.remove(claim);
          _wake();
        }
      }
    } finally {
      await output?.close();
      _wake();
    }
  }

  Future<void> _download(_Claim claim, RandomAccessFile output) async {
    final link = transfer._link(this);
    final url = await link;
    if (!_wanted || claim.cursor >= claim.end) return;
    final response = await transfer._http.sendAbortable(
      'GET',
      Uri.parse(url),
      abort: claim.aborted,
      timeout: idle,
      message: 'PikPak 文件连接超时',
      headers: {
        'Range': 'bytes=${claim.cursor}-${claim.end - 1}',
        'Accept-Encoding': 'identity',
      },
    );
    if (const {401, 403, 404, 410}.contains(response.statusCode)) {
      await response.stream.listen(null).cancel();
      transfer._expire(this, link);
      throw const HttpException('PikPak 下载链接已失效');
    }
    if (response.statusCode != HttpStatus.partialContent ||
        !(response.headers['content-range'] ?? '').startsWith(
          'bytes ${claim.cursor}-',
        )) {
      await response.stream.listen(null).cancel();
      throw HttpException('PikPak 文件下载失败（HTTP ${response.statusCode}）');
    }
    await output.setPosition(claim.cursor);
    await for (final bytes in response.stream.timeout(idle)) {
      final length = min(bytes.length, claim.end - claim.cursor);
      if (length > 0) {
        await output.writeFrom(bytes, 0, length);
        have.add(claim.cursor, claim.cursor + length);
        claim.cursor += length;
        transfer._received.update(
          '${task['id']}',
          (value) => value + length,
          ifAbsent: () => length,
        );
        arrived();
      }
      if (claim.cursor >= claim.end || !_wanted) break;
    }
    if (_wanted && claim.cursor < claim.end) {
      throw const HttpException('PikPak 连接提前结束');
    }
  }

  /// The next range to fetch: where a reader waits, then the windows ahead
  /// of readers, newest first, then the rest of the file from the newest
  /// reader on.
  _Claim? _pick() {
    for (final reader in readers.reversed) {
      final waiting = reader.waiting;
      if (waiting == null) continue;
      final claim = claims
          .where((claim) => claim.cursor <= waiting && waiting < claim.end)
          .firstOrNull;
      if (claim == null) return _claim(waiting, near);
      if (waiting - claim.cursor > near) {
        claim.end = waiting;
        return _claim(waiting, near);
      }
    }
    for (final reader in readers.reversed) {
      final start = _gap(reader.position, min(reader.position + window, size));
      if (start != null) return _claim(start, near);
    }
    final from = readers.lastOrNull?.position ?? 0;
    final start = _gap(from, size) ?? _gap(0, from);
    return start == null ? null : _claim(start, far);
  }

  int? _gap(int from, int limit) {
    var offset = from;
    while (offset < limit) {
      final covered = have.endFrom(offset);
      if (covered > offset) {
        offset = covered;
        continue;
      }
      final claim = claims
          .where((claim) => claim.cursor <= offset && offset < claim.end)
          .firstOrNull;
      if (claim == null) return offset;
      offset = claim.end;
    }
    return null;
  }

  _Claim _claim(int start, int length) {
    var end = min(start + length, size);
    end = min(end, have.nextStart(start) ?? end);
    for (final claim in claims) {
      if (claim.cursor > start && claim.cursor < end) end = claim.cursor;
    }
    return _Claim(start, end);
  }

  /// Bytes from [offset] up to the end of the data held, waiting until it
  /// arrives; null once the reader is closed or the fetch stopped.
  Future<int?> _readable(_Reader reader, int offset) async {
    while (true) {
      if (reader.closed || error != null) return null;
      final end = have.endFrom(offset);
      if (end > offset) {
        reader.waiting = null;
        return end;
      }
      if (running == null && !done) return null;
      if (reader.waiting != offset) {
        reader.waiting = offset;
        _preempt(offset);
        _wake();
      }
      await _data.future;
    }
  }

  /// Hands the connection furthest from [offset] to it when every
  /// connection is busy and none will reach it soon.
  void _preempt(int offset) {
    if (claims.length < connections ||
        claims.any(
          (claim) =>
              claim.cursor <= offset &&
              offset < claim.end &&
              offset - claim.cursor <= near,
        )) {
      return;
    }
    bool ahead(_Claim claim) => readers.any(
      (reader) =>
          claim.cursor >= reader.position &&
          claim.cursor < reader.position + window,
    );
    final victims = claims.where((claim) => !ahead(claim)).toList()
      ..sort(
        (a, b) =>
            (b.cursor - offset).abs().compareTo((a.cursor - offset).abs()),
      );
    victims.firstOrNull?.abort();
  }

  /// Writes bytes up to [end] to the reader's socket as they arrive.
  Future<void> send(_Reader reader, int end) async {
    // The player may connect before the part file is there.
    await _preparing;
    try {
      await finishing;
    } on FileSystemException {
      // The rename failed; the data stays in the part file.
    }
    final input = await File(file['complete'] == true ? path : partPath).open();
    try {
      var offset = reader.position;
      while (offset < end) {
        final readable = await _readable(reader, offset);
        if (readable == null) return;
        final length = min(min(readable, end) - offset, 512 * 1024);
        await input.setPosition(offset);
        reader.socket.add(await input.read(length));
        await reader.socket.flush();
        offset += length;
        reader.position = offset;
      }
    } finally {
      await input.close();
    }
  }
}

class _Claim {
  _Claim(this.cursor, this.end);

  /// The next byte this connection writes; [end] may be cut short while it
  /// runs.
  int cursor;
  int end;
  final aborted = Completer<void>();
  void abort() {
    if (!aborted.isCompleted) aborted.complete();
  }
}

/// A player connection reading from [position].
class _Reader {
  _Reader(this.stream, this.position, this.socket);
  final int stream;
  final Socket socket;
  int position;
  int? waiting;
  bool closed = false;
}

/// Sorted, disjoint byte ranges, each `[start, end)`.
class _Ranges {
  _Ranges.fromJson(Object? value) {
    for (final range in value is List ? value : const <Object?>[]) {
      if (range case [final int start, final int end]) add(start, end);
    }
  }

  final _starts = <int>[];
  final _ends = <int>[];

  void add(int start, int end) {
    if (end <= start) return;
    var rangeStart = start;
    var rangeEnd = end;
    var i = 0;
    while (i < _starts.length && _ends[i] < rangeStart) {
      i++;
    }
    var j = i;
    while (j < _starts.length && _starts[j] <= rangeEnd) {
      rangeStart = min(rangeStart, _starts[j]);
      rangeEnd = max(rangeEnd, _ends[j]);
      j++;
    }
    _starts.replaceRange(i, j, [rangeStart]);
    _ends.replaceRange(i, j, [rangeEnd]);
  }

  /// The end of the range holding [offset], or [offset] when none does.
  int endFrom(int offset) {
    for (var i = 0; i < _starts.length; i++) {
      if (_starts[i] > offset) break;
      if (offset < _ends[i]) return _ends[i];
    }
    return offset;
  }

  int? nextStart(int offset) {
    for (final start in _starts) {
      if (start > offset) return start;
    }
    return null;
  }

  bool covers(int size) =>
      size == 0 || (_starts.length == 1 && _starts[0] == 0 && _ends[0] >= size);

  int get total {
    var sum = 0;
    for (var i = 0; i < _starts.length; i++) {
      sum += _ends[i] - _starts[i];
    }
    return sum;
  }

  void clip(int length) {
    for (var i = _starts.length - 1; i >= 0; i--) {
      if (_starts[i] >= length) {
        _starts.removeAt(i);
        _ends.removeAt(i);
      } else if (_ends[i] > length) {
        _ends[i] = length;
      }
    }
  }

  List<List<int>> toJson() => [
    for (var i = 0; i < _starts.length; i++) [_starts[i], _ends[i]],
  ];

  List<(int, int)> get spans => [
    for (var i = 0; i < _starts.length; i++) (_starts[i], _ends[i]),
  ];
}
