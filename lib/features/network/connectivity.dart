import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/error_message.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../core/proxy.dart';
import '../../domain/sources.dart';
import '../../integrations/melon_api/source_rules.dart';
import '../acquisition/source_registry.dart';

/// A service the app talks to, probed at [url] with [headers].
class ProbeTarget {
  const ProbeTarget(
    this.id,
    this.name,
    this.group,
    this.url, {
    this.headers = const {},
  });
  final String id;
  final String name;
  final String group;
  final Uri url;
  final Map<String, String> headers;
}

enum ProbeState { waiting, running, reachable, limited, failed }

class ProbeResult {
  const ProbeResult(this.state, {this.elapsed, this.status, this.error});
  final ProbeState state;
  final Duration? elapsed;
  final int? status;
  final String? error;
}

/// Checks whether each service answers, through the current proxy setting.
/// Any HTTP response counts as reachable, but 403, 451 and 5xx (usually a
/// block or an outage) as limited. Hosts are probed where the app reads: a
/// front page can sit behind a bot challenge while the API stays open
/// (api.gamer.com.tw, share.acgnx.se and api.wujinapi.com answer 403 at the
/// root and 200 there).
class ConnectivityCheck extends ChangeNotifier {
  ConnectivityCheck(this.sources, this.proxy);
  final SourceRegistry sources;
  final NetworkProxy proxy;
  final results = <String, ProbeResult>{};

  /// The targets a test just reached, by id: what failed at one of them
  /// elsewhere can be tried again. Nothing comes back the other way, so the
  /// results only ever say what the user's own tests found.
  Stream<String> get reached => _reached.stream;
  final _reached = StreamController<String>.broadcast();

  /// Whether a test of everything is under way.
  bool get running => _all != null;
  RequestCancellation? _all;
  RequestCancellation _retests = RequestCancellation();

  List<ProbeTarget> get targets => [
    ProbeTarget(
      'bangumi-api',
      'Bangumi API',
      'Bangumi',
      Uri.https('api.bgm.tv', '/v0/me'),
    ),
    ProbeTarget('bangumi-web', 'Bangumi 网站与登录', 'Bangumi', Uri.https('bgm.tv')),
    ProbeTarget(
      'bangumi-next',
      'Bangumi 社区',
      'Bangumi',
      Uri.https('next.bgm.tv'),
    ),
    ProbeTarget(
      'bangumi-image',
      'Bangumi 图片',
      'Bangumi',
      Uri.https('lain.bgm.tv'),
    ),
    ProbeTarget('melon-api', 'Melon API', '服务', Uri.parse('$melonApiOrigin/')),
    ProbeTarget('github', 'GitHub（更新）', '服务', Uri.https('github.com')),
    ProbeTarget('dandanplay', '弹弹play', '弹幕', Uri.https('api.dandanplay.net')),
    ProbeTarget('bilibili', 'Bilibili', '弹幕', Uri.https('api.bilibili.com')),
    ProbeTarget(
      'bahamut',
      '巴哈姆特',
      '弹幕',
      Uri.https('api.gamer.com.tw', '/anime/v1/search.php', {
        'kw': _probeQuery,
      }),
    ),
    ProbeTarget('tencent', '腾讯视频', '弹幕', Uri.https('dm.video.qq.com')),
    ProbeTarget('iqiyi', '爱奇艺', '弹幕', Uri.https('cmts.iqiyi.com')),
    for (final kind in SourceKind.values)
      for (final source in sources.instancesOf(kind))
        if (sources.isEnabled(source.id))
          if (Uri.tryParse(sources.currentDomain(source.id)) case final url?
              when url.hasScheme && url.host.isNotEmpty)
            ProbeTarget(
              'source:${source.id}',
              source.name,
              kind == SourceKind.online ? '在线源' : 'BT 索引',
              _searchAddress(source, url),
              headers: {
                ...object(source.config['headers']),
                ...object(object(source.config['search'])['headers']),
              }.map((key, value) => MapEntry(key, '$value')),
            ),
    ProbeTarget('pikpak', 'PikPak', '网盘', Uri.https('api-drive.mypikpak.com')),
  ];

  /// What sites list nothing for: their search answers quickly and small.
  static const _probeQuery = 'melonbang';

  /// The search [source]'s rule reads, at [base]; [base] itself for a
  /// source without a search address (B 站 is opened by link only).
  static Uri _searchAddress(SourceInstance source, Uri base) {
    final search = object(source.config['search']);
    if (search['url'] case final String path) {
      return base.resolve(
        path.replaceAllMapped(
          RegExp(r'\{(\w+)\}'),
          (match) => match[1] == 'query' ? _probeQuery : '',
        ),
      );
    }
    return base;
  }

  /// The target probing [id], if it is checked.
  ProbeTarget? target(String id) =>
      targets.where((target) => target.id == id).firstOrNull;

  /// Probes the [ids] again, also while a test of everything goes on, and
  /// leaves the other results as they are.
  Future<void> retest(Iterable<String> ids) {
    final wanted = ids.toSet();
    return _run([
      for (final target in targets)
        if (wanted.contains(target.id) && !_busy(target.id)) target,
    ], _retests);
  }

  /// Probes every target.
  Future<void> runAll() async {
    stop();
    results.clear();
    final cancel = _all = RequestCancellation();
    try {
      await _run(targets, cancel);
    } finally {
      if (identical(_all, cancel)) {
        _all = null;
        notifyListeners();
      }
    }
  }

  /// Ends every test under way, keeping the results there are.
  void stop() {
    _all?.cancel();
    _all = null;
    _retests.cancel();
    _retests = RequestCancellation();
    results.removeWhere((id, _) => _busy(id));
    notifyListeners();
  }

  bool _busy(String id) => switch (results[id]?.state) {
    ProbeState.waiting || ProbeState.running => true,
    _ => false,
  };

  /// Probes [list], four at a time, after looking for the proxy again: a test
  /// usually follows changing it.
  Future<void> _run(List<ProbeTarget> list, RequestCancellation cancel) async {
    void show(ProbeTarget target, ProbeState state) {
      results[target.id] = ProbeResult(state);
      notifyListeners();
    }

    for (final target in list) {
      show(target, ProbeState.waiting);
    }
    final client = ApiClient(timeout: const Duration(seconds: 10));
    final left = list.iterator;
    Future<void> worker() async {
      while (!cancel.isCancelled && left.moveNext()) {
        final target = left.current;
        show(target, ProbeState.running);
        final result = await _probe(client, target);
        if (cancel.isCancelled) return;
        results[target.id] = result;
        notifyListeners();
        if (result.state == ProbeState.reachable) _reached.add(target.id);
      }
    }

    final unlink = cancel.listen(client.close);
    await proxy.refresh();
    await Future.wait([for (var i = 0; i < 4; i++) worker()]);
    unlink();
    client.close();
  }

  @override
  void dispose() {
    stop();
    unawaited(_reached.close());
    super.dispose();
  }

  static final Set<int> _anyStatus = {
    for (var code = 100; code < 600; code++) code,
  };

  Future<ProbeResult> _probe(ApiClient client, ProbeTarget target) async {
    final clock = Stopwatch()..start();
    try {
      final response = await client.send(
        target.url,
        headers: {'Accept': '*/*', ...target.headers},
        acceptedStatuses: _anyStatus,
      );
      final status = response.statusCode;
      return ProbeResult(
        status == 403 || status == 451 || status >= 500
            ? ProbeState.limited
            : ProbeState.reachable,
        elapsed: clock.elapsed,
        status: status,
      );
    } on TimeoutException {
      return const ProbeResult(ProbeState.failed, error: '两次都超时');
    } on Object catch (e) {
      return ProbeResult(ProbeState.failed, error: describeNetworkError(e));
    }
  }
}

/// A short reason for a failed connection.
String describeNetworkError(Object error) =>
    networkFailure(error) ?? errorMessage(error);
