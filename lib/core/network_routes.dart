import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_log.dart';
import 'json.dart';
import 'settings.dart';

/// Second-level names under which each name is a site of its own:
/// `bgm.com.cn` is a site, `com.cn` is not, and neither is `github.io`.
const _sharedSuffixes = {
  'com.cn', 'net.cn', 'org.cn', 'gov.cn', 'edu.cn', 'ac.cn', //
  'com.tw', 'net.tw', 'org.tw', 'idv.tw', 'com.hk', 'net.hk', 'org.hk',
  'co.jp', 'ne.jp', 'or.jp', 'ac.jp', 'co.kr', 'or.kr',
  'co.uk', 'org.uk', 'ac.uk', 'com.au', 'net.au', 'com.sg', 'co.nz',
  'github.io', 'workers.dev', 'pages.dev', 'vercel.app', 'netlify.app',
};

/// The site [host] belongs to, which a route is remembered for: `lain.bgm.tv`
/// and `api.bgm.tv` are both `bgm.tv`. Addresses stay whole.
String siteOf(String host) {
  final name = host.toLowerCase();
  if (InternetAddress.tryParse(name) != null) return name;
  final labels = name.split('.');
  final keep =
      labels.length > 2 &&
          _sharedSuffixes.contains(labels.sublist(labels.length - 2).join('.'))
      ? 3
      : 2;
  return labels.length <= keep
      ? name
      : labels.sublist(labels.length - keep).join('.');
}

/// Sites that cannot be reached directly and answer through the proxy,
/// learned when a direct request failed (or was blocked) and the same one
/// through the proxy went through. Other sites connect directly by default.
/// Never synced: it is this device's network.
class NetworkRoutes extends ChangeNotifier {
  NetworkRoutes(this.settings) {
    for (final MapEntry(:key, :value) in object(
      settings.get(setting),
    ).entries) {
      if (value is int) {
        _proxied[key] = DateTime.fromMillisecondsSinceEpoch(value * 1000);
      }
    }
  }
  final Settings settings;

  /// Site → when it was found to need the proxy, in seconds.
  static const setting = JsonSetting(
    'network-proxied-sites',
    sync: SettingSync.local,
  );

  /// Kept to the latest this many: a site out of the list costs one failed
  /// attempt to learn again.
  static const limit = 200;

  final _proxied = <String, DateTime>{};

  /// Site → whether it last answered through the proxy, since the app started
  /// or the network changed.
  final _answers = <String, bool>{};

  /// The sites sent through the proxy and when each was learned, oldest first.
  Map<String, DateTime> get proxied => Map.unmodifiable(_proxied);

  /// Whether [host] is best reached through the proxy: as it last answered,
  /// or as it was learned to.
  bool prefersProxy(String host) {
    final site = siteOf(host);
    return _answers[site] ?? _proxied.containsKey(site);
  }

  /// The way [host] is known to answer now, null while none is.
  bool? answeredBy(String host) => _answers[siteOf(host)];

  void answered(String host, {required bool proxied}) =>
      _answers[siteOf(host)] = proxied;

  /// The way [host] was known to answer no longer reaches it.
  void failed(String host, {required bool proxied}) {
    final site = siteOf(host);
    if (_answers[site] == proxied) _answers.remove(site);
  }

  /// The network or the proxy changed: how sites answered says nothing now.
  void networkChanged() => _answers.clear();

  /// Remembers that [host]'s site needs the proxy, or, with [proxied] false,
  /// connects directly again.
  void learn(String host, {required bool proxied}) {
    final site = siteOf(host);
    if (_proxied.containsKey(site) == proxied) return;
    appLog.note('$site ${proxied ? '直连不通，以后经由代理' : '可以直连，以后不再经由代理'}');
    if (proxied) {
      _proxied[site] = DateTime.now();
      while (_proxied.length > limit) {
        _proxied.remove(_proxied.keys.first);
      }
    } else {
      _proxied.remove(site);
    }
    unawaited(_save());
    notifyListeners();
  }

  Future<void> clear() async {
    _answers.clear();
    if (_proxied.isEmpty) return;
    _proxied.clear();
    notifyListeners();
    await _save();
  }

  Future<void> _save() => settings.set(setting, {
    for (final MapEntry(:key, :value) in _proxied.entries)
      key: value.millisecondsSinceEpoch ~/ 1000,
  });
}
