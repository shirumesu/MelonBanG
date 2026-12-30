import 'dart:convert';
import 'dart:isolate';

import 'network.dart';

final _lineBreak = RegExp(r'\r?\n');
final _resolution = RegExp(r'RESOLUTION=(\d+)x(\d+)');
final _uriAttr = RegExp('URI="([^"]+)"');

/// The lines of a playlist that say something: blank ones mean nothing, and
/// some sites indent theirs, which would read as a segment.
Iterable<String> _linesOf(String text) => text
    .split(_lineBreak)
    .map((line) => line.trim())
    .where((line) => line.isNotEmpty);

Future<String> _read(
  ApiClient api,
  Uri uri,
  Map<String, String> headers,
  RequestCancellation? cancel,
) async {
  final response = await api.send(uri, headers: headers, cancel: cancel);
  final text = utf8.decode(response.bodyBytes).trimLeft();
  if (!text.startsWith('#EXTM3U')) {
    throw StateError('视频源返回的播放清单无效');
  }
  return text;
}

/// Follows master playlists to a media playlist and rewrites every URI as
/// absolute. With [filter], drops discontinuity blocks served from a foreign
/// directory (inserted advertisements).
Future<(String, Uri)> fetchPlaylist(
  ApiClient api,
  Uri uri,
  Map<String, String> headers, {
  bool filter = false,
  RequestCancellation? cancel,
}) async {
  var current = uri;
  for (var depth = 0; depth < 4; depth++) {
    final text = await _read(api, current, headers, cancel);
    final lines = _linesOf(text);
    if (lines.any((line) => line.startsWith('#EXT-X-STREAM-INF'))) {
      final next = lines.where((line) => !line.startsWith('#')).firstOrNull;
      if (next == null) throw StateError('视频源的播放清单里没有视频');
      current = current.resolve(next);
      continue;
    }
    final base = current;
    final rendered = text.length > 32768
        ? await Isolate.run(() => _renderPlaylist(text, base, filter: filter))
        : _renderPlaylist(text, base, filter: filter);
    cancel?.throwIfCancelled();
    return (rendered, current);
  }
  throw StateError('视频源返回的播放清单无效');
}

/// The picture size a master playlist states for its first variant, the
/// one [fetchPlaylist] follows; null for a media playlist, which states
/// none.
Future<({int width, int height})?> playlistResolution(
  ApiClient api,
  Uri uri,
  Map<String, String> headers, {
  RequestCancellation? cancel,
}) async {
  final text = await _read(api, uri, headers, cancel);
  final variant = _linesOf(text)
      .where((line) => line.startsWith('#EXT-X-STREAM-INF'))
      .firstOrNull;
  if (variant == null) return null;
  final size = _resolution.firstMatch(variant);
  if (size == null) return null;
  return (width: int.parse(size[1]!), height: int.parse(size[2]!));
}

String _renderPlaylist(String text, Uri base, {required bool filter}) =>
    filter ? _filterPlaylist(text, base) : _absolutePlaylist(text, base);

String _rewriteLine(String line, Uri base) {
  if (!line.startsWith('#')) return base.resolve(line).toString();
  if (!line.contains('URI="')) return line;
  return line.replaceAllMapped(
    _uriAttr,
    (match) => 'URI="${base.resolve(match[1]!)}"',
  );
}

String _absolutePlaylist(String text, Uri base) =>
    [for (final line in _linesOf(text)) _rewriteLine(line, base)].join('\n');

String _filterPlaylist(String text, Uri base) {
  // Split on the tag's own lines: #EXT-X-DISCONTINUITY-SEQUENCE shares its
  // prefix and belongs to the block it heads.
  final blocks = <List<String>>[[]];
  for (final line in _linesOf(text)) {
    if (line == '#EXT-X-DISCONTINUITY') {
      blocks.add([]);
    } else {
      blocks.last.add(line);
    }
  }
  final directory = base.resolve('.').path;
  final kept = <String>[];
  var hasEndList = false;
  var hasVideo = false;
  for (final (index, lines) in blocks.indexed) {
    final rewritten = <String>[];
    var allLocal = true;
    var hasSegments = false;
    for (final line in lines) {
      if (line.startsWith('#EXT-X-ENDLIST')) {
        hasEndList = true;
        continue;
      }
      if (!line.startsWith('#')) {
        hasSegments = true;
        if (!base.resolve(line).path.startsWith(directory)) allLocal = false;
      }
      rewritten.add(_rewriteLine(line, base));
    }
    // Content segments may use a separate CDN host from the playlist.
    if (!hasSegments || allLocal) {
      hasVideo |= hasSegments;
      kept.add(rewritten.join('\n'));
    } else if (index == 0) {
      // An advertisement before the first discontinuity still follows the
      // playlist's own tags.
      final header = lines
          .takeWhile(
            (line) => line.startsWith('#') && !line.startsWith('#EXTINF'),
          )
          .map((line) => _rewriteLine(line, base))
          .join('\n');
      kept.add(header);
    }
  }
  if (!hasVideo) throw StateError('去掉广告后没有剩下正片');
  final body = kept.join('\n#EXT-X-DISCONTINUITY\n');
  return hasEndList ? '$body\n#EXT-X-ENDLIST\n' : '$body\n';
}
