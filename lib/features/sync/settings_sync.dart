import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/app_log.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../core/settings.dart';
import '../../integrations/melon_api/source_rules.dart' show melonApiOrigin;
import 'settings_merge.dart';

export 'settings_merge.dart' show SettingConflict;

enum SettingsSyncStatus {
  /// Turned off on this device.
  off,

  /// Waits for a Bangumi sign-in.
  signedOut,
  idle,
  syncing,

  /// Settings changed differently here and elsewhere; [SettingsSync.conflicts]
  /// waits for the user to pick. Until then each side keeps its own value
  /// of those, and everything else syncs as usual.
  conflict,
  failed,
}

/// One kind of data in the synced document, by key: the settings, or the
/// subscriptions and per-show records. Keys a part does not own, or a part
/// turned off on this device, pass through the cloud copy untouched.
abstract interface class SyncPart {
  /// Whether this device syncs the part now.
  bool get enabled;
  bool owns(String key);

  /// This device's values, as JSON by key.
  Future<Map<String, Object?>> values();

  /// Saves values that arrived by sync, null removing one.
  Future<void> apply(Map<String, Object?> changes);

  /// Fires when this device changes something the part syncs.
  Stream<void> get changes;

  /// Fires [changes] now for a change it holds back, such as a place in an
  /// episode waiting to stop moving: the app is quitting.
  void flush();

  /// Whether [key]'s object merges as a whole rather than field by field.
  bool atomic(String key);

  /// Settles a conflict without asking: true for the cloud's value, false
  /// for this device's, null to ask the user.
  bool? preferRemote(SettingConflict conflict);

  /// Reads what [label] and [describe] need for [conflicts] before the
  /// user is asked, such as the titles of the shows they are about.
  Future<void> prepare(List<SettingConflict> conflicts);

  /// What a conflicting value is called, and how its values read.
  String label(SettingConflict conflict);
  String describe(SettingConflict conflict, Object? value);
}

/// The synced settings, as a [SyncPart].
class SettingsPart implements SyncPart {
  SettingsPart(this.settings);
  final Settings settings;
  @override
  bool get enabled => true;
  @override
  bool owns(String key) =>
      (settings.familyOf(key)?.sync ?? settings.declaration(key)?.sync) ==
      SettingSync.synced;
  @override
  Future<Map<String, Object?>> values() async => settings.syncedValues();
  @override
  Future<void> apply(Map<String, Object?> changes) =>
      settings.applySynced(changes);
  @override
  Stream<void> get changes => settings.localChanges;
  @override
  void flush() {
    // Settings are persisted immediately; nothing buffered to flush.
    return;
  }

  @override
  bool atomic(String key) => false;
  @override
  bool? preferRemote(SettingConflict conflict) => null;
  @override
  Future<void> prepare(List<SettingConflict> conflicts) => Future<void>.value();
  @override
  String label(SettingConflict conflict) =>
      settings.labelOf(conflict.key, conflict.field);
  @override
  String describe(SettingConflict conflict, Object? value) =>
      settings.describe(conflict.key, conflict.field, value);
}

/// Keeps the synced settings, the subscriptions (unless this device opts
/// out) and the per-show records the same on every device signed in to one
/// Bangumi account, through Melon API.
///
/// Each sync merges the cloud copy three ways with the copy this device last
/// agreed on ([mergeSettings]), applies the result and uploads it if it
/// differs, naming the revision it was based on; when another device got in
/// first, the merge runs again on its copy. A conflict the user has not
/// settled holds back only its own value: the cloud keeps its side, this
/// device keeps its own, and the rest goes up. One account is expected on one
/// device at a time, so it syncs at start, on sign-in, on each synced change
/// and as the app quits ([flush]); nothing polls, and a failed upload is
/// retried with the next sync.
class SettingsSync extends ChangeNotifier {
  SettingsSync({
    required this.api,
    required this.settings,
    required this.token,
    required this.userId,
    required Stream<void> accountChanges,
    List<SyncPart> parts = const [],
    this.origin = melonApiOrigin,
  }) : parts = [SettingsPart(settings), ...parts] {
    _subscriptions = [
      accountChanges.listen((_) => _accountChanged()),
      for (final part in this.parts)
        part.changes.listen((_) {
          if (part.enabled) _changed(report: part is SettingsPart);
        }),
    ];
  }

  static const enabledSetting = BoolSetting(
    'sync-settings',
    true,
    sync: SettingSync.local,
  );

  /// The copy this device and the cloud last agreed on: `user`, `rev`,
  /// `data` (the cloud copy at `rev`), `at` (milliseconds) and `held`, the
  /// conflicts left waiting, each with the value both sides agreed on
  /// before it (`key`, `field`, `value`): `data` already holds the cloud's
  /// side there, and the next merge must still see both sides as changed.
  static const baseSetting = JsonSetting(
    'sync-settings-base',
    sync: SettingSync.local,
  );

  final ApiClient api;
  final Settings settings;
  final List<SyncPart> parts;

  /// Melon API's address.
  final String origin;

  /// The Bangumi access token; throws while signed out.
  final Future<String> Function() token;

  /// The signed-in Bangumi user, null while signed out.
  final String? Function() userId;

  /// Told when a setting changed here, or a conflict the user settled, could
  /// not go up; once until a sync goes through again. Any other failure only
  /// shows in Settings.
  void Function(String message)? onFailed;

  late final List<StreamSubscription<void>> _subscriptions;
  Timer? _timer;
  Future<void>? _running;

  /// The attempt under way: cancelled once what it began with no longer
  /// holds, so that a slow or dead connection does not keep the next one
  /// waiting.
  RequestCancellation? _attempt;
  bool _again = false;
  bool _closed = false;
  bool _report = false;
  bool _told = false;
  String? _lastUser;

  SettingsSyncStatus status = SettingsSyncStatus.off;
  String? error;

  /// Settings waiting for the user to pick a side. The same list as long
  /// as the same conflicts wait, so a sync that finds them again does not
  /// ask again.
  List<SettingConflict> get conflicts => _pending ?? const [];
  List<SettingConflict>? _pending;

  /// The sides the user picked, by conflict id, with the conflict as it
  /// was shown. A pick settles that conflict in the following syncs while
  /// both sides still hold the values it was picked between; kept until a
  /// sync goes through, so a failed one does not ask again.
  final _picked = <String, ({SettingConflict conflict, bool useRemote})>{};

  bool get enabled => settings.get(enabledSetting);

  /// When this device last agreed with the cloud.
  DateTime? get syncedAt {
    final base = _base;
    if (base == null || base['user'] != userId()) return null;
    final at = base['at'];
    return at is num ? DateTime.fromMillisecondsSinceEpoch(at.toInt()) : null;
  }

  Json? get _base => switch (settings.get(baseSetting)) {
    final Map<String, dynamic> value => value,
    _ => null,
  };

  SyncPart _partOf(String key) =>
      parts.firstWhere((part) => part.owns(key), orElse: () => parts.first);

  String labelOf(SettingConflict conflict) =>
      _partOf(conflict.key).label(conflict);
  String describe(SettingConflict conflict, Object? value) =>
      _partOf(conflict.key).describe(conflict, value);

  /// Syncs once, as the app starts.
  void start() {
    _lastUser = userId();
    _refreshStatus();
    _schedule();
  }

  Future<void> setEnabled(bool value) async {
    await settings.set(enabledSetting, value);
    _restart();
    if (value) await syncNow();
  }

  /// Turns [part] on again after it was off: what this device and the cloud
  /// agreed on back then no longer holds, so its keys merge as on a first
  /// sync, keeping what either side has rather than removing anything.
  Future<void> forgetBaseOf(SyncPart part) => forgetBase(part.owns);

  /// [forgetBaseOf] for the [keys] alone.
  Future<void> forgetBase(bool Function(String key) keys) async {
    final base = _base;
    if (base == null) return;
    // A sync under way would remember the whole copy over this when it
    // ends, and the next would read the keys missing here as removed.
    _attempt?.cancel();
    final data = _map(base['data'])..removeWhere((key, _) => keys(key));
    final held = [
      for (final entry in objects(base['held']))
        if (!keys('${entry['key']}')) entry,
    ];
    // Without the revision the next sync reads the whole cloud copy: the
    // base no longer is it, so an unchanged answer would lose the part.
    await settings.set(baseSetting, {
      for (final MapEntry(:key, :value) in base.entries)
        if (key != 'rev' && key != 'held') key: value,
      'data': data,
      if (held.isNotEmpty) 'held': held,
    });
  }

  /// Syncs now, after any sync already running.
  Future<void> syncNow() {
    _timer?.cancel();
    return _start();
  }

  /// Settles the [shown] conflicts: the ids in [useRemote] take the cloud's
  /// value, the rest keep this device's, then syncs them. The sync merges
  /// what both sides hold by then: a change made here meanwhile stays, and a
  /// conflict that changed on either side since it was shown, or appeared
  /// after, is asked about rather than settled by this pick.
  Future<void> resolve(List<SettingConflict> shown, Set<String> useRemote) {
    for (final conflict in shown) {
      _picked[conflict.id] = (
        conflict: conflict,
        useRemote: useRemote.contains(conflict.id),
      );
    }
    _report = true;
    _told = false;
    return syncNow();
  }

  /// Something synced changed here: upload after a short debounce so rapid
  /// edits (sliders, batch toggles) go up together.
  void _changed({required bool report}) {
    _report |= report;
    _schedule(delay: const Duration(milliseconds: 1500));
  }

  void _accountChanged() {
    final user = userId();
    if (user == _lastUser) return;
    _lastUser = user;
    _restart();
    _schedule();
  }

  /// Sync was turned on or off, or the account changed: what was going on
  /// and what waits for the user were about before.
  void _restart() {
    _attempt?.cancel();
    _pending = null;
    _picked.clear();
    _refreshStatus();
  }

  void _refreshStatus() {
    final next = !enabled
        ? SettingsSyncStatus.off
        : userId() == null
        ? SettingsSyncStatus.signedOut
        : _pending != null
        ? SettingsSyncStatus.conflict
        : SettingsSyncStatus.idle;
    if (next == status) return;
    status = next;
    error = null;
    notifyListeners();
  }

  void _schedule({Duration delay = Duration.zero}) {
    if (_closed) return;
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(_start()));
  }

  /// As the app quits: uploads what still waits to go up, such as the place
  /// an episode was just left at, for [limit] at most; what does not make it
  /// goes up with the next start's sync.
  Future<void> flush(Duration limit) async {
    for (final part in parts) {
      if (part.enabled) part.flush();
    }
    if (_timer?.isActive != true && _running == null) return;
    _timer?.cancel();
    // The window is closing: a failure has no one left to tell.
    _report = false;
    try {
      await _start().timeout(limit);
    } on TimeoutException {
      // Left for the next start, as above.
      appLog.note('退出前没来得及同步设置，下次启动时继续');
    }
  }

  Future<void> _start() {
    if (_running != null) {
      _again = true;
      return _running!;
    }
    return _running = _loop().whenComplete(() => _running = null);
  }

  Future<void> _loop() async {
    do {
      _again = false;
      final report = _report;
      _report = false;
      final user = userId();
      if (_closed || !enabled || user == null) {
        _refreshStatus();
        return;
      }
      final attempt = _attempt = RequestCancellation();
      status = SettingsSyncStatus.syncing;
      notifyListeners();
      try {
        await _sync(user, attempt);
        _settled();
      } on Object catch (failure) {
        if (attempt.isCancelled) {
          // Whatever it ended with is about how things were; go by now.
          _report |= report;
          _again = true;
        } else if (_again) {
          // Asked for again meanwhile: that one says how it went.
          _report |= report;
        } else {
          _failed(failure, report: report);
        }
      } finally {
        _attempt = null;
      }
    } while (_again && !_closed);
  }

  void _settled() {
    if (_closed) return;
    status = _pending == null
        ? SettingsSyncStatus.idle
        : SettingsSyncStatus.conflict;
    error = null;
    _told = false;
    notifyListeners();
  }

  void _failed(Object failure, {required bool report}) {
    if (_closed) return;
    status = SettingsSyncStatus.failed;
    error = appLog.failed('同步设置', failure);
    notifyListeners();
    if (!report || _told) return;
    _told = true;
    onFailed?.call(error!);
  }

  /// The values of the parts this device syncs.
  Future<Map<String, Object?>> _local() async => {
    for (final part in parts)
      if (part.enabled) ...await part.values(),
  };

  bool _owned(String key) =>
      parts.any((part) => part.enabled && part.owns(key));

  Map<String, Object?> _ownedOf(Map<String, Object?> values) => {
    for (final MapEntry(:key, :value) in values.entries)
      if (_owned(key)) key: value,
  };

  /// Merges [user]'s cloud copy with this device's settings. The merge is
  /// made for how things were when [attempt] began: once that is cancelled
  /// this throws [RequestCancelled] rather than save or upload anything.
  Future<void> _sync(String user, RequestCancellation attempt) async {
    for (var round = 0; round < 3; round++) {
      final base = _base?['user'] == user ? _base : null;
      final baseData = _map(base?['data']);
      final remote = await _download(
        knownRev: base?['rev'],
        baseData: baseData,
        attempt: attempt,
      );
      final local = await _local();
      final agreed = _ownedOf(_withHeld(baseData, base?['held']));
      final found = mergeSettings(
        base: agreed,
        local: local,
        remote: _ownedOf(remote.data),
        atomic: (key) => _partOf(key).atomic(key),
      );
      // Conflicts a part settles itself, such as the later of two places
      // in an episode, never ask; nor do those the user picked a side of.
      final settled = {
        for (final conflict in found.conflicts)
          conflict.id:
              ?(_partOf(conflict.key).preferRemote(conflict) ??
              _pickFor(conflict)),
      };
      final merge = SettingsMerge(
        found.resolve({
          for (final MapEntry(:key, :value) in settled.entries)
            if (value) key,
        }),
        [
          for (final conflict in found.conflicts)
            if (!settled.containsKey(conflict.id)) conflict,
        ],
      );
      if (merge.conflicts.isNotEmpty) {
        for (final part in parts) {
          await part.prepare([
            for (final conflict in merge.conflicts)
              if (part.owns(conflict.key)) conflict,
          ]);
        }
      }
      if (await _finish(
        (user: user, attempt: attempt),
        local,
        merge,
        remote,
        agreed,
      )) {
        attempt.throwIfCancelled();
        _picked.clear();
        _wait(merge.conflicts);
        return;
      }
    }
    throw StateError('云端设置一直在变化，稍后再试');
  }

  /// Leaves [conflicts] waiting for the user, keeping the list already
  /// waiting when it holds the same ones.
  void _wait(List<SettingConflict> conflicts) {
    final pending = _pending;
    final same =
        pending != null &&
        pending.length == conflicts.length &&
        conflicts.indexed.every((entry) {
          final (index, conflict) = entry;
          final waiting = pending[index];
          return waiting.id == conflict.id &&
              sameJson(waiting.local, conflict.local) &&
              sameJson(waiting.remote, conflict.remote);
        });
    if (!same) _pending = conflicts.isEmpty ? null : conflicts;
  }

  /// [data] with the value each [held] conflict was merged against.
  static Map<String, Object?> _withHeld(
    Map<String, Object?> data,
    Object? held,
  ) {
    var result = data;
    for (final json in objects(held)) {
      result = withValueAt(
        result,
        '${json['key']}',
        json['field'] as String?,
        json['value'],
      );
    }
    return result;
  }

  /// The side the user picked for [conflict], if they picked between these
  /// very values; null to ask.
  bool? _pickFor(SettingConflict conflict) {
    final pick = _picked[conflict.id];
    if (pick == null ||
        !sameJson(pick.conflict.local, conflict.local) ||
        !sameJson(pick.conflict.remote, conflict.remote)) {
      return null;
    }
    return pick.useRemote;
  }

  /// Applies [merge] here and uploads it to the user's copy against
  /// [remote]'s revision. Only what the merge changed from [local], the
  /// values it was merged from, is applied: a change made here since
  /// stays. A conflict still waiting keeps this device's value here and
  /// the cloud's there, and is remembered with its value in [agreed]
  /// (see [baseSetting]). Returns false when another device uploaded
  /// first: [remote] becomes the base and the caller merges again with the
  /// newer copy.
  Future<bool> _finish(
    ({String user, RequestCancellation attempt}) run,
    Map<String, Object?> local,
    SettingsMerge merge,
    _Remote remote,
    Map<String, Object?> agreed,
  ) async {
    final (:user, :attempt) = run;
    final merged = merge.merged;
    final changes = {
      for (final key in {...local.keys, ...merged.keys})
        if (!sameJson(local[key], merged[key])) key: merged[key],
    };
    var applied = false;
    for (final part in parts) {
      if (!part.enabled) continue;
      final own = {
        for (final MapEntry(:key, :value) in changes.entries)
          if (part.owns(key)) key: value,
      };
      if (own.isNotEmpty) {
        attempt.throwIfCancelled();
        await part.apply(own);
        applied = true;
      }
    }
    // What this device does not sync (a part turned off here, a setting
    // this version does not know) stays in the cloud copy as it was.
    final currentLocal = applied ? await _local() : local;
    var upload = {
      for (final MapEntry(:key, :value) in remote.data.entries)
        if (!_owned(key)) key: value,
      ...currentLocal,
    };
    final held = [
      for (final conflict in merge.conflicts)
        {
          'key': conflict.key,
          'field': conflict.field,
          'value': valueAt(agreed, conflict.key, conflict.field),
        },
    ];
    for (final conflict in merge.conflicts) {
      upload = withValueAt(
        upload,
        conflict.key,
        conflict.field,
        conflict.remote,
      );
    }
    attempt.throwIfCancelled();
    if (sameJson(upload, remote.data)) {
      await _remember(user, remote.rev, remote.data, held);
      return true;
    }
    final bearer = await attempt.race(token());
    final response = await api.send(
      Uri.parse('$origin/v1/sync/settings'),
      method: 'PUT',
      body: {'data': upload},
      headers: {
        'Authorization': 'Bearer $bearer',
        'If-Match': '"${remote.rev}"',
      },
      acceptedStatuses: const {412},
      cancel: attempt,
    );
    if (response.statusCode == 412) {
      // Merged into this device already: the old cloud copy is now what
      // both agree on, and the newer one merges against it. That one may be
      // this very upload, sent again after its answer was lost.
      await _remember(user, remote.rev, remote.data, held);
      return false;
    }
    final saved = _Remote.fromJson(await _decode(response.bodyBytes));
    attempt.throwIfCancelled();
    await _remember(user, saved.rev, upload, held);
    return true;
  }

  Future<_Remote> _download({
    required Object? knownRev,
    required Map<String, Object?> baseData,
    required RequestCancellation attempt,
  }) async {
    final response = await api.send(
      Uri.parse('$origin/v1/sync/settings'),
      headers: {
        'Authorization': 'Bearer ${await attempt.race(token())}',
        if (knownRev is num) 'If-None-Match': '"${knownRev.toInt()}"',
      },
      acceptedStatuses: const {304},
      cancel: attempt,
    );
    if (response.statusCode == 304) {
      return _Remote((knownRev! as num).toInt(), baseData);
    }
    return _Remote.fromJson(await _decode(response.bodyBytes));
  }

  Future<void> _remember(
    String user,
    int rev,
    Map<String, Object?> data,
    List<Json> held,
  ) => settings.set(baseSetting, {
    'user': user,
    'rev': rev,
    'data': data,
    'at': DateTime.now().millisecondsSinceEpoch,
    if (held.isNotEmpty) 'held': held,
  });

  static Future<Json> _decode(List<int> bytes) async =>
      object(await decodeJsonBytes(bytes));

  static Map<String, Object?> _map(Object? value) =>
      value is Map ? {for (final e in value.entries) '${e.key}': e.value} : {};

  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    _attempt?.cancel();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }
}

class _Remote {
  const _Remote(this.rev, this.data);
  factory _Remote.fromJson(Json value) => _Remote(
    number(value['rev'] ?? 0).toInt(),
    SettingsSync._map(value['data']),
  );
  final int rev;
  final Map<String, Object?> data;
}
