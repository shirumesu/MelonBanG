import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:protobuf/protobuf.dart';
import 'package:xml/xml.dart';

import '../../core/app_log.dart';
import '../../core/error_message.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../domain/chinese_script.dart';
import '../../domain/danmaku.dart';
import '../../domain/sources.dart';
import '../sources/bilibili.dart';
import '../sources/bilibili_account.dart';
import 'matching.dart';

/// The episode (`ep…`) or video (`BV…`) a [locator] names.
String _playable(String locator) => switch (bilibiliId(locator)) {
  final id? when !id.startsWith('ss') => id,
  _ => throw const FormatException('请输入 BV 号、EP 号或播放链接'),
};

/// Bilibili: automatic matching takes official `media_bangumi` matches
/// only; manual search is the resource search's, over official seasons and
/// uploads. Locators are EP ids or BV ids with their part as `p`.
class BilibiliDanmaku implements DanmakuSearch, DanmakuFollower {
  BilibiliDanmaku(this.api, [BilibiliAccount? account])
    : _engine = BilibiliEngine(
        api,
        SourceInstance(
          id: 'bilibili-danmaku',
          name: 'Bilibili',
          engine: 'bilibili-web',
          kind: SourceKind.online,
          baseUrls: ['https://api.bilibili.com'],
          website: 'https://www.bilibili.com',
          config: {},
        ),
        account,
      );
  final ApiClient api;
  final BilibiliEngine _engine;
  final _metaCache = <String, _BiliMeta>{};
  static const _metaTtl = Duration(minutes: 5);
  static const _maxMetaCache = 32;

  @override
  String get id => 'bilibili';
  @override
  String get label => 'Bilibili';

  @override
  String get description =>
      '自动匹配番剧区的官方条目；也可以在播放器的弹幕页搜索番剧、投稿视频和合集，'
      '或粘贴 EP、BV 号和播放链接。登录 B 站后读到的弹幕多得多。';
  @override
  String? get unconfigured => null;

  @override
  Future<DanmakuMatch> match(
    DanmakuQuery query, {
    RequestCancellation? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final episode = await query.episode();
    cancel?.throwIfCancelled();
    if (episode.special) return const DanmakuMatch.none('特别篇请手动匹配');
    final locator = await _locator(episode, cancel: cancel);
    return locator == null
        ? const DanmakuMatch.none('未匹配到官方番剧或章节')
        : DanmakuMatch.found(locator);
  }

  Future<String?> _locator(
    DanmakuEpisode episode, {
    RequestCancellation? cancel,
  }) async {
    final titles = searchTitles(episode);
    if (titles.isEmpty) return null;
    final normalizedTitles = titles.map(normalizedTitle).toSet();
    final candidates = <String>{};
    // Search refuses requests without a browser agent and guest cookie.
    await _engine.guest(cancel);
    final queries = titles.map(simplifiedChinese).toSet();
    final results = await Future.wait([
      for (final query in queries)
        _engine.request('/x/web-interface/search/type', {
          'search_type': 'media_bangumi',
          'keyword': query,
        }, cancel: cancel),
    ]);
    for (final result in results) {
      final data = object(result['data']);
      if (data['result'] is! List && data['numResults'] != 0) {
        throw StateError('Bilibili 番剧搜索暂不可用');
      }
      for (final item in objects(data['result'])) {
        if (normalizedTitles.contains(normalizedTitle('${item['title']}'))) {
          final id = positiveId(item['season_id']);
          if (id != null) candidates.add(id);
        }
      }
    }
    if (candidates.length != 1) return null;
    final season = await _engine.request('/pgc/view/web/season', {
      'season_id': candidates.single,
    }, cancel: cancel);
    if (season['result'] is! Map) throw StateError('Bilibili 番剧详情暂不可用');
    final episodes = objects(object(season['result'])['episodes'])
        .where((item) => episodeNumber('${item['title']}') == episode.number)
        .map((item) => positiveId(item['id']))
        .whereType<String>()
        .toSet();
    return episodes.length == 1 ? 'ep${episodes.single}' : null;
  }

  @override
  Future<List<DanmakuCandidate>> search(String title) async => [
    for (final subject in await _engine.searchSubjects(
      simplifiedChinese(title),
    ))
      DanmakuCandidate(
        title: subject.title,
        subtitle: [
          subject.line,
          ?subject.year?.toString(),
          if (subject.episodeTotal case final total?) '$total 话',
          // A season's notes speak of playback, not comments.
          if (subject.choosePart) ?subject.description,
          if (subject.danmakuCount case final count?) _comments(count),
        ].join('  '),
        site: subject,
        open: subject.choosePart
            ? () => _video(subject.id)
            : () async => [
                for (final episode in await _engine.seasonEpisodes(
                  subject,
                  members: true,
                ))
                  DanmakuCandidate(
                    title: episode.label,
                    subtitle: episode.description,
                    locator: 'ep${episode.ref.data['epId']}',
                  ),
              ],
      ),
  ];

  /// An upload's parts, then the collection it belongs to.
  Future<List<DanmakuCandidate>> _video(String bvid) async {
    await _engine.guest(null);
    final value = await _engine.request('/x/web-interface/view', {
      'bvid': bvid,
    });
    final data = object(value['data']);
    final collection = object(data['ugc_season']);
    return [
      ..._parts(
        data,
        comments: number(object(data['stat'])['danmaku']).toInt(),
      ),
      if (collection.isNotEmpty)
        DanmakuCandidate(
          title: '${collection['title']}',
          subtitle: collection['ep_count'] == null
              ? '合集'
              : '合集  ${collection['ep_count']} 个视频',
          open: () async => _collection(collection),
        ),
    ];
  }

  /// A collection's videos, under its sections when it has several; a
  /// multi-part video opens to its parts.
  List<DanmakuCandidate> _collection(Json collection) {
    List<DanmakuCandidate> videos(Json section) => [
      for (final video in objects(section['episodes']))
        if (objects(video['pages']).length > 1)
          DanmakuCandidate(
            title: '${video['title']}',
            subtitle:
                '${objects(video['pages']).length} P  '
                '${_comments(_videoComments(video))}',
            open: () async => _parts(video),
          )
        else
          ..._parts(video, comments: _videoComments(video)),
    ];
    final sections = objects(collection['sections']);
    return sections.length == 1
        ? videos(sections.single)
        : [
            for (final section in sections)
              DanmakuCandidate(
                title: '${section['title']}',
                subtitle: '${objects(section['episodes']).length} 个视频',
                open: () async => videos(section),
              ),
          ];
  }

  /// A video's parts; a single part takes the video's title and, when
  /// known, its [comments] count. Bilibili counts comments per video only.
  List<DanmakuCandidate> _parts(Json video, {int? comments}) {
    final pages = objects(video['pages']);
    return [
      for (final page in pages)
        DanmakuCandidate(
          title: pages.length == 1
              ? '${video['title']}'
              : 'P${page['page']} ${page['part']}',
          subtitle: [
            '${(number(page['duration']) / 60).round()} 分钟',
            if (comments != null && pages.length == 1) _comments(comments),
          ].join('  '),
          locator: '${video['bvid']}?p=${page['page']}',
        ),
    ];
  }

  int _videoComments(Json video) =>
      number(object(object(video['arc'])['stat'])['danmaku']).toInt();

  @override
  Future<DanmakuCandidate?> follow(
    String locator,
    double from,
    double to, {
    RequestCancellation? cancel,
  }) async {
    await _engine.guest(cancel);
    final id = _playable(locator);
    final List<({String name, String label, String locator, num seconds})> rows;
    if (id.startsWith('ep')) {
      final value = await _engine.request('/pgc/view/web/season', {
        'ep_id': id.substring(2),
      }, cancel: cancel);
      rows = [
        for (final item in objects(object(value['result'])['episodes']))
          (
            name: '${item['title']}',
            label: '第${item['title']}话 ${item['long_title']}'.trim(),
            locator: 'ep${item['id']}',
            seconds: number(item['duration']) / 1000,
          ),
      ];
    } else {
      final value = await _engine.request('/x/web-interface/view', {
        'bvid': id,
      }, cancel: cancel);
      final data = object(value['data']);
      final pages = objects(data['pages']);
      // A multi-part video's parts, else the single-part videos of the
      // collection it belongs to.
      rows = pages.length > 1
          ? [
              for (final page in pages)
                (
                  name: '${page['part']}',
                  label: 'P${page['page']} ${page['part']}',
                  locator: '$id?p=${page['page']}',
                  seconds: number(page['duration']),
                ),
            ]
          : [
              for (final section in objects(
                object(data['ugc_season'])['sections'],
              ))
                for (final video in objects(section['episodes']))
                  if (objects(video['pages']) case [final page])
                    (
                      name: '${video['title']}',
                      label: '${video['title']}',
                      locator: '${video['bvid']}?p=1',
                      seconds: number(page['duration']),
                    ),
            ];
    }
    final anchor = rows.where((row) => row.locator == locator).firstOrNull;
    if (anchor == null) return null;
    final row = followRow(
      // Much shorter than the picked episode: a preview, clip or half.
      rows.where((row) => row.seconds >= anchor.seconds * .6),
      (row) => row.name,
      anchor,
      from,
      to,
    );
    return row == null
        ? null
        : DanmakuCandidate(title: row.label, locator: row.locator);
  }

  Future<_BiliMeta> _resolveMeta(
    String locator, {
    RequestCancellation? cancel,
  }) async {
    final now = DateTime.now();
    final cached = _metaCache.remove(locator);
    if (cached != null && now.difference(cached.at) < _metaTtl) {
      _metaCache[locator] = cached;
      return cached;
    }
    final id = _playable(locator);
    final episode = id.startsWith('ep');
    final Json video;
    if (episode) {
      final epId = id.substring(2);
      final response = await _engine.request('/pgc/view/web/season', {
        'ep_id': epId,
      }, cancel: cancel);
      final data = object(response['result']);
      final episodes = [
        ...objects(data['episodes']),
        ...objects(data['section']).expand((s) => objects(s['episodes'])),
      ];
      video = episodes.firstWhere(
        (e) => '${e['id']}' == epId,
        orElse: () => throw StateError('未找到 Bilibili 章节'),
      );
    } else {
      final response = await _engine.request('/x/web-interface/view', {
        'bvid': id,
      }, cancel: cancel);
      final pages = objects(object(response['data'])['pages']);
      final page =
          int.tryParse(Uri.tryParse(locator)?.queryParameters['p'] ?? '1') ?? 1;
      video = pages.firstWhere(
        (v) => v['page'] == page,
        orElse: () => throw StateError('未找到 Bilibili 分 P'),
      );
    }
    final cid = number(video['cid']).toInt();
    if (cid <= 0) throw StateError('B 站没有给出这一话的弹幕');
    final duration = number(video['duration']) / (episode ? 1000 : 1);
    final meta = _BiliMeta(cid: cid, duration: duration, at: now);
    _metaCache[locator] = meta;
    while (_metaCache.length > _maxMetaCache) {
      _metaCache.remove(_metaCache.keys.first);
    }
    return meta;
  }

  @override
  Future<List<DanmakuComment>> load(
    String locator, {
    RequestCancellation? cancel,
  }) async {
    await _engine.guest(cancel);
    final meta = await _resolveMeta(locator, cancel: cancel);
    final cid = meta.cid;
    final segmentCount = (meta.duration / 360).ceil().clamp(1, 100);
    // The XML holds what older clients see; when it fails, the segments can
    // still hold the comments.
    final xml = api
        .send(
          Uri.https('comment.bilibili.com', '/$cid.xml'),
          headers: _engine.mediaHeaders,
          cancel: cancel,
        )
        .then<(TransferableTypedData, bool)?>(
          (xml) => (
            TransferableTypedData.fromList([xml.bodyBytes]),
            xml.headers['content-encoding']?.toLowerCase() == 'deflate',
          ),
          onError: (Object error, StackTrace stackTrace) =>
              error is RequestCancelled
              ? Error.throwWithStackTrace(error, stackTrace)
              : null,
        );
    // Six-minute segments over the whole episode, two at a time: Bilibili
    // turns away clients asking much faster. A guest gets a fraction of
    // each; an account up to some ten thousand.
    final segments =
        fetchParts(segmentCount, width: 2, cancel: cancel, (index) async {
          final response = await api.send(
            Uri.https('api.bilibili.com', '/x/v2/dm/web/seg.so', {
              'type': '1',
              'oid': '$cid',
              'segment_index': '${index + 1}',
            }),
            headers: _engine.apiHeaders,
            cancel: cancel,
          );
          return TransferableTypedData.fromList([response.bodyBytes]);
        }).then<(List<TransferableTypedData>, (Object, StackTrace)?)>(
          (parts) => (parts, null),
          onError: (Object error, StackTrace stackTrace) =>
              error is RequestCancelled
              ? Error.throwWithStackTrace(error, stackTrace)
              : (const <TransferableTypedData>[], (error, stackTrace)),
        );
    final fetched = await Future.wait<Object?>([xml, segments]);
    final (parts, fetchFailure) =
        fetched[1]! as (List<TransferableTypedData>, (Object, StackTrace)?);
    final (comments, decoded, parseFailure) = await _decodeBilibili(
      fetched[0] as (TransferableTypedData, bool)?,
      parts,
    );
    if (parseFailure case (final error, final stackTrace)?) {
      appLog.ignored('解析 B 站弹幕', error, stackTrace);
    }
    if (decoded == 0 && comments.isEmpty) {
      final (error, stackTrace) = fetchFailure ?? parseFailure!;
      Error.throwWithStackTrace(
        StateError('B 站弹幕获取失败：${errorMessage(error)}'),
        stackTrace,
      );
    }
    return comments;
  }
}

class _BiliMeta {
  const _BiliMeta({
    required this.cid,
    required this.duration,
    required this.at,
  });
  final int cid;
  final double duration;
  final DateTime at;
}

/// Decodes the XML and every segment in one isolate, sorted, with how many
/// segments decoded and the last failure. Top-level, so the
/// isolate gets only the bytes.
Future<(List<DanmakuComment>, int, (Object, StackTrace)?)> _decodeBilibili(
  (TransferableTypedData, bool)? xml,
  List<TransferableTypedData> segments,
) async {
  final (comments, decoded, failure) = await Isolate.run(() {
    final comments = <DanmakuComment?>[];
    (Object, String)? failure;
    if (xml case (final data, final deflated)) {
      try {
        comments.addAll(
          _decodeXml((data.materialize().asUint8List(), deflated)),
        );
      } on Object catch (error, stackTrace) {
        // The segments can still hold the comments.
        failure = (error, '$stackTrace');
      }
    }
    var decoded = 0;
    for (final segment in segments) {
      try {
        comments.addAll(_parseSegment(segment.materialize().asUint8List()));
        decoded++;
      } on Object catch (error, stackTrace) {
        failure = (error, '$stackTrace');
      }
    }
    return (sortedComments(comments), decoded, failure);
  });
  return (
    comments,
    decoded,
    switch (failure) {
      (final error, final stackTrace) => (
        error,
        StackTrace.fromString(stackTrace),
      ),
      null => null,
    },
  );
}

/// "856 条弹幕", "1.2 万条弹幕".
String _comments(int count) =>
    count < 10000 ? '$count 条弹幕' : '${(count / 10000).toStringAsFixed(1)} 万条弹幕';

List<DanmakuComment?> _decodeXml((List<int>, bool) payload) {
  var (bytes, deflated) = payload;
  if (deflated) {
    try {
      bytes = zlib.decode(bytes);
    } on FormatException {
      bytes = ZLibDecoder(raw: true).convert(bytes);
    }
  }
  // A few stray bytes outside UTF-8 must not cost every comment.
  final document = XmlDocument.parse(utf8.decode(bytes, allowMalformed: true));
  return document.findAllElements('d').map((d) {
    final fields = (d.getAttribute('p') ?? '').split(',');
    return DanmakuComment.parse(
      source: 'bilibili',
      time: double.tryParse(fields.first),
      mode: fields.length > 1
          ? danmakuMode(int.tryParse(fields[1]) ?? 0)
          : null,
      color: fields.length > 3
          ? (int.tryParse(fields[3]) ?? 0xffffff) & 0xffffff
          : null,
      text: d.innerText,
    );
  }).toList();
}

/// Decode only the fields needed from DmSegMobileReply / DanmakuElem.
List<DanmakuComment?> _parseSegment(Uint8List bytes) {
  final rows = <DanmakuComment?>[];
  final outer = CodedBufferReader(bytes);
  while (!outer.isAtEnd()) {
    final tag = outer.readTag();
    if (tag != 10) {
      if (!outer.skipField(tag)) {
        throw const FormatException('Invalid protobuf field');
      }
      continue;
    }
    final entry = CodedBufferReader(outer.readBytes());
    double time = 0;
    DanmakuMode? mode;
    int? color;
    String? text;
    while (!entry.isAtEnd()) {
      final tag = entry.readTag();
      switch (tag) {
        case 16:
          time = entry.readInt32() / 1000;
        case 24:
          mode = danmakuMode(entry.readInt32());
        case 40:
          color = entry.readUint32() & 0xffffff;
        case 58:
          text = entry.readString();
        default:
          if (!entry.skipField(tag)) {
            throw const FormatException('Invalid protobuf field');
          }
      }
    }
    rows.add(
      DanmakuComment.parse(
        source: 'bilibili',
        time: time,
        mode: mode,
        color: color,
        text: text,
      ),
    );
  }
  return rows;
}
