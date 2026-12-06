import 'dart:convert';
import 'dart:isolate';

import '../../core/json.dart';
import '../../core/network.dart';
import '../../domain/chinese_script.dart';
import '../../domain/danmaku.dart';
import 'matching.dart';

final _tencentVid = RegExp(r'^(?:vid=)?([0-9a-z]{11})$');
final _htmlTag = RegExp('<[^>]+>');
final _spaces = RegExp(r'\s+');

/// Tencent Video: automatic matching takes a series of the same title and
/// season, dubs aside; locators are video ids (`vid=…`). Comments of a whole
/// episode, members-only ones included, are public.
class TencentDanmaku implements DanmakuSearch {
  TencentDanmaku(this.api);
  final ApiClient api;

  @override
  String get id => 'tencent';
  @override
  String get label => '腾讯视频';

  @override
  String get description =>
      '腾讯视频正版番剧的弹幕，自动匹配同名同季的正片，不含配音版；'
      '也可以在播放器的弹幕页搜索。';
  @override
  String? get unconfigured => null;

  static const _headers = {
    'Origin': 'https://v.qq.com',
    'Referer': 'https://v.qq.com/',
  };

  @override
  Future<DanmakuMatch> match(
    DanmakuQuery query, {
    RequestCancellation? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final episode = await query.episode();
    cancel?.throwIfCancelled();
    if (episode.special) return const DanmakuMatch.none('特别篇请手动匹配');
    final titles = searchTitles(episode);
    final wanted = titles.map(seasonedTitle).toSet();
    final series = <String>{};
    for (final found in await Future.wait(
      titles
          .map(simplifiedChinese)
          .toSet()
          .map((title) => _search(title, cancel: cancel)),
    )) {
      for (final (:cid, :title, year: _) in found) {
        if (!dubbedTitle.hasMatch(title) &&
            wanted.contains(seasonedTitle(title))) {
          series.add(cid);
        }
      }
    }
    if (series.length != 1) {
      return const DanmakuMatch.none('未匹配到腾讯视频番剧');
    }
    final rows = await _episodes(
      series.single,
      around: episode.number,
      cancel: cancel,
    );
    final vids = {
      for (final row in rows)
        if (episodeNumber(row.title) == episode.number) row.vid,
    };
    return vids.length == 1
        ? DanmakuMatch.found('vid=${vids.single}')
        : const DanmakuMatch.none('未匹配到腾讯视频章节');
  }

  @override
  Future<List<DanmakuCandidate>> search(String title) async => [
    for (final (:cid, :title, :year) in await _search(simplifiedChinese(title)))
      DanmakuCandidate(title: title, subtitle: year, open: () => _listed(cid)),
  ];

  /// The series a search for [query] finds: 15-character cids playing on
  /// Tencent itself, not short clips nor `sdp` links to other sites.
  /// Films (video type 1) are included for manual search.
  Future<List<({String cid, String title, String? year})>> _search(
    String query, {
    RequestCancellation? cancel,
  }) async {
    final value = await api.map(
      Uri.https(
        'pbaccess.video.qq.com',
        '/trpc.videosearch.mobile_search.MultiTerminalSearch/MbSearch',
        {'vplatform': '2'},
      ),
      method: 'POST',
      headers: _headers,
      cancel: cancel,
      body: {
        'version': '25042201',
        'clientType': 1,
        'filterValue': '',
        'retry': 0,
        'query': query,
        'pagenum': 0,
        'pagesize': 20,
        'queryFrom': 0,
        'isneedQc': true,
        'extraInfo': {'multi_terminal_pc': '1'},
      },
    );
    final data = object(value['data']);
    // The main results and the box of series the query names; other boxes
    // recommend unrelated shows, or the same series under another cid.
    final items = [
      ...objects(object(data['normalList'])['itemList']),
      for (final box in objects(data['areaBoxList']))
        if (box['boxId'] == 'MainNeed') ...objects(box['itemList']),
    ];
    final seen = <String>{};
    return [
      for (final item in items)
        if ('${object(item['doc'])['id'] ?? ''}' case final cid
            when cid.length == 15 && !cid.startsWith('sdp') && seen.add(cid))
          if (object(item['videoInfo']) case final info
              when info['videoType'] == 1 || info['videoType'] == 3)
            (
              cid: cid,
              title: _plain('${info['title'] ?? ''}'),
              year: switch (info['year']) {
                final int year when year > 0 => '$year',
                _ => null,
              },
            ),
    ];
  }

  /// The episodes of series [cid], from the tab holding episode [around]
  /// when the list is split into tabs.
  Future<List<({String vid, String title})>> _episodes(
    String cid, {
    double? around,
    RequestCancellation? cancel,
  }) async {
    var page = await _page(cid, '', cancel: cancel);
    if (around != null) {
      for (final tab in page.tabs) {
        if (around >= tab.begin && around <= tab.end) {
          if (tab.context.isNotEmpty) {
            page = await _page(cid, tab.context, cancel: cancel);
          }
          break;
        }
      }
    }
    return page.rows;
  }

  /// Series [cid]'s episodes, or its tabs when the list is split.
  Future<List<DanmakuCandidate>> _listed(String cid) async {
    final page = await _page(cid, '');
    List<DanmakuCandidate> episodes(List<({String vid, String title})> rows) =>
        [
          for (final row in rows)
            DanmakuCandidate(
              title: switch (episodeNumber(row.title)) {
                final number? => '第 ${number.toStringAsFixed(0)} 集',
                null => row.title,
              },
              locator: 'vid=${row.vid}',
            ),
        ];
    if (page.tabs.length < 2) return episodes(page.rows);
    return [
      for (final tab in page.tabs)
        DanmakuCandidate(
          title: '第 ${tab.begin}–${tab.end} 集',
          open: () async => episodes((await _page(cid, tab.context)).rows),
        ),
    ];
  }

  Future<
    ({
      List<({String vid, String title})> rows,
      List<({int begin, int end, String context})> tabs,
    })
  >
  _page(String cid, String context, {RequestCancellation? cancel}) async {
    final value = await api.map(
      Uri.https(
        'pbaccess.video.qq.com',
        '/trpc.universal_backend_service.page_server_rpc.PageServer/GetPageData',
        {'video_appid': '3000010', 'vplatform': '2'},
      ),
      method: 'POST',
      headers: _headers,
      cancel: cancel,
      body: {
        'page_params': {
          'req_from': 'web_vsite',
          'page_id': 'vsite_episode_list',
          'page_type': 'detail_operation',
          'id_type': '1',
          'page_size': '',
          'cid': cid,
          'vid': '',
          'lid': '',
          'page_num': '',
          'page_context': context,
          'detail_page_type': '1',
        },
        'has_cache': 1,
      },
    );
    final module = object(
      objects(
        object(
          objects(object(value['data'])['module_list_datas']).firstOrNull,
        )['module_datas'],
      ).firstOrNull,
    );
    final tabs = '${object(module['module_params'])['tabs'] ?? ''}';
    return (
      rows: [
        for (final item in objects(
          object(module['item_data_lists'])['item_datas'],
        ))
          if (object(item['item_params']) case final params
              when params['is_trailer'] != '1' &&
                  '${params['vid'] ?? ''}'.isNotEmpty)
            (vid: '${params['vid']}', title: '${params['title'] ?? ''}'),
      ],
      tabs: [
        if (tabs.isNotEmpty)
          for (final tab in objects(jsonDecode(tabs)))
            (
              begin: number(tab['begin']).toInt(),
              end: number(tab['end']).toInt(),
              context: '${tab['page_context'] ?? ''}',
            ),
      ],
    );
  }

  @override
  Future<List<DanmakuComment>> load(
    String locator, {
    RequestCancellation? cancel,
  }) async {
    final vid = _tencentVid.firstMatch(locator)?[1];
    if (vid == null) throw const FormatException('请输入腾讯视频的 vid');
    final base = await api.map(
      Uri.https('dm.video.qq.com', '/barrage/base/$vid'),
      cancel: cancel,
    );
    // Thirty-second segments over the whole episode, a film's hundreds of
    // them a few at a time.
    final names = [
      for (final segment in object(base['segment_index']).values)
        '${object(segment)['segment_name']}',
    ];
    final segments = await fetchParts(
      names.length,
      (index) async => (await api.send(
        Uri.https('dm.video.qq.com', '/barrage/segment/$vid/${names[index]}'),
        cancel: cancel,
      )).bodyBytes,
      width: 8,
      cancel: cancel,
    );
    if (segments.isEmpty) return const [];
    return await _decodeTencent([
      for (final bytes in segments) TransferableTypedData.fromList([bytes]),
    ]);
  }
}

/// [text] with highlight tags removed and spaces collapsed.
String _plain(String text) =>
    text.replaceAll(_htmlTag, '').replaceAll(_spaces, ' ').trim();

/// Decodes the segments in one isolate, sorted. A segment that does not
/// decode is lost on its own; when none does, the last failure is thrown.
/// Top-level, so the isolate gets only the bytes.
Future<List<DanmakuComment>> _decodeTencent(
  List<TransferableTypedData> payloads,
) async {
  final (comments, failure) = await Isolate.run(() {
    final segments = <Json>[];
    (Object, String)? failure;
    for (final payload in payloads) {
      try {
        segments.add(
          object(
            jsonDecode(
              utf8.decode(
                payload.materialize().asUint8List(),
                allowMalformed: true,
              ),
            ),
          ),
        );
      } on Object catch (error, stackTrace) {
        failure = (error, '$stackTrace');
      }
    }
    return (segments.isEmpty ? null : _comments(segments), failure);
  });
  if (comments != null) return comments;
  final (error, stackTrace) = failure!;
  Error.throwWithStackTrace(error, StackTrace.fromString(stackTrace));
}

/// The comments of [segments], each with its time in milliseconds and a
/// style that may set its colour.
List<DanmakuComment> _comments(List<Json> segments) {
  final parsed = <DanmakuComment?>[];
  for (final segment in segments) {
    for (final row in objects(segment['barrage_list'])) {
      final style = switch (row['content_style']) {
        final String text when text.startsWith('{') => _style(text),
        _ => const <String, dynamic>{},
      };
      parsed.add(
        DanmakuComment.parse(
          source: 'tencent',
          time: (int.tryParse('${row['time_offset']}') ?? -1000) / 1000,
          text: row['content'],
          color: hexColor('#${style['color'] ?? ''}'),
          mode: DanmakuMode.scroll,
        ),
      );
    }
  }
  return sortedComments(parsed);
}

/// A comment's style; a malformed one only loses its colour.
Json _style(String text) {
  try {
    return object(jsonDecode(text));
  } on FormatException {
    return const {};
  }
}
