import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/app_log.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../core/service_configuration.dart';
import '../../domain/danmaku.dart';
import 'matching.dart';

/// Dandanplay: Bangumi mapping, then title search, then file matching.
class DandanplayDanmaku implements DanmakuSearch {
  DandanplayDanmaku(this.api, this.configuration);
  final ApiClient api;
  final ServiceConfiguration configuration;

  @override
  String get id => 'dandanplay';
  @override
  String get label => '弹弹play';

  @override
  String get description =>
      '先按 Bangumi 条目对应，再按番名和集数搜索，最后按文件匹配；包含弹弹play 关联的其他网站弹幕。';
  @override
  String? get unconfigured =>
      configuration.hasDandanplay ? null : '此版本没有弹弹play 应用凭证';

  (Uri, Map<String, String>) _signedRequest(String path) {
    if (!configuration.hasDandanplay) {
      throw StateError('此版本尚未启用弹弹play，请使用其他弹幕来源或已配置的应用版本。');
    }
    final appId = configuration.dandanplayAppId.trim();
    final appSecret = configuration.dandanplayAppSecret.trim();
    final uri = Uri.parse('https://api.dandanplay.net$path');
    final timestamp = '${DateTime.now().millisecondsSinceEpoch ~/ 1000}';
    final signature = base64Encode(
      sha256
          .convert(utf8.encode('$appId$timestamp${uri.path}$appSecret'))
          .bytes,
    );
    return (
      uri,
      {'X-AppId': appId, 'X-Timestamp': timestamp, 'X-Signature': signature},
    );
  }

  Future<Json> _request(
    String path, {
    Json? body,
    RequestCancellation? cancel,
  }) async {
    final (uri, headers) = _signedRequest(path);
    return body == null
        ? await api.map(uri, headers: headers, cancel: cancel)
        : await api.ask(uri, body, headers: headers, cancel: cancel);
  }

  @override
  Future<List<DanmakuCandidate>> search(String title) async =>
      _candidates(await _search(title));

  Future<List<Json>> _search(
    String title, {
    double? episode,
    RequestCancellation? cancel,
  }) async {
    final value = await _request(
      '/api/v2/search/episodes?anime=${Uri.encodeQueryComponent(title)}'
      '${episode == null ? '' : '&episode=${episode.toInt()}'}',
      cancel: cancel,
    );
    if (value['success'] != true) throw _refused('弹弹play搜索失败', value);
    return objects(value['animes'])
        .expand(
          (anime) => objects(anime['episodes']).map(
            (e) => {
              ...e,
              'animeTitle': anime['animeTitle'],
              'animeId': anime['animeId'],
            },
          ),
        )
        .toList();
  }

  @override
  Future<DanmakuMatch> match(
    DanmakuQuery query, {
    RequestCancellation? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final file = query.file;
    final DanmakuEpisode episode;
    try {
      episode = await query.episode();
    } catch (error) {
      // A missing catalogue episode must not prevent filename matching.
      if (file == null) rethrow;
      appLog.ignored('读取这一话的信息', error);
      return _found(await _matchFile(file, cancel: cancel));
    }
    cancel?.throwIfCancelled();
    var match = const DanmakuMatch.none('');
    try {
      match = await _matchBangumi(
        episode.subjectId,
        episode.number,
        special: episode.special,
        cancel: cancel,
      );
    } on RequestCancelled {
      rethrow;
    } on Object catch (error) {
      // Mapping availability is independent of episode search.
      appLog.ignored('查询弹弹play 的对应条目', error);
    }
    if (match.empty && !episode.special) {
      match = await _matchTitles(episode.names, episode.number, cancel: cancel);
    }
    if (match.empty && file != null) {
      match = await _matchFile(file, cancel: cancel);
    }
    return _found(match);
  }

  DanmakuMatch _found(DanmakuMatch match) =>
      match.empty ? const DanmakuMatch.none('未匹配到唯一章节') : match;

  Future<DanmakuMatch> _matchBangumi(
    int subjectId,
    double episode, {
    bool special = false,
    RequestCancellation? cancel,
  }) async {
    if (!episode.isFinite || episode <= 0) return const DanmakuMatch.none('');
    final value = await _request(
      '/api/v2/bangumi/bgmtv/$subjectId',
      cancel: cancel,
    );
    if (value['success'] != true) {
      throw _refused('弹弹play查询对应番剧失败', value);
    }
    final bangumi = object(value['bangumi']);
    bool matchesNumber(String raw) {
      if (!special) return episodeNumber(raw) == episode;
      final sp = _specialEpisodeNumber.firstMatch(raw.trim());
      return sp != null && double.tryParse(sp[1]!) == episode;
    }

    final candidates = objects(bangumi['episodes'])
        .where((item) => matchesNumber('${item['episodeNumber']}'))
        .where((item) => positiveId(item['episodeId']) != null)
        .map((item) => {...item, 'animeTitle': bangumi['animeTitle']})
        .toList();
    return _matched(candidates.length == 1 ? candidates.single : null, [
      ...candidates,
    ]);
  }

  static final _specialEpisodeNumber = RegExp(
    r'^(?:SP|S|OVA|OAD)\s*0*(\d+(?:\.\d+)?)$',
    caseSensitive: false,
  );
  static final _prefixEpisode = RegExp(r'^第\s*(\d+)\s*[話话集](?:\s|$)');

  Future<DanmakuMatch> _matchTitles(
    Iterable<String> names,
    double episode, {
    RequestCancellation? cancel,
  }) async {
    if (!episode.isFinite ||
        episode <= 0 ||
        episode != episode.roundToDouble()) {
      return const DanmakuMatch.none('');
    }
    final titles = names
        .map((name) => name.trim())
        .where((name) => name.length >= 2)
        .toSet();
    final normalized = titles.map(normalizedTitle).toSet();
    final candidates = <String, Json>{};
    for (final found in await Future.wait([
      for (final title in titles)
        _search(title, episode: episode, cancel: cancel),
    ])) {
      for (final item in found) {
        final id = positiveId(item['episodeId']);
        if (id != null) candidates[id] = item;
      }
    }
    final exact = candidates.values.where((item) {
      final prefix = _prefixEpisode.firstMatch('${item['episodeTitle']}');
      final number =
          episodeNumber('${item['episodeNumber'] ?? item['episodeTitle']}') ??
          (prefix == null ? null : double.tryParse(prefix[1]!));
      return normalized.contains(normalizedTitle('${item['animeTitle']}')) &&
          number == episode;
    }).toList();
    return _matched(
      exact.length == 1 ? exact.single : null,
      exact.isEmpty ? candidates.values : exact,
    );
  }

  Future<DanmakuMatch> _matchFile(
    DanmakuFile file, {
    RequestCancellation? cancel,
  }) async {
    var size = file.size;
    String? hash;
    if (!file.filenameOnly) {
      final path = file.path;
      final fingerprint = await Isolate.run(() => _fileFingerprint(path));
      cancel?.throwIfCancelled();
      hash = fingerprint.$1;
      size = fingerprint.$2;
    }
    final value = await _request(
      '/api/v2/match',
      cancel: cancel,
      body: {
        'fileName': p.basenameWithoutExtension(file.path),
        'fileHash': ?hash,
        if (size != null && size > 0) 'fileSize': size,
        'videoDuration': file.duration.isFinite && file.duration > 0
            ? file.duration.round()
            : 0,
        'matchMode': file.filenameOnly ? 'fileNameOnly' : 'hashAndFileName',
      },
    );
    if (value['success'] != true) {
      throw _refused('弹弹play匹配失败', value);
    }
    final matches = objects(value['matches']);
    if (value['isMatched'] == true && matches.length == 1) {
      final id = positiveId(matches.single['episodeId']);
      if (id == null) throw StateError('弹弹play返回的剧集信息无效');
      return DanmakuMatch.found(id);
    }
    return _matched(null, matches);
  }

  DanmakuMatch _matched(Json? unique, Iterable<Json> candidates) {
    if (unique != null) {
      return DanmakuMatch.found(positiveId(unique['episodeId'])!);
    }
    final list = _candidates(candidates);
    return list.isEmpty
        ? const DanmakuMatch.none('')
        : DanmakuMatch.suggested(list);
  }

  /// [rows] to choose from; one without an episode has no comments.
  List<DanmakuCandidate> _candidates(Iterable<Json> rows) => [
    for (final item in rows)
      if (positiveId(item['episodeId']) case final id?)
        DanmakuCandidate(
          locator: id,
          title: '${item['animeTitle'] ?? '候选番剧'}',
          subtitle: '${item['episodeTitle'] ?? item['episodeNumber'] ?? ''}',
        ),
  ];

  @override
  Future<List<DanmakuComment>> load(
    String locator, {
    RequestCancellation? cancel,
  }) async {
    final (uri, headers) = _signedRequest(
      '/api/v2/comment/${int.parse(locator)}?withRelated=true&chConvert=1',
    );
    final response = await api.send(uri, headers: headers, cancel: cancel);
    final payload = TransferableTypedData.fromList([response.bodyBytes]);
    return await Isolate.run(() => _parseDandanplay(payload));
  }
}

/// [failed], with the reason [answer] gives when it does.
StateError _refused(String failed, Json answer) =>
    StateError(switch (answer['errorMessage']) {
      final String reason when reason.trim().isNotEmpty => '$failed：$reason',
      _ => failed,
    });

List<DanmakuComment> _parseDandanplay(TransferableTypedData payload) {
  final value = object(
    jsonDecode(utf8.decode(payload.materialize().asUint8List())),
  );
  if (value['success'] == false) {
    throw _refused('弹弹play弹幕获取失败', value);
  }
  final rows = objects(value['comments']);
  return sortedComments(
    rows.map((c) {
      final fields = '${c['p']}'.split(',');
      return DanmakuComment.parse(
        source: 'dandanplay',
        time: double.tryParse(fields.first),
        mode: fields.length > 1
            ? danmakuMode(int.tryParse(fields[1]) ?? 1)
            : DanmakuMode.scroll,
        color: fields.length > 2
            ? (int.tryParse(fields[2]) ?? 0xffffff) & 0xffffff
            : null,
        text: c['m'],
      );
    }),
  );
}

Future<(String, int)> _fileFingerprint(String path) async {
  const maxBytes = 16 * 1024 * 1024;
  const chunkBytes = 256 * 1024;
  final file = File(path);
  final handle = await file.open();
  try {
    final output = _DigestSink();
    final input = md5.startChunkedConversion(output);
    var remaining = maxBytes;
    while (remaining > 0) {
      final chunk = await handle.read(
        remaining < chunkBytes ? remaining : chunkBytes,
      );
      if (chunk.isEmpty) break;
      input.add(chunk);
      remaining -= chunk.length;
    }
    input.close();
    return (output.value!.toString(), await file.length());
  } finally {
    await handle.close();
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {
    // Nothing to flush.
    return;
  }
}
