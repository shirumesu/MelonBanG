import 'dart:async';

import '../../core/app_log.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../domain/catalog.dart';
import '../../domain/community.dart';
import 'account.dart';
import 'servers.dart';

class BangumiPrivateClient implements SubjectCommunitySource {
  BangumiPrivateClient(this.account);
  final AccountRepository account;

  @override
  String get userId => account.userId;
  @override
  AccountProfile? get profile => account.profile;
  static const _fresh = Duration(minutes: 5);
  static const _maxCache = 64;
  static final _yearPattern = RegExp(r'\b(19|20)\d{2}\b');
  final _rows = <String, ({DateTime savedAt, List<Json> rows, int total})>{};
  final _episodeComments =
      <String, ({DateTime savedAt, List<TopicPost> posts})>{};
  final _topics = <String, ({DateTime savedAt, List<TopicPost> posts})>{};
  final _blogs = <String, ({DateTime savedAt, String content})>{};
  final _pageRequests = <String, Future<({List<Json> rows, int total})>>{};
  final _commentRequests = <String, Future<List<TopicPost>>>{};
  final _topicRequests = <String, Future<List<TopicPost>>>{};
  final _blogRequests = <String, Future<String>>{};

  /// Drops pages past [_fresh], which would only be requested again, so
  /// browsing many subjects does not keep every page read.
  void _evictStale() {
    final now = DateTime.now();
    _rows.removeWhere((_, page) => now.difference(page.savedAt) >= _fresh);
    _episodeComments.removeWhere(
      (_, page) => now.difference(page.savedAt) >= _fresh,
    );
    _topics.removeWhere((_, page) => now.difference(page.savedAt) >= _fresh);
    _blogs.removeWhere((_, page) => now.difference(page.savedAt) >= _fresh);
    while (_rows.length > _maxCache) {
      _rows.remove(_rows.keys.first);
    }
    while (_episodeComments.length > _maxCache) {
      _episodeComments.remove(_episodeComments.keys.first);
    }
    while (_topics.length > _maxCache) {
      _topics.remove(_topics.keys.first);
    }
    while (_blogs.length > _maxCache) {
      _blogs.remove(_blogs.keys.first);
    }
  }

  /// Asks next.bgm.tv, in [call] when api.bgm.tv can answer it too.
  Future<Object?> _request(String path, [BangumiCall? call]) async {
    Future<dynamic> send(Map<String, String> headers) => call == null
        ? account.api.json(
            Uri.parse('https://${BangumiServer.next.host}$path'),
            headers: headers,
          )
        : call.send(
            path,
            (uri, cancel) =>
                account.api.json(uri, headers: headers, cancel: cancel),
          );
    final user = account.userId;
    final headers = <String, String>{};
    if (account.session != null && !account.needsAuthorization) {
      try {
        headers['Authorization'] = 'Bearer ${await account.accessToken()}';
      } catch (error) {
        // The pages are public: a login that cannot be used reads as a guest.
        if (user != account.userId) rethrow;
        appLog.ignored('用登录身份读取社区内容', error);
      }
    }
    Object? result;
    try {
      result = await send(headers);
    } on ApiException catch (error) {
      if (headers.isEmpty || (error.status != 401 && error.status != 403)) {
        rethrow;
      }
      result = await send(const {});
    }
    if (user != account.userId) throw StateError('账号已经切换');
    return result;
  }

  @override
  Future<CommunityPage> page(
    int subjectId,
    String segment, {
    int offset = 0,
    bool refresh = false,
  }) async {
    final page = await _page(
      subjectId,
      segment,
      offset: offset,
      refresh: refresh,
    );
    return CommunityPage(
      entries: [for (final row in page.rows) _entry(row, segment)],
      total: page.total,
    );
  }

  static String _name(Json user) =>
      '${user['nickname'] ?? user['username'] ?? '未知用户'}';
  static String? _avatar(Json user) =>
      coverAddress(object(user['avatar'])['medium']);

  CommunityEntry _entry(Json row, String segment) {
    final entry = segment == 'reviews' ? object(row['entry']) : row;
    final user = object(row[segment == 'topics' ? 'creator' : 'user']);
    final comments = segment == 'comments';
    return CommunityEntry(
      id: number(entry['id']).toInt(),
      userId: '${user['id']}',
      author: _name(user),
      avatarUrl: _avatar(user),
      score: comments ? number(row['rate']).toInt() : 0,
      status: comments
          ? CollectionStatus.values
                .where((status) => status.remoteValue == number(row['type']))
                .firstOrNull
          : null,
      replies: number(row['replyCount']).toInt(),
      title: entry['title'] as String?,
      text: '${comments ? row['comment'] ?? '' : entry['summary'] ?? ''}',
      time: number(
        segment == 'topics'
            ? row['updatedAt']
            : entry['createdAt'] ?? entry['updatedAt'],
      ).toInt(),
    );
  }

  Future<({List<Json> rows, int total})> _page(
    int subjectId,
    String segment, {
    int offset = 0,
    bool refresh = false,
    BangumiCall? call,
  }) async {
    final prefix = '${account.userId}:$subjectId:$segment:';
    final key = '$prefix$offset';
    final cached = _rows[key];
    if (!refresh &&
        cached != null &&
        DateTime.now().difference(cached.savedAt) < _fresh) {
      return (rows: cached.rows, total: cached.total);
    }
    if (!refresh) {
      if (_pageRequests[key] case final pending?) return await pending;
    }
    final request = () async {
      final response = object(
        await _request(
          '/p1/subjects/$subjectId/$segment?limit=20&offset=$offset',
          call,
        ),
      );
      final data = objects(response['data']);
      final total = response['total'] is num
          ? number(response['total']).toInt()
          : offset + data.length;
      if (offset == 0) _rows.removeWhere((k, _) => k.startsWith(prefix));
      _rows[key] = (savedAt: DateTime.now(), rows: data, total: total);
      _evictStale();
      return (rows: data, total: total);
    }();
    _pageRequests[key] = request;
    try {
      return await request;
    } finally {
      if (identical(_pageRequests[key], request)) {
        unawaited(_pageRequests.remove(key));
      }
    }
  }

  @override
  Future<List<TopicPost>> topic(int topicId) async {
    final key = '${account.userId}:$topicId';
    final cached = _topics[key];
    if (cached != null && DateTime.now().difference(cached.savedAt) < _fresh) {
      return cached.posts;
    }
    return await _topicRequests.putIfAbsent(key, () async {
      try {
        final response = object(
          await _request('/p1/subjects/-/topics/$topicId'),
        );
        final posts = objects(response['replies']).map(_post).toList();
        _topics[key] = (savedAt: DateTime.now(), posts: posts);
        _evictStale();
        return posts;
      } finally {
        unawaited(_topicRequests.remove(key));
      }
    });
  }

  @override
  Future<String> blog(int entryId) async {
    final key = '${account.userId}:$entryId';
    final cached = _blogs[key];
    if (cached != null && DateTime.now().difference(cached.savedAt) < _fresh) {
      return cached.content;
    }
    return await _blogRequests.putIfAbsent(key, () async {
      try {
        final content =
            '${object(await _request('/p1/blogs/$entryId'))['content'] ?? ''}';
        _blogs[key] = (savedAt: DateTime.now(), content: content);
        _evictStale();
        return content;
      } finally {
        unawaited(_blogRequests.remove(key));
      }
    });
  }

  @override
  Future<List<TopicPost>> episodeComments(
    int episodeId, {
    bool refresh = false,
  }) async {
    final key = '${account.userId}:$episodeId';
    final cached = _episodeComments[key];
    if (!refresh &&
        cached != null &&
        DateTime.now().difference(cached.savedAt) < _fresh) {
      return cached.posts;
    }
    if (!refresh) {
      if (_commentRequests[key] case final pending?) return await pending;
    }
    final request = () async {
      final posts = [
        for (final row in objects(
          await _request('/p1/episodes/$episodeId/comments'),
        ))
          if (_commentShown(row)) _comment(row),
      ];
      _episodeComments[key] = (savedAt: DateTime.now(), posts: posts);
      _evictStale();
      return posts;
    }();
    _commentRequests[key] = request;
    try {
      return await request;
    } finally {
      if (identical(_commentRequests[key], request)) {
        unawaited(_commentRequests.remove(key));
      }
    }
  }

  /// Deleted comments stay only to hold their replies.
  bool _commentShown(Json row) =>
      '${row['content'] ?? ''}'.trim().isNotEmpty ||
      objects(row['replies']).any(_commentShown);

  TopicPost _comment(Json row) {
    final user = object(row['user']);
    return TopicPost(
      id: number(row['id']).toInt(),
      author: _name(user),
      avatarUrl: _avatar(user),
      time: number(row['createdAt']).toInt(),
      content: '${row['content'] ?? ''}',
      replies: [
        for (final reply in objects(row['replies']))
          if (_commentShown(reply)) _comment(reply),
      ],
    );
  }

  TopicPost _post(Json row) {
    final user = object(row['creator']);
    return TopicPost(
      id: number(row['id']).toInt(),
      author: _name(user),
      avatarUrl: _avatar(user),
      time: number(row['createdAt']).toInt(),
      content: '${row['content'] ?? ''}',
      replies: objects(row['replies']).map(_post).toList(),
    );
  }

  @override
  Future<List<Subject>> relations(int subjectId, {bool refresh = false}) async {
    Future<({List<Json> rows, int total})> page(BangumiCall call, int offset) =>
        _page(
          subjectId,
          'relations',
          offset: offset,
          refresh: refresh,
          call: call,
        );
    final values = await account.servers.read(
      // It tells the year and score of each as well.
      first: BangumiServer.next,
      next: (call) async {
        final first = await page(call, 0);
        final step = first.rows.length;
        final rest = await Future.wait([
          if (step > 0)
            for (var offset = step; offset < first.total; offset += step)
              page(call, offset),
        ]);
        return [
          for (final page in [first, ...rest])
            for (final row in page.rows) _relation(row, private: true),
        ];
      },
      api: (call) async => [
        for (final row in objects(
          await call.send(
            '/v0/subjects/$subjectId/subjects',
            (uri, cancel) => account.api.json(uri, cancel: cancel),
          ),
        ))
          _relation(row, private: false),
      ],
    );
    return values
        .where((row) => number(row['subjectId']) > 0)
        .map(Subject.fromJson)
        .toList();
  }

  Json _relation(Json row, {required bool private}) {
    final subject = private ? object(row['subject']) : row;
    final images = object(subject['images']);
    final info = '${subject['info'] ?? subject['air_date'] ?? ''}';
    final year = _yearPattern.firstMatch(info)?.group(0);
    return {
      'subjectId': number(subject['id']).toInt(),
      'name': subject['name'],
      'nameCn': subject['nameCN'] ?? subject['name_cn'],
      'coverUrl': images['common'] ?? images['large'] ?? images['medium'],
      'relation': private
          ? object(row['relation'])['cn'] ?? '其他'
          : row['relation'] ?? '其他',
      'season': {'year': year},
      'score': object(subject['rating'])['score'],
      'platform':
          const {1: '书籍', 2: '动画', 3: '音乐', 4: '游戏', 6: '三次元'}[number(
            subject['type'],
          ).toInt()] ??
          '其他',
    };
  }
}
