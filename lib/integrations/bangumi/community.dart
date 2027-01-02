import '../../core/app_log.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../core/recent_reads.dart';
import '../../domain/catalog.dart';
import '../../domain/community.dart';
import 'account.dart';
import 'next_shapes.dart';
import 'servers.dart';

class BangumiPrivateClient implements SubjectCommunitySource {
  BangumiPrivateClient(this.account);
  final AccountRepository account;

  @override
  String get userId => account.userId;
  @override
  AccountProfile? get profile => account.profile;
  static final _yearPattern = RegExp(r'\b(19|20)\d{2}\b');
  static const _fresh = Duration(minutes: 5);
  final _pages = RecentReads<({List<Json> rows, int total})>(_fresh);
  final _episodeComments = RecentReads<List<TopicPost>>(_fresh);
  final _topics = RecentReads<List<TopicPost>>(_fresh);
  final _blogs = RecentReads<String>(_fresh);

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
  }) {
    final prefix = '${account.userId}:$subjectId:$segment:';
    return _pages.get('$prefix$offset', () async {
      final response = object(
        await _request(
          '/p1/subjects/$subjectId/$segment?limit=20&offset=$offset',
          call,
        ),
      );
      final rows = objects(response['data']);
      final total = response['total'] is num
          ? number(response['total']).toInt()
          : offset + rows.length;
      // The pages after it may begin elsewhere now.
      if (offset == 0) _pages.removeWhere((key) => key.startsWith(prefix));
      return (rows: rows, total: total);
    }, refresh: refresh);
  }

  @override
  Future<List<TopicPost>> topic(int topicId) => _topics.get(
    '${account.userId}:$topicId',
    () async {
      final response = object(await _request('/p1/subjects/-/topics/$topicId'));
      return objects(response['replies']).map(_post).toList();
    },
  );

  @override
  Future<String> blog(int entryId) =>
      _blogs.get('${account.userId}:$entryId', () async {
        final response = object(await _request('/p1/blogs/$entryId'));
        return '${response['content'] ?? ''}';
      });

  @override
  Future<List<TopicPost>> episodeComments(
    int episodeId, {
    bool refresh = false,
  }) => _episodeComments.get(
    '${account.userId}:$episodeId',
    () async => [
      for (final row in objects(
        await _request('/p1/episodes/$episodeId/comments'),
      ))
        if (_commentShown(row)) _comment(row),
    ],
    refresh: refresh,
  );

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
      // next.bgm.tv leaves a relation it has no name for empty.
      'relation': switch (private
          ? object(row['relation'])['cn']
          : row['relation']) {
        final String name when name.isNotEmpty => name,
        _ => '其他',
      },
      'season': {'year': year},
      'score': scoreFromNext(subject['rating']),
      'platform':
          const {1: '书籍', 2: '动画', 3: '音乐', 4: '游戏', 6: '三次元'}[number(
            subject['type'],
          ).toInt()] ??
          '其他',
    };
  }
}
