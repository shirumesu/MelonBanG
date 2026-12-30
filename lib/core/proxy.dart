import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import 'app_log.dart';
import 'error_message.dart';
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
  ProxyServer(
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

  static final _schemePattern = RegExp('^([a-zA-Z][a-zA-Z0-9+.-]*)://');
  static final _portPattern = RegExp(r':\d+$');

  /// `host:port`, `http://…`, `https://…`, `socks5://…`, `socks5h://…` or
  /// `socks://…` (with optional `user:pass@`); throws a [FormatException]
  /// with the reason otherwise.
  static ProxyServer parse(String text) {
    var value = text.trim();
    if (value.isEmpty) throw const FormatException('请填写代理地址');
    final match = _schemePattern.firstMatch(value);
    final rawScheme = match?[1]?.toLowerCase();
    final scheme = switch (rawScheme) {
      null || 'http' => ProxyScheme.http,
      'https' => ProxyScheme.https,
      'socks5' || 'socks5h' || 'socks' => ProxyScheme.socks5,
      _ => throw const FormatException(
        '只支持 HTTP、HTTPS 或 SOCKS5 代理，例如 http://127.0.0.1:7890 或 socks5://127.0.0.1:1080',
      ),
    };
    value = match == null
        ? 'http://$value'
        : '$rawScheme://${value.substring(match.end)}';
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
    if (!_portPattern.hasMatch(authority) ||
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
  late final (String, String) decodedCredentials = _decodeCredentials();

  (String, String) _decodeCredentials() {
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
  late final String directive = _buildDirective();

  String _buildDirective() {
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
/// proxy. Every `HttpClient` made after [install] asks it per request, so
/// a changed setting applies to the next connection; `RoutedClient`s also
/// send a site direct once it connects only that way. BT peers go direct.
class NetworkProxy extends ChangeNotifier {
  NetworkProxy(this.settings) : routes = NetworkRoutes(settings);
  final Settings settings;

  /// The sites that answer only through the proxy.
  final NetworkRoutes routes;

  /// The proxy the app's clients route by, set by [install] / [initialize].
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

  ProxyMode? _cachedMode;
  ProxyMode get mode {
    if (_cachedMode case final value?) return value;
    final value = settings.get(modeSetting);
    _cachedMode = value;
    return value;
  }

  /// The custom proxy address as typed.
  String? _cachedAddress;
  String get address {
    if (_cachedAddress case final value?) return value;
    final value = settings.get(addressSetting);
    _cachedAddress = value;
    return value;
  }

  SystemProxy system = const SystemProxy();
  ProxyServer? _parsedCustom;
  bool _customParsed = false;
  ProxyServer? _systemHttp;
  ProxyServer? _systemHttps;
  ProxyServer? _systemSocks;
  List<_ExceptionRule> _systemExceptions = const [];

  /// What automatic mode found the last time it looked, and the local proxy
  /// when that is what it found.
  AutoRoute _autoRoute = AutoRoute.detecting;
  ProxyServer? _local;

  /// The proxy that was set, by the user or in the system, did not answer
  /// the last time it was looked for, and the one found here to use until it
  /// does.
  bool _absent = false;
  ProxyServer? _standIn;
  Future<void>? _refreshing;

  /// Why the last look at the system and local proxies failed, until one
  /// succeeds; startup does not wait on that look, so the settings page
  /// shows it.
  Object? _lookFailed;
  late final ProxyBridge _bridge = ProxyBridge(_bridgedUpstream);

  /// Whether a proxy needs the bridge and it could not start, so that
  /// requests go direct.
  bool _bridgeFailed = false;

  /// The custom server, or null while [address] is invalid.
  ProxyServer? get custom {
    if (!_customParsed) {
      _customParsed = true;
      _parsedCustom = _tryParse(address);
    }
    return _parsedCustom;
  }

  static ProxyServer? _tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      return ProxyServer.parse(raw);
    } on FormatException {
      return null;
    }
  }

  void _rebuildSystemCache(SystemProxy next) {
    _systemHttp = _tryParse(next.http);
    _systemHttps = _tryParse(next.https);
    _systemSocks = _tryParse(next.socks);
    _systemExceptions = [
      for (final rule in next.exceptions) ?_ExceptionRule.parse(rule),
    ];
  }

  /// Starts the bridge once a proxy needs it; true when whether it failed
  /// changed.
  Future<bool> _syncBridge() async {
    var failed = false;
    if (_bridgedUpstream('https') != null) {
      try {
        await _bridge.ensureStarted();
      } on SocketException catch (error, stack) {
        appLog.ignored('打开代理的本机转接端口', error, stack);
        failed = true;
      }
    }
    final changed = failed != _bridgeFailed;
    _bridgeFailed = failed;
    return changed;
  }

  /// The proxy the bridge passes requests of [scheme] on to. mpv sends
  /// everything a video needs to the one proxy it was given, so those whose
  /// own proxy needs no bridge go where the others do.
  ProxyServer? _bridgedUpstream(String scheme) => switch (mode) {
    ProxyMode.custom => [?custom],
    ProxyMode.auto when _autoRoute != AutoRoute.system => <ProxyServer>[],
    _ => _systemServers(scheme),
  }.where((server) => server.needsBridge).firstOrNull;

  /// Installs this proxy globally without blocking on network probes.
  void install() {
    _installed = this;
    HttpOverrides.global = _ProxyOverrides(this);
  }

  /// Looks for the proxy after [install]; requests sent before it is found
  /// go direct.
  Future<void> initialize() async {
    await _syncBridge();
    await refresh();
  }

  /// Rereads the system proxy and, in automatic mode, looks again for a TUN
  /// and a local proxy when [probeLocal] is true. A look that fails is in
  /// the log and in [describe].
  Future<void> refresh({bool probeLocal = true}) =>
      _refreshing ??= _refresh(probeLocal: probeLocal)
          .whenComplete(() => _refreshing = null);

  Future<void> _refresh({required bool probeLocal}) async {
    Object? failure;
    try {
      await _look(probeLocal: probeLocal);
    } on Object catch (error, stack) {
      appLog.ignored('检测代理', error, stack);
      failure = error;
    }
    if (failure == null && _lookFailed == null) return;
    _lookFailed = failure;
    notifyListeners();
  }

  Future<void> _look({required bool probeLocal}) async {
    final next = await SystemSettings.proxy();
    var changed =
        next.http != system.http ||
        next.https != system.https ||
        next.socks != system.socks ||
        !listEquals(next.exceptions, system.exceptions);
    final systemTurnedOff = system.enabled && !next.enabled;
    system = next;
    _rebuildSystemCache(next);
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
    // First, as looking for a proxy that is not there takes seconds.
    changed |= await _syncBridge();
    changed |= await _checkNamed();
    if (changed) _changed();
  }

  void _changed() {
    appLog.note('网络：${describe()}');
    routes.networkChanged();
    notifyListeners();
  }

  /// Whether the proxy that was set answers, and what stands in for it when
  /// it does not; true when either changed.
  Future<bool> _checkNamed() async {
    final named = _named;
    final absent = named != null && !await _listens(named);
    final standIn = absent ? await _localProxy() : null;
    final changed = absent != _absent || '$standIn' != '$_standIn';
    _absent = absent;
    _standIn = standIn;
    return changed;
  }

  /// The proxy the user or the system names, null when neither does.
  ProxyServer? get _named => switch (mode) {
    ProxyMode.custom => custom,
    ProxyMode.auto when _autoRoute != AutoRoute.system => null,
    _ => _systemServers('https').firstOrNull,
  };

  static Future<bool> _listens(ProxyServer server) async {
    try {
      final socket = await Socket.connect(
        server.host,
        server.port,
        timeout: const Duration(seconds: 2),
      );
      socket.destroy();
      return true;
    } on SocketException {
      return false;
    }
  }

  Future<void> setMode(ProxyMode value) async {
    _cachedMode = value;
    await settings.set(modeSetting, value);
    await _syncBridge();
    _changed();
    await _refreshAgain();
  }

  /// [refresh] for a setting just changed, which one already under way may
  /// not have seen.
  Future<void> _refreshAgain() async {
    await _refreshing;
    await refresh();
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
  static final List<_ExceptionRule> _privateExceptions = [
    for (final rule in const [
      '<local>',
      '10.0.0.0/8',
      '172.16.0.0/12',
      '192.168.0.0/16',
      '169.254.0.0/16',
    ])
      _ExceptionRule.parse(rule)!,
  ];

  static final _ExceptionRule _fakeIpRule = _ExceptionRule.parse(
    '198.18.0.0/15',
  )!;
  static final _http200 = RegExp(r'^HTTP/1\.[01] 200');

  /// A TUN wins over a local port, which a TUN-mode proxy also opens. Its
  /// adapter is listed in milliseconds, so the slower probes only run when
  /// it is absent.
  static Future<(AutoRoute, ProxyServer?)> _detect() async {
    if (await _hasTunAdapter()) return (AutoRoute.tun, null);
    final (fakeIp, local) = await (_hasFakeIpDns(), _localProxy()).wait;
    if (fakeIp) return (AutoRoute.tun, null);
    if (local != null) return (AutoRoute.local, local);
    return (AutoRoute.direct, null);
  }

  /// Clash, Mihomo and sing-box in TUN mode bring up an adapter of their
  /// own, which Mihomo addresses in 198.18.0.0/15; with fake-ip they also
  /// answer every name with an address in that range.
  static Future<bool> _hasTunAdapter() async {
    final adapters = await NetworkInterface.list();
    return adapters.any(
      (adapter) =>
          _tunAdapter.hasMatch(adapter.name) ||
          adapter.addresses.any((a) => _fakeIpRule.matches(a.address)),
    );
  }

  static Future<bool> _hasFakeIpDns() async {
    try {
      final addresses = await InternetAddress.lookup(_probeHost)
          .timeout(const Duration(seconds: 2));
      return addresses.any((a) => _fakeIpRule.matches(a.address));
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

  /// Only ports something listens on are asked: on Windows a connection to a
  /// closed loopback port takes seconds of retries to be refused.
  static Future<ProxyServer?> _localProxy() async {
    final listening = Platform.isWindows
        ? _WindowsTcpTable.listeningPorts()
        : null;
    final candidates = [
      for (final port in _localPorts)
        if (listening == null || listening.contains(port)) port,
    ];
    final answers = await Future.wait(candidates.map(_answersAsProxy));
    for (final (i, port) in candidates.indexed) {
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
      return _http200.hasMatch(latin1.decode(chunks.first));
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
    final parsed = ProxyServer.parse(value);
    final trimmed = value.trim();
    _cachedAddress = trimmed;
    _parsedCustom = parsed;
    _customParsed = true;
    await settings.set(addressSetting, trimmed);
    await _syncBridge();
    _changed();
    unawaited(_refreshAgain());
  }

  /// The server requests to [uri] go through, or null for a direct one:
  /// direct by default, and the configured proxy for a site that answers
  /// only there.
  ProxyServer? serverFor(Uri uri) =>
      routes.prefersProxy(uri.host) ? configuredFor(uri) : null;

  /// The server the proxy setting names for [uri], whatever was learned.
  /// HTTPS and SOCKS5 proxies resolve through the local loopback HTTP
  /// bridge; until it has started, requests go direct.
  ProxyServer? configuredFor(Uri uri) {
    final raw = _rawConfiguredFor(uri);
    if (raw == null || !raw.needsBridge) return raw;
    return switch (_bridge.port) {
      final port? => ProxyServer('127.0.0.1', port),
      null => null,
    };
  }

  ProxyServer? _rawConfiguredFor(Uri uri) {
    final host = uri.host;
    if (_loopback(host)) return null;
    final named = switch (mode) {
      ProxyMode.custom => custom,
      ProxyMode.system => _systemServer(uri, host),
      ProxyMode.auto => switch ((_autoRoute, _local)) {
        (AutoRoute.system, _) => _systemServer(uri, host),
        (AutoRoute.local, final server?) => _found(server, host),
        _ => null,
      },
    };
    return named != null && _standIn != null ? _found(_standIn!, host) : named;
  }

  /// [server], found here rather than set by anyone, for all but the LAN.
  static ProxyServer? _found(ProxyServer server, String host) =>
      _matchesAny(_privateExceptions, host) ? null : server;

  ProxyServer? _systemServer(Uri uri, String host) {
    if (_matchesAny(_systemExceptions, host)) return null;
    return _systemServers(uri.scheme).firstOrNull;
  }

  /// The system's proxies in the order requests of [scheme] take them.
  List<ProxyServer> _systemServers(String scheme) => scheme == 'https'
      ? [?_systemHttps, ?_systemHttp, ?_systemSocks]
      : [?_systemHttp, ?_systemHttps, ?_systemSocks];

  static bool _matchesAny(List<_ExceptionRule> rules, String host) {
    if (rules.isEmpty) return false;
    final lower = host.toLowerCase();
    for (final rule in rules) {
      if (rule.matchesLower(lower)) return true;
    }
    return false;
  }

  /// Whether automatic mode found a TUN: every connection then goes to the
  /// proxy app, whose rules alone pick direct or proxy for each site.
  bool get throughTun => mode == ProxyMode.auto && _autoRoute == AutoRoute.tun;

  /// What the current setting means, for the settings page.
  String describe() {
    final systemLabel = system.https ?? system.http ?? system.socks;
    if (_lookFailed case final error? when mode != ProxyMode.custom) {
      return '检测代理失败：${errorMessage(error)}';
    }
    if (_absent) {
      final named = '${mode == ProxyMode.custom ? '' : '系统'}代理 $_named 没有响应';
      return switch (_standIn) {
        final server? => '$named，连不上的网站暂时经由本机代理 $server',
        null => '$named，暂时只能直接连接',
      };
    }
    if (_bridgeFailed) return '这种代理要用的本机端口没能打开，暂时只能直接连接';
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
}

/// Precompiled proxy exception rule (`<local>`, CIDR, wildcard or domain
/// suffix) so per-request routing performs zero regex compilations.
sealed class _ExceptionRule {
  const _ExceptionRule();

  static final _cidr = RegExp(r'^(\d{1,3}(?:\.\d{1,3}){0,3})/(\d{1,2})$');

  bool matches(String host) => matchesLower(host.toLowerCase());
  bool matchesLower(String lowerHost);

  static _ExceptionRule? parse(String raw) {
    final pattern = raw.trim().toLowerCase();
    if (pattern.isEmpty) return null;
    if (pattern == '<local>') return const _LocalRule();
    if (_cidr.firstMatch(pattern) case final cidr?) {
      final bits = int.parse(cidr[2]!);
      final octets = [...cidr[1]!.split('.').map(int.parse), 0, 0, 0].take(4);
      if (bits > 32 || octets.any((octet) => octet > 255)) return null;
      final network = octets.fold(0, (value, octet) => value << 8 | octet);
      final mask = bits == 0 ? 0 : (0xffffffff << (32 - bits)) & 0xffffffff;
      return _CidrRule(network & mask, mask);
    }
    if (pattern.contains('*')) {
      return _WildcardRule(
        RegExp('^${pattern.split('*').map(RegExp.escape).join('.*')}\$'),
      );
    }
    return _SuffixRule(pattern);
  }
}

final class _LocalRule extends _ExceptionRule {
  const _LocalRule();
  @override
  bool matchesLower(String lowerHost) => !lowerHost.contains('.');
}

final class _CidrRule extends _ExceptionRule {
  const _CidrRule(this.network, this.mask);
  final int network;
  final int mask;

  @override
  bool matchesLower(String lowerHost) {
    final address = InternetAddress.tryParse(lowerHost);
    if (address == null || address.type != InternetAddressType.IPv4) {
      return false;
    }
    final bytes = address.rawAddress;
    final value =
        (bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
    return (value & mask) == network;
  }
}

final class _WildcardRule extends _ExceptionRule {
  const _WildcardRule(this.expression);
  final RegExp expression;
  @override
  bool matchesLower(String lowerHost) => expression.hasMatch(lowerHost);
}

final class _SuffixRule extends _ExceptionRule {
  const _SuffixRule(this.domain);
  final String domain;
  @override
  bool matchesLower(String lowerHost) =>
      lowerHost == domain || lowerHost.endsWith('.$domain');
}

abstract final class _WindowsTcpTable {
  static const _errorInsufficientBuffer = 122;
  static const _listenState = 2;
  static const _loopbackNetworkOrder = 0x0100007f;

  static final _iphlpapi = DynamicLibrary.open('iphlpapi.dll');
  static final int Function(Pointer<Void>, Pointer<Uint32>, int) _getTcpTable =
      _iphlpapi.lookupFunction<
        Uint32 Function(Pointer<Void>, Pointer<Uint32>, Int32),
        int Function(Pointer<Void>, Pointer<Uint32>, int)
      >('GetTcpTable');

  /// The IPv4 ports listening on every address or on loopback.
  static Set<int> listeningPorts() => using((arena) {
    final size = arena<Uint32>()..value = 16384;
    Pointer<Uint8> buffer;
    int status;
    // The table can grow between the call that sizes it and the next.
    do {
      buffer = arena<Uint8>(size.value);
      status = _getTcpTable(buffer.cast(), size, 0);
    } while (status == _errorInsufficientBuffer);
    if (status != 0) throw OSError('GetTcpTable failed', status);
    final words = buffer.cast<Uint32>();
    final count = words[0];
    final ports = <int>{};
    for (var i = 0; i < count; i++) {
      final base = 1 + i * 5;
      if (words[base] != _listenState) continue;
      final addr = words[base + 1];
      if (addr != 0 && addr != _loopbackNetworkOrder) continue;
      final rawPort = words[base + 2];
      ports.add(((rawPort & 0xff) << 8) | ((rawPort >> 8) & 0xff));
    }
    return ports;
  });
}

class _ProxyOverrides extends HttpOverrides {
  _ProxyOverrides(this.proxy);
  final NetworkProxy proxy;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = (uri) => proxy.serverFor(uri)?.directive ?? 'DIRECT';
}
