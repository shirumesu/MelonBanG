import 'dart:convert';
import 'dart:isolate';

import 'package:html/parser.dart' as html;
import 'package:xml/xml.dart';

import '../../core/app_log.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../core/web_address.dart';
import '../../domain/resource_title.dart';
import '../../domain/sources.dart';
import '../../domain/torrent_identity.dart';

final _mikanAnUl = RegExp(r'an-ul[\s\S]*?</ul>');
final _mikanLeftbar = RegExp(r'leftbar-nav[\s\S]*?</ul>');
final _magnetPattern = RegExp(r'magnet:\?[^\s<>"\x27]+');
final _sha1Hex = RegExp(r'^[0-9a-fA-F]{40}$');

/// A Mikan series' releases and its groups' failures, keyed by the series
/// page a search reads once however many of its keywords find the series.
final _mikanSeries =
    Expando<Future<(List<TorrentRelease>, List<(Object, StackTrace)>)>>(
      'mikanSeries',
    );

/// Torrent index sites read through RSS search feeds. An optional `metadata`
/// step names a known page parser that adds release groups and sizes.
class RssEngine implements TorrentSourceEngine {
  RssEngine(this.api, this.instance);
  final ApiClient api;
  @override
  final SourceInstance instance;

  /// The mirror that answered last; the first one until then.
  String? _base;
  @override
  String get currentBase => _base ?? instance.baseUrls.firstOrNull ?? '';
  Json get _metadata => object(instance.config['metadata']);

  Uri _address(Json step, String keyword, [String? base]) =>
      Uri.parse(base ?? currentBase).resolve(
        '${step['url']}'.replaceAll(
          '{query}',
          Uri.encodeQueryComponent(keyword),
        ),
      );

  /// [uri]'s text, or with [end] only up to where it matches.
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
    // A mirror that fails or answers with something else than a feed (a
    // challenge page) hands over to the next; the last failure is reported.
    Object? failure;
    StackTrace? failureStack;
    for (final base in {?_base, ...instance.baseUrls}) {
      final uri = _address(step, keyword, base);
      try {
        final releases = await _releases(
          _rss,
          await _read(
            uri,
            step,
            'application/rss+xml,application/xml,text/xml',
            cancel: cancel,
          ),
          uri,
        );
        _base = base;
        return releases;
      } on Object catch (error, stackTrace) {
        cancel?.throwIfCancelled();
        appLog.ignored('从 ${uri.host} 读取资源', error, stackTrace);
        failure = error;
        failureStack = stackTrace;
      }
    }
    if (failure != null) {
      Error.throwWithStackTrace(failure, failureStack!);
    }
    throw const FormatException('资源站返回的内容无法读取');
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
        // Mikan can be slow (2026-10-27: about 10 KB/s for a 530 KB search
        // page, past the request timeout), but the series list and a series'
        // group list sit in the first 15 KB, so only that is read. Each
        // group's feed holds all its releases, past the search feed's 100
        // (2026-10-21: 二十世纪电气目录 lost a group's first two episodes).
        // Series publish as they arrive, one failing holds back none of the
        // others, and the first failure is thrown once all have arrived.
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

/// Parses a feed or page off the UI isolate: a whole-subject search reads
/// many large ones at once. [parse] must be a top-level function, so the
/// closure carries nothing but the text.
Future<T> _parse<T>(T Function(String, Uri) parse, String body, Uri base) =>
    Isolate.run(() => parse(body, base));

/// Parses releases like [_parse], along with what a search works out from
/// each: its identity and title annotations, which the UI isolate then only
/// looks up. Working them out there stalled it for a page of releases.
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

/// Reads every group feed of the Mikan series at [address]; a group whose
/// feed fails to load or parse is listed with its failure, the others still
/// count.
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

/// Parses group feeds in one isolate, crediting each release to its group,
/// like [_releases]; a feed that does not parse is returned as a failure.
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

/// The magnet or .torrent address of feed [item], resolved against [base].
String? _rssLocator(XmlElement item, Uri base) {
  final attachment = item.getElement('enclosure');
  final enclosure = attachment?.getAttribute('url')?.trim();
  var raw =
      _isTorrentLocator(enclosure) ||
          attachment?.getAttribute('type') == 'application/x-bittorrent'
      ? enclosure
      : null;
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
  return switch (Uri.tryParse(raw)) {
    final uri? => base.resolveUri(uri).toString(),
    null => null,
  };
}

String? _childText(XmlElement item, String name) => item.childElements
    .where((e) => e.name.local == name)
    .firstOrNull
    ?.innerText
    .trim();

/// [link] resolved against [base] when it is a web page: release pages
/// open in the browser, and a feed's link may be anything.
String? _webPage(Uri base, String? link) {
  final uri = link == null ? null : Uri.tryParse(link);
  if (uri == null) return null;
  final page = base.resolveUri(uri);
  return page.isWebAddress ? page.toString() : null;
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

/// A Mikan series page's groups as (id, name), from the list at its top.
/// The name is null for 202, 生肉/不明字幕, where Mikan files releases of no
/// known group.
List<(String, String?)> mikanGroups(String body, Uri _) => [
  for (final link
      in html
          .parse(body)
          .querySelectorAll('.leftbar-nav a.subgroup-name[data-anchor]'))
    if (link.attributes['data-anchor']!.replaceFirst('#', '') case final id
        when id.isNotEmpty)
      (id, id == '202' ? null : link.text.trim()),
];
