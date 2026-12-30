import 'dart:convert';

import '../../core/json.dart';
import '../../core/network.dart';
import '../../domain/sources.dart';
import 'rule_engine.dart';

const _noAddress = '视频源的网页里没有播放地址';

/// Static HTML/JSON pages described by CSS, JSONPath or regex extraction
/// steps (`search`, `detail`, optional `play` and `extract`).
class SelectorEngine extends HttpRuleEngine implements OnlineSourceEngine {
  SelectorEngine(super.api, super.instance);

  @override
  Future<List<SourceSubject>> searchSubjects(
    String name, {
    RequestCancellation? cancel,
  }) => searchWithFallbacks(name, (query) async {
    final step = object(config['search']);
    final (body, uri) = await request(step, {'query': query}, cancel: cancel);
    return [
      for (final row in rows(body, step, uri))
        if (('${row['title'] ?? ''}', row['id'] ?? row['url'])
            case (final title, final id?) when title.isNotEmpty)
          SourceSubject(
            id: '$id',
            title: title,
            year: int.tryParse('${row['year'] ?? ''}'),
            episodeTotal: int.tryParse('${row['episodeTotal'] ?? ''}'),
            data: row,
          ),
    ];
  });

  @override
  Future<List<SourceEpisode>> episodes(
    SourceSubject subject, {
    RequestCancellation? cancel,
  }) async {
    final step = object(config['detail']);
    final (body, uri) = await request(step, {
      ...subject.data,
      'id': subject.id,
    }, cancel: cancel);
    return [
      for (final row in rows(body, step, uri))
        // One without a link is yet to come.
        if ((row['label'] ?? row['title'], row['url']) case (
          final label?,
          final url?,
        ))
          SourceEpisode(
            label: '$label',
            line: '${row['line'] ?? '默认线路'}',
            ref: StreamRef(instance.id, {
              'subjectId': subject.id,
              'episodeLabel': label,
              'line': row['line'] ?? '默认线路',
              'url': url,
            }),
          ),
    ];
  }

  @override
  Future<ResolvedStream> resolve(
    StreamRef ref, {
    RequestCancellation? cancel,
  }) async {
    final address = ref.data['url'] as String;
    final configured = object(config['play']);
    final step = configured.isEmpty ? {'url': address} : configured;
    final (body, uri) = await request(step, {
      ...ref.data,
      'url': address,
    }, cancel: cancel);
    final media = resolveLink(uri, decoded(playerAddress(body, step)));
    if (media == null) throw StateError(_noAddress);
    return stream('$media', ref);
  }

  String playerAddress(String body, Json step) =>
      '${extract(body, config['extract'] ?? step['extract']) ?? ''}';
}

/// MacCMS HTML themes, whose play pages embed a `player_xxx = {...}` object.
class MaccmsHtmlEngine extends SelectorEngine {
  MaccmsHtmlEngine(super.api, super.instance);

  @override
  String playerAddress(String body, Json step) {
    final match = RegExp(r'player_\w+\s*=\s*(\{[^\n]+?\})\s*[;\n<]')
        .firstMatch(body);
    if (match == null) throw StateError(_noAddress);
    final player = object(jsonDecode(match[1]!));
    var address = '${player['url'] ?? ''}';
    if ('${player['encrypt']}' == '2') {
      address = utf8.decode(base64.decode(address));
    }
    if ('${player['encrypt']}' == '1' || '${player['encrypt']}' == '2') {
      address = unescapeAddress(address);
    }
    return address;
  }
}
