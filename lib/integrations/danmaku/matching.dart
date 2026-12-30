import 'dart:math' as math;

import 'package:html/parser.dart' as html;

import '../../core/app_log.dart';
import '../../core/cancellation.dart';
import '../../domain/chinese_script.dart';
import '../../domain/danmaku.dart';

final _punctuation = RegExp(r'[\s\p{P}\p{S}]', unicode: true);
final _episodePattern = RegExp(r'^(?:第\s*)?(\d+(?:\.\d+)?)(?:\s*[話话集])?$');
final _numberToken = RegExp(r'\d{1,9}|[一二三四五六七八九]?十[一二三四五六七八九]?|[一二三四五六七八九]');
final _rangeJoiner = RegExp(r'^\s*[-~～〜至到—–]\s*$');
final _bracketed = RegExp(r'[\[【（(][^\]】）)]*[\]】）)]');
final _seasonPattern = RegExp(
  r'第\s*([一二三四五六七八九十\d]+)\s*[季期部]|season\s*(\d+)|\bs(\d+)\b',
  caseSensitive: false,
);

String normalizedTitle(String value) {
  final plain = value.contains('<') || value.contains('&')
      ? (html.parseFragment(value).text ?? '')
      : value;
  return simplifiedChinese(plain).toLowerCase().replaceAll(_punctuation, '');
}

String? positiveId(Object? value) {
  final id = int.tryParse('$value');
  return id != null && id > 0 ? '$id' : null;
}

double? episodeNumber(String value) {
  final match = _episodePattern.firstMatch(value.trim());
  return match == null ? null : double.tryParse(match[1]!);
}

/// The row named for episode [to] the way [anchor] is named for episode
/// [from]: the same text before a number moved by [to] − [from], punctuation
/// aside. Numbers equal to [from] are the anchor's episode number; without
/// one, any number may be (a series numbered apart from the catalogue).
/// Where several rows match, as in an uploader's collection of a season's
/// shows all titled `『第7话 …』`, the one whose text after the number reads
/// most like the anchor's wins. Null unless one row is the closest.
T? followRow<T>(
  Iterable<T> rows,
  String Function(T) name,
  T anchor,
  double from,
  double to,
) {
  final step = to - from;
  if (step != step.roundToDouble()) return null;
  final numbers = _numbers(name(anchor));
  final own = numbers.where((number) => number.value == from).toList();
  final wanted = [
    for (final number in own.isEmpty ? numbers : own)
      (
        before: number.before,
        value: number.value + step.toInt(),
        after: number.after,
      ),
  ];
  int? likeness(T row) {
    final shared = [
      for (final number in _numbers(name(row)))
        for (final target in wanted)
          if (number.before == target.before && number.value == target.value)
            _sharedStart(number.after, target.after),
    ];
    return shared.isEmpty ? null : shared.reduce(math.max);
  }

  final scored = [
    for (final row in rows)
      if (likeness(row) case final score?) (row: row, score: score),
  ];
  if (scored.isEmpty) return null;
  final best = scored.map((entry) => entry.score).reduce(math.max);
  final closest = scored.where((entry) => entry.score == best).toList();
  return closest.length == 1 ? closest.single.row : null;
}

int _sharedStart(String a, String b) {
  var length = 0;
  while (length < a.length && length < b.length && a[length] == b[length]) {
    length++;
  }
  return length;
}

/// Each number in [title], in digits or Chinese up to 99, with the
/// normalized text before and after it. Both ends of a range such as "1-3"
/// are left out: such a row holds several episodes, or one episode's part.
List<({String before, int value, String after})> _numbers(String title) {
  final matches = _numberToken.allMatches(title).toList();
  bool joined(int i) =>
      i + 1 < matches.length &&
      _rangeJoiner.hasMatch(
        title.substring(matches[i].end, matches[i + 1].start),
      );
  return [
    for (var i = 0; i < matches.length; i++)
      if (!joined(i) && (i == 0 || !joined(i - 1)))
        (
          before: normalizedTitle(title.substring(0, matches[i].start)),
          value: _value(matches[i][0]!),
          after: normalizedTitle(title.substring(matches[i].end)),
        ),
  ];
}

int _value(String number) {
  const digits = '一二三四五六七八九';
  if (int.tryParse(number) case final value?) return value;
  final ten = number.indexOf('十');
  if (ten < 0) return digits.indexOf(number) + 1;
  return (ten == 0 ? 1 : digits.indexOf(number[0]) + 1) * 10 +
      (ten == number.length - 1 ? 0 : digits.indexOf(number[ten + 1]) + 1);
}

/// Trimmed, distinct titles; empty when the episode cannot be searched.
Set<String> searchTitles(DanmakuEpisode episode) {
  if (!episode.number.isFinite || episode.number <= 0) return const {};
  return {
    episode.title,
    ...episode.names,
  }.map((value) => value.trim()).where((value) => value.isNotEmpty).toSet();
}

/// Bilibili/dandanplay numeric comment modes.
DanmakuMode? danmakuMode(int value) => switch (value) {
  1 || 2 || 3 => DanmakuMode.scroll,
  4 => DanmakuMode.bottom,
  5 => DanmakuMode.top,
  _ => null,
};

/// A platform's series [title] as compared with the catalogue's: normalized,
/// without its season, with the season it states (1 when none) and
/// bracketed marks such as `[日语版]`. `间谍过家家 第2季` and `间谍过家家
/// 第二季` are both (间谍过家家, 2).
(String, int) seasonedTitle(String title) {
  var text = title.replaceAll(_bracketed, ' ');
  final season = _seasonPattern.firstMatch(text);
  if (season != null) text = text.replaceRange(season.start, season.end, ' ');
  final number = season?[1] ?? season?[2] ?? season?[3];
  return (normalizedTitle(text), number == null ? 1 : _value(number));
}

/// Mandarin, Cantonese and other dubs, which platforms list as their own
/// series and are not the catalogue's.
final dubbedTitle = RegExp('普通话|国语|粤语|中配|配音版');

/// The [comments] an isolate read from the parts of [source], null when it
/// could read none, and its last [failure], which is thrown then and else
/// only noted: one broken part does not cost the rest.
List<DanmakuComment> decodedParts(
  String source,
  List<DanmakuComment>? comments,
  (Object, String)? failure,
) {
  if (failure case (final error, final trace)?) {
    final stack = StackTrace.fromString(trace);
    if (comments == null) Error.throwWithStackTrace(error, stack);
    appLog.ignored('解析$source弹幕', error, stack);
  }
  return comments!;
}

/// Parts 0 to [count] − 1 of an episode's comments, up to [width] in flight
/// via a sliding worker pool, returned in index order. A failed part is left
/// out, so one lost file does not cost the rest; the last failure is thrown
/// only when every part failed.
Future<List<T>> fetchParts<T>(
  int count,
  Future<T> Function(int index) part, {
  int width = 4,
  RequestCancellation? cancel,
}) async {
  if (count <= 0) return const [];
  final results = List<T?>.filled(count, null);
  final done = List<bool>.filled(count, false);
  Object? failure;
  StackTrace? trace;
  var next = 0;
  final workers = math.min(count, math.max(1, width));
  Future<void> worker() async {
    while (true) {
      if (cancel?.isCancelled ?? false) return;
      final index = next++;
      if (index >= count) return;
      try {
        results[index] = await part(index);
        done[index] = true;
      } on RequestCancelled {
        rethrow;
      } on Object catch (error, stack) {
        appLog.ignored('读取一段弹幕', error);
        failure = error;
        trace = stack;
      }
    }
  }

  await Future.wait([for (var i = 0; i < workers; i++) worker()]);
  cancel?.throwIfCancelled();
  if (!done.contains(true)) {
    Error.throwWithStackTrace(failure!, trace!);
  }
  return [
    for (var index = 0; index < count; index++)
      if (done[index]) results[index] as T,
  ];
}
