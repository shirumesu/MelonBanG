import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../../core/app_log.dart';
import '../../core/credentials.dart';
import '../../core/hex.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../core/retry.dart';

class PikPakException implements HttpFailure, Exception {
  const PikPakException(
    this.message, {
    this.code = 0,
    this.status = 0,
    this.reason = '',
  });
  final String message;
  final int code;
  @override
  final int status;

  /// The server's `error` identifier, such as `captcha_invalid`.
  final String reason;

  /// What was asked for is not, or no longer, in the drive.
  bool get notFound => status == 404 || reason.contains('not_found');
  @override
  String toString() => message;
}

class PikPakCaptchaRequired extends PikPakException {
  const PikPakCaptchaRequired(this.url) : super('PikPak 需要网页验证，请完成验证后重试');
  final Uri url;
}

/// PikPak does not hold the content of [name].
class PikPakContentMissing extends PikPakException {
  const PikPakContentMissing(this.name) : super('PikPak 没有收录 $name');
  final String name;
}

/// A leaf file of a torrent in PikPak's content index. A null [gcid] means
/// PikPak has never stored it.
class PikPakIndexedFile {
  const PikPakIndexedFile(this.path, this.size, this.gcid);
  final String path;
  final int size;
  final String? gcid;
  String get name => path.split('/').last;
}

/// A file in the drive, with its path below the folder it was listed from.
class PikPakDriveFile {
  const PikPakDriveFile(this.id, this.path, this.size);
  final String id;
  final String path;
  final int size;
  String get name => path.split('/').last;
}

/// Native PikPak protocol; account credentials and tokens stay in secure storage.
class PikPakClient {
  PikPakClient(this.credentials);

  final Credentials credentials;
  final _http = RoutedClient(idleTimeout: const Duration(minutes: 5));
  static final _containsCjk = RegExp('[一-鿿]');
  static const _auth = 'user.mypikpak.com';
  static const _drive = 'api-drive.mypikpak.com';
  // Public web-client protocol identifiers, also used by rclone's PikPak backend:
  // https://github.com/rclone/rclone/tree/master/backend/pikpak
  static const _clientId = 'YUMx5nI8ZU8Ap8pm';
  static const _clientVersion = '2.0.0';
  static const _captchaSalts = [
    'C9qPpZLN8ucRTaTiUMWYS9cQvWOE',
    '+r6CQVxjzJV6LCV',
    'F',
    'pFJRC',
    '9WXYIDGrwTCz2OiVlgZa90qpECPD6olt',
    '/750aCr4lm/Sly/c',
    'RB+DT/gZCrbV',
    '',
    'CyLsf7hdkIRxRm215hl',
    '7xHvLi2tOYP0Y92b',
    'ZGTXXxu8E/MIWaEDB+Sm/',
    '1UI3',
    'E7fP5Pfijd+7K+t6Tg/NhuLq0eEUVChpJSkrKxpO',
    'ihtqpG6FMt65+Xk+tWUH2',
    'NhXXU9rg4XXdzo7u5o',
  ];

  Json? _tokens;
  Future<String>? _scratch;
  String _deviceId = _newDeviceId();
  String _captchaToken = '';
  DateTime _captchaExpiry = DateTime.fromMillisecondsSinceEpoch(0);
  String? _captchaAccount;
  Uri? _challenge;
  Future<void>? _refreshing;

  /// The captcha token being read, and whose it is: signing in reads its own
  /// by the username, and one read before the account changed fails.
  ({int generation, String? username, Future<String> token})?
  _captchaRefreshing;
  Future<void> _writes = Future.value();
  final _requests = <Completer<void>>{};
  int _generation = 0;
  bool _closed = false;
  bool _needsAuthorization = false;

  bool get isSignedIn => _tokens != null;
  bool get needsAuthorization => _needsAuthorization;
  Uri? get verificationUrl => _challenge;
  String? get account => _tokens?['account'] as String?;
  String? get userId => _tokens?['sub'] as String?;

  static String _newDeviceId() {
    final random = Random.secure();
    return hexEncode(List.generate(16, (_) => random.nextInt(256)));
  }

  Future<void> initialize() async {
    try {
      await _restore(allowInteraction: false);
    } on CredentialInteractionRequired {
      _needsAuthorization = true;
    }
  }

  Future<void> unlock() => _restore(allowInteraction: true);

  Future<void> _restore({required bool allowInteraction}) async {
    final generation = _generation;
    final value = await credentials.read(
      'pikpak',
      allowInteraction: allowInteraction,
    );
    _checkGeneration(generation);
    if (value != null) {
      final saved = object(jsonDecode(value));
      if ('${saved['refresh_token'] ?? ''}'.isNotEmpty &&
          '${saved['sub'] ?? ''}'.isNotEmpty) {
        _tokens = saved;
        _scratch = null;
        _deviceId = '${saved['device_id'] ?? _deviceId}';
      }
    }
    _needsAuthorization = false;
  }

  Future<void> signIn(String username, String password) async {
    final trimmedUsername = username.trim();
    if (trimmedUsername.isEmpty || password.isEmpty) {
      throw const PikPakException('请输入 PikPak 账号和密码');
    }
    final generation = ++_generation;
    if (_captchaAccount != trimmedUsername) {
      _clearCaptcha();
      _captchaAccount = trimmedUsername;
    }
    const action = 'POST:/v1/auth/signin';
    Future<Json> signIn({bool force = false}) async {
      final captcha = await _captcha(
        action,
        username: trimmedUsername,
        force: force,
      );
      _checkGeneration(generation);
      return await _send(
        'POST',
        Uri.https(_auth, '/v1/auth/signin'),
        body: {
          'username': trimmedUsername,
          'password': password,
          'client_id': _clientId,
        },
        captcha: captcha,
      );
    }

    Json response;
    try {
      response = await signIn();
    } on PikPakException catch (error) {
      if (!_isCaptchaError(error)) rethrow;
      response = await signIn(force: true);
    }
    await _saveTokens(response, trimmedUsername, generation);
    _scratch = null;
    _needsAuthorization = false;
    _clearCaptcha();
  }

  Future<void> signOut() async {
    ++_generation;
    _tokens = null;
    _scratch = null;
    _needsAuthorization = false;
    _clearCaptcha();
    await _write(null);
  }

  Future<void> _write(Json? value) {
    final next = _writes
        .catchError((Object _) {
          return;
        })
        .then(
          (_) => credentials.write(
            'pikpak',
            value == null ? null : jsonEncode(value),
          ),
        );
    _writes = next;
    return next;
  }

  Future<void> _saveTokens(Json response, String name, int generation) async {
    _checkGeneration(generation);
    if ('${response['access_token'] ?? ''}'.isEmpty ||
        '${response['refresh_token'] ?? ''}'.isEmpty ||
        '${response['sub'] ?? ''}'.isEmpty) {
      throw const PikPakException('PikPak 没有返回登录信息，请重试');
    }
    final tokens = <String, dynamic>{
      'account': name,
      'device_id': _deviceId,
      'sub': response['sub'],
      'access_token': response['access_token'],
      'refresh_token': response['refresh_token'],
      'expires_at':
          DateTime.now().millisecondsSinceEpoch +
          (pikPakInt(response['expires_in'], fallback: 7200) - 60) * 1000,
    };
    await _write(tokens);
    _checkGeneration(generation);
    _tokens = tokens;
  }

  Future<void> _refresh({bool force = false}) async {
    if (_tokens == null) throw const PikPakException('请先在数据源页面登录 PikPak');
    if (!force &&
        pikPakInt(_tokens!['expires_at']) >
            DateTime.now().millisecondsSinceEpoch) {
      return;
    }
    final current = _refreshing;
    if (current != null) return await current;
    final generation = _generation;
    final name = account!;
    final refreshToken = _tokens!['refresh_token'];
    final operation = () async {
      final Json response;
      try {
        response = await _send(
          'POST',
          Uri.https(_auth, '/v1/auth/token'),
          body: {
            'client_id': _clientId,
            'grant_type': 'refresh_token',
            'refresh_token': refreshToken,
          },
        );
      } on PikPakException catch (error) {
        // A rejected refresh token never works again. Signing out shows it,
        // and pauses tasks until sign-in, instead of failing every request
        // while the account still looks signed in.
        if ((error.reason == 'invalid_grant' || error.code == 4126) &&
            generation == _generation) {
          ++_generation;
          _tokens = null;
          _scratch = null;
          // Left in the keychain, it is rejected again next launch.
          await _write(null).catchError(
            (Object error) => appLog.ignored('清除 PikPak 登录信息', error),
          );
        }
        rethrow;
      }
      await _saveTokens(response, name, generation);
    }();
    _refreshing = operation;
    try {
      await operation;
    } finally {
      if (identical(_refreshing, operation)) _refreshing = null;
    }
  }

  void _clearCaptcha() {
    _captchaToken = '';
    _captchaExpiry = DateTime.fromMillisecondsSinceEpoch(0);
    _challenge = null;
  }

  Future<String> _captcha(
    String action, {
    String? username,
    bool force = false,
  }) async {
    // The verification page completes this token on the server. Reuse it once
    // when the user retries; an API rejection requests a new challenge.
    if (!force && _challenge != null && _captchaToken.isNotEmpty) {
      _challenge = null;
      return _captchaToken;
    }
    if (!force &&
        _captchaToken.isNotEmpty &&
        DateTime.now().isBefore(_captchaExpiry)) {
      return _captchaToken;
    }
    if (_captchaRefreshing case final current?
        when current.generation == _generation &&
            current.username == username) {
      return await current.token;
    }
    final operation = _initCaptcha(action, username);
    _captchaRefreshing = (
      generation: _generation,
      username: username,
      token: operation,
    );
    try {
      return await operation;
    } finally {
      if (identical(_captchaRefreshing?.token, operation)) {
        _captchaRefreshing = null;
      }
    }
  }

  Future<String> _initCaptcha(String action, String? username) async {
    final generation = _generation;
    final timestamp = '${DateTime.now().millisecondsSinceEpoch}';
    var sign = '$_clientId${_clientVersion}mypikpak.com$_deviceId$timestamp';
    for (final salt in _captchaSalts) {
      sign = md5.convert(utf8.encode('$sign$salt')).toString();
    }
    final response = await _send(
      'POST',
      Uri.https(_auth, '/v1/shield/captcha/init'),
      idempotent: true,
      body: {
        'client_id': _clientId,
        'device_id': _deviceId,
        'action': action,
        'captcha_token': _captchaToken,
        'meta': username != null
            ? {'username': username}
            : {
                'captcha_sign': '1.$sign',
                'timestamp': timestamp,
                'client_version': _clientVersion,
                'package_name': 'mypikpak.com',
                'user_id': userId ?? '',
              },
      },
    );
    _checkGeneration(generation);
    _captchaToken = '${response['captcha_token'] ?? ''}';
    _captchaExpiry = DateTime.now().add(
      Duration(seconds: pikPakInt(response['expires_in'])),
    );
    final url = Uri.tryParse('${response['url'] ?? ''}');
    if (url != null && url.scheme == 'https' && url.host.isNotEmpty) {
      _challenge = url;
      throw PikPakCaptchaRequired(url);
    }
    if (_captchaToken.isEmpty) {
      throw const PikPakException('没能通过 PikPak 的安全验证，请重试');
    }
    return _captchaToken;
  }

  Future<Json> _request(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
  }) async {
    final generation = _generation;
    await _refresh();
    var captchaRetried = false;
    var tokenRetried = false;
    while (true) {
      _checkGeneration(generation);
      final token = '${_tokens?['access_token'] ?? ''}';
      final captcha = await _captcha('$method:$path');
      _checkGeneration(generation);
      try {
        final result = await _send(
          method,
          Uri.https(_drive, path, query),
          body: body,
          token: token,
          captcha: captcha,
        );
        _checkGeneration(generation);
        return result;
      } on PikPakException catch (error) {
        if (!tokenRetried && (error.status == 401 || error.code == 16)) {
          tokenRetried = true;
          if (_tokens?['access_token'] == token) await _refresh(force: true);
        } else if (!captchaRetried && _isCaptchaError(error)) {
          captchaRetried = true;
          if (_captchaToken == captcha) {
            await _captcha('$method:$path', force: true);
          }
        } else {
          rethrow;
        }
      }
    }
  }

  /// The torrent's files as PikPak's content index knows them, without an
  /// offline task; null when PikPak has never seen the torrent. A torrent
  /// with one root folder lists paths inside it.
  Future<List<PikPakIndexedFile>?> resolveMagnet(String magnet) async {
    final response = await _request(
      'POST',
      '/drive/v1/resource/list',
      body: {'urls': magnet, 'page_size': 500, 'thumbnail_type': 'FROM_HASH'},
    );
    final top = objects(object(response['list'])['resources']);
    final files = <PikPakIndexedFile>[];
    void collect(List<Json> entries, String prefix) {
      for (final entry in entries) {
        final name = '${entry['name'] ?? ''}';
        if (name.isEmpty) continue;
        final path = prefix.isEmpty ? name : '$prefix/$name';
        if (entry['is_dir'] == true) {
          collect(objects(object(entry['dir'])['resources']), path);
        } else {
          final hash = '${object(entry['meta'])['hash'] ?? ''}';
          files.add(
            PikPakIndexedFile(
              path,
              int.tryParse('${entry['file_size']}') ?? 0,
              hash.isEmpty ? null : hash.toUpperCase(),
            ),
          );
        }
      }
    }

    if (top.length == 1 && top.single['is_dir'] == true) {
      collect(objects(object(top.single['dir'])['resources']), '');
    } else {
      collect(top, '');
    }
    // An unknown torrent answers one placeholder entry without a hash.
    return files.any((file) => file.gcid != null) ? files : null;
  }

  /// Free drive space in bytes; null when the account has no limit.
  Future<int?> freeSpace() async {
    final quota = object((await _request('GET', '/drive/v1/about'))['quota']);
    final limit = int.tryParse('${quota['limit']}') ?? 0;
    if (limit <= 0) return null;
    return limit - (int.tryParse('${quota['usage']}') ?? 0);
  }

  /// A signed download link for content PikPak already stores, without
  /// keeping a drive file: the file is created from its hash in a scratch
  /// folder and deleted once its link is read. The link outlives the file.
  /// Each lease is charged against the account's upload allowance.
  Future<String> lease(PikPakIndexedFile file) async {
    Future<Json> create(Future<String> folder) async => object(
      (await _request(
        'POST',
        '/drive/v1/files',
        body: {
          'kind': 'drive#file',
          'name': file.name,
          'size': '${file.size}',
          'hash': file.gcid,
          'upload_type': 'UPLOAD_TYPE_RESUMABLE',
          'parent_id': await folder,
          'body': {'duration': '', 'width': '', 'height': ''},
          'objProvider': {'provider': 'UPLOAD_TYPE_UNKNOWN'},
        },
      ))['file'],
    );
    Json created;
    final folder = _folder();
    try {
      created = await create(folder);
    } on PikPakException catch (error) {
      // The folder was deleted elsewhere; resolving it again recreates it,
      // unless another lease already has.
      if (!error.notFound) rethrow;
      if (identical(_scratch, folder)) _scratch = null;
      created = await create(_folder());
    }
    final id = '${created['id']}';
    try {
      // Anything but complete waits for bytes a hash-only create never sends.
      if (created['phase'] != 'PHASE_TYPE_COMPLETE') {
        throw PikPakContentMissing(file.name);
      }
      return await link(id);
    } finally {
      // A delete that does not land is swept with the scratch folder later.
      _delete([id]).ignore();
    }
  }

  /// A signed download link for the drive file [id].
  Future<String> link(String id) async {
    final detail = await _request(
      'GET',
      '/drive/v1/files/${Uri.encodeComponent(id)}',
      query: {'usage': 'FETCH'},
    );
    final original = object(
      object(detail['links'])['application/octet-stream'],
    )['url'];
    return _required(
      original ?? detail['web_content_link'],
      'PikPak 没有给出下载链接，请稍后重试',
    );
  }

  /// [value], text the server's answer has to hold; it fails with [missing]
  /// when it does not.
  static String _required(Object? value, String missing) => switch (value) {
    final String text when text.isNotEmpty => text,
    _ => throw PikPakException(missing),
  };

  /// Has PikPak's servers download [magnet] into the drive; returns the
  /// offline task's id. A single-file download is named after the magnet's
  /// display name, or after the link itself when it has none.
  Future<String> offline(String magnet) async {
    final result = await _request(
      'POST',
      '/drive/v1/files',
      body: {
        'kind': 'drive#file',
        'upload_type': 'UPLOAD_TYPE_URL',
        'folder_type': 'DOWNLOAD',
        'url': {'url': magnet},
      },
    );
    return _required(object(result['task'])['id'], 'PikPak 没有接受这个云端下载，请稍后重试');
  }

  Future<Json> offlineTask(String id) =>
      _request('GET', '/drive/v1/tasks/${Uri.encodeComponent(id)}');

  /// Deletes an offline task and permanently deletes what it downloaded;
  /// the task's own file deletion only moves them to the trash, which still
  /// counts against the drive quota.
  Future<void> deleteOffline(String id) async {
    final file = '${(await offlineTask(id))['file_id'] ?? ''}';
    await _request(
      'DELETE',
      '/drive/v1/tasks',
      query: {'task_ids': id, 'delete_files': 'false'},
    );
    if (file.isNotEmpty) await _delete([file]);
  }

  /// The leaf files below drive file [rootId], or the file itself.
  Future<List<PikPakDriveFile>> files(String rootId) async {
    final root = await _request(
      'GET',
      '/drive/v1/files/${Uri.encodeComponent(rootId)}',
    );
    PikPakDriveFile leaf(Json entry, String path) => PikPakDriveFile(
      '${entry['id']}',
      path,
      int.tryParse('${entry['size']}') ?? 0,
    );
    if (root['kind'] != 'drive#folder') return [leaf(root, '${root['name']}')];
    final result = <PikPakDriveFile>[];
    Future<void> visit(String id, String prefix) async {
      var page = '';
      do {
        final response = await _request(
          'GET',
          '/drive/v1/files',
          query: {
            'parent_id': id,
            'limit': '500',
            'page_token': page,
            'filters': jsonEncode({
              'trashed': {'eq': false},
            }),
          },
        );
        for (final entry in objects(response['files'])) {
          final path = '$prefix${entry['name']}';
          if (entry['kind'] == 'drive#folder') {
            await visit('${entry['id']}', '$path/');
          } else {
            result.add(leaf(entry, path));
          }
        }
        page = '${response['next_page_token'] ?? ''}';
      } while (page.isNotEmpty);
    }

    await visit(rootId, '');
    return result;
  }

  static const _scratchName = 'MelonBanG-Temp';

  Future<String> _folder() {
    if (_scratch case final known?) return known;
    late final Future<String> folder;
    folder = _scratchFolder().onError<Object>((error, stack) {
      // Another account's may have taken its place.
      if (identical(_scratch, folder)) _scratch = null;
      Error.throwWithStackTrace(error, stack);
    });
    return _scratch = folder;
  }

  /// The scratch folder for leases, emptied of objects an earlier run left
  /// behind when it stopped between a lease's create and delete.
  Future<String> _scratchFolder() async {
    final root = await _request(
      'GET',
      '/drive/v1/files',
      query: {
        'parent_id': '',
        'limit': '500',
        'filters': jsonEncode({
          'kind': {'eq': 'drive#folder'},
          'trashed': {'eq': false},
        }),
      },
    );
    final existing = objects(root['files'])
        .where((entry) => entry['name'] == _scratchName)
        .firstOrNull;
    if (existing == null) {
      final created = await _request(
        'POST',
        '/drive/v1/files',
        body: {'kind': 'drive#folder', 'name': _scratchName},
      );
      return _required(
        object(created['file'])['id'],
        'PikPak 没能建好中转用的文件夹，请稍后重试',
      );
    }
    final id = '${existing['id']}';
    final left = await _request(
      'GET',
      '/drive/v1/files',
      query: {'parent_id': id, 'limit': '500'},
    );
    await _delete([
      for (final entry in objects(left['files'])) '${entry['id']}',
    ]);
    return id;
  }

  Future<void> _delete(List<String> ids) async {
    if (ids.isEmpty) return;
    await _request('POST', '/drive/v1/files:batchDelete', body: {'ids': ids});
  }

  // Code 9 also reports a file in the recycle bin; captcha rejections name
  // themselves.
  static bool _isCaptchaError(PikPakException error) =>
      (error.code == 9 && error.reason.startsWith('captcha')) ||
      error.code == 4002;

  /// Sends a request, and once more when the network failed it; a POST not
  /// [idempotent] only when it never left, as it may add a file or use up a
  /// refresh token.
  Future<Json> _send(
    String method,
    Uri uri, {
    Json? body,
    String? token,
    String? captcha,
    bool idempotent = false,
  }) => retryOnce(
    uri,
    _http,
    (client) => _sendBy(
      client,
      method,
      uri,
      body: body,
      token: token,
      captcha: captcha,
    ),
    repeat: method == 'POST' && !idempotent ? Repeat.never : Repeat.inTurn,
  );

  Future<Json> _sendBy(
    RoutedClient client,
    String method,
    Uri uri, {
    required Json? body,
    required String? token,
    required String? captcha,
  }) async {
    if (_closed) throw const PikPakException('PikPak 服务已关闭');
    final abort = Completer<void>();
    final request =
        http.AbortableRequest(method, uri, abortTrigger: abort.future)
          ..headers.addAll({
            'Content-Type': 'application/json',
            'Accept': 'application/json',
            'User-Agent': 'Mozilla/5.0 Melonbang/1.0',
            'Referer': 'https://mypikpak.com/',
            'X-Client-Id': _clientId,
            'X-Client-Version': _clientVersion,
            'X-Device-Id': _deviceId,
            if (token != null) 'Authorization': 'Bearer $token',
            'X-Captcha-Token': ?captcha,
          });
    if (body != null) request.body = jsonEncode(body);
    _requests.add(abort);
    http.Response response;
    try {
      response = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(
            const Duration(seconds: 30),
            onTimeout: () {
              if (!abort.isCompleted) abort.complete();
              throw TimeoutException('PikPak 连接超时');
            },
          );
    } finally {
      _requests.remove(abort);
    }
    Json result;
    try {
      result = object(await decodeJsonBytes(response.bodyBytes));
    } on FormatException catch (_, stackTrace) {
      Error.throwWithStackTrace(
        PikPakException('PikPak 返回的数据无法识别', status: response.statusCode),
        stackTrace,
      );
    }
    final code = pikPakInt(result['error_code']);
    if (response.statusCode >= 400 || code != 0 || result['error'] != null) {
      // The server's own wording is shown only when it is Chinese.
      final described = '${result['error_description'] ?? ''}';
      final message = switch (result['error']) {
        'invalid_account_or_password' => '账号或密码不正确',
        'invalid_grant' => '登录已过期，请重新登录',
        _ when code == 4126 => '登录已过期，请重新登录',
        _ when _containsCjk.hasMatch(described) => described,
        _ when response.statusCode == 429 => '请求太频繁，请稍后再试',
        _ when response.statusCode >= 500 => '服务暂时不可用，请稍后再试',
        _ => '请求没有成功，请稍后再试',
      };
      throw PikPakException(
        'PikPak：$message',
        code: code,
        status: response.statusCode,
        reason: '${result['error'] ?? ''}',
      );
    }
    return result;
  }

  void _checkGeneration(int generation) {
    if (_closed || generation != _generation) {
      throw const PikPakException('PikPak 账号已更改，请重试');
    }
  }

  void close() {
    _closed = true;
    ++_generation;
    for (final abort in _requests) {
      if (!abort.isCompleted) abort.complete();
    }
    _http.close();
  }
}

/// A whole number from PikPak's JSON, which sends some as strings;
/// [fallback] when [value] is neither.
int pikPakInt(Object? value, {int fallback = 0}) =>
    value is num ? value.toInt() : int.tryParse('$value') ?? fallback;
