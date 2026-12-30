import 'package:html/parser.dart' as html;

import '../../core/json.dart';
import '../../core/network.dart';
import '../../domain/sources.dart';
import 'bilibili_account.dart';

/// Bilibili web API, as the signed-in [account] or a guest: official seasons
/// and uploader videos, played as the sharpest video track, in HEVC, else AVC,
/// else AV1, with a separate audio track, in AAC where there is one.
class BilibiliEngine implements OnlineSourceEngine {
  BilibiliEngine(this.api, this.instance, [this.account]);
  final ApiClient api;
  final BilibiliAccount? account;
  @override
  final SourceInstance instance;
  String? _cookie;
  Future<void>? _guestFuture;
  @override
  String get currentBase => instance.baseUrls.first;
  Map<String, String> get mediaHeaders => {
    'Referer': '${instance.website}/',
    'User-Agent': 'Mozilla/5.0',
  };

  /// [mediaHeaders] with the guest's and the [account]'s cookies, for the
  /// API; media files need none.
  Map<String, String> get apiHeaders => {
    ...mediaHeaders,
    if ([?_cookie, ?account?.cookie] case final cookies when cookies.isNotEmpty)
      'Cookie': cookies.join('; '),
  };

  /// Whether members-only episodes play: the account is 大会员.
  bool get member => account?.vip ?? false;

  Future<Json> request(
    String path,
    Map<String, String> query, {
    RequestCancellation? cancel,
  }) async {
    final uri = Uri.parse(currentBase)
        .replace(path: path, queryParameters: query);
    final response = await api.send(uri, headers: apiHeaders, cancel: cancel);
    final value = object(await decodeJsonBytes(response.bodyBytes));
    if (value['code'] == -352 || value['code'] == -412) {
      throw SourceVerificationRequired('${instance.website}');
    }
    if (value['code'] != 0) {
      throw StateError('B 站没有返回内容，可能需要登录或有地区限制');
    }
    return value;
  }

  Future<void> guest(RequestCancellation? cancel) async {
    if (_cookie != null) return;
    cancel?.throwIfCancelled();
    final future = _guestFuture ??= _loadGuest().whenComplete(
      () => _guestFuture = null,
    );
    await future;
    cancel?.throwIfCancelled();
  }

  Future<void> _loadGuest() async {
    final value = await request('/x/frontend/finger/spi', {});
    final data = object(value['data']);
    _cookie = 'buvid3=${data['b_3']}; buvid4=${data['b_4']}';
  }

  /// Null for a row missing its season. A dub is a season of its own, titled
  /// `… 中配版`; its line says so. Search rows badge each members-only
  /// episode, which plays for 大会员 only.
  SourceSubject? season(Json row, {bool direct = false}) {
    if (row['season_id'] == null) return null;
    final title = _text(row['title']);
    final dub = _dubSuffix.firstMatch(title);
    final members = objects(row['eps'])
        .where(
          (e) => objects(e['badges']).any((badge) => badge['text'] == '会员'),
        )
        .length;
    final free = objects(row['eps']).length - members;
    return SourceSubject(
      id: 'ss${row['season_id']}',
      title: dub == null ? title : title.substring(0, dub.start),
      line: dub == null ? '官方番剧' : '官方番剧  中配',
      description: members == 0 || member
          ? null
          : free == 0
          ? '全部为大会员专享'
          : '${account?.signedIn ?? false ? '' : '访客'}可看 $free 集，其余为大会员专享',
      year: switch (row['pubtime']) {
        final int timestamp => DateTime.fromMillisecondsSinceEpoch(
          timestamp * 1000,
        ).year,
        _ => null,
      },
      episodeTotal: intOrNull(row['ep_size']),
      direct: direct,
      data: {'seasonId': row['season_id']},
    );
  }

  /// Null for a row missing its video.
  SourceSubject? video(Json row, {bool direct = false}) {
    if (row['bvid'] case final String id when id.isNotEmpty) {
      final author = row['author'] ?? object(row['owner'])['name'] ?? '';
      // Search rows give "m:ss"; the view API gives seconds.
      final duration = switch (row['duration']) {
        final String clock =>
          clock.split(':').fold(0, (a, b) => a * 60 + (int.tryParse(b) ?? 0)),
        final value => intOrNull(value),
      };
      return SourceSubject(
        id: id,
        title: _text(row['title']),
        line: '投稿  $author',
        description: duration == null ? null : _clock(duration),
        choosePart: true,
        durationSeconds: duration,
        publishedAt: switch (intOrNull(row['pubdate'])) {
          final seconds? => DateTime.fromMillisecondsSinceEpoch(seconds * 1000),
          null => null,
        },
        // Only search rows carry the uploader's comma-separated tags.
        tags: [
          for (final tag in '${row['tag'] ?? ''}'.split(','))
            if (tag.trim().isNotEmpty) tag.trim(),
        ],
        // Search rows count comments as `video_review`; the view API in
        // `stat`.
        danmakuCount: intOrNull(
          row['video_review'] ?? object(row['stat'])['danmaku'],
        ),
        direct: direct,
      );
    }
    return null;
  }

  @override
  Future<List<SourceSubject>> searchSubjects(
    String name, {
    RequestCancellation? cancel,
  }) async {
    await guest(cancel);
    if (bilibiliId(name) case final id?) {
      if (id.startsWith('BV')) {
        final data = await request('/x/web-interface/view', {
          'bvid': id,
        }, cancel: cancel);
        return [?video(object(data['data']), direct: true)];
      }
      final data = await request('/pgc/view/web/season', {
        id.startsWith('ss') ? 'season_id' : 'ep_id': id.substring(2),
      }, cancel: cancel);
      return [?season(object(data['result']), direct: true)];
    }
    Future<List<Json>> search(
      String type, [
      Map<String, String>? filter,
    ]) async {
      final value = await request('/x/web-interface/search/type', {
        'search_type': type,
        'keyword': name,
        'page': '1',
        'page_size': '50',
        ...?filter,
      }, cancel: cancel);
      return objects(object(value['data'])['result']);
    }

    // A common name buries the show's uploads under other topics (萤火虫
    // finds cars), so the animation zone is searched apart too.
    final [seasons, animation, all] = await Future.wait([
      search('media_bangumi'),
      search('video', {'tids': '1'}),
      search('video'),
    ]);
    final uploads = {
      for (final row in [...animation, ...all]) '${row['bvid']}': row,
    }.values;
    // Commentary, music, art and game zones seldom hold an episode, though
    // uploaders file episodes under many others.
    bool aside(Json row) => _asideZones.contains('${row['typeid']}');
    return [
      for (final row in seasons) ?season(row),
      for (final row in uploads.where((row) => !aside(row))) ?video(row),
      for (final row in uploads.where(aside)) ?video(row),
    ];
  }

  @override
  Future<List<SourceEpisode>> episodes(
    SourceSubject subject, {
    RequestCancellation? cancel,
  }) async {
    await guest(cancel);
    if (subject.choosePart) {
      final value = await request('/x/web-interface/view', {
        'bvid': subject.id,
      }, cancel: cancel);
      final data = object(value['data']);
      final line = '投稿  ${object(data['owner'])['name']}';
      return [
        for (final page in objects(data['pages']))
          SourceEpisode(
            label: 'P${page['page']} ${page['part']}',
            part: '${page['part']}',
            description: switch (intOrNull(page['duration'])) {
              final seconds? => _clock(seconds),
              null => null,
            },
            line: line,
            ref: StreamRef(instance.id, {
              'bvid': data['bvid'],
              'cid': page['cid'],
              'page': page['page'],
              'line': line,
              'url':
                  '${instance.website}/video/${data['bvid']}?p=${page['page']}',
            }),
          ),
      ];
    }
    return await seasonEpisodes(subject, cancel: cancel);
  }

  /// A season's episodes, labelled by number and the site's badge such as
  /// 会员, with the episode's own title as the description. Members-only
  /// ones (status 13) play for 大会员 only, so they are left out for others
  /// unless [members], as their comments still load.
  Future<List<SourceEpisode>> seasonEpisodes(
    SourceSubject subject, {
    bool members = false,
    RequestCancellation? cancel,
  }) async {
    await guest(cancel);
    final value = await request('/pgc/view/web/season', {
      'season_id': '${subject.data['seasonId']}',
    }, cancel: cancel);
    final line = subject.line!;
    return [
      for (final episode in objects(
        object(value['result'])['episodes'],
      ).where((episode) => members || member || episode['status'] != 13))
        SourceEpisode(
          label: [
            '第${episode['title']}话',
            if ('${episode['badge'] ?? ''}' case final badge
                when badge.isNotEmpty)
              badge,
          ].join('  '),
          description: switch ('${episode['long_title'] ?? ''}'.trim()) {
            '' => null,
            final title => title,
          },
          line: line,
          ref: StreamRef(instance.id, {
            'epId': episode['id'],
            'bvid': episode['bvid'],
            'cid': episode['cid'],
            'line': line,
            'members': episode['status'] == 13,
            'url': '${instance.website}/bangumi/play/ep${episode['id']}',
          }),
        ),
    ];
  }

  @override
  Future<ResolvedStream> resolve(
    StreamRef ref, {
    RequestCancellation? cancel,
  }) async {
    await guest(cancel);
    // The season player API caps guests at 480p and gives others' members
    // episodes as a preview; it plays members' episodes for 大会员. Others
    // play through the video player API, whose `try_look` lifts guests to
    // 1080p; an account gets what its membership allows on either.
    final Json dash;
    if (ref.data['members'] == true && member) {
      final value = await request('/pgc/player/web/playurl', {
        'ep_id': '${ref.data['epId']}',
        'cid': '${ref.data['cid']}',
        'fnval': '4048',
        'qn': '120',
        'fourk': '1',
      }, cancel: cancel);
      dash = object(object(value['result'])['dash']);
    } else {
      final value = await request('/x/player/playurl', {
        'bvid': '${ref.data['bvid']}',
        'cid': '${ref.data['cid']}',
        'fnval': '4048',
        'qn': '120',
        'fourk': '1',
        'try_look': '1',
      }, cancel: cancel);
      dash = object(object(value['data'])['dash']);
    }
    final locator = ref.data['epId'] != null
        ? 'ep${ref.data['epId']}'
        : '${ref.data['bvid']}?p=${ref.data['page']}';
    final allVideos = objects(dash['video'])
        .where((track) => _mediaUrls(track).isNotEmpty)
        .toList();
    int videoCodecRank(Json track) {
      final codecs = '${track['codecs'] ?? ''}'.toLowerCase();
      if (codecs.startsWith('hev1') || codecs.startsWith('hvc1')) return 3;
      if (codecs.startsWith('avc1')) return 2;
      if (codecs.startsWith('av01')) return 1;
      return 0;
    }

    final videos = allVideos
      ..sort((a, b) {
        final byQuality = number(b['id']).compareTo(number(a['id']));
        if (byQuality != 0) return byQuality;
        final byPixels = (number(b['width']) * number(b['height'])).compareTo(
          number(a['width']) * number(a['height']),
        );
        if (byPixels != 0) return byPixels;
        final byCodec = videoCodecRank(b).compareTo(videoCodecRank(a));
        if (byCodec != 0) return byCodec;
        return number(b['bandwidth']).compareTo(number(a['bandwidth']));
      });
    final allAudios = objects(dash['audio'])
        .where((track) => _mediaUrls(track).isNotEmpty)
        .toList();
    final mp4aAudios = allAudios
        .where((track) => '${track['codecs']}'.startsWith('mp4a'))
        .toList();
    final audios = (mp4aAudios.isNotEmpty ? mp4aAudios : allAudios)
      ..sort(
        (a, b) => number(b['bandwidth']).compareTo(number(a['bandwidth'])),
      );
    if (videos.isEmpty || audios.isEmpty) {
      throw StateError('Bilibili 没有返回可播放的完整视频和音轨');
    }
    final selected = videos.first;
    return ResolvedStream(
      url: _mediaUrl(selected),
      audioUrl: _mediaUrl(audios.first),
      format: StreamFormat.file,
      headers: mediaHeaders,
      sourceId: instance.id,
      line: ref.data['line'] as String?,
      quality: '${selected['height']}p',
      danmakuProvider: 'bilibili',
      danmakuLocator: locator,
    );
  }
}

// A BV id may hold `ep4`, and a title `step1` or `第二季 ep1`: a season's or
// an episode's id counts only as the whole text or in its page's address.
final _bilibiliId = RegExp(
  r'(?<![0-9A-Za-z])BV[0-9A-Za-z]{10}(?![0-9A-Za-z])'
  r'|(?<=bilibili\.com/bangumi/play/|b23\.tv/)(?:ss|ep)\d+(?![0-9A-Za-z])'
  r'|^(?:ss|ep)\d+$',
);

/// The video (`BV…`), season (`ss…`) or episode (`ep…`) that [text] names:
/// its id, its link, or shared words with either. Null for any other text.
String? bilibiliId(String text) => _bilibiliId.firstMatch(text.trim())?[0];

/// Search zones (`typeid`) of commentary (动漫杂谈), music, radio, voice
/// acting, painting, games, news and official extras.
const _asideZones = {
  '253',
  '130',
  '28',
  '31',
  '59',
  '193',
  '29',
  '243',
  '267',
  '257',
  '162',
  '17',
  '172',
  '136',
  '51',
  '152',
};

/// The first of the track's URLs most likely to play: a Bilibili-hosted
/// `upos-` mirror, then any other, and Akamai's `upos-*.akamaized.net` last.
/// The primary URL is often a third-party PCDN edge whose TLS handshakes
/// fail intermittently; the Akamai mirror answers a player's open-ended
/// first range (`bytes=0-`) with 403, so a track served from it would not
/// open, and an audio track lost that way left the video silent.
String _mediaUrl(Json track) {
  int rank(String url) {
    final host = Uri.parse(url).host;
    if (host.endsWith('.akamaized.net')) return 2;
    return host.startsWith('upos-') ? 0 : 1;
  }

  return _mediaUrls(track).reduce((a, b) => rank(b) < rank(a) ? b : a);
}

List<String> _mediaUrls(Json track) => [
  for (final url in [
    track['baseUrl'],
    if (track['backupUrl'] case final List<Object?> backups) ...backups,
  ])
    if (url is String && url.isNotEmpty) url,
];

final _dubSuffix = RegExp(r'\s*中配版?$');
// Only real tags: a title's own `<前篇>` is text to the HTML parser too.
final _htmlTags = RegExp('</?[A-Za-z][^>]*>');

/// Search rows mark the matched words in `<em>`.
String _text(Object? value) {
  final raw = '${value ?? ''}';
  if (!raw.contains('<') && !raw.contains('&')) return raw;
  final stripped = raw.contains('<') ? raw.replaceAll(_htmlTags, '') : raw;
  if (!stripped.contains('&')) return stripped;
  return html.parseFragment(stripped).text ?? stripped;
}

/// "1:02:03" or "2:03".
String _clock(int seconds) {
  String two(int value) => value.toString().padLeft(2, '0');
  final minutes = seconds ~/ 60 % 60;
  final hours = seconds ~/ 3600;
  return hours > 0
      ? '$hours:${two(minutes)}:${two(seconds % 60)}'
      : '$minutes:${two(seconds % 60)}';
}
