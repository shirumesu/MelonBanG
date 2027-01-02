import 'dart:convert';

import '../core/cancellation.dart';
import '../core/error_message.dart';
import '../core/json.dart';

/// Rules with a higher `minEngine` are listed but never executed. 3 added RSS
/// mirrors, and feeds stating info hashes apart from the .torrent link (Nyaa).
const sourceEngineVersion = 3;

enum SourceKind { online, torrent }

/// Everything site-specific lives in [config], which only the engine reads.
final class SourceInstance {
  SourceInstance({
    required this.id,
    required this.name,
    required this.engine,
    required this.kind,
    required this.baseUrls,
    required this.config,
    this.website,
    this.description,
    this.manualOnly = false,
    this.disabled = false,
    this.minEngine = 1,
  });

  factory SourceInstance.fromJson(Json rule) {
    if (rule['id'] is! String ||
        rule['name'] is! String ||
        rule['baseUrls'] is! List ||
        rule['engine'] is! String) {
      throw const FormatException('来源规则不完整');
    }
    return SourceInstance(
      id: rule['id'] as String,
      name: rule['name'] as String,
      engine: rule['engine'] as String,
      kind: rule['kind'] == 'torrent' ? SourceKind.torrent : SourceKind.online,
      baseUrls: [for (final url in rule['baseUrls'] as List) '$url'],
      website: rule['website'] as String?,
      description: rule['description'] as String?,
      manualOnly: rule['manualOnly'] == true,
      disabled: rule['disabled'] == true,
      minEngine: number(rule['minEngine'] ?? 1).toInt(),
      config: rule,
    );
  }

  final String id;
  final String name;
  final String engine;
  final SourceKind kind;
  final List<String> baseUrls;
  final String? website;
  final String? description;
  final bool manualOnly;
  final bool disabled;
  final int minEngine;
  final Json config;
  bool get supported => minEngine <= sourceEngineVersion;
}

final class SourceSnapshot {
  SourceSnapshot({
    required this.version,
    required this.updatedAt,
    required this.instances,
    required this.json,
  });

  factory SourceSnapshot.fromJson(Json value) {
    if (value['version'] is! String || value['rules'] is! List) {
      throw const FormatException('规则格式无效');
    }
    return SourceSnapshot(
      version: value['version'] as String,
      updatedAt: DateTime.tryParse('${value['updatedAt']}'),
      instances: objects(value['rules']).map(SourceInstance.fromJson).toList(),
      json: value,
    );
  }

  final String version;
  final DateTime? updatedAt;
  final List<SourceInstance> instances;

  /// The original payload, kept for the local rule cache.
  final Json json;
}

class SourceVerificationRequired implements UserFacingError {
  const SourceVerificationRequired(this.url);
  final String url;
  @override
  String get userMessage => '站点要求人机验证，在浏览器里打开一次后再试';
  @override
  String toString() => '$userMessage：$url';
}

/// [data] is private to the producing engine.
final class SourceSubject {
  const SourceSubject({
    required this.id,
    required this.title,
    this.year,
    this.episodeTotal,
    this.line,
    this.description,
    this.choosePart = false,
    this.durationSeconds,
    this.publishedAt,
    this.tags = const [],
    this.aliases = const [],
    this.danmakuCount,
    this.direct = false,
    this.data = const {},
  });
  final String id;
  final String title;
  final int? year;
  final int? episodeTotal;
  final String? line;
  final String? description;

  /// The entry is a single upload whose parts must be chosen explicitly.
  final bool choosePart;

  final int? durationSeconds;
  final DateTime? publishedAt;
  final List<String> tags;

  /// Other titles the site gives the entry, such as its original name.
  final List<String> aliases;

  /// Comments posted on an upload, across its parts.
  final int? danmakuCount;

  /// Looked up by an identifier the user entered, so it is never filtered out
  /// as a mismatch.
  final bool direct;
  final Json data;
}

/// [data] is private to the producing engine.
final class StreamRef {
  const StreamRef(this.sourceId, this.data);
  final String sourceId;
  final Json data;

  /// The same for every reading of the same entry.
  String get key => '$sourceId:${jsonEncode(data)}';
}

final class SourceEpisode {
  const SourceEpisode({
    required this.label,
    required this.line,
    required this.ref,
    this.description,
    this.part,
  });
  final String label;
  final String line;
  final String? description;

  /// The uploader's name for this part of an upload, which may state its
  /// episode (`第6话`, `06`, `(6)`).
  final String? part;
  final StreamRef ref;
}

enum StreamFormat {
  hls('hls'),
  file('mp4');

  const StreamFormat(this.key);
  final String key;
}

final class ResolvedStream {
  const ResolvedStream({
    required this.url,
    required this.format,
    required this.sourceId,
    this.headers = const {},
    this.playlist,
    this.audioUrl,
    this.line,
    this.quality,
    this.danmakuProvider,
    this.danmakuLocator,
  });
  final String url;
  final String sourceId;
  final StreamFormat format;
  final Map<String, String> headers;

  /// Filtered HLS manifest to play instead of [url].
  final String? playlist;

  /// A separate audio track for the video at [url].
  final String? audioUrl;
  final String? line;
  final String? quality;
  final String? danmakuProvider;
  final String? danmakuLocator;

  ResolvedStream withPlaylist(String value) => ResolvedStream(
    url: url,
    format: format,
    sourceId: sourceId,
    headers: headers,
    playlist: value,
    audioUrl: audioUrl,
    line: line,
    quality: quality,
    danmakuProvider: danmakuProvider,
    danmakuLocator: danmakuLocator,
  );
}

final class TorrentRelease {
  const TorrentRelease({
    required this.title,
    required this.locator,
    this.publishedAt,
    this.sizeBytes,
    this.sizeLabel,
    this.detailUrl,
    this.releaseGroups = const [],
  });
  final String title;
  final String locator;
  final String? publishedAt;
  final String? sizeLabel;
  final String? detailUrl;
  final int? sizeBytes;

  /// Authoritative groups from site metadata, never parsed from the title.
  final List<String> releaseGroups;

  TorrentRelease enrich(TorrentRelease metadata) => TorrentRelease(
    title: title,
    locator: locator,
    publishedAt: publishedAt,
    sizeBytes: sizeBytes,
    sizeLabel: metadata.sizeLabel ?? sizeLabel,
    detailUrl: metadata.detailUrl ?? detailUrl,
    releaseGroups: metadata.releaseGroups.isEmpty
        ? releaseGroups
        : metadata.releaseGroups,
  );
}

abstract interface class SourceRules {
  SourceSnapshot get bundled;

  /// Returns `null` when the snapshot matching [etag] is still current.
  Future<({SourceSnapshot snapshot, String? etag})?> fetch({String? etag});
}

/// Keyed by the rule's `engine` name.
typedef SourceEngineFactory = SourceEngine Function(SourceInstance instance);

abstract interface class SourceEngine {
  String get currentBase;
}

abstract interface class OnlineSourceEngine implements SourceEngine {
  Future<List<SourceSubject>> searchSubjects(
    String name, {
    RequestCancellation? cancel,
  });
  Future<List<SourceEpisode>> episodes(
    SourceSubject subject, {
    RequestCancellation? cancel,
  });

  /// Always reads fresh addresses; site links may expire.
  Future<ResolvedStream> resolve(StreamRef ref, {RequestCancellation? cancel});
}

abstract interface class TorrentSourceEngine implements SourceEngine {
  Future<List<TorrentRelease>> search(
    String keyword, {
    RequestCancellation? cancel,
  });

  /// Site pages carrying release groups and sizes, published as they arrive.
  /// [pages] shares page reads between the keywords of one search.
  Stream<List<TorrentRelease>> metadata(
    String keyword, {
    Map<Uri, Future<String>>? pages,
    RequestCancellation? cancel,
  });
}

final class ReleaseCandidate {
  const ReleaseCandidate({
    required this.candidateId,
    required this.sourceId,
    required this.sourceName,
    required this.release,
    required this.subjectId,
    this.episodeId,
    this.coverUrl,
    this.otherSources = const [],
  });
  final String candidateId;
  final String sourceId;
  final String sourceName;
  final TorrentRelease release;
  final int subjectId;
  final int? episodeId;
  final String? coverUrl;

  /// Other index sites listing the same torrent.
  final List<String> otherSources;

  ReleaseCandidate withRelease(TorrentRelease value) => ReleaseCandidate(
    candidateId: candidateId,
    sourceId: sourceId,
    sourceName: sourceName,
    release: value,
    subjectId: subjectId,
    episodeId: episodeId,
    coverUrl: coverUrl,
    otherSources: otherSources,
  );

  ReleaseCandidate listedBy(String source) =>
      source == sourceId || otherSources.contains(source)
      ? this
      : ReleaseCandidate(
          candidateId: candidateId,
          sourceId: sourceId,
          sourceName: sourceName,
          release: release,
          subjectId: subjectId,
          episodeId: episodeId,
          coverUrl: coverUrl,
          otherSources: [...otherSources, source],
        );
}

enum SearchStatus { loading, ready, partial, error }

final class SourceProgress {
  const SourceProgress({
    required this.sourceId,
    required this.sourceName,
    required this.total,
    this.status = SearchStatus.loading,
    this.resultCount = 0,
    this.completed = 0,
    this.failed = 0,
    this.message,
    this.metadataMessage,
  });
  final String sourceId;
  final String sourceName;
  final SearchStatus status;
  final int resultCount;
  final int completed;
  final int failed;
  final int total;
  final String? message;
  final String? metadataMessage;

  SourceProgress copyWith({
    SearchStatus? status,
    int? resultCount,
    int? completed,
    int? failed,
    String? message,
    String? metadataMessage,
  }) => SourceProgress(
    sourceId: sourceId,
    sourceName: sourceName,
    total: total,
    status: status ?? this.status,
    resultCount: resultCount ?? this.resultCount,
    completed: completed ?? this.completed,
    failed: failed ?? this.failed,
    message: message ?? this.message,
    metadataMessage: metadataMessage ?? this.metadataMessage,
  );
}

final class ReleaseSearchResult {
  const ReleaseSearchResult({
    this.candidates = const [],
    this.sources = const [],
  });
  final List<ReleaseCandidate> candidates;
  final List<SourceProgress> sources;
}

enum SourceHealth { enabled, error, verification, update, disabled }
