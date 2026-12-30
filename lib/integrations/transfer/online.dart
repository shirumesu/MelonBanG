import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:pointycastle/export.dart';

import '../../core/app_log.dart';
import '../../core/hex.dart';
import '../../core/hls_playlist.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../core/store.dart';
import '../../domain/sources.dart';
import '../../domain/transfer.dart';
import 'records.dart';

/// Online entries saved into the media cache, one task at a time. HLS is
/// fetched segment by segment over several connections, AES-128 segments
/// decrypted, and joined into one file; a direct stream is fetched as a
/// file with its separate audio track beside it. Expired links are read
/// from the source again. Until a task completes, it plays from the source.
class OnlineDownloads implements OnlineTransfer {
  OnlineDownloads(this.store, String directory, this.api, this.resolve)
    : directory = p.normalize(p.absolute(directory));

  final AppStore store;
  @override
  final String directory;
  final ApiClient api;

  /// Reads an entry's stream from its source, advertisements filtered.
  final Future<ResolvedStream> Function(StreamRef ref) resolve;
  final _http = RoutedClient(idleTimeout: const Duration(minutes: 5));
  static const _connections = 6;
  static const _idle = Duration(seconds: 30);

  @override
  CacheMethod get method => CacheMethod.online;
  final _changes = StreamController<void>.broadcast();
  @override
  Stream<void> get changes => _changes.stream;
  final _tasks = <String, Json>{};
  late final _saved = TaskRecords(store, 'online_downloads', directory);
  final _removing = <String, Future<void>>{};
  final _received = <String, int>{};
  Future<void>? _worker;
  Future<void>? _closing;
  String? _runningId;
  Completer<void>? _halt;
  Timer? _ticker;
  int _ticks = 0;
  bool _closed = false;

  @override
  Future<void> initialize() async {
    _requireOpen();
    final present = _saved.present;
    for (final task in await _saved.restore()) {
      // A file deleted outside the app is fetched again.
      for (final file in _files(task)) {
        if (present &&
            file['complete'] == true &&
            !File('${file['path']}').existsSync()) {
          file['complete'] = false;
          file['progress'] = 0.0;
          task['complete'] = false;
        }
      }
      if (task['complete'] != true && task['status'] != 'failed') {
        task['status'] = task['manualPaused'] == true ? 'paused' : 'queued';
      }
      _updateProgress(task);
      _tasks['${task['id']}'] = task;
    }
    _schedule();
    _emit();
  }

  @override
  List<DownloadTask> tasks() => [
    for (final task in _tasks.values) downloadTask(task, method),
  ];

  @override
  bool contains(String id) => _tasks.containsKey(id);

  @override
  Future<DownloadTask> addOnline(
    StreamRef ref, {
    required String title,
    required String source,
    int? subjectId,
    int? episodeId,
    String? coverUrl,
  }) async {
    _requireOpen();
    final fingerprint = ref.key;
    coverUrl ??= await cachedCover(store, subjectId);
    await _removing[fingerprint];
    _requireOpen();
    final existing = _tasks.values
        .where((task) => task['fingerprint'] == fingerprint)
        .firstOrNull;
    if (existing != null) return downloadTask(existing, method);
    final id = newId();
    final task = <String, dynamic>{
      'id': id,
      'provider': 'online',
      'createdAt': DateTime.now().millisecondsSinceEpoch,
      'kind': 'online',
      'fingerprint': fingerprint,
      'ref': {'sourceId': ref.sourceId, 'data': ref.data},
      'title': title,
      'source': source,
      'savePath': p.join(directory, id),
      'subjectId': subjectId,
      'episodeId': episodeId,
      'coverUrl': coverUrl,
      'status': 'queued',
      'progress': 0.0,
      'complete': false,
      'manualPaused': false,
      'downloadSpeedBytesPerSecond': 0,
      'files': <Json>[],
    };
    _tasks[id] = task;
    await _persist(task);
    _schedule();
    _emit();
    return downloadTask(task, method);
  }

  StreamRef _ref(Json task) {
    final ref = object(task['ref']);
    return StreamRef('${ref['sourceId']}', object(ref['data']));
  }

  bool _active(Json task) =>
      !_closed &&
      identical(_tasks['${task['id']}'], task) &&
      task['manualPaused'] != true;

  /// Whether the run [halt] stops goes on: a task paused and resumed before
  /// it ended waits for a run of its own.
  bool _runs(Json task, Completer<void> halt) =>
      !halt.isCompleted && _active(task);

  void _schedule() {
    if (_closed || _worker != null) return;
    final next = _tasks.values
        .where(
          (task) =>
              _active(task) &&
              task['complete'] != true &&
              task['status'] == 'queued',
        )
        .firstOrNull;
    if (next == null) return;
    _runningId = '${next['id']}';
    final halt = _halt = Completer<void>();
    // Counts speed and saves progress once a second while a task runs.
    _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) => _tick());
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
      task['status'] = 'metadata';
      task['errorMessage'] = null;
      _emit();
      final job = _Job(this, task, halt, await resolve(_ref(task)));
      if (!_runs(task, halt)) return;
      if (job.stream.danmakuProvider case final provider?) {
        task['danmakuProvider'] = provider;
        task['danmakuLocator'] = job.stream.danmakuLocator;
      }
      task['status'] = 'downloading';
      _emit();
      if (job.stream.format == StreamFormat.hls) {
        await job.hls();
      } else {
        await job.direct();
      }
      // One paused as its last file was put in place is complete all the
      // same.
      if (!identical(_tasks['${task['id']}'], task) ||
          _files(task).any((file) => file['complete'] != true)) {
        return;
      }
      task['complete'] = true;
      task['status'] = 'completed';
      task['downloadSpeedBytesPerSecond'] = 0;
      await _persist(task);
    } on Object catch (error) {
      if (!_runs(task, halt)) return;
      task['status'] = 'failed';
      task['errorMessage'] = appLog.failed('缓存「${task['title']}」', error);
      task['downloadSpeedBytesPerSecond'] = 0;
      await _persist(task);
    } finally {
      _emit();
    }
  }

  void _count(Json task, int bytes) => _received.update(
    '${task['id']}',
    (value) => value + bytes,
    ifAbsent: () => bytes,
  );

  void _tick() {
    if (_closed) return;
    var changed = false;
    for (final task in _tasks.values) {
      final speed = _received['${task['id']}'] ?? 0;
      if (task['downloadSpeedBytesPerSecond'] != speed) {
        task['downloadSpeedBytesPerSecond'] = speed;
        changed = true;
      }
    }
    _received.clear();
    final running = _tasks[_runningId];
    if (running != null) {
      final prevProgress = running['progress'];
      final prevTotal = running['totalBytes'];
      _updateProgress(running);
      if (running['progress'] != prevProgress ||
          running['totalBytes'] != prevTotal) {
        changed = true;
      }
      if (++_ticks % 5 == 0) unawaited(savedInPassing(_persist(running)));
    } else if (!changed && _worker == null) {
      _ticker?.cancel();
      _ticker = null;
    }
    if (changed) _emit();
  }

  /// The task's own file records, which runs update in place.
  List<Json> _files(Json task) => (task['files'] as List).cast<Json>();

  void _updateProgress(Json task) {
    final files = _files(task);
    if (task['segmentCount'] case final int count) {
      final done = (task['segmentsDone'] as List? ?? const []).length;
      final bytes = number(task['segmentBytes']).toInt();
      final file = files.firstOrNull;
      final progress = task['complete'] == true ? 1.0 : done / count;
      if (file != null && file['complete'] != true) {
        file['size'] = done == 0 ? 0 : bytes * count ~/ done;
        file['downloadedBytes'] = bytes;
        file['progress'] = progress;
      }
      task['progress'] = progress;
    } else {
      var total = 0;
      var bytes = 0;
      for (final file in files) {
        final size = number(file['size']).toInt();
        final have = file['complete'] == true
            ? size
            : number(file['downloadedBytes']).toInt();
        file['progress'] = size > 0 ? have / size : 0.0;
        total += size;
        bytes += have;
      }
      task['progress'] = task['complete'] == true
          ? 1.0
          : total > 0 && files.every((file) => number(file['size']) > 0)
          ? bytes / total
          : 0.0;
    }
    task['totalBytes'] = files.fold<int>(
      0,
      (sum, file) => sum + number(file['size']).toInt(),
    );
  }

  @override
  Future<void> pause(String id) async {
    _requireOpen();
    final task = _task(id);
    if (task['complete'] == true) return;
    task['manualPaused'] = true;
    task['status'] = 'paused';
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

  Future<void> _stopWorker(String id) async {
    if (_runningId != id) return;
    if (_halt?.isCompleted == false) _halt!.complete();
    await _worker;
  }

  @override
  Future<void> remove(String id) async {
    _requireOpen();
    final task = _tasks[id];
    if (task == null) return;
    final fingerprint = '${task['fingerprint']}';
    await _removing.putIfAbsent(
      fingerprint,
      () => _remove(id, task).whenComplete(() {
        unawaited(_removing.remove(fingerprint));
      }),
    );
  }

  Future<void> _remove(String id, Json task) async {
    _tasks.remove(id);
    await _stopWorker(id);
    try {
      await _saved.discard(id);
    } on TaskFilesInUse {
      // Nothing was deleted: the task stays as it was.
      _tasks[id] = task;
      if (task['complete'] != true && task['status'] != 'failed') {
        task['status'] = task['manualPaused'] == true ? 'paused' : 'queued';
      }
      _schedule();
      rethrow;
    } finally {
      _emit();
    }
  }

  @override
  TransferMedia media(String id, {String? fileId}) {
    final task = _task(id);
    final files = _files(task);
    final video = files
        .where((file) => file['mediaKind'] == 'video')
        .firstOrNull;
    if (video == null) throw StateError('尚未读取到视频地址');
    final audio = files
        .where((file) => file['mediaKind'] == 'audio')
        .firstOrNull;
    return TransferMedia(
      file: downloadFile(video),
      incomplete: task['complete'] != true,
      subjectId: task['subjectId'] as int?,
      episodeId: task['episodeId'] as int?,
      audioPath: audio?['path'] as String?,
      danmaku: switch (task['danmakuProvider']) {
        final String provider => (provider, '${task['danmakuLocator']}'),
        _ => null,
      },
    );
  }

  @override
  Future<TransferMedia> openMedia(String id, {String? fileId}) async {
    final selected = media(id, fileId: fileId);
    if (!selected.incomplete) return selected;
    return selected.playingOnline(await resolve(_ref(_task(id))));
  }

  @override
  void releaseStreamsExcept(int? keep) {
    return;
  }

  @override
  List<(int, int)>? streamedRanges(int streamId) => null;

  Future<void> _persist(Json task) {
    _updateProgress(task);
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
    if (_halt?.isCompleted == false) _halt!.complete();
    await _worker;
    await settleAll(_removing.values);
    for (final task in _tasks.values) {
      task['downloadSpeedBytesPerSecond'] = 0;
      await _persist(task);
    }
    await _saved.settled;
    _http.close();
    await _changes.close();
  }
}

/// The source refused a link it handed out earlier.
class _Expired implements Exception {
  const _Expired(this.status);
  final int status;
}

/// One run of a task: its current stream, read again when links expire.
class _Job {
  _Job(this.transfer, this.task, this.halt, this.stream) {
    halt.future.whenComplete(() {
      for (final abort in _aborts.toList()) {
        if (!abort.isCompleted) abort.complete();
      }
      _aborts.clear();
    }).ignore();
  }
  final OnlineDownloads transfer;
  final Json task;
  final Completer<void> halt;
  ResolvedStream stream;
  _Media? media;
  Future<void>? _refreshing;
  int _refreshes = 0;
  final _keys = <Uri, Future<Uint8List>>{};

  /// The requests still running, each stopped when the job halts; a long
  /// HLS download makes thousands, so each leaves once its body is read.
  final _aborts = <Completer<void>>{};

  String get savePath => '${task['savePath']}';
  bool get active => transfer._runs(task, halt);

  /// Reads the stream again; three reads in a row without a successful
  /// fetch fail the task.
  Future<void> _refresh() => _refreshing ??= () async {
    if (++_refreshes > 3) throw StateError('视频源的地址反复失效，请稍后重试');
    final fresh = await transfer.resolve(transfer._ref(task));
    if (media case final old?) {
      final next = await _playlist(fresh);
      if (next.segments.length != old.segments.length ||
          next.layout != old.layout) {
        throw StateError('视频源的分段已变化，请移除后重新下载');
      }
      media = next;
    }
    // Together with its segments: their links go with its headers.
    stream = fresh;
  }().whenComplete(() => _refreshing = null);

  /// Runs [action], reading the stream again when its links expire and
  /// retrying network failures a few times. One that resumes where it
  /// stopped tells how far it [reached]: a failure past the furthest point
  /// yet is the first again, so a long file outlasts any number of drops.
  Future<T> _retry<T>(
    Future<T> Function() action, {
    int Function()? reached,
  }) async {
    var failures = 0;
    var furthest = reached?.call() ?? 0;
    while (true) {
      final used = stream;
      try {
        final result = await action();
        _refreshes = 0;
        return result;
      } on _Expired {
        // Connections that failed together share one new read.
        if (identical(stream, used)) {
          await _refresh();
        } else {
          await _refreshing;
        }
      } on Exception {
        if (reached?.call() case final now? when now > furthest) {
          furthest = now;
          failures = _refreshes = 0;
        }
        if (!active || ++failures > 4) rethrow;
        await Future.any([
          Future<void>.delayed(Duration(seconds: failures)),
          halt.future,
        ]);
        if (!active) rethrow;
      }
    }
  }

  Future<_Media> _playlist(ResolvedStream stream) async => _Media.parse(
    stream.playlist ??
        (await fetchPlaylist(
          transfer.api,
          Uri.parse(stream.url),
          stream.headers,
        )).$1,
  );

  Future<http.StreamedResponse> _get(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    final abort = Completer<void>();
    if (halt.isCompleted) abort.complete();
    _aborts.add(abort);
    final http.StreamedResponse response;
    try {
      response = await transfer._http.sendAbortable(
        'GET',
        uri,
        abort: abort,
        timeout: OnlineDownloads._idle,
        message: '视频源连接超时',
        headers: {'User-Agent': 'Mozilla/5.0', ...stream.headers, ...headers},
      );
    } catch (_) {
      _aborts.remove(abort);
      rethrow;
    }
    if (const {401, 403, 404, 410}.contains(response.statusCode)) {
      _aborts.remove(abort);
      await response.stream.listen(null).cancel();
      throw _Expired(response.statusCode);
    }
    if (response.statusCode >= 300) {
      _aborts.remove(abort);
      await response.stream.listen(null).cancel();
      throw HttpException('视频源下载失败（HTTP ${response.statusCode}）');
    }
    Stream<List<int>> body() async* {
      try {
        yield* response.stream;
      } finally {
        _aborts.remove(abort);
      }
    }

    return http.StreamedResponse(
      body(),
      response.statusCode,
      contentLength: response.contentLength,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  Future<Uint8List> _bytes(Uri uri) async {
    final response = await _get(uri);
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(OnlineDownloads._idle)) {
      builder.add(chunk);
      transfer._count(task, chunk.length);
    }
    return builder.takeBytes();
  }

  static final _invalidFileChars = RegExp(r'[<>:"/\\|?*\x00-\x1f]');
  static final _contentRangeTotal = RegExp(r'/(\d+)$');
  static final _contentRangeFull = RegExp(r'^bytes\s+(\d+)-\d+/(\d+|\*)$');

  String _name(String extension) {
    final base = '${task['title']}'.replaceAll(_invalidFileChars, '_').trim();
    final short = base.length > 120 ? base.substring(0, 120) : base;
    return '${short.isEmpty ? task['id'] : short}$extension';
  }

  Json _file(String id, String name, String kind) => {
    'id': id,
    'downloadId': '${task['id']}',
    'name': name,
    'relativePath': name,
    'path': p.join(savePath, name),
    'size': 0,
    'downloadedBytes': 0,
    'progress': 0.0,
    'complete': false,
    'mediaKind': kind,
  };

  /// Fetches the segments not yet on disk, then joins them in order.
  Future<void> hls() async {
    final initial = await _retry(() => _playlist(stream));
    media = initial;
    final count = initial.segments.length;
    final folder = Directory(p.join(savePath, 'segments'));
    // Segments of an earlier run are kept only for the same version of the
    // stream. Tasks saved before layouts were recorded match by count.
    final same =
        task['segmentCount'] == count &&
        switch (task['segmentLayout']) {
          null => true,
          final layout => layout == initial.layout,
        };
    final done = <int>{
      if (same)
        for (final index in task['segmentsDone'] as List? ?? const [])
          index as int,
    };
    if (!same && folder.existsSync()) {
      await folder.delete(recursive: true);
    }
    await folder.create(recursive: true);
    final bytes = await _keepSaved(folder, done);
    final extension = initial.map == null ? '.ts' : '.mp4';
    final existingName = transfer._files(task).firstOrNull?['name'];
    if (existingName is! String || !existingName.endsWith(extension)) {
      task['files'] = <Json>[_file('0', _name(extension), 'video')];
    }
    // Appended to as segments arrive; each save copies it.
    final finished = done.toList();
    task
      ..['segmentCount'] = count
      ..['segmentLayout'] = initial.layout
      ..['segmentsDone'] = finished
      ..['segmentBytes'] = bytes;
    await transfer._persist(task);
    final initPath = _initPath(folder);
    if (initial.map != null && !File(initPath).existsSync()) {
      final data = await _retry(() => _bytes(media!.map!));
      await File(initPath).writeAsBytes(data);
    }
    final pending = [
      for (var index = 0; index < count; index++)
        if (!done.contains(index)) index,
    ];
    await _fetchSegments(folder, pending, finished, bytes);
    if (!active) return;
    await _join(folder, count, withInit: initial.map != null);
  }

  static String _segment(Directory folder, int index) =>
      p.join(folder.path, '$index.seg');

  /// Drops from [done] the segments missing from [folder]; returns the size
  /// of those still there.
  static Future<int> _keepSaved(Directory folder, Set<int> done) async {
    if (done.isEmpty) return 0;
    final sizes = <int, int>{};
    await for (final entity in folder.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!name.endsWith('.seg')) continue;
      final index = int.tryParse(name.substring(0, name.length - 4));
      if (index == null || !done.contains(index)) continue;
      sizes[index] = await entity.length();
    }
    done.removeWhere((index) => !sizes.containsKey(index));
    var bytes = 0;
    for (final size in sizes.values) {
      bytes += size;
    }
    return bytes;
  }

  /// Fetches [pending] into [folder] over several connections, adding each
  /// one saved to [finished]; [bytes] were saved before.
  Future<void> _fetchSegments(
    Directory folder,
    List<int> pending,
    List<int> finished,
    int bytes,
  ) async {
    var saved = bytes;
    var next = 0;
    Object? failure;
    StackTrace? failureStack;
    Future<void> worker() async {
      while (next < pending.length && failure == null && active) {
        final index = pending[next++];
        try {
          final data = await _retry(() => _segmentData(index));
          if (!active) return;
          final file = File(_segment(folder, index));
          await File('${file.path}.part').writeAsBytes(data);
          await File('${file.path}.part').rename(file.path);
          finished.add(index);
          saved += data.length;
          task['segmentBytes'] = saved;
        } on Object catch (error, stack) {
          if (!active) return;
          failure ??= error;
          failureStack ??= stack;
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < OnlineDownloads._connections; i++) worker(),
    ]);
    if (failure != null) Error.throwWithStackTrace(failure!, failureStack!);
  }

  Future<Uint8List> _segmentData(int index) async {
    final part = media!.segments[index];
    final raw = await _bytes(part.uri);
    return part.key == null
        ? raw
        : await _decrypt(raw, await _key(part.key!), part.iv!);
  }

  /// Joins the [count] segments in [folder], after its init segment
  /// [withInit], into the task's file, then removes [folder].
  Future<void> _join(
    Directory folder,
    int count, {
    required bool withInit,
  }) async {
    final file = transfer._files(task).first;
    final part = File('${file['path']}.part');
    final sink = part.openWrite();
    try {
      if (withInit) await sink.addStream(File(_initPath(folder)).openRead());
      for (var index = 0; index < count; index++) {
        await sink.addStream(File(_segment(folder, index)).openRead());
      }
    } finally {
      await sink.close();
    }
    await part.rename('${file['path']}');
    await folder.delete(recursive: true);
    file
      ..['size'] = await File('${file['path']}').length()
      ..['complete'] = true
      ..['progress'] = 1.0;
  }

  static String _initPath(Directory folder) => p.join(folder.path, 'init.seg');

  Future<Uint8List> _key(Uri uri) =>
      _keys[uri] ??= _retry(() => _bytes(uri))
          .then((key) {
            if (key.length != 16) throw StateError('视频源给的密钥无效，无法解密视频');
            return key;
          })
          .onError<Object>((error, stack) {
            unawaited(_keys.remove(uri));
            Error.throwWithStackTrace(error, stack);
          });

  static Future<Uint8List> _decrypt(
    Uint8List data,
    Uint8List key,
    Uint8List iv,
  ) async {
    final input = TransferableTypedData.fromList([data]);
    final keyCopy = Uint8List.fromList(key);
    final ivCopy = Uint8List.fromList(iv);
    final output = await Isolate.run(() {
      final cipher =
          PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
            ..init(
              false,
              PaddedBlockCipherParameters(
                ParametersWithIV(KeyParameter(keyCopy), ivCopy),
                null,
              ),
            );
      return TransferableTypedData.fromList([
        cipher.process(input.materialize().asUint8List()),
      ]);
    });
    return output.materialize().asUint8List();
  }

  /// Fetches the video file and its separate audio track, resuming partial
  /// files.
  Future<void> direct() async {
    final extension = switch (p
        .extension(Uri.parse(stream.url).path)
        .toLowerCase()) {
      final known
          when const {'.mp4', '.mkv', '.flv', '.webm'}.contains(known) =>
        known,
      _ => '.mp4',
    };
    final ids = ['0', if (stream.audioUrl != null) '1'];
    await Directory(savePath).create(recursive: true);
    final kept = transfer._files(task);
    task['files'] = <Json>[
      for (final id in ids)
        kept.where((file) => file['id'] == id).firstOrNull ??
            (id == '0'
                ? _file(id, _name(extension), 'video')
                : _file(id, _name('.audio.m4a'), 'audio')),
    ];
    await transfer._persist(task);
    for (final file in transfer._files(task)) {
      if (!active) return;
      if (file['complete'] == true) continue;
      await _retry(
        () =>
            _fetchFile(file, file['id'] == '0' ? stream.url : stream.audioUrl!),
        reached: () => number(file['downloadedBytes']).toInt(),
      );
    }
  }

  Future<void> _fetchFile(Json file, String url) async {
    final part = File('${file['path']}.part');
    var offset = part.existsSync() ? await part.length() : 0;
    final known = number(file['size']).toInt();
    // A part file holding the whole file, as when renaming it failed, is
    // only renamed: a range past its end would be refused.
    if (known == 0 || offset != known) {
      var response = await _get(
        Uri.parse(url),
        headers: {if (offset > 0) 'Range': 'bytes=$offset-'},
      );
      if (offset > 0 &&
          response.statusCode == HttpStatus.partialContent &&
          !_continues(response, offset, known)) {
        // The source now serves another version of the file, such as
        // another quality, or answered another range: appending would join
        // two files, so it is fetched whole.
        await response.stream.listen(null).cancel();
        offset = 0;
        response = await _get(Uri.parse(url));
      }
      if (response.statusCode != HttpStatus.partialContent) offset = 0;
      final total = switch (_contentRangeTotal.firstMatch(
        response.headers['content-range'] ?? '',
      )) {
        final match? => int.parse(match[1]!),
        null => offset + (response.contentLength ?? 0),
      };
      file['size'] = total;
      final output = await part.open(
        mode: offset == 0 ? FileMode.write : FileMode.append,
      );
      try {
        await for (final chunk in response.stream.timeout(
          OnlineDownloads._idle,
        )) {
          await output.writeFrom(chunk);
          offset += chunk.length;
          file['downloadedBytes'] = offset;
          transfer._count(task, chunk.length);
          if (!active) return;
        }
      } finally {
        await output.close();
      }
      if (total > 0 && offset < total) {
        throw const HttpException('视频源连接提前结束');
      }
    }
    await part.rename('${file['path']}');
    file
      ..['size'] = offset
      ..['complete'] = true;
  }

  /// Whether a 206 [response] to a range from [offset] continues the file
  /// the part holds: it starts there, and the file is [known] bytes long
  /// when that was read before.
  static bool _continues(
    http.StreamedResponse response,
    int offset,
    int known,
  ) {
    final range = _contentRangeFull.firstMatch(
      (response.headers['content-range'] ?? '').trim(),
    );
    if (range == null || int.parse(range[1]!) != offset) return false;
    return known == 0 || range[2] == '*' || int.parse(range[2]!) == known;
  }
}

class _Segment {
  const _Segment(this.uri, this.key, this.iv);
  final Uri uri;
  final Uri? key;
  final Uint8List? iv;
}

/// A media playlist with absolute URIs.
class _Media {
  const _Media(this.segments, this.map, this.layout);
  final List<_Segment> segments;

  /// The initialization section fragmented MP4 segments share.
  final Uri? map;

  /// A digest of the segments' durations. Links and hosts change between
  /// reads of one version of the stream, but its durations stay, and a
  /// version encoded again almost never cuts its segments at the same times
  /// even when it has as many.
  final String layout;

  static final _lineBreak = RegExp(r'\r?\n');
  static final _attrPattern = RegExp('([A-Z0-9-]+)=("[^"]*"|[^,]*)');
  static final _hexPrefix = RegExp('^0[xX]');

  factory _Media.parse(String text) {
    var sequence = 0;
    Uri? key;
    Uri? map;
    Uint8List? iv;
    final segments = <_Segment>[];
    final durations = <String>[];
    for (final raw in text.split(_lineBreak)) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXTINF:')) {
        durations.add(line.substring(8).split(',').first.trim());
      } else if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        sequence = int.tryParse(line.substring(22)) ?? 0;
      } else if (line.startsWith('#EXT-X-KEY:')) {
        final attributes = _attributes(line.substring(11));
        switch (attributes['METHOD']) {
          case 'NONE':
            key = null;
            iv = null;
          case 'AES-128':
            key = _uri(attributes);
            iv = switch (attributes['IV']) {
              final String hex => _hex(hex),
              null => null,
            };
          case null:
            throw StateError(_invalid);
          case final method:
            throw StateError('视频用了不支持的加密方式（$method）');
        }
      } else if (line.startsWith('#EXT-X-MAP:')) {
        final attributes = _attributes(line.substring(11));
        if (attributes.containsKey('BYTERANGE')) {
          throw StateError('视频的分段方式不受支持，无法缓存');
        }
        final uri = _uri(attributes);
        if (map != null && map != uri) throw StateError('视频的分段方式不受支持，无法缓存');
        map = uri;
      } else if (line.startsWith('#EXT-X-BYTERANGE')) {
        throw StateError('视频的分段方式不受支持，无法缓存');
      } else if (!line.startsWith('#')) {
        segments.add(
          _Segment(
            Uri.parse(line),
            key,
            key == null ? null : iv ?? _sequenceIv(sequence + segments.length),
          ),
        );
      }
    }
    if (segments.isEmpty) throw StateError('视频源的播放清单里没有视频');
    final digest = SHA256Digest().process(utf8.encode(durations.join(',')));
    return _Media(segments, map, hexEncode(digest));
  }

  static Map<String, String> _attributes(String value) => {
    for (final match in _attrPattern.allMatches(value))
      match[1]!: match[2]!.replaceAll('"', ''),
  };

  static const _invalid = '视频源返回的播放清单无效';

  static Uri _uri(Map<String, String> attributes) =>
      switch (attributes['URI']) {
        final uri? => Uri.parse(uri),
        null => throw StateError(_invalid),
      };

  static Uint8List _hex(String value) {
    final digits = value.replaceFirst(_hexPrefix, '').padLeft(32, '0');
    if (digits.length > 32) throw StateError(_invalid);
    return Uint8List.fromList([
      for (var i = 0; i < 32; i += 2)
        int.parse(digits.substring(i, i + 2), radix: 16),
    ]);
  }

  /// Without an IV attribute a segment's IV is its media sequence number.
  static Uint8List _sequenceIv(int sequence) {
    final iv = Uint8List(16);
    for (var i = 15, value = sequence; i >= 8; i--, value >>= 8) {
      iv[i] = value & 0xff;
    }
    return iv;
  }
}
