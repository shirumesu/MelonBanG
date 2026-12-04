import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'network_routes.dart';
import 'proxy_bridge.dart';
import 'settings.dart';
import 'system_settings.dart';

export 'network_routes.dart';

/// How requests find their way out. There is no "off": automatic detection
/// connects direct when it finds no proxy, and a saved `off` reads as
/// automatic.
enum ProxyMode {
  auto('自动检测'),
  system('使用系统代理'),
  custom('自定义代理');

  const ProxyMode(this.label);
  final String label;
}

enum ProxyScheme { http, https, socks5 }

/// An HTTP, HTTPS or SOCKS5 proxy server; `user:password@` is optional.
class ProxyServer {
  const ProxyServer(
    this.host,
    this.port, {
    this.scheme = ProxyScheme.http,
    this.userInfo = '',
  });
  final String host;
  final int port;
  final ProxyScheme scheme;

  /// `user:password`, percent-encoded as in the address.
  final String userInfo;

  bool get needsBridge => scheme != ProxyScheme.http;

  /// `host:port`, `http://…`, `https://…`, `socks5://…`, `socks5h://…` or
  /// `socks://…` (with optional `user:pass@`); throws a [FormatException]
  /// with the reason otherwise.
  static ProxyServer parse(String text) {
    var value = text.trim();
    if (value.isEmpty) throw const FormatException('请填写代理地址');
    final match = RegExp('^([a-zA-Z][a-zA-Z0-9+.-]*)://').firstMatch(value);
    final rawScheme = match?[1]?.toLowerCase();
    final scheme = switch (rawScheme) {
      null || 'http' => ProxyScheme.http,
      'https' => ProxyScheme.https,
      'socks5' || 'socks5h' || 'socks' => ProxyScheme.socks5,
      _ => throw const FormatException(
        '只支持 HTTP、HTTPS 或 SOCKS5 代理，例如 http://127.0.0.1:7890 或 socks5://127.0.0.1:1080',
      ),
    };
    if (match == null) {
      value = 'http://$value';
    } else {
      value = '$rawScheme://${value.substring(match.end)}';
    }
    final uri = Uri.tryParse(value);
    if (uri == null || uri.host.isEmpty) {
      if ('@'.allMatches(value).length > 1) {
        throw const FormatException('用户名或密码里的 @ 请写成 %40');
      }
      throw const FormatException('地址格式不正确，例如 127.0.0.1:7890');
    }
    // A parsed address leaves out HTTP's default port 80 even when written,
    // so whether one was given is read from the text.
    final authority = value.substring(value.indexOf('://') + 3).split('/')[0];
    if (!RegExp(r':\d+$').hasMatch(authority) ||
        uri.port <= 0 ||
        uri.port > 65535) {
      throw const FormatException('请填写端口，例如 127.0.0.1:7890');
    }
    if (uri.path.isNotEmpty && uri.path != '/') {
      throw const FormatException('代理地址不能带路径');
    }
    final server = ProxyServer(
      uri.host,
      uri.port,
      scheme: scheme,
      userInfo: uri.userInfo,
    );
    if (server.userInfo.isNotEmpty) server._checkCredentials();
    return server;
  }

  void _checkCredentials() {
    final (user, password) = decodedCredentials;
    if (user.isEmpty || password.isEmpty) {
      throw const FormatException(
        '账号需要同时填写用户名和密码，例如 http://用户名:密码@127.0.0.1:7890',
      );
    }
    if (user.contains(':')) {
      throw const FormatException('用户名不能包含冒号');
    }
    if (!needsBridge && '$user$password'.contains(';')) {
      throw const FormatException('HTTP 代理用户名和密码不能包含分号');
    }
  }

  /// The user name and password, decoded.
  (String, String) get decodedCredentials {
    final colon = userInfo.indexOf(':');
    String decode(String part) {
      try {
        return Uri.decodeComponent(part);
      } on Object catch (error) {
        // A literal % that starts no escape is part of the password.
        if (error is ArgumentError) return part;
        rethrow;
      }
    }

    return colon < 0
        ? (decode(userInfo), '')
        : (
            decode(userInfo.substring(0, colon)),
            decode(userInfo.substring(colon + 1)),
          );
  }

  String get _hostPort => '${host.contains(':') ? '[$host]' : host}:$port';

  /// The proxy as Dart's [HttpClient.findProxy] names it, with the account
  /// decoded: Dart sends it as written.
  String get directive {
    if (userInfo.isEmpty) return 'PROXY $_hostPort';
    final (user, password) = decodedCredentials;
    return 'PROXY $user:$password@$_hostPort';
  }

  /// The proxy as mpv's `http-proxy` option takes it; FFmpeg decodes the
  /// percent-encoded account itself.
  String get url =>
      '${scheme.name}://${userInfo.isEmpty ? '' : '$userInfo@'}$_hostPort';

  @override
  String toString() => scheme == ProxyScheme.http
      ? '$host:$port'
      : '${scheme.name}://$host:$port';
}

/// What automatic mode found, looked for in this order.
enum AutoRoute {
  /// Not looked yet: requests go direct meanwhile.
  detecting,

  /// The system proxy is set: requests follow it as [ProxyMode.system].
  system,

  /// A TUN adapter takes every connection, so direct ones reach it too.
  tun,

  /// A proxy app listens on one of its usual ports without being made the
  /// system proxy.
  local,

  /// None of these.
  direct,
}

/// Routes the app's HTTP requests and online playback through the chosen
/// proxy. Every `HttpClient` made after [initialize] asks it per request, so
/// a changed setting applies to the next connection; `RoutedClient`s also
/// send a site direct once it connects only that way. BT peers go direct.
class NetworkProxy extends ChangeNotifier {
  NetworkProxy(this.settings) : routes = NetworkRoutes(settings);
  final Settings settings;

  /// Sites the proxy cannot reach, sent direct.
  final NetworkRoutes routes;

  /// The proxy the app's clients route by, set by [initialize].
  static NetworkProxy? get installed => _installed;
  static NetworkProxy? _installed;

  /// This device's network: never synced. The address can hold a password.
  static const EnumSetting<ProxyMode> modeSetting = EnumSetting(
    'network-proxy-mode',
    ProxyMode.values,
    ProxyMode.auto,
    sync: SettingSync.local,
  );
  static const addressSetting = StringSetting(
    'network-proxy-address',
    '',
    sync: SettingSync.local,
  );

  ProxyMode get mode => settings.get(modeSetting);

  /// The custom proxy address as typed.
  String get address => settings.get(addressSetting);

  SystemProxy system = const SystemProxy();

  /// What automatic mode found the last time it looked, and the local proxy
  /// when that is what it found.
  AutoRoute _autoRoute = AutoRoute.detecting;
  ProxyServer? _local;
  Future<void>? _refreshing;
  late final ProxyBridge _bridge = ProxyBridge(() => _bridgedUpstream);
  ProxyServer? _bridgedUpstream;

  /// The custom server, or null while [address] is invalid.
  ProxyServer? get custom {
    try {
      return ProxyServer.parse(address);
    } on FormatException {
      return null;
    }
  }

  Future<void> _syncBridge() async {
    final upstream = _activeBridgedUpstream();
    _bridgedUpstream = upstream;
    if (upstream != null) {
      await _bridge.ensureStarted();
    }
  }

  ProxyServer? _activeBridgedUpstream() {
    final candidate = switch (mode) {
      ProxyMode.custom => custom,
      ProxyMode.system => _systemCandidate(),
      ProxyMode.auto =>
        _autoRoute == AutoRoute.system ? _systemCandidate() : null,
    };
    return candidate != null && candidate.needsBridge ? candidate : null;
  }

  ProxyServer? _systemCandidate() {
    for (final raw in [system.https, system.http, system.socks]) {
      if (raw == null) continue;
      try {
        final server = ProxyServer.parse(raw);
        if (server.needsBridge) return server;
      } on FormatException {
        continue;
      }
    }
    return null;
  }

  /// Starts routing requests, then looks for the proxy. A local port slow
  /// to answer holds the window back no more than a second; requests sent
  /// before it answers go direct.
  Future<void> initialize() async {
    _installed = this;
    HttpOverrides.global = _ProxyOverrides(this);
    await _syncBridge();
    await Future.any([
      refresh(),
      Future<void>.delayed(const Duration(seconds: 1)),
    ]);
  }

  /// Rereads the system proxy and, in automatic mode, looks again for a TUN
  /// and a local proxy when [probeLocal] is true.
  Future<void> refresh({bool probeLocal = true}) =>
      _refreshing ??= _refresh(probeLocal: probeLocal)
          .whenComplete(() => _refreshing = null);

  Future<void> _refresh({required bool probeLocal}) async {
    final next = await SystemSettings.proxy();
    var changed =
        next.http != system.http ||
        next.https != system.https ||
        next.socks != system.socks ||
        !listEquals(next.exceptions, system.exceptions);
    final systemTurnedOff = system.enabled && !next.enabled;
    system = next;
    if (mode == ProxyMode.auto) {
      if (next.enabled) {
        changed |= _autoRoute != AutoRoute.system || _local != null;
        _autoRoute = AutoRoute.system;
        _local = null;
      } else if (probeLocal ||
          systemTurnedOff ||
          _autoRoute == AutoRoute.detecting) {
        final (route, local) = await _detect();
        changed |= route != _autoRoute || '$local' != '$_local';
        _autoRoute = route;
        _local = local;
      }
    }
    await _syncBridge();
    if (changed) notifyListeners();
  }

  Future<void> setMode(ProxyMode value) async {
    await settings.set(modeSetting, value);
    await _syncBridge();
    notifyListeners();
    if (value == ProxyMode.system || value == ProxyMode.auto) await refresh();
  }

  /// The host a TUN's fake address and a local proxy's tunnel are tried
  /// with: the one the app needs most.
  static const _probeHost = 'api.bgm.tv';

  /// Where proxy apps listen by default, the most common first: Clash and
  /// Mihomo, Clash Verge, v2rayN (mixed, then HTTP), NekoBox, Hiddify,
  /// v2rayA, Shadowsocks, ShadowsocksX-NG, Qv2ray and Surge.
  static const _localPorts = [
    7890,
    7897,
    10808,
    10809,
    2080,
    12334,
    20171,
    1080,
    1087,
    8889,
    6152,
  ];

  /// Addresses a detected local proxy is not used for: the LAN.
  static const _privateRanges = [
    '<local>',
    '10.0.0.0/8',
    '172.16.0.0/12',
    '192.168.0.0/16',
    '169.254.0.0/16',
  ];

  static Future<(AutoRoute, ProxyServer?)> _detect() async {
    final (tun, local) = await (_tunActive(), _localProxy()).wait;
    if (tun) return (AutoRoute.tun, null);
    if (local != null) return (AutoRoute.local, local);
    return (AutoRoute.direct, null);
  }

  /// Clash, Mihomo and sing-box in TUN mode bring up an adapter of their
  /// own, which Mihomo addresses in 198.18.0.0/15; with fake-ip they also
  /// answer every name with an address in that range.
  static Future<bool> _tunActive() async {
    bool fake(InternetAddress address) =>
        _excepted('198.18.0.0/15', address.address);
    final adapters = await NetworkInterface.list();
    if (adapters.any(
      (adapter) =>
          _tunAdapter.hasMatch(adapter.name) || adapter.addresses.any(fake),
    )) {
      return true;
    }
    try {
      final addresses = await InternetAddress.lookup(_probeHost)
          .timeout(const Duration(seconds: 2));
      return addresses.any(fake);
    } on SocketException {
      // Offline or without DNS: no fake answer either.
      return false;
    } on TimeoutException {
      return false;
    }
  }

  /// The names Mihomo, Clash and sing-box's Windows and Linux builds give
  /// their adapter; macOS names every tunnel utun, its own included.
  static final _tunAdapter = RegExp(
    r'^(mihomo|meta|clash|sing-?box|singbox_tun|wintun)$',
    caseSensitive: false,
  );

  static Future<ProxyServer?> _localProxy() async {
    final answers = await Future.wait(_localPorts.map(_answersAsProxy));
    for (final (i, port) in _localPorts.indexed) {
      if (answers[i]) return ProxyServer('127.0.0.1', port);
    }
    return null;
  }

  /// Whether a proxy listens on [port] here: it opens a tunnel when asked,
  /// which any other server listening there refuses.
  static Future<bool> _answersAsProxy(int port) async {
    final Socket socket;
    try {
      socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(milliseconds: 500),
      );
    } on SocketException {
      return false;
    }
    // A write the port refuses shows below as no reply.
    socket.done.ignore();
    try {
      socket.write(
        'CONNECT $_probeHost:443 HTTP/1.1\r\n'
        'Host: $_probeHost:443\r\n\r\n',
      );
      final chunks = await socket
          .take(1)
          .toList()
          .timeout(const Duration(seconds: 3));
      if (chunks.isEmpty) return false;
      return RegExp(r'^HTTP/1\.[01] 200').hasMatch(latin1.decode(chunks.first));
    } on SocketException {
      return false;
    } on TimeoutException {
      return false;
    } finally {
      socket.destroy();
    }
  }

  /// Saves a custom address; throws a [FormatException] for an invalid one.
  Future<void> setAddress(String value) async {
    ProxyServer.parse(value);
    await settings.set(addressSetting, value.trim());
    await _syncBridge();
    notifyListeners();
  }

  /// The server requests to [uri] go through, or null for a direct one:
  /// direct by default, and the configured proxy for a site learned to need it.
  ProxyServer? serverFor(Uri uri) =>
      routes.usesProxy(uri.host) ? configuredFor(uri) : null;

  /// The server the proxy setting names for [uri], whatever was learned.
  /// HTTPS and SOCKS5 proxies resolve through the local loopback HTTP bridge.
  ProxyServer? configuredFor(Uri uri) {
    final raw = _rawConfiguredFor(uri);
    if (raw == null || !raw.needsBridge) return raw;
    _bridgedUpstream = raw;
    final bridgePort = _bridge.port;
    if (bridgePort == null) {
      unawaited(_bridge.ensureStarted());
      return null;
    }
    return ProxyServer('127.0.0.1', bridgePort);
  }

  ProxyServer? _rawConfiguredFor(Uri uri) {
    if (_loopback(uri.host)) return null;
    switch (mode) {
      case ProxyMode.custom:
        return custom;
      case ProxyMode.system:
        return _systemServer(uri);
      case ProxyMode.auto:
        return switch ((_autoRoute, _local)) {
          (AutoRoute.system, _) => _systemServer(uri),
          (AutoRoute.local, final server?)
              when !_privateRanges.any((rule) => _excepted(rule, uri.host)) =>
            server,
          _ => null,
        };
    }
  }

  ProxyServer? _systemServer(Uri uri) {
    if (system.exceptions.any((rule) => _excepted(rule, uri.host))) {
      return null;
    }
    final address = uri.scheme == 'https'
        ? system.https ?? system.http ?? system.socks
        : system.http ?? system.https ?? system.socks;
    if (address == null) return null;
    try {
      return ProxyServer.parse(address);
    } on FormatException {
      return null;
    }
  }

  /// Whether automatic mode found a TUN: every connection then goes to the
  /// proxy app, whose rules alone pick direct or proxy for each site.
  bool get throughTun => mode == ProxyMode.auto && _autoRoute == AutoRoute.tun;

  /// What the current setting means, for the settings page.
  String describe() {
    final systemLabel = system.https ?? system.http ?? system.socks;
    return switch (mode) {
      ProxyMode.custom =>
        custom == null ? '代理地址无效，暂时直接连接' : '默认直连，连不上时经由 ${custom!}',
      ProxyMode.system =>
        !system.enabled ? '系统未设置代理，直接连接' : '默认直连，连不上时经由 $systemLabel',
      ProxyMode.auto => switch ((_autoRoute, _local)) {
        (AutoRoute.detecting, _) => '正在检测代理',
        (AutoRoute.system, _) => '默认直连，连不上时经由系统代理 $systemLabel',
        (AutoRoute.tun, _) => '检测到 TUN 模式，由代理软件的规则决定是否走代理',
        (AutoRoute.local, final server?) => '默认直连，连不上时经由本机代理 $server',
        _ => '未检测到代理，直接连接',
      },
    };
  }

  Future<void> close() => _bridge.close();

  static bool _loopback(String host) {
    final name = host.toLowerCase();
    if (name == 'localhost' || name.endsWith('.localhost')) return true;
    final address = InternetAddress.tryParse(
      name.startsWith('[') ? name.substring(1, name.length - 1) : name,
    );
    return address?.isLoopback ?? false;
  }

  /// Windows and macOS exception notation: `<local>`, `*.domain`, `domain`,
  /// `192.168.*` and IPv4 ranges such as `169.254/16`, `172.16.0.0/12` or
  /// `10.0.0.5/32`, which hold only addresses, not names.
  static bool _excepted(String rule, String host) {
    final pattern = rule.trim().toLowerCase();
    final name = host.toLowerCase();
    if (pattern.isEmpty) return false;
    if (pattern == '<local>') return !name.contains('.');
    final cidr = RegExp(r'^(\d{1,3}(?:\.\d{1,3}){0,3})/(\d{1,2})$')
        .firstMatch(pattern);
    if (cidr != null) {
      final address = InternetAddress.tryParse(name);
      final bits = int.parse(cidr[2]!);
      // Octets left out are zero: 169.254/16 is 169.254.0.0/16.
      final network = [...cidr[1]!.split('.').map(int.parse), 0, 0, 0].take(4);
      if (address == null ||
          address.type != InternetAddressType.IPv4 ||
          bits > 32 ||
          network.any((octet) => octet > 255)) {
        return false;
      }
      int value(Iterable<int> octets) =>
          octets.fold(0, (value, octet) => value << 8 | octet);
      final mask = (0xffffffff << (32 - bits)) & 0xffffffff;
      return (value(address.rawAddress) & mask) == (value(network) & mask);
    }
    if (pattern.contains('*')) {
      final expression = RegExp(
        '^${pattern.split('*').map(RegExp.escape).join('.*')}\$',
      );
      return expression.hasMatch(name);
    }
    return name == pattern || name.endsWith('.$pattern');
  }
}

class _ProxyOverrides extends HttpOverrides {
  _ProxyOverrides(this.proxy);
  final NetworkProxy proxy;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = (uri) => proxy.serverFor(uri)?.directive ?? 'DIRECT';
}
