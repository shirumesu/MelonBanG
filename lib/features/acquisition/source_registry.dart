import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../core/app_log.dart';
import '../../core/hls_playlist.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../core/settings.dart';
import '../../domain/sources.dart';

class _SourceRead {
  final cancel = RequestCancellation();
  late Future<List<Object>> value;
  int users = 0;
}

/// Maintained sources of this run: the rule snapshot, per-source enablement
/// and health, engine instances and shared, briefly cached reads.
class SourceRegistry extends ChangeNotifier {
  SourceRegistry(this.api, this.settings, this.rules, this.engines) {
    // Turned on or off on another device.
    settings.watchPrefix(enabledFamily.prefix, () {
      if (!settings.changedBySync) return;
      for (final key in settings.changed) {
        final id = enabledFamily.idOf(key);
        if (id == null) continue;
        if (isEnabled(id) && health[id] == SourceHealth.verification) {
          health.remove(id);
        }
        _clearReads(source: id);
      }
      _notify();
    });
  }
  final ApiClient api;
  final Settings settings;

  /// Each source's switch on the Sources page; `pikpak` also covers the
  /// PikPak transfer.
  static final enabledFamily = SettingFamily<bool>(
    'source-enabled-',
    (key) => BoolSetting(key, true, sync: SettingSync.synced),
    sync: SettingSync.synced,
    label: (id, name) => '数据源 › ${name(id)}',
  );

  /// The rule snapshot last downloaded and its ETag: a cache.
  static const rulesSetting = StringSetting(
    'online-source-rules',
    '',
    sync: SettingSync.local,
  );
  static const rulesEtagSetting = StringSetting(
    'online-source-etag',
    '',
    sync: SettingSync.local,
  );
  final SourceRules rules;
  final Map<String, SourceEngineFactory> engines;
  final health = <String, SourceHealth>{};
  final errors = <String, String>{};
  final _engines = <String, SourceEngine>{};
  final _reads = <String, _SourceRead>{};
  final _cache = <String, ({DateTime expires, List<Object> rows})>{};
  final _resolutionCache =
      <String, ({DateTime expires, ({int width, int height})? size})>{};
  late SourceSnapshot _snapshot = rules.bundled;
  late Map<String, SourceInstance> _instancesById = _indexInstances(_snapshot);
  SourceSnapshot get snapshot => _snapshot;
  set snapshot(SourceSnapshot value) {
    _snapshot = value;
    _instancesById = _indexInstances(value);
  }

  static Map<String, SourceInstance> _indexInstances(SourceSnapshot value) => {
    for (final instance in value.instances) instance.id: instance,
  };
  String ruleOrigin = '安装包内置';
  String? updateIssue;
  bool _closed = false;
  Future<void>? _refreshing;

  List<SourceInstance> get instances => snapshot.instances;
  List<SourceInstance> instancesOf(SourceKind kind) =>
      instances.where((instance) => instance.kind == kind).toList();
  SourceInstance instance(String id) =>
      _instancesById[id] ??
      // A saved entry can name a source a rule update removed.
      (throw StateError('这个来源已下线'));
  String get version => snapshot.version;
  bool get needsUpdate => instances.any((instance) => !instance.supported);

  /// Whether the sidebar flags the Sources page: an online source failing,
  /// or a BT index failing searches twice in a row, as one feed timing out
  /// once is common; any source waiting on verification is left out of
  /// searches until retried.
  bool get warning => health.entries.any(
    (e) =>
        isEnabled(e.key) &&
        switch (e.value) {
          SourceHealth.verification => true,
          SourceHealth.error =>
            _instancesById[e.key]?.kind != SourceKind.torrent ||
                (_failedInARow[e.key] ?? 0) >= 2,
          _ => false,
        },
  );

  /// Failures of each source since it last worked.
  final _failedInARow = <String, int>{};

  /// Also covers the PikPak transfer, which shares the Sources page switch.
  bool isEnabled(String id) => settings.get(enabledFamily.of(id));
  bool usable(SourceInstance instance) =>
      isEnabled(instance.id) &&
      !instance.disabled &&
      instance.supported &&
      health[instance.id] != SourceHealth.verification;
  List<SourceInstance> usableOf(SourceKind kind) =>
      instancesOf(kind).where(usable).toList();

  SourceHealth status(String id) {
    final rule = _instancesById[id];
    if (!isEnabled(id) || rule?.disabled == true) return SourceHealth.disabled;
    if (rule != null && !rule.supported) return SourceHealth.update;
    return health[id] ?? SourceHealth.enabled;
  }

  Future<void> setEnabled(String id, bool enabled) async {
    await settings.set(enabledFamily.of(id), enabled);
    if (enabled && health[id] == SourceHealth.verification) health.remove(id);
    _clearReads(source: id);
    _notify();
  }

  void _notify() {
    if (!_closed) notifyListeners();
  }

  SourceEngine engine(String id) => _engines.putIfAbsent(id, () {
    final rule = instance(id);
    final create = engines[rule.engine];
    if (create == null) throw StateError('这个来源需要更新应用');
    return create(rule);
  });
  OnlineSourceEngine online(String id) => engine(id) as OnlineSourceEngine;
  TorrentSourceEngine torrent(String id) => engine(id) as TorrentSourceEngine;
  String currentDomain(String id) =>
      _engines[id]?.currentBase ?? instance(id).baseUrls.firstOrNull ?? '';

  Future<void> initialize() {
    final cached = settings.get(rulesSetting);
    if (cached.isNotEmpty) {
      try {
        final value = object(jsonDecode(cached));
        // A snapshot cached by an older engine lacks rules this client runs.
        if (value['clientEngine'] == sourceEngineVersion) {
          snapshot = SourceSnapshot.fromJson(value);
          ruleOrigin = '本地缓存';
        }
      } on FormatException catch (error) {
        // A damaged cache falls back to the bundled rules until refreshed.
        appLog.ignored('读取保存的数据源规则', error);
      }
    }
    // A failed refresh is shown as [updateIssue] on the Sources page.
    unawaited(
      refreshRules().catchError((Object _) {
        // Failure is already recorded on [updateIssue].
        return;
      }),
    );
    return Future<void>.value();
  }

  Future<void> refreshRules() =>
      _refreshing ??= _refresh().whenComplete(() => _refreshing = null);
  Future<void> _refresh() async {
    try {
      final result = await rules.fetch(
        etag: ruleOrigin == '安装包内置'
            ? null
            : switch (settings.get(rulesEtagSetting)) {
                '' => null,
                final etag => etag,
              },
      );
      if (_closed) return;
      updateIssue = null;
      if (result != null) {
        await settings.set(rulesSetting, jsonEncode(result.snapshot.json));
        if (result.etag != null) {
          await settings.set(rulesEtagSetting, result.etag!);
        } else {
          await settings.remove(rulesEtagSetting);
        }
        snapshot = result.snapshot;
        ruleOrigin = 'Melon API';
        _engines.clear();
        _clearReads();
      }
      _notify();
    } catch (error) {
      updateIssue = '规则更新失败，继续使用$ruleOrigin：${appLog.failed('更新数据源规则', error)}';
      _notify();
      rethrow;
    }
  }

  /// Searches a source that asked for verification again, once the user
  /// has passed it.
  void retry(String id) {
    if (health[id] != SourceHealth.verification) return;
    health.remove(id);
    _clearReads(source: id);
    _notify();
  }

  /// Sources being read again after they failed.
  final rechecking = <String>{};

  /// Reads source [id] once, so a failure noted earlier clears once the site
  /// works again; [errors] tells how it went. What failed may be one title or
  /// episode the site lacks, so a title every site knows is searched instead.
  Future<void> recheck(String id) async {
    if (!rechecking.add(id)) return;
    _notify();
    const title = '海贼王';
    try {
      await switch (instance(id).kind) {
        SourceKind.online => searchSubjects(id, const [title], refresh: true),
        SourceKind.torrent => searchTorrents(id, title),
      };
    } on Object catch (_) {
      // Noted in [errors] by the search.
    } finally {
      rechecking.remove(id);
      _notify();
    }
  }

  void succeeded(String id) {
    _failedInARow.remove(id);
    if (!health.containsKey(id) && !errors.containsKey(id)) return;
    health.remove(id);
    errors.remove(id);
    _notify();
  }

  void failed(String id, Object error) {
    _failedInARow[id] = (_failedInARow[id] ?? 0) + 1;
    health[id] = error is SourceVerificationRequired
        ? SourceHealth.verification
        : SourceHealth.error;
    errors[id] = appLog.failed('读取「${instance(id).name}」', error);
    _notify();
  }

  /// Searches BT index [id] for [keyword], as the Sources page tries it,
  /// noting how it did.
  Future<List<TorrentRelease>> searchTorrents(
    String id,
    String keyword, {
    RequestCancellation? cancel,
  }) async {
    try {
      final rows = await torrent(id).search(keyword, cancel: cancel);
      succeeded(id);
      return rows;
    } catch (error) {
      cancel?.throwIfCancelled();
      failed(id, error);
      rethrow;
    }
  }

  /// Searches every name concurrently, or in order until [enough] accepts the
  /// merged rows. One failing name does not discard the others.
  Future<List<SourceSubject>> searchSubjects(
    String id,
    Iterable<String> names, {
    bool refresh = false,
    RequestCancellation? cancel,
    bool Function(List<SourceSubject>)? enough,
  }) async {
    try {
      final rows = <String, SourceSubject>{};
      (Object, StackTrace)? failure;
      var completed = false;
      Future<List<SourceSubject>?> read(String name) async {
        final key = '$version:search:$id:$name';
        if (refresh) _cache.remove(key);
        try {
          final values = await _cachedRead(
            key,
            (token) => online(id).searchSubjects(name, cancel: token),
            cancel: cancel,
          );
          return values.cast<SourceSubject>();
        } on SourceVerificationRequired {
          rethrow;
        } on Object catch (error, stackTrace) {
          cancel?.throwIfCancelled();
          failure = (error, stackTrace);
          return null;
        }
      }

      void merge(List<SourceSubject>? values) {
        if (values == null) return;
        completed = true;
        for (final row in values) {
          rows[row.id] = row;
        }
      }

      final unique = names
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toSet();
      if (enough == null) {
        (await Future.wait(unique.map(read))).forEach(merge);
      } else {
        for (final name in unique) {
          cancel?.throwIfCancelled();
          merge(await read(name));
          if (enough(rows.values.toList())) break;
        }
      }
      if (!completed) {
        if (failure case (final error, final stackTrace)) {
          Error.throwWithStackTrace(error, stackTrace);
        }
      }
      succeeded(id);
      return rows.values.toList();
    } catch (error) {
      cancel?.throwIfCancelled();
      failed(id, error);
      rethrow;
    }
  }

  Future<List<SourceEpisode>> episodes(
    String id,
    SourceSubject subject, {
    RequestCancellation? cancel,
  }) async {
    try {
      final values = await _cachedRead(
        '$version:episodes:$id:${subject.id}',
        (token) => online(id).episodes(subject, cancel: token),
        cancel: cancel,
      );
      return values.cast<SourceEpisode>();
    } catch (error) {
      cancel?.throwIfCancelled();
      failed(id, error);
      rethrow;
    }
  }

  /// Reads a fresh address; inserted HLS advertisements are filtered when the
  /// rule declares them.
  Future<ResolvedStream> resolve(
    StreamRef ref, {
    RequestCancellation? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final id = ref.sourceId;
    if (!isEnabled(id)) throw StateError('视频源已停用');
    final rule = instance(id);
    if (rule.disabled) throw StateError('维护者已停用该视频源');
    if (!rule.supported) throw StateError('该视频源需要更新应用');
    try {
      var resolved = await online(id).resolve(ref, cancel: cancel);
      if (resolved.format == StreamFormat.hls && _filtersAds(rule)) {
        final manifest = await fetchPlaylist(
          api,
          Uri.parse(resolved.url),
          resolved.headers,
          filter: true,
          cancel: cancel,
        );
        resolved = resolved.withPlaylist(manifest.$1);
      }
      succeeded(id);
      return resolved;
    } catch (error) {
      if (cancel?.isCancelled != true) failed(id, error);
      rethrow;
    }
  }

  /// The picture size [ref]'s stream states, read without playing it: a
  /// master HLS playlist states its variants'; null when it states none.
  Future<({int width, int height})?> streamResolution(
    StreamRef ref, {
    RequestCancellation? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final id = ref.sourceId;
    final key = '$version:res:${ref.key}';
    final cached = _resolutionCache.remove(key);
    if (cached != null && cached.expires.isAfter(DateTime.now())) {
      _resolutionCache[key] = cached;
      return cached.size;
    }
    try {
      final stream = await online(id).resolve(ref, cancel: cancel);
      final size = stream.format == StreamFormat.hls
          ? await playlistResolution(
              api,
              Uri.parse(stream.url),
              stream.headers,
              cancel: cancel,
            )
          : null;
      succeeded(id);
      _resolutionCache[key] = (
        expires: DateTime.now().add(const Duration(minutes: 10)),
        size: size,
      );
      while (_resolutionCache.length > 128) {
        _resolutionCache.remove(_resolutionCache.keys.first);
      }
      return size;
    } catch (error) {
      cancel?.throwIfCancelled();
      failed(id, error);
      rethrow;
    }
  }

  bool _filtersAds(SourceInstance rule) =>
      object(rule.config['playlistFilter'])['foreignPathBlocks'] == true;

  Future<List<Object>> _cachedRead(
    String key,
    Future<List<Object>> Function(RequestCancellation) load, {
    RequestCancellation? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final cached = _cache.remove(key);
    if (cached != null && cached.expires.isAfter(DateTime.now())) {
      _cache[key] = cached;
      return cached.rows;
    }
    var read = _reads[key];
    if (read == null || read.cancel.isCancelled) {
      final created = _SourceRead();
      read = created;
      _reads[key] = created;
      // A load that throws before its first await fails this read alone,
      // not every later one under the same key.
      created.value = Future.sync(() => load(created.cancel))
          .then((rows) {
            created.cancel.throwIfCancelled();
            _cache[key] = (
              expires: DateTime.now().add(const Duration(minutes: 5)),
              rows: rows,
            );
            while (_cache.length > 64) {
              _cache.remove(_cache.keys.first);
            }
            return rows;
          })
          .whenComplete(() {
            if (identical(_reads[key], created)) _reads.remove(key);
          });
    }
    final active = read;
    active.users++;
    try {
      return await (cancel?.race(active.value) ?? active.value);
    } finally {
      active.users--;
      if (active.users == 0 && identical(_reads[key], active)) {
        active.cancel.cancel();
      }
    }
  }

  /// Drops reads of [source], or of every source; keys are
  /// `version:kind:source:…`.
  void _clearReads({String? source}) {
    // The version is a server-given string, so the prefix is matched whole.
    bool matches(String key) =>
        source == null ||
        key.startsWith('$version:search:$source:') ||
        key.startsWith('$version:episodes:$source:') ||
        key.startsWith('$version:res:$source:');
    for (final MapEntry(:key, value: read) in _reads.entries) {
      if (matches(key)) read.cancel.cancel();
    }
    _reads.removeWhere((key, _) => matches(key));
    _cache.removeWhere((key, _) => matches(key));
    _resolutionCache.removeWhere((key, _) => matches(key));
  }

  @override
  void dispose() {
    _clearReads();
    _closed = true;
    super.dispose();
  }
}
