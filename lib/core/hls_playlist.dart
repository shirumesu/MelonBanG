import 'dart:convert';

import 'network.dart';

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
    final response = await api.send(current, headers: headers, cancel: cancel);
    final text = utf8.decode(response.bodyBytes);
    if (!text.trimLeft().startsWith('#EXTM3U')) {
      throw StateError('站点没有返回有效 m3u8');
    }
    final lines = text.split(RegExp(r'\r?\n'));
    if (lines.any((line) => line.startsWith('#EXT-X-STREAM-INF'))) {
      final next = lines
          .where((line) => line.trim().isNotEmpty && !line.startsWith('#'))
          .firstOrNull;
      if (next == null) throw StateError('主清单没有播放线路');
      current = current.resolve(next.trim());
      continue;
    }
    final rendered = filter
        ? _filterPlaylist(text, current)
        : _absolutePlaylist(text, current);
    return (rendered, current);
  }
  throw StateError('m3u8 清单嵌套层数过多');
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
  final response = await api.send(uri, headers: headers, cancel: cancel);
  final text = utf8.decode(response.bodyBytes);
  if (!text.trimLeft().startsWith('#EXTM3U')) {
    throw StateError('站点没有返回有效 m3u8');
  }
  final variant = text
      .split(RegExp(r'\r?\n'))
      .where((line) => line.startsWith('#EXT-X-STREAM-INF'))
      .firstOrNull;
  if (variant == null) return null;
  final size = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(variant);
  if (size == null) return null;
  return (width: int.parse(size[1]!), height: int.parse(size[2]!));
}

String _absolutePlaylist(String text, Uri base) => text
    .split(RegExp(r'\r?\n'))
    .map((line) {
      if (line.isNotEmpty && !line.startsWith('#')) {
        return base.resolve(line.trim()).toString();
      }
      return line.replaceAllMapped(
        RegExp('URI="([^"]+)"'),
        (match) => 'URI="${base.resolve(match[1]!)}"',
      );
    })
    .join('\n');

String _filterPlaylist(String text, Uri base) {
  final blocks = text.split('#EXT-X-DISCONTINUITY');
  final directory = base.resolve('.').path;
  final kept = <String>[];
  for (final (index, block) in blocks.indexed) {
    final segments = block
        .split(RegExp(r'\r?\n'))
        .where((line) => line.isNotEmpty && !line.startsWith('#'))
        .map((line) => base.resolve(line.trim()))
        .toList();
    // Content segments may use a separate CDN host from the playlist.
    if (segments.isEmpty ||
        segments.every((segment) => segment.path.startsWith(directory))) {
      kept.add(block.replaceAll('#EXT-X-ENDLIST', '').trim());
    } else if (index == 0) {
      // An advertisement before the first discontinuity still follows the
      // playlist's own tags.
      kept.add(
        block
            .split(RegExp(r'\r?\n'))
            .takeWhile(
              (line) => line.startsWith('#') && !line.startsWith('#EXTINF'),
            )
            .join('\n')
            .trim(),
      );
    }
  }
  final result = kept.join('\n#EXT-X-DISCONTINUITY\n');
  if (!result.contains('#EXTM3U')) throw StateError('过滤后没有正片清单');
  return _absolutePlaylist(
    '$result\n${text.contains('#EXT-X-ENDLIST') ? '#EXT-X-ENDLIST\n' : ''}',
    base,
  );
}
