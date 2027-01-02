class PlaybackSession {
  const PlaybackSession({
    required this.id,
    required this.title,
    required this.url,
    this.headers = const {},
    this.playlist,
    this.audioUrl,
    this.danmaku,
    this.path,
    this.resumeKey,
    this.streamId,
    this.subjectId,
    this.episodeId,
    this.downloadId,
    this.fileId,
    this.fileSize,
    this.remote = false,
    this.standalone = false,
    this.startSeconds,
  });

  final String id;
  final String title;
  final String url;
  final Map<String, String> headers;

  /// An online stream's manifest, which replaces [url].
  final String? playlist;

  /// A separate audio track played with [url].
  final String? audioUrl;

  /// (provider, locator), supplied by the stream or its saved copy.
  final (String, String)? danmaku;

  final String? path;

  /// `download:<id>:<fileId>` or `online:<subject>:<episode>`. It is saved, as
  /// are the progress keys derived from it, so it must stay stable.
  final String? resumeKey;

  /// Set while an incomplete download is streamed.
  final int? streamId;
  final int? subjectId;
  final int? episodeId;
  final String? downloadId;
  final String? fileId;
  final int? fileSize;

  /// Not a complete local file.
  final bool remote;

  /// Online playback outside a catalogue episode: no progress, danmaku matching
  /// or autoplay.
  final bool standalone;

  /// Overrides saved progress, e.g. when recovering mid-episode.
  final double? startSeconds;

  String get progressKey => resumeKey ?? url;

  PlaybackSession startingAt(double seconds) => PlaybackSession(
    id: id,
    title: title,
    url: url,
    headers: headers,
    playlist: playlist,
    audioUrl: audioUrl,
    danmaku: danmaku,
    path: path,
    resumeKey: resumeKey,
    streamId: streamId,
    subjectId: subjectId,
    episodeId: episodeId,
    downloadId: downloadId,
    fileId: fileId,
    fileSize: fileSize,
    remote: remote,
    standalone: standalone,
    startSeconds: seconds,
  );
}
