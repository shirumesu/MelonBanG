import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:url_launcher/url_launcher.dart';

import '../../core/app_log.dart';
import '../../core/credentials.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../core/service_configuration.dart';
import '../../core/store.dart';
import '../../domain/catalog.dart';
import '../melon_api/bangumi_token.dart';
import 'servers.dart';

class AccountRepository implements Account {
  AccountRepository(
    this.api,
    this.servers,
    this.credentials, {
    required this.store,
    required this.configuration,
  });
  final ApiClient api;
  final BangumiServers servers;
  final Credentials credentials;
  final AppStore store;
  final ServiceConfiguration configuration;

  static Future<void> _launch(Uri uri) async {
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      throw StateError('无法打开登录网页');
    }
  }

  Json? _bundle;
  Json? _profile;
  Json? get session => _bundle == null ? _profile : object(_bundle!['user']);
  @override
  AccountProfile? get profile =>
      session == null ? null : AccountProfile.fromJson(session!);
  @override
  bool get needsAuthorization => _restoreNeedsAuthorization;
  @override
  String get userId => '${session?['userId'] ?? 'local'}';
  HttpServer? _callback;
  Completer<String>? _authorization;
  Future<String>? _refresh;
  Future<void> _credentialWrites = Future.value();
  int _signInGeneration = 0;
  bool _closed = false;
  bool _restoreNeedsAuthorization = false;

  /// The keychain was asked this session and access was refused: requests
  /// stop asking until the user acts.
  bool _unlockDeclined = false;
  bool _expired = false;

  /// The login Bangumi refused to renew while it still worked: it is used
  /// until it expires, and not renewed ahead of that again.
  Json? _unrenewable;

  /// The renewed login lives only in memory: saving it failed, and the
  /// keychain still holds the refresh token Bangumi has retired.
  bool _unsaved = false;
  Future<void>? _unlocking;
  final _changes = StreamController<void>.broadcast();
  @override
  bool get sessionExpired => _expired;
  @override
  bool get credentialsUnsaved => _unsaved;
  @override
  Stream<void> get changes => _changes.stream;
  void _notify() {
    if (!_changes.isClosed) _changes.add(null);
  }

  Future<void> initialize() async {
    _profile = await store.get('account', 'profile');
    try {
      final saved = await credentials.read('account', allowInteraction: false);
      if (saved != null) {
        _bundle = object(jsonDecode(saved));
        await _rememberProfile();
      } else if (_profile != null) {
        _profile = null;
        await store.remove('account', 'profile');
      }
    } on CredentialInteractionRequired {
      _restoreNeedsAuthorization = true;
    }
  }

  Future<void> _rememberProfile() async {
    final user = object(_bundle!['user']);
    // Only public identity belongs in SQLite; tokens stay in native storage.
    final next = {
      for (final key in ['userId', 'username', 'nickname', 'avatarUrl'])
        if (user.containsKey(key)) key: user[key],
    };
    final previous = _profile;
    _profile = next;
    if (previous != null &&
        previous.length == next.length &&
        next.entries.every((e) => previous[e.key] == e.value)) {
      return;
    }
    await store.put('account', 'profile', next);
  }

  Json _oauthConfiguration() {
    if (!configuration.hasBangumi) {
      throw StateError('此版本尚未启用 Bangumi 登录，请使用已配置的应用版本。');
    }
    final uri = Uri.parse(configuration.bangumiRedirectUri.trim());
    if (uri.scheme != 'http' ||
        uri.host != '127.0.0.1' ||
        !uri.hasPort ||
        uri.port <= 0 ||
        uri.port > 65535) {
      throw const FormatException('回调地址需为 http://127.0.0.1:端口/路径');
    }
    return {
      'clientId': configuration.bangumiClientId.trim(),
      'redirectUri': uri.toString(),
    };
  }

  @override
  Future<Json> signIn() async {
    final generation = ++_signInGeneration;
    void checkCurrent() {
      if (_closed || generation != _signInGeneration) {
        throw const RequestCancelled();
      }
    }

    await _cancelPendingSignIn();
    if (_restoreNeedsAuthorization) await unlock();
    checkCurrent();
    if (_bundle != null && !_expired) return session!;
    final config = _oauthConfiguration();
    final redirect = Uri.parse('${config['redirectUri']}');
    final state = newId();
    final server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      redirect.port,
    );
    if (_closed || generation != _signInGeneration) {
      await server.close(force: true);
      throw const RequestCancelled();
    }
    final authorization = Completer<String>();
    _authorization = authorization;
    _callback = server;
    server.listen(
      (request) =>
          unawaited(_answerCallback(request, redirect, state, authorization)),
    );
    try {
      // Attach the timeout before opening the browser so cancellation is observed.
      final codeFuture = authorization.future.timeout(
        const Duration(minutes: 5),
      );
      unawaited(
        _launch(
          Uri.https('bgm.tv', '/oauth/authorize', {
            'client_id': '${config['clientId']}',
            'response_type': 'code',
            'redirect_uri': redirect.toString(),
            'state': state,
          }),
        ).catchError((Object e) {
          if (!authorization.isCompleted) authorization.completeError(e);
        }),
      );
      final bundle = await _signedInBundle(
        config,
        await codeFuture,
        state,
        authorization,
      );
      await _saveBundle(
        bundle,
        () =>
            !_closed &&
            generation == _signInGeneration &&
            _authorization == authorization,
      );
      return session!;
    } finally {
      await server.close(force: true);
      if (_authorization == authorization) {
        _authorization = null;
        _callback = null;
      }
    }
  }

  static Future<void> _answerCallback(
    HttpRequest request,
    Uri redirect,
    String state,
    Completer<String> authorization,
  ) async {
    if (request.uri.path != redirect.path ||
        request.uri.queryParameters['state'] != state) {
      request.response.statusCode = 400;
    } else if (request.uri.queryParameters['code'] case final String code) {
      if (!authorization.isCompleted) authorization.complete(code);
      request.response.headers.contentType = ContentType.html;
      request.response.write('<meta charset="utf-8">登录完成，可以返回 MelonBanG。');
    } else {
      if (!authorization.isCompleted) {
        authorization.completeError(StateError('登录未授权'));
      }
      request.response.headers.contentType = ContentType.html;
      request.response.write(
        '<meta charset="utf-8">没有完成授权，可以返回 MelonBanG 重新登录。',
      );
    }
    // The browser may have gone already; the sign-in does not depend on it.
    await request.response.close().catchError((Object _) {
      // Ignore broken client sockets on callback response close.
      return;
    }, test: (error) => error is IOException);
  }

  /// The tokens and profile [code] signs in as, while [authorization] is
  /// still the sign-in in progress.
  Future<Json> _signedInBundle(
    Json config,
    String code,
    String state,
    Completer<String> authorization,
  ) async {
    final token = await _token(config, {
      'grant_type': 'authorization_code',
      'code': code,
      'state': state,
    });
    if (_closed || _authorization != authorization) {
      throw const RequestCancelled();
    }
    Future<Json> me(BangumiCall call, String path) => call.send(
      path,
      (uri, cancel) async => object(
        await api.json(
          uri,
          headers: {'Authorization': 'Bearer ${token['access_token']}'},
          cancel: cancel,
        ),
      ),
    );
    final user = await servers.read(
      api: (call) => me(call, '/v0/me'),
      next: (call) => me(call, '/p1/me'),
    );
    if (_closed || _authorization != authorization) {
      throw const RequestCancelled();
    }
    return <String, dynamic>{
      ...token,
      'user': {
        'userId': '${user['id']}',
        'username': user['username'],
        'nickname': user['nickname'],
        'avatarUrl': object(user['avatar'])['medium'],
      },
    };
  }

  Future<Json> _token(Json config, Map<String, String> grant) async {
    final token = await requestBangumiToken(api, {
      ...grant,
      'client_id': '${config['clientId']}',
      'redirect_uri': '${config['redirectUri']}',
    });
    if (token['access_token'] is! String) {
      throw StateError('Bangumi 没有返回登录信息，请重试');
    }
    return {
      ...token,
      'expiresAt':
          DateTime.now().millisecondsSinceEpoch +
          number(token['expires_in']).toInt() * 1000,
    };
  }

  @override
  Future<void> unlock() {
    if (!_restoreNeedsAuthorization) return Future.value();
    return _unlocking ??= _unlock().whenComplete(() => _unlocking = null);
  }

  /// Reads the saved credentials, letting the keychain ask for access.
  Future<void> _unlock() async {
    final generation = _signInGeneration;
    final String? saved;
    try {
      saved = await credentials.read('account');
    } on Object catch (error, stackTrace) {
      appLog.ignored('读取 Bangumi 登录信息', error, stackTrace);
      _unlockDeclined = true;
      Error.throwWithStackTrace(
        StateError('没有获得钥匙串授权，无法同步到 Bangumi'),
        stackTrace,
      );
    }
    if (_closed || generation != _signInGeneration) {
      throw const RequestCancelled();
    }
    _restoreNeedsAuthorization = _unlockDeclined = false;
    if (saved != null) {
      _bundle = object(jsonDecode(saved));
      await _rememberProfile();
    } else if (_bundle == null) {
      _profile = null;
      await store.remove('account', 'profile');
    }
  }

  Future<String> accessToken() async {
    if (!_closed && _bundle == null && needsAuthorization) {
      if (_unlockDeclined) throw const CredentialInteractionRequired();
      await unlock();
    }
    if (_closed || _bundle == null) throw StateError('请先登录 Bangumi');
    if (_expired) throw StateError('Bangumi 登录已过期，请重新登录');
    if (_usable(_bundle!)) {
      // Bangumi does not publish how long a refresh token lasts. Renewing a
      // day-old login keeps it as fresh as the last use, instead of the last
      // expiry, so a fortnight away does not end it.
      final lifetime = number(_bundle!['expires_in']) * 1000;
      if (_refresh == null &&
          !identical(_unrenewable, _bundle) &&
          _remaining(_bundle!) < lifetime - Duration.millisecondsPerDay) {
        _startRenew().ignore();
      }
      return '${_bundle!['access_token']}';
    }
    return await (_refresh ?? _startRenew());
  }

  /// How long the access token of [bundle] still works, in milliseconds.
  static double _remaining(Json bundle) =>
      number(bundle['expiresAt']) - DateTime.now().millisecondsSinceEpoch;
  static bool _usable(Json bundle) => _remaining(bundle) > 60000;

  Future<String> _startRenew() {
    late final Future<String> refreshing;
    refreshing = _renew().whenComplete(() {
      if (identical(_refresh, refreshing)) _refresh = null;
    });
    return _refresh = refreshing;
  }

  Future<void> _saveBundle(Json bundle, bool Function() valid) {
    final writing = _credentialWrites.then((_) async {
      if (!valid()) throw StateError('账号已经切换');
      try {
        await credentials.write('account', jsonEncode(bundle));
      } catch (error, stack) {
        appLog.failed('保存 Bangumi 登录信息', error, stack);
        if (valid() && identical(_bundle, bundle)) {
          _unsaved = true;
          _notify();
        }
        rethrow;
      }
      if (!valid()) throw StateError('账号已经切换');
      _bundle = bundle;
      _expired = _unsaved = false;
      await _rememberProfile();
      _notify();
    });
    _credentialWrites = writing.catchError((Object _) {
      // Errors are surfaced to the caller awaiting [writing].
      return;
    });
    return writing;
  }

  /// Saves the renewed login again after the keychain refused it, letting the
  /// keychain ask for access.
  @override
  Future<void> saveCredentials() async {
    final bundle = _bundle;
    if (!_unsaved || bundle == null) return;
    try {
      await _saveBundle(bundle, () => !_closed && identical(_bundle, bundle));
    } on Object catch (_, stackTrace) {
      Error.throwWithStackTrace(StateError('登录信息没能保存到钥匙串'), stackTrace);
    }
  }

  /// Exchanges the refresh token. While the access token still works, a
  /// failure ends nothing: the renewal on its expiry reports.
  Future<String> _renew() async {
    final old = _bundle!;
    final config = _oauthConfiguration();
    if (_closed || !identical(_bundle, old)) throw StateError('账号已经切换');
    final Json token;
    try {
      token = await _token(config, {
        'grant_type': 'refresh_token',
        'refresh_token': '${old['refresh_token']}',
      });
    } on ApiException catch (e, stackTrace) {
      // invalid_grant: the refresh token expired or was already used, and only
      // a new sign-in recovers. Other refusals, such as a misconfigured
      // client, are not the user's login.
      // The token may have expired, or been turned down, since this began.
      if (e.code != 'invalid_grant') rethrow;
      if (_usable(old)) {
        _unrenewable = old;
        rethrow;
      }
      if (identical(_bundle, old)) {
        _expired = true;
        _notify();
      }
      Error.throwWithStackTrace(StateError('Bangumi 登录已过期，请重新登录'), stackTrace);
    }
    if (_closed || !identical(_bundle, old)) throw StateError('账号已经切换');
    final bundle = <String, dynamic>{...old, ...token, 'user': old['user']};
    // Bangumi has retired the old refresh token: keep the new one for this
    // session even when the keychain refuses it.
    _bundle = bundle;
    try {
      await _saveBundle(bundle, () => !_closed && identical(_bundle, bundle));
    } on Object catch (_) {
      // A refused write shows as [credentialsUnsaved].
    }
    return '${token['access_token']}';
  }

  /// An authorized request to one of Bangumi's servers; throws once the
  /// account changes. The rest is as [ApiClient.json] has it.
  Future<dynamic> request(
    Uri uri, {
    String method = 'GET',
    Json? body,
    Repeat? repeat,
    RequestCancellation? cancel,
  }) async {
    final user = userId;
    final generation = _signInGeneration;
    var token = await accessToken();
    for (var attempt = 0; ; attempt++) {
      if (_closed || user != userId || generation != _signInGeneration) {
        throw StateError('账号已经切换');
      }
      try {
        final result = await api.json(
          uri,
          method: method,
          body: body,
          repeat: repeat,
          headers: {'Authorization': 'Bearer $token'},
          cancel: cancel,
        );
        if (_closed || user != userId || generation != _signInGeneration) {
          throw StateError('账号已经切换');
        }
        return result;
      } on ApiException catch (e) {
        if (e.status != 401 ||
            attempt != 0 ||
            _closed ||
            user != userId ||
            generation != _signInGeneration) {
          rethrow;
        }
        // A concurrent request may already have replaced the rejected token.
        if (_bundle?['access_token'] == token) _bundle!['expiresAt'] = 0;
        token = await accessToken();
      }
    }
  }

  @override
  Future<void> cancelSignIn() async {
    _signInGeneration++;
    await _cancelPendingSignIn();
  }

  Future<void> _cancelPendingSignIn() async {
    final pending = _authorization;
    final callback = _callback;
    _authorization = null;
    _callback = null;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(const RequestCancelled());
    }
    await callback?.close(force: true);
  }

  @override
  Future<void> signOut() async {
    await cancelSignIn();
    _bundle = null;
    _profile = null;
    _refresh = null;
    _restoreNeedsAuthorization = _unlockDeclined = _expired = _unsaved = false;
    // Settings sync follows the account by these events: without one here,
    // signing in again to the same account would look like no change.
    _notify();
    final deleting = _credentialWrites.then((_) async {
      await credentials.write('account', null);
      await store.remove('account', 'profile');
    });
    _credentialWrites = deleting.catchError((Object _) {
      // Errors are surfaced to the caller awaiting [deleting].
      return;
    });
    await deleting;
  }

  Future<void> close() async {
    _closed = true;
    await cancelSignIn();
    await _credentialWrites;
    await _changes.close();
  }
}
