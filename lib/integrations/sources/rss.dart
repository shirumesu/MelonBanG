import 'dart:convert';
import 'dart:isolate';

import 'package:html/parser.dart' as html;
import 'package:xml/xml.dart';

import '../../core/json.dart';
import '../../core/network.dart';
import '../../core/web_address.dart';
import '../../domain/resource_title.dart';
import '../../domain/sources.dart';
import '../../domain/torrent_identity.dart';
import 'mirrors.dart';
import 'rule_engine.dart' show resolveLink;

final _mikanAnUl = RegExp(r'an-ul[\s\S]*?</ul>');
final _mikanLeftbar = RegExp(r'leftbar-nav[\s\S]*?</ul>');
final _magnetPattern = RegExp(r'magnet:\?[^\s<>"\x27]+');
final _sha1Hex = RegExp(r'^[0-9a-fA-F]{40}$');

/// Keyed by the series page, which a search reads once however many of its
/// keywords find the series.
final _mikanSeries =
    Expando<Future<(List<TorrentRelease>, List<(Object, StackTrace)>)>>(
      'mikanSeries',
    );

/// Torrent index sites read through RSS search feeds. An optional `metadata`
/// step names a known page parser that adds release groups and sizes.
class RssEngine implements TorrentSourceEngine {
  RssEngine(this.api, this.instance);
  final ApiClient api;
  final SourceInstance instance;

  late final _mirrors = Mirrors(instance.baseUrls);
  @override
  String get currentBase => _mirrors.current;
  Json get _metadata => object(instance.config['metadata']);

  Uri _address(Json step, String keyword, [String? base]) =>
      Uri.parse(base ?? currentBase).resolve(
        '${step['url']}'.replaceAll(
          '{query}',
          Uri.encodeQueryComponent(keyword),
        ),
      );

  /// With [end], only up to where it matches.
  Future<String> _read(
    Uri uri,
    Json step,
    String accept, {
    Pattern? end,
    RequestCancellation? cancel,
  }) async {
    final headers = {
      'Accept': accept,
      ...object(step['headers']).map((k, v) => MapEntry(k, '$v')),
    };
    if (end != null) {
      return await api.head(uri, end, headers: headers, cancel: cancel);
    }
    final response = await api.send(uri, cancel: cancel, headers: headers);
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }

  @override
  Future<List<TorrentRelease>> search(
    String keyword, {
    RequestCancellation? cancel,
  }) async {
    final step = object(instance.config['search']);
    // Parsed in here so a mirror answering with a challenge page fails like one
    // that is down.
    return await _mirrors.read((base) async {
      final uri = _address(step, keyword, base);
      return await _releases(
        _rss,
        await _read(
          uri,
          step,
          'application/rss+xml,application/xml,text/xml',
          cancel: cancel,
        ),
        uri,
      );
    }, cancel: cancel);
  }

  @override
  Stream<List<TorrentRelease>> metadata(
    String keyword, {
    Map<Uri, Future<String>>? pages,
    RequestCancellation? cancel,
  }) async* {
    final step = _metadata;
    if (step.isEmpty) return;
    final shared = pages ?? {};
    Future<String> page(Uri uri, {Pattern? end}) => shared.putIfAbsent(
      uri,
      () => _read(uri, step, 'text/html', end: end, cancel: cancel),
    );
    Future<String> feed(Uri uri) => shared.putIfAbsent(
      uri,
      () => _read(
        uri,
        step,
        'application/rss+xml,application/xml,text/xml',
        cancel: cancel,
      ),
    );
    final uri = _address(step, keyword);
    switch (step['parser']) {
      case 'dmhy':
        yield await _releases(dmhyMetadata, await page(uri), uri);
      case 'mikan':
        // Mikan can take longer than the request timeout for a whole search
        // page, but the series list and a series' group list sit in the first
        // 15 KB, so only that is read. A group's feed holds all its releases,
        // past the search feed's 100. One series failing holds back none of the
        // others; the first failure is thrown once all have arrived.
        final series = await _parse(
          mikanSeriesPages,
          await page(uri, end: _mikanAnUl),
          uri,
        );
        Object? failure;
        StackTrace? failureStack;
        void remember(Object error, StackTrace stackTrace) {
          cancel?.throwIfCancelled();
          if (failure == null) {
            failure = error;
            failureStack = stackTrace;
          }
        }

        yield* Stream.fromFutures(
          series.map((address) {
            final seriesPage = page(address, end: _mikanLeftbar);
            final read = _mikanSeries[seriesPage] ??= _mikanSeriesReleases(
              seriesPage,
              address,
              feed,
            );
            return read
                .then((result) {
                  final (rows, failures) = result;
                  for (final (error, stackTrace) in failures) {
                    remember(error, stackTrace);
                  }
                  return rows;
                })
                .catchError((Object error, StackTrace stackTrace) {
                  remember(error, stackTrace);
                  return const <TorrentRelease>[];
                });
          }),
        );
        if (failure case final error?) {
          Error.throwWithStackTrace(error, failureStack!);
        }
      default:
        throw FormatException('该资源站需要更新应用', step['parser']);
    }
  }
}

/// [parse] must be a top-level function, so the isolate gets only the text.
Future<T> _parse<T>(T Function(String, Uri) parse, String body, Uri base) =>
    Isolate.run(() => parse(body, base));

/// Like [_parse], and works out each release's identity and title annotations
/// there too, so the UI isolate only looks them up.
Future<List<TorrentRelease>> _releases(
  List<TorrentRelease> Function(String, Uri) parse,
  String body,
  Uri base,
) async {
  final (rows, identities, described) = await Isolate.run(() {
    final rows = parse(body, base);
    return (
      rows,
      torrentIdentities(rows.map((row) => row.locator)),
      describeReleases(rows),
    );
  });
  keepIdentities(identities);
  keepDescribed(described);
  return rows;
}

/// A group whose feed fails is returned as a failure; the others still count.
Future<(List<TorrentRelease>, List<(Object, StackTrace)>)> _mikanSeriesReleases(
  Future<String> seriesPage,
  Uri address,
  Future<String> Function(Uri) feed,
) async {
  final groups = await _parse(mikanGroups, await seriesPage, address);
  final bangumi = address.pathSegments.last;
  final failures = <(Object, StackTrace)>[];
  final fetched = await Future.wait([
    for (final (group, name) in groups)
      feed(address.resolve('/RSS/Bangumi?bangumiId=$bangumi&subgroupid=$group'))
          .then<(String?, String)?>(
            (body) => (name, body),
            onError: (Object error, StackTrace stackTrace) {
              failures.add((error, stackTrace));
              return null;
            },
          ),
  ]);
  final (rows, failed) = await _creditedReleases(
    fetched.nonNulls.toList(),
    address,
  );
  return (
    rows,
    [
      ...failures,
      for (final (error, stackTrace) in failed)
        (error, StackTrace.fromString(stackTrace)),
    ],
  );
}

/// Like [_releases], for a series' group feeds.
Future<(List<TorrentRelease>, List<(Object, String)>)> _creditedReleases(
  List<(String?, String)> feeds,
  Uri base,
) async {
  if (feeds.isEmpty) {
    return (const <TorrentRelease>[], const <(Object, String)>[]);
  }
  final (rows, failed, identities, described) = await Isolate.run(() {
    final rows = <TorrentRelease>[];
    final failed = <(Object, String)>[];
    for (final (group, body) in feeds) {
      try {
        rows.addAll(_credited(group, body, base));
      } on Object catch (error, stackTrace) {
        failed.add((error, '$stackTrace'));
      }
    }
    return (
      rows,
      failed,
      torrentIdentities(rows.map((row) => row.locator)),
      describeReleases(rows),
    );
  });
  keepIdentities(identities);
  keepDescribed(described);
  return (rows, failed);
}

List<TorrentRelease> _credited(String? group, String body, Uri base) => [
  for (final row in parseRss(body, base: base))
    if (group == null)
      row
    else
      row.enrich(
        TorrentRelease(
          title: row.title,
          locator: row.locator,
          releaseGroups: [group],
        ),
      ),
];

List<TorrentRelease> _rss(String body, Uri base) => parseRss(body, base: base);

List<TorrentRelease> parseRss(String xml, {required Uri base}) {
  final document = XmlDocument.parse(xml);
  if (document.rootElement.name.local != 'rss') {
    throw const FormatException('资源站返回的内容无法读取');
  }
  return [
    for (final item in document.findAllElements('item'))
      ?_rssRelease(item, base),
  ];
}

TorrentRelease? _rssRelease(XmlElement item, Uri base) {
  final locator = _rssLocator(item, base);
  if (locator == null) return null;
  return TorrentRelease(
    title: item.getElement('title')?.innerText.trim() ?? '未命名资源',
    locator: locator,
    publishedAt:
        item.getElement('pubDate')?.innerText ??
        item.getElement('torrent')?.getElement('pubDate')?.innerText,
    sizeBytes: int.tryParse(
      item.getElement('enclosure')?.getAttribute('length') ?? '',
    ),
    sizeLabel: _childText(item, 'size'),
    detailUrl: _webPage(base, item.getElement('link')?.innerText.trim()),
  );
}

String? _rssLocator(XmlElement item, Uri base) {
  final enclosure = item.getElement('enclosure');
  var raw = switch (enclosure?.getAttribute('url')?.trim()) {
    final url?
        when url.isNotEmpty &&
            (_isTorrentLocator(url) ||
                enclosure?.getAttribute('type') ==
                    'application/x-bittorrent') =>
      url,
    _ => null,
  };
  if (raw == null) {
    final magnet = _magnetPattern.firstMatch(item.innerText)?.group(0);
    if (magnet != null) {
      raw = magnet;
    } else {
      final link = item.getElement('link')?.innerText.trim();
      if (_isTorrentLocator(link)) raw = link;
    }
  }
  if (raw == null) return null;
  if (raw.startsWith('magnet:')) return raw;
  // Nyaa names its .torrent files by number and states the info hash
  // apart; as a magnet the release merges with other sites' copies.
  final hash = _childText(item, 'infoHash');
  if (hash != null && _sha1Hex.hasMatch(hash)) {
    return 'magnet:?xt=urn:btih:${hash.toLowerCase()}';
  }
  return resolveLink(base, raw)?.toString();
}

String? _childText(XmlElement item, String name) => item.childElements
    .where((e) => e.name.local == name)
    .firstOrNull
    ?.innerText
    .trim();

/// Null unless a web page: release pages open in the browser, and a feed's link
/// may be anything.
String? _webPage(Uri base, String? link) {
  final page = link == null ? null : resolveLink(base, link);
  return page != null && page.isWebAddress ? page.toString() : null;
}

bool _isTorrentLocator(String? value) {
  if (value == null) return false;
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'magnet' || uri.path.toLowerCase().endsWith('.torrent'));
}

List<TorrentRelease> dmhyMetadata(String body, Uri base) {
  final document = html.parse(body);
  final result = <TorrentRelease>[];
  for (final row in document.querySelectorAll('#topic_list tbody tr')) {
    final title = row.querySelector('td.title a[href*="/topics/view/"]');
    final magnet = row.querySelector('a[href^="magnet:"]')?.attributes['href'];
    if (title == null || magnet == null) continue;
    final cells = row.querySelectorAll('td');
    result.add(
      TorrentRelease(
        title: title.text.trim(),
        locator: magnet,
        releaseGroups: row
            .querySelectorAll('td.title a[href*="/team_id/"]')
            .map((e) => e.text.trim())
            .where((e) => e.isNotEmpty)
            .toSet()
            .toList(),
        sizeLabel: cells.length > 4 ? cells[4].text.trim() : null,
        detailUrl: _webPage(base, title.attributes['href']),
      ),
    );
  }
  return result;
}

List<Uri> mikanSeriesPages(String body, Uri base) => html
    .parse(body)
    .querySelectorAll('.an-ul a[href^="/Home/Bangumi/"]')
    .map((e) => base.resolve(e.attributes['href']!))
    .toSet()
    .toList();

/// The name is null for 202, 生肉/不明字幕, where Mikan files releases of no known
/// group.
List<(String, String?)> mikanGroups(String body, Uri _) => [
  for (final link
      in html
          .parse(body)
          .querySelectorAll('.leftbar-nav a.subgroup-name[data-anchor]'))
    if (link.attributes['data-anchor']!.replaceFirst('#', '') case final id
        when id.isNotEmpty)
      (id, id == '202' ? null : link.text.trim()),
];
