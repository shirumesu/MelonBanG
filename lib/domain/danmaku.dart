import '../core/cancellation.dart';
import 'chinese_script.dart';
import 'sources.dart';

enum DanmakuMode { scroll, top, bottom }

class DanmakuComment {
  /// Works out once what merging compares, off the UI isolate where comments
  /// are parsed.
  factory DanmakuComment(
    double time,
    String text, {
    required String source,
    DanmakuMode mode = DanmakuMode.scroll,
    int color = 0xffffff,
    bool own = false,
  }) {
    final simplified = simplifiedCharacters(text);
    return DanmakuComment._(
      time,
      text,
      source: source,
      mode: mode,
      color: color,
      own: own,
      simplified: simplified,
      mergeKey: _mergeKey(simplified),
    );
  }

  const DanmakuComment._(
    this.time,
    this.text, {
    required this.source,
    required this.mode,
    required this.color,
    required this.own,
    required this.simplified,
    required this.mergeKey,
  });

  /// Null when time, text or mode is unusable.
  static DanmakuComment? parse({
    required String source,
    required Object? time,
    required Object? text,
    required DanmakuMode? mode,
    int? color,
  }) {
    final trimmed = text is String ? text.trim() : '';
    if (time is! num || !time.isFinite || time < 0 || trimmed.isEmpty) {
      return null;
    }
    if (mode == null) return null;
    return DanmakuComment(
      time.toDouble(),
      trimmed,
      source: source,
      mode: mode,
      color: color ?? 0xffffff,
    );
  }

  final double time;
  final String text;

  /// Provider id; merging keeps sources apart.
  final String source;
  final DanmakuMode mode;

  /// 0xRRGGBB.
  final int color;

  /// Sent from this app in the current session; never merged or filtered away.
  final bool own;

  /// Copies synced from another source match by it.
  final String simplified;

  /// [simplified] with case, width, spacing and trailing punctuation
  /// ignored: repeats merged for display match by it.
  final String mergeKey;

  bool get traditional => simplified != text;
}

final _trailingPunctuation = RegExp(r'[!?.,~。！？，、…～]+$');

String _mergeKey(String simplified) {
  final buffer = StringBuffer();
  for (var i = 0; i < simplified.length; i++) {
    final unit = simplified.codeUnitAt(i);
    if (unit == 0x20 || unit == 0x09 || unit == 0x3000) continue;
    // Full-width ASCII forms.
    buffer.writeCharCode(
      unit >= 0xff01 && unit <= 0xff5e ? unit - 0xfee0 : unit,
    );
  }
  final key = buffer.toString().toLowerCase();
  final trimmed = key.replaceFirst(_trailingPunctuation, '');
  final result = trimmed.isEmpty ? key : trimmed;
  // Shares the string, as most comments need no change.
  return result == simplified ? simplified : result;
}

int? hexColor(Object? value) => value is String && _hexColor.hasMatch(value)
    ? int.parse(value.substring(1), radix: 16)
    : null;
final _hexColor = RegExp(r'^#[0-9a-fA-F]{6}$');

/// Drops repeats within a source, whatever their colour, and sorts by time.
List<DanmakuComment> sortedComments(Iterable<DanmakuComment?> input) {
  final unique = <(String, double, DanmakuMode, String), DanmakuComment>{};
  for (final comment in input) {
    if (comment == null) continue;
    unique[(comment.source, comment.time, comment.mode, comment.text)] =
        comment;
  }
  return unique.values.toList()..sort((a, b) => a.time.compareTo(b.time));
}

/// An episode to confirm or pick, or a group (series, version list,
/// collection, multi-part video) to open.
class DanmakuCandidate {
  const DanmakuCandidate({
    required this.title,
    this.subtitle,
    this.locator,
    this.open,
    this.site,
  });
  final String title;
  final String? subtitle;

  /// The entry a search row stands for, checked as resource search checks it.
  final SourceSubject? site;

  /// Null for a group.
  final String? locator;

  final Future<List<DanmakuCandidate>> Function()? open;
}

class DanmakuMatch {
  const DanmakuMatch.found(String this.locator)
    : candidates = const [],
      message = null;
  const DanmakuMatch.suggested(this.candidates)
    : locator = null,
      message = '找到候选剧集，请选择确认';
  const DanmakuMatch.none(String this.message)
    : locator = null,
      candidates = const [];
  final String? locator;
  final List<DanmakuCandidate> candidates;

  /// Why nothing was loaded automatically.
  final String? message;
  bool get empty => locator == null && candidates.isEmpty;
}

/// Reported as unmatched rather than as an error.
class DanmakuUnmatched implements Exception {
  const DanmakuUnmatched(this.message);
  final String message;
  @override
  String toString() => message;
}

class DanmakuEpisode {
  const DanmakuEpisode({
    required this.subjectId,
    required this.title,
    required this.names,
    required this.number,
    this.special = false,
  });
  final int subjectId;
  final String title;

  /// Catalogue title and aliases.
  final List<String> names;
  final double number;
  final bool special;
}

class DanmakuFile {
  const DanmakuFile({
    required this.path,
    required this.duration,
    this.size,
    this.filenameOnly = false,
  });
  final String path;
  final double duration;
  final int? size;

  /// Incomplete or remote media must not be read for a fingerprint.
  final bool filenameOnly;
}

class DanmakuQuery {
  const DanmakuQuery({required this.episode, this.episodeId, this.file});

  /// Null when the session is not bound to a Bangumi episode.
  final int? episodeId;

  /// Shared by providers; throws [DanmakuUnmatched] for an unknown episode.
  final Future<DanmakuEpisode> Function() episode;
  final DanmakuFile? file;
}

/// A locator is an episode id, a playback URL or a local file path.
abstract interface class DanmakuProvider {
  String get id;
  String get label;
  Future<List<DanmakuComment>> load(
    String locator, {
    RequestCancellation? cancel,
  });
}

/// A provider that can find a locator for the playing episode on its own.
abstract interface class DanmakuMatcher implements DanmakuProvider {
  Future<DanmakuMatch> match(DanmakuQuery query, {RequestCancellation? cancel});

  String get description;

  /// Why this build cannot use the source at all; null when it can.
  String? get unconfigured;
}

abstract interface class DanmakuSender implements DanmakuProvider {
  /// Why sending is impossible now; null when it can send.
  String? get unavailable;

  Future<DanmakuQuota> send(String locator, DanmakuComment comment);

  Future<DanmakuQuota> quota();
}

class DanmakuQuota {
  const DanmakuQuota({
    required this.limit,
    required this.remaining,
    this.wait = Duration.zero,
  });
  final int limit;
  final int remaining;

  /// Until the next comment may go.
  final Duration wait;
}

class DanmakuSendRejected implements Exception {
  const DanmakuSendRejected(this.message, this.quota);
  final String message;
  final DanmakuQuota? quota;
  @override
  String toString() => message;
}

/// The viewer can also pick an episode by hand, by title or pasted link.
abstract interface class DanmakuSearch implements DanmakuMatcher {
  Future<List<DanmakuCandidate>> search(String title);
}

/// Carries an episode picked by hand over to the subject's other episodes,
/// within the same multi-part video, collection or season.
abstract interface class DanmakuFollower implements DanmakuProvider {
  /// [locator] was picked for episode [from]; null unless exactly one plausible
  /// episode is found.
  Future<DanmakuCandidate?> follow(
    String locator,
    double from,
    double to, {
    RequestCancellation? cancel,
  });
}
