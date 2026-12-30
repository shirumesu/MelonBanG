import 'dart:async';

import '../../core/json.dart';
import '../../domain/transfer.dart';
import 'records.dart';

/// A transfer that runs its tasks one at a time: which one runs, how it is
/// stopped, and which one follows. What a run does, how far a task has come
/// and what is deleted with it are for the transfer itself.
abstract class QueuedTransfer implements Transfer {
  final _changes = StreamController<void>.broadcast();
  @override
  Stream<void> get changes => _changes.stream;

  /// The task records by id, which runs update in place.
  final records = <String, Json>{};
  final _removing = <String, Future<void>>{};
  final _received = <String, int>{};
  Future<void>? _worker;
  Future<void>? _closing;
  String? _runningId;
  Completer<void>? _halt;
  bool _closed = false;
  bool get closed => _closed;

  /// Fetches [task] until it is done, fails, or [halt] completes.
  Future<void> run(Json task, Completer<void> halt);

  /// Saves [task] with how far it has come.
  Future<void> persist(Json task);

  /// Deletes [task], which no longer runs, with its files. Throws
  /// [TaskFilesInUse] when nothing was deleted.
  Future<void> discard(Json task);

  /// Ends everything and saves the tasks; [close] calls it once.
  Future<void> shutDown();

  @override
  List<DownloadTask> tasks() => [
    for (final task in records.values) downloadTask(task, method),
  ];

  @override
  bool contains(String id) => records.containsKey(id);

  Json record(String id) => records[id] ?? (throw StateError('下载任务不存在'));

  /// The task that fetches [fingerprint]; null when there is none.
  Json? recordOf(String fingerprint) => records.values
      .where((task) => task['fingerprint'] == fingerprint)
      .firstOrNull;

  /// The removal under way of the task that fetches [fingerprint]: until it
  /// ends the task may come back.
  Future<void>? removal(String fingerprint) => _removing[fingerprint];

  void requireOpen() {
    if (_closed) throw StateError('下载器已关闭');
  }

  void emit() {
    if (!_closed) _changes.add(null);
  }

  /// Whether [task] was not removed. Once it was, its folder is being
  /// deleted, and its record must not come back.
  bool kept(Json task) => identical(records['${task['id']}'], task);

  bool active(Json task) =>
      !_closed && kept(task) && task['manualPaused'] != true;

  /// Whether the run [halt] stops goes on: a task paused and resumed before
  /// it ended waits for a run of its own.
  bool runs(Json task, Completer<void> halt) =>
      !halt.isCompleted && active(task);

  /// The task whose turn it is; null when none waits.
  Json? next() => records.values
      .where(
        (task) =>
            active(task) &&
            task['complete'] != true &&
            task['status'] == 'queued',
      )
      .firstOrNull;

  /// Whether a run has not ended yet, which one of a removed task may not.
  bool get busy => _worker != null;

  /// The task that runs; null when none does or it was removed.
  Json? get running => records[_runningId];

  /// Has [task], new or known, wait for its turn.
  Future<void> enqueue(Json task) async {
    records['${task['id']}'] = task;
    task['status'] = 'queued';
    await persist(task);
    schedule();
    emit();
  }

  /// Runs the next task unless one still runs.
  void schedule() {
    if (_closed || busy) return;
    final task = next();
    if (task == null) return;
    _runningId = '${task['id']}';
    final halt = _halt = Completer<void>();
    _worker = run(task, halt).whenComplete(() {
      _worker = null;
      _runningId = null;
      _halt = null;
      schedule();
      emit();
    });
  }

  /// Ends the run under way, if any.
  Future<void> stopRun() async {
    if (_halt?.isCompleted == false) _halt!.complete();
    await _worker;
  }

  Future<void> _stop(String id) async {
    if (_runningId == id) await stopRun();
  }

  /// Notes [bytes] received for [task], for [updateSpeeds].
  void count(Json task, int bytes) => _received.update(
    '${task['id']}',
    (value) => value + bytes,
    ifAbsent: () => bytes,
  );

  /// Sets every task's speed to the bytes counted since the last call, a
  /// second ago; whether any changed.
  bool updateSpeeds() {
    var changed = false;
    for (final task in records.values) {
      final speed = _received['${task['id']}'] ?? 0;
      if (task['downloadSpeedBytesPerSecond'] == speed) continue;
      task['downloadSpeedBytesPerSecond'] = speed;
      changed = true;
    }
    _received.clear();
    return changed;
  }

  @override
  Future<void> pause(String id) async {
    requireOpen();
    final task = record(id);
    if (task['complete'] == true) return;
    task['manualPaused'] = true;
    task['status'] = 'paused';
    task['downloadSpeedBytesPerSecond'] = 0;
    _received.remove(id);
    emit();
    // Saved before the run ends, which can take until a request does.
    await Future.wait([persist(task), _stop(id)]);
    // What it still wrote.
    if (kept(task)) await persist(task);
    schedule();
    emit();
  }

  @override
  Future<void> resume(String id) async {
    requireOpen();
    final task = record(id);
    if (task['complete'] == true) return;
    // One still stopping or just failed is queued again, and runs once its
    // last run has ended.
    if (_runningId == id && task['status'] != 'failed' && runs(task, _halt!)) {
      return;
    }
    task['manualPaused'] = false;
    task['errorMessage'] = null;
    await enqueue(task);
  }

  @override
  Future<void> remove(String id) async {
    requireOpen();
    final task = records[id];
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
    records.remove(id);
    await _stop(id);
    try {
      await discard(task);
    } on TaskFilesInUse {
      // Nothing was deleted: the task stays as it was.
      records[id] = task;
      if (task['complete'] != true && task['status'] != 'failed') {
        task['status'] = task['manualPaused'] == true ? 'paused' : 'queued';
      }
      schedule();
      rethrow;
    } finally {
      emit();
    }
  }

  @override
  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    await shutDown();
    await _changes.close();
  }

  /// Ends the run and the removals under way.
  Future<void> settle() async {
    await stopRun();
    await settleAll(_removing.values);
  }

  /// Saves every task as it is with nothing running.
  Future<void> persistAll() async {
    for (final task in records.values) {
      task['downloadSpeedBytesPerSecond'] = 0;
      await persist(task);
    }
  }
}
