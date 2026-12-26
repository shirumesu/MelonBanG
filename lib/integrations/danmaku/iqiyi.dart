import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import '../../core/json.dart';
import '../../core/network.dart';
import '../../domain/chinese_script.dart';
import '../../domain/danmaku.dart';
import 'matching.dart';

final _iqiyiChannel = RegExp('^(动漫|电影)');
final _iqiyiYear = RegExp(r'^\d{4}');

/// iQIYI: automatic matching takes an album of the same title and season,
/// dubs aside; locators are `tvid=…` with the episode's length in seconds,
/// which sets how many five-minute comment files there are. Comments of a
/// whole episode, members-only ones included, are public.
class IqiyiDanmaku implements DanmakuSearch {
  IqiyiDanmaku(this.api);
  final ApiClient api;

  @override
  String get id => 'iqiyi';
  @override
  String get label => '爱奇艺';

  @override
  String get description =>
      '爱奇艺正版番剧的弹幕，自动匹配同名同季的正片，不含配音版；'
      '也可以在播放器的弹幕页搜索。';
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
    final titles = searchTitles(episode);
    final wanted = titles.map(seasonedTitle).toSet();
    final albums = <String, _Album>{};
    for (final found in await Future.wait(
      titles
          .map(simplifiedChinese)
          .toSet()
          .map((title) => _search(title, cancel: cancel)),
    )) {
      for (final album in found) {
        if (!dubbedTitle.hasMatch(album.title) &&
            wanted.contains(seasonedTitle(album.title))) {
          albums[album.id] = album;
        }
      }
    }
    if (albums.length != 1) return const DanmakuMatch.none('未匹配到爱奇艺番剧');
    final locators = {
      for (final row in await _episodes(albums.values.single, cancel: cancel))
        if (row.number == episode.number) row.locator,
    };
    return locators.length == 1
        ? DanmakuMatch.found(locators.single)
        : const DanmakuMatch.none('未匹配到爱奇艺章节');
  }

  @override
  Future<List<DanmakuCandidate>> search(String title) async => [
    for (final album in await _search(simplifiedChinese(title)))
      DanmakuCandidate(
        title: album.title,
        subtitle: [?album.year, ?album.progress].join('  '),
        open: () async => [
          for (final row in await _episodes(album))
            DanmakuCandidate(title: row.name, locator: row.locator),
        ],
      ),
  ];

  /// The albums, series and films, a search for [query] finds on iQIYI
  /// itself. The web search lays results out as templates: 101 holds one
  /// series, 112 a row of them; the rest are clips (108), shows with nothing
  /// to play (104) and the like.
  Future<List<_Album>> _search(
    String query, {
    RequestCancellation? cancel,
  }) async {
    final value = await api.map(
      Uri.https('mesh.if.iqiyi.com', '/portal/lw/search/homePageV3', {
        'key': query,
        'pageNum': '1',
        'pageSize': '25',
      }),
      cancel: cancel,
    );
    return [
      for (final template in objects(object(value['data'])['templates']))
        for (final row in switch (template['template']) {
          101 => [object(template['albumInfo'])],
          112 => objects(template['intentAlbumInfos']),
          _ => const <Json>[],
        })
          ?_Album.from(row),
    ];
  }

  /// [album]'s main episodes, a film being its one video.
  Future<List<({double? number, String name, String locator})>> _episodes(
    _Album album, {
    RequestCancellation? cancel,
  }) async {
    if (album.film) {
      return [(number: 1, name: album.title, locator: 'tvid=${album.id}')];
    }
    final rows = <({double? number, String name, String locator})>[];
    for (var page = 1; page <= 20; page++) {
      final data = object(
        (await api.map(
          Uri.https('pcw-api.iqiyi.com', '/albums/album/avlistinfo', {
            'aid': album.id,
            'page': '$page',
            'size': '200',
          }),
          cancel: cancel,
        ))['data'],
      );
      for (final item in objects(data['epsodelist'])) {
        if (item['contentType'] != 1 || positiveId(item['tvId']) == null) {
          continue;
        }
        final seconds = _seconds('${item['duration'] ?? ''}');
        rows.add((
          number: switch (item['order']) {
            final num order => order.toDouble(),
            _ => null,
          },
          name: '${item['name'] ?? '第 ${item['order']} 集'}',
          locator: [
            'tvid=${item['tvId']}',
            if (seconds != null) 'duration=$seconds',
          ].join('&'),
        ));
      }
      if (data['hasMore'] != true) break;
    }
    return rows;
  }

  @override
  Future<List<DanmakuComment>> load(
    String locator, {
    RequestCancellation? cancel,
  }) async {
    final fields = Uri.splitQueryString(locator);
    final tvid = positiveId(fields['tvid'] ?? locator);
    if (tvid == null || tvid.length < 4) {
      throw const FormatException('请输入爱奇艺的 tvid');
    }
    final seconds = int.tryParse(fields['duration'] ?? '');
    // One file per five minutes; without a known length, read on until one
    // is missing.
    Future<Uint8List?> part(int index) async {
      final response = await api.send(
        Uri.https(
          'cmts.iqiyi.com',
          '/bullet/${tvid.substring(tvid.length - 4, tvid.length - 2)}'
              '/${tvid.substring(tvid.length - 2)}/${tvid}_300_$index.z',
        ),
        acceptedStatuses: const {404},
        cancel: cancel,
      );
      return response.statusCode == 404 ? null : response.bodyBytes;
    }

    final rawParts = seconds != null && seconds > 0
        ? (await fetchParts(
            (seconds / 300).ceil(),
            (index) => part(index + 1),
            cancel: cancel,
          )).nonNulls.toList()
        : await _fetchUntilEnd(part, cancel: cancel);
    if (rawParts.isEmpty) return const [];
    return await _decodeIqiyi([
      for (final bytes in rawParts) TransferableTypedData.fromList([bytes]),
    ]);
  }

  /// Fetches unknown-length episodes in parallel waves of 4 until a 404 stops.
  Future<List<Uint8List>> _fetchUntilEnd(
    Future<Uint8List?> Function(int index) part, {
    RequestCancellation? cancel,
  }) async {
    final parts = <Uint8List>[];
    const wave = 4;
    for (var start = 1; start <= 40; start += wave) {
      cancel?.throwIfCancelled();
      final end = start + wave - 1 <= 40 ? start + wave - 1 : 40;
      final outcomes = await Future.wait([
        for (var i = start; i <= end; i++)
          part(i).then<({Uint8List? bytes, Object? error, StackTrace? stack})>(
            (bytes) => (bytes: bytes, error: null, stack: null),
            onError: (Object error, StackTrace stack) =>
                (bytes: null, error: error, stack: stack),
          ),
      ]);
      for (final outcome in outcomes) {
        if (outcome.error case final error?) {
          if (error is RequestCancelled || parts.isEmpty) {
            Error.throwWithStackTrace(error, outcome.stack!);
          }
          return parts;
        }
        if (outcome.bytes == null) return parts;
        parts.add(outcome.bytes!);
      }
    }
    return parts;
  }
}

/// Inflates and parses the bullet files in one isolate, sorted. A file that
/// does not inflate is lost on its own; when none does, the last failure is
/// thrown. Top-level, so the isolate gets only the bytes.
Future<List<DanmakuComment>> _decodeIqiyi(
  List<TransferableTypedData> payloads,
) async {
  final (comments, failure) = await Isolate.run(() {
    final texts = <String>[];
    (Object, String)? failure;
    for (final payload in payloads) {
      try {
        final compressed = payload.materialize().asUint8List();
        texts.add(utf8.decode(zlib.decode(compressed), allowMalformed: true));
      } on Object catch (error, stackTrace) {
        failure = (error, '$stackTrace');
      }
    }
    return (
      texts.isEmpty ? null : sortedComments(texts.expand(_parse)),
      failure,
    );
  });
  if (comments != null) return comments;
  final (error, stackTrace) = failure!;
  Error.throwWithStackTrace(error, StackTrace.fromString(stackTrace));
}

/// A bullet file's comments.
Iterable<DanmakuComment?> _parse(String text) sync* {
  final XmlDocument document;
  try {
    document = XmlDocument.parse(text);
  } on XmlException {
    return; // One broken file loses only its five minutes.
  }
  for (final bullet in document.findAllElements('bulletInfo')) {
    String field(String name) =>
        bullet.getElement(name)?.innerText.trim() ?? '';
    yield DanmakuComment.parse(
      source: 'iqiyi',
      time: double.tryParse(field('showTime')),
      text: field('content'),
      color: hexColor('#${field('color')}'),
      mode: DanmakuMode.scroll,
    );
  }
}

/// `24:09` or `1:02:03` in seconds.
int? _seconds(String text) {
  final parts = text.split(':').map(int.tryParse).toList();
  if (parts.isEmpty || parts.length > 3 || parts.contains(null)) return null;
  return parts.fold<int>(0, (total, part) => total * 60 + part!);
}

class _Album {
  const _Album({
    required this.id,
    required this.title,
    required this.film,
    this.progress,
    this.year,
  });

  /// An animation or film on iQIYI itself, from a search row; null for
  /// another site's entry. A qipu id ending in 01 is an album, one ending
  /// in 00 a single video, as a film is.
  static _Album? from(Json row) {
    final id = positiveId(row['qipuId']);
    final site = row['siteId'];
    if (id == null ||
        (site != null && site != 'iqiyi') ||
        !_iqiyiChannel.hasMatch('${row['channel']}')) {
      return null;
    }
    final film = id.endsWith('00');
    if (!film && !id.endsWith('01')) return null;
    // `28集全` or `更新至12集`; a film's is its rating.
    final status = row['subscriptContent'];
    // A series row dates itself in `year`, a row of a list in `superscript`.
    final year = object(row['year'])['value'] ?? row['superscript'];
    return _Album(
      id: id,
      title: '${row['title']}'.trim(),
      film: film,
      progress: status is String && status.contains('集') ? status : null,
      year: year == null ? null : _iqiyiYear.firstMatch('$year')?[0],
    );
  }

  final String id;
  final String title;

  /// A single video, whose album id is its tvid.
  final bool film;
  final String? progress;
  final String? year;
}
