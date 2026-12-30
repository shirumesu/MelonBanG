import 'dart:math';
import 'dart:typed_data';

import 'package:pinyin/pinyin.dart';

import '../../domain/catalog.dart';
import '../../domain/chinese_script.dart';
import '../../domain/resource_title.dart';
import '../../domain/sources.dart';
import '../../domain/transfer.dart';

/// Simplified, width-folded title without punctuation, plus its season.
(String, int) normalizeSourceTitle(String input) {
  final (title, season) = _normalize(input, ending: true);
  return (title, season ?? 1);
}

const _seasonNumbers = {
  '一': 1,
  '二': 2,
  '三': 3,
  '四': 4,
  '五': 5,
  '六': 6,
  '七': 7,
  '八': 8,
  '九': 9,
  '十': 10,
  'ii': 2,
  'ⅱ': 2,
  'iii': 3,
  'ⅲ': 3,
  'iv': 4,
  'ⅳ': 4,
};

/// [normalizeSourceTitle] with the season only when the title states one:
/// 第2季, 第3期, Season 2, 2nd Season or S2. With [ending], a catalogue name
/// may also state it by a final number or Roman numeral (`边缘行者 2`,
/// `転生したら剣でしたII`); a site's titles end with episode numbers, so
/// theirs are not read that way.
(String, int?) _normalize(String input, {bool ending = false}) {
  var title = simplifiedChinese(
    String.fromCharCodes(
      input.runes.map(
        (c) => c == 0x3000
            ? 32
            : c >= 0xff01 && c <= 0xff5e
            ? c - 0xfee0
            : c,
      ),
    ),
  ).toLowerCase();
  final season =
      _statedSeason.firstMatch(title) ??
      (ending ? _endingSeason.firstMatch(title) : null);
  if (season != null) title = title.replaceRange(season.start, season.end, '');
  final raw = season
      ?.groups([for (var i = 1; i <= season.groupCount; i++) i])
      .nonNulls
      .first;
  return (
    title.replaceAll(_nonAlnum, ''),
    raw == null ? null : int.tryParse(raw) ?? _seasonNumbers[raw] ?? 1,
  );
}

final _nonAlnum = RegExp(r'[^a-z0-9\u3040-\u30ff\u3400-\u9fff]');
final _batchRange = RegExp(r'^(\d+)–(\d+)');
final _uploadRange = RegExp(
  r'(\d{1,3})\s*[-–~～至到]\s*(\d{1,3})\s*(?:[集话\]】)）])',
);
final _uploadTotal = RegExp(r'全\s*(\d{1,3})\s*[集话]');
final _uploadEpisode = RegExp(
  r'第\s*(\d{1,3})\s*[集话]|(?<![A-Z])EP\s*(\d{1,3})(?!\d)',
);
final _statedSeason = RegExp(
  r'第\s*([一二三四五六七八九十\d]+)\s*[季期]|season\s*(\d+)'
  r'|(\d+)(?:st|nd|rd|th)\s*season|(?<![a-z0-9])s(\d{1,2})(?![a-z0-9])',
);
final _endingSeason = RegExp(
  r'(?<=\s)(\d{1,2})\s*$|(?<![a-z])(ii|iii|iv|ⅱ|ⅲ|ⅳ)\s*$',
);

Set<String> _bigrams(String value) => {
  for (var i = 0; i < value.length - 1; i++) value.substring(i, i + 2),
};

/// Dice similarity of the best catalogue name, penalizing season mismatch and
/// adjusted by year and episode count. Calibrated thresholds: .84 automatic,
/// .55 possible match.
double sourceMatchScore(
  Subject subject,
  SourceSubject site,
  Iterable<String> names,
) {
  var best = 0.0;
  // Pre-normalize catalogue names and bigrams once across all titles/aliases.
  final expectedList = [
    for (final name in names)
      () {
        final (text, season) = normalizeSourceTitle(name);
        return (text, season, text.length < 2 ? null : _bigrams(text));
      }(),
  ];
  // An alias, often the original name alone, has the season the site's
  // title states.
  final stated = _normalize(site.title).$2;
  for (final title in [site.title, ...site.aliases]) {
    final (text, season) = _normalize(title);
    final targetSeason = season ?? stated ?? 1;
    final targetBigrams = text.length < 2 ? null : _bigrams(text);
    for (final (expectedText, expectedSeason, expectedBigrams)
        in expectedList) {
      final sim = expectedText == text
          ? 1.0
          : _dice(expectedBigrams, targetBigrams);
      final score = sim - (expectedSeason != targetSeason ? .4 : 0);
      if (score > best) best = score;
    }
  }
  return _adjustedByDetails(best, subject, site).clamp(0, 1);
}

/// Dice similarity of two titles' bigrams; 0 when either is too short.
double _dice(Set<String>? a, Set<String>? b) {
  if (a == null || b == null) return 0;
  var overlap = 0;
  final (smaller, larger) = a.length <= b.length ? (a, b) : (b, a);
  for (final gram in smaller) {
    if (larger.contains(gram)) overlap++;
  }
  return 2 * overlap / (a.length + b.length);
}

/// [score] adjusted by whether the site's year and episode count agree.
double _adjustedByDetails(double score, Subject subject, SourceSubject site) {
  var adjusted = score;
  final year = int.tryParse((subject.airDate ?? '').split('-').first);
  if (year != null && site.year != null) {
    adjusted += year == site.year ? .03 : -.12;
  }
  if ((site.episodeTotal, subject.episodeTotal)
      case (final count?, final total?) when (count - total).abs() <= 2) {
    adjusted += .02;
  }
  return adjusted;
}

/// Precomputed episode lookup tables per [Subject] instance.
class _EpisodeIndex {
  _EpisodeIndex(Subject subject) {
    for (final episode in subject.episodes) {
      if (!episode.main) {
        specialsBySort.putIfAbsent(episode.sort, () => episode);
      }
      if (episode.numberedApart) continue;
      numbered.add(episode);
      bySort.putIfAbsent(episode.sort, () => episode);
      if (episode.absolute case final abs?) {
        byAbsolute.putIfAbsent(abs, () => episode);
        if (abs != episode.sort) {
          sequel = true;
          bySequelAbsolute.putIfAbsent(abs, () => episode);
        }
      }
    }
    statedSeason = _subjectSeason(subject);
    season = statedSeason ?? (sequel ? null : 1);
  }

  final numbered = <Episode>[];
  final bySort = <double, Episode>{};
  final byAbsolute = <double, Episode>{};
  final bySequelAbsolute = <double, Episode>{};
  final specialsBySort = <double, Episode>{};
  bool sequel = false;
  late final int? statedSeason;
  late final int? season;
}

final _episodeIndexes = Expando<_EpisodeIndex>('episodeIndex');

_EpisodeIndex _indexOf(Subject subject) =>
    _episodeIndexes[subject] ??= _EpisodeIndex(subject);

/// The episode of [subject] a site names one of its entries by, or a
/// search's episode term: numbered within the season (`第01集`, `第1话  会员`,
/// `EP03`, `03`, `S02E03`), else across seasons, as some sites number a
/// sequel (`第49集` for a third season's first), or a special by its own
/// number (`SP1`, `第SP1话`); an interlude goes by its number (`第11.5集`).
/// A name stating another season holds none, nor does one stating no number
/// (`正片`, `HD`), a range (`第01-10集`), a recap's count (`总集篇1`) or a
/// trailer (`PV1`).
Episode? sourceEpisode(Subject subject, String label) {
  final stated = _statedEpisode(label, bare: true);
  if (stated == null) return null;
  final index = _indexOf(subject);
  if (stated.season != null &&
      index.season != null &&
      stated.season != index.season) {
    return null;
  }
  if (stated.special) return index.specialsBySort[stated.number];
  // Sites mostly number within the season, so that reading goes first
  // where a number could be either.
  return index.bySort[stated.number] ?? index.byAbsolute[stated.number];
}

/// The season the subject's titles state, if any.
int? _subjectSeason(Subject subject) => [
  subject.title,
  ?subject.name,
  ?subject.nameCn,
].map(resourceSeason).nonNulls.firstOrNull;

/// The episode of [subject] a single-episode release holds. Releases of a
/// sequel number it within the season (`第三季 - 03`) or across seasons
/// (`[51]`, `03(51)`); a release without a season counts across seasons
/// there, since it is more likely an earlier season's. A release naming
/// another season holds none.
Episode? releaseEpisode(Subject subject, ResourceTitleInfo info) {
  final number = info.episode;
  if (number == null) return null;
  final index = _indexOf(subject);
  if (info.season != null &&
      index.season != null &&
      info.season != index.season) {
    return null;
  }
  final across = info.absoluteEpisode ?? number;
  if (index.sequel) {
    final match = index.byAbsolute[across];
    if (match != null || info.season == null) return match;
  }
  return index.bySort[number];
}

/// The main episodes of [subject] a batch holds, numbered within the season
/// or across seasons (`[25-48]`). Like [releaseEpisode], a batch of a
/// sequel naming no season counts across seasons, as `[01-24]` is more
/// likely the first season's; one naming another season holds none.
List<Episode> batchEpisodes(Subject subject, ResourceTitleInfo info) {
  if (!info.batch || info.episodeConflict) return const [];
  final index = _indexOf(subject);
  if (info.season != null &&
      index.season != null &&
      info.season != index.season) {
    return const [];
  }
  final range = _batchRange.firstMatch(info.episodeLabel!)!;
  final start = int.parse(range[1]!);
  final end = int.parse(range[2]!);
  bool within(double? number) =>
      number != null && number >= start && number <= end;
  final allowSort = !(index.sequel && info.season == null);
  return [
    for (final episode in index.numbered)
      if (within(episode.absolute) || (allowSort && within(episode.sort)))
        episode,
  ];
}

/// The videos of [task], a download of [subject], by the episode each
/// holds: its own episode for a single video cached for one, otherwise the
/// number a video's name gives (`S02E03`, `[03]`, ` - 03(51)`), within the
/// season or across seasons. The task already belongs to the subject, so the
/// season a name states is checked only against one the subject's title
/// states. Episodes that several videos claim are left out.
Map<int, DownloadFile> episodeFiles(Subject subject, DownloadTask task) {
  final videos = task.videos;
  if (task.episodeId case final id? when videos.length == 1) {
    return {id: videos.single};
  }
  final index = _indexOf(subject);
  final season = index.statedSeason;
  final found = <int, DownloadFile>{};
  final claimed = <int>{};
  for (final file in videos) {
    final info = describeResource(file.name);
    final number = info.episode;
    if (number == null ||
        (info.season != null && season != null && info.season != season)) {
      continue;
    }
    final across = info.absoluteEpisode ?? number;
    final episode = index.bySequelAbsolute[across] ?? index.bySort[number];
    if (episode == null) continue;
    if (!claimed.add(episode.id)) {
      found.remove(episode.id);
    } else {
      found[episode.id] = file;
    }
  }
  return found;
}

/// The episodes [task] holds: the one it was cached for and those
/// [episodeFiles] finds.
Set<int> taskEpisodeIds(Subject subject, DownloadTask task) => {
  ?task.episodeId,
  ...episodeFiles(subject, task).keys,
};

/// Whether a release may hold [episode]: a single-episode release must be
/// it, a batch must span it within or across seasons, and a special needs a
/// special. Titles stating no episode may hold any.
bool releaseMayHold(Subject subject, Episode episode, ResourceTitleInfo info) {
  if (info.episode != null) {
    return releaseEpisode(subject, info)?.id == episode.id;
  }
  final label = info.episodeLabel;
  if (label == null || label == '剧场版') return true;
  if (label.startsWith('特别篇')) return !episode.main;
  final range = _batchRange.firstMatch(label)!;
  final start = int.parse(range[1]!);
  final end = int.parse(range[2]!);
  bool within(double? number) =>
      number != null && number >= start && number <= end;
  return within(episode.sort) || within(episode.absolute);
}

/// Whether a site subject a search found may hold [subject]'s episodes: one
/// looked up by an identifier the user entered, an upload passing
/// [uploadMatches], or a season scoring at least a possible match.
bool siteMatches(
  Subject subject,
  Episode? episode,
  SourceSubject site,
  Iterable<String> names,
) =>
    site.direct ||
    (site.choosePart
        ? uploadMatches(subject, episode, site, names)
        : sourceMatchScore(subject, site, names) >= .55);

/// Openings/endings, soundtracks and songs, audio tracks, recaps, tutorials,
/// merchandise, audiobooks, radio shows, live-action adaptations, ambience
/// and foreigners' reactions reuse a title without holding an episode.
/// Uploaders also disguise full episodes as `reaction`, so that word alone
/// says nothing.
final _notEpisode = RegExp(
  'NCOP|NCED|OST|原声|主题曲|片头曲|片尾曲|歌曲|音乐集|音轨|看完|解说|盘点|混剪|预告|教程|攻略|手办'
  '|有声|广播|真人版|白噪音|老外看',
  caseSensitive: false,
);

/// Whether an upload can hold the subject's episodes. Its title or tags must
/// name the subject, tolerating the variant spellings uploaders use against
/// takedowns: inserted punctuation, homophones and, for longer names, a wrong
/// character. It must not state another season, must be about as long as an
/// episode, and must not predate the subject's broadcast.
bool uploadMatches(
  Subject subject,
  Episode? episode,
  SourceSubject upload,
  Iterable<String> names,
) {
  if (_notEpisode.hasMatch(upload.title)) return false;
  final aired = DateTime.tryParse(subject.airDate ?? '');
  final published = upload.publishedAt;
  if (aired != null &&
      published != null &&
      published.isBefore(aired.subtract(const Duration(days: 1)))) {
    return false;
  }
  final length = episodeLength(subject, episode);
  final duration = upload.durationSeconds;
  if (duration != null && duration < (length ?? 240) * 3 ~/ 4) return false;
  final stated = _normalize(upload.title).$2;
  final normalized = _normalize([upload.title, ...upload.tags].join(' ')).$1;
  List<Set<String>>? textSounds;
  for (final name in names) {
    final (expected, season) = normalizeSourceTitle(name);
    if (expected.isEmpty || (stated != null && stated != season)) {
      continue;
    }
    if (normalized.contains(expected)) return true;
    final allowed = expected.length >= 10
        ? 2
        : expected.length >= 5
        ? 1
        : 0;
    textSounds ??= _sounds(normalized);
    if (_closestDistance(_sounds(expected), textSounds, allowed) <= allowed) {
      return true;
    }
  }
  return false;
}

/// [episode]'s length in seconds, else the subject's first known one.
int? episodeLength(Subject subject, Episode? episode) =>
    episode?.durationSeconds ??
    subject.episodes.map((e) => e.durationSeconds).nonNulls.firstOrNull;

/// How an upload's title places [episode]: 0 when it names the episode or a
/// range holding it (`第3集`, `EP03`, `1-12`, `全12集`), 2 when it names only
/// other episodes, 1 when it names none, as fan works seldom do. A sequel's
/// episode may go by its number across seasons too.
int uploadNamesEpisode(String title, Episode episode) {
  final text = simplifiedChinese(title).toUpperCase();
  final numbers = {episode.sort, ?episode.absolute};
  var other = false;
  for (final match in _uploadRange.allMatches(text)) {
    final from = int.parse(match[1]!);
    final to = int.parse(match[2]!);
    if (numbers.any((number) => number >= from && number <= to)) return 0;
    other = true;
  }
  for (final match in _uploadTotal.allMatches(text)) {
    final total = int.parse(match[1]!);
    if (numbers.any((number) => number <= total)) return 0;
    other = true;
  }
  for (final match in _uploadEpisode.allMatches(text)) {
    if (numbers.contains(double.parse(match[1] ?? match[2]!))) return 0;
    other = true;
  }
  return other ? 2 : 1;
}

/// The episode of [subject] each part of an upload titled [title] holds,
/// in order. A part's name states it (`第6话`, `EP06`, `06`, `(6)`,
/// `第三季1`), else a lone part's is the one the title states, else, when no
/// part's name states one, each part is the episode at its position (`P3`
/// holds the third). A name stating another season, a special or a range
/// holds none. Like [releaseEpisode], a sequel's number may count across
/// seasons.
List<Episode?> uploadPartEpisodes(
  Subject subject,
  String title,
  List<String> parts,
) {
  // A part holding a special holds none of the subject's episodes here.
  (int?, double)? held(String text, {required bool bare}) =>
      switch (_statedEpisode(text, bare: bare)) {
        (:final season, :final number, special: false) when number != 0 => (
          season,
          number,
        ),
        _ => null,
      };
  var stated = [for (final name in parts) held(name, bare: true)];
  if (parts.length == 1 && stated.single == null) {
    stated = [held(title, bare: false)];
  }
  if (parts.length > 1 && stated.every((e) => e == null)) {
    stated = [for (var i = 1; i <= parts.length; i++) (null, i.toDouble())];
  }
  final index = _indexOf(subject);
  return [
    for (final found in stated)
      if (found case (final named, final number)
          when named == null || index.season == null || named == index.season)
        (index.sequel ? index.byAbsolute[number] : null) ?? index.bySort[number]
      else
        null,
  ];
}

/// The season and number of the episode [text] states, and whether it is a
/// special's own number (`SP2`, `OVA 1`, `第SP1话`, `特别篇2`). Null for none,
/// a range (`第1~5话`, `全12集`), a trailer or credits (`PV1`, `NCOP`) or a
/// special without a number. With [bare], a text that is only a number
/// (`06`, `(6)`, `6_合并`, `1 4K`, `01集`, `11.5`) states it too; an upload's
/// title carries `4K` and `1080P`, so it must say 第6话 or EP06. A number
/// after other words is theirs, not an episode's: `总集篇1` is a recap's.
({int? season, double number, bool special})? _statedEpisode(
  String text, {
  required bool bare,
}) {
  final season = resourceSeason(text);
  final name = simplifiedChinese(text)
      .toUpperCase()
      .replaceAll(_seasonPhrase, ' ')
      .trim();
  if (_partExtra.hasMatch(name) || _partRange.hasMatch(name)) return null;
  final special = _partSpecial.hasMatch(name);
  final match = special
      ? _specialNumber.firstMatch(name)
      : _partNumber.firstMatch(name) ??
            (bare ? _bareNumber.firstMatch(name) : null);
  if (match == null) return null;
  final raw = match
      .groups([for (var i = 1; i <= match.groupCount; i++) i])
      .nonNulls
      .first;
  final number = double.tryParse(raw) ?? _chineseNumber(raw);
  return number == null
      ? null
      : (season: season, number: number, special: special);
}

final _seasonPhrase = RegExp(
  r'第\s*[一二三四五六七八九十\d]+\s*[季期]|(?<![A-Z0-9])S\d{1,2}(?![0-9E])',
);
final _partSpecial = RegExp('(?<![A-Z])(?:SP|OVA|OAD)(?![A-Z])|特别篇|番外');
final _specialNumber = RegExp(
  r'(?:(?<![A-Z])(?:SP|OVA|OAD)|特别篇|番外)\s*(\d{1,3}(?:\.5)?)(?!\d)',
);
final _partExtra = RegExp('(?<![A-Z])(?:PV|NCOP|NCED)(?![A-Z])|预告');
final _partRange = RegExp(
  r'\d{1,3}\s*[-–~～至到]\s*\d{1,3}\s*[集话]|全\s*\d{1,3}\s*[集话]',
);
final _partNumber = RegExp(
  r'第\s*(\d{1,3}(?:\.5)?|[一二三四五六七八九十]{1,3})\s*[集话回]'
  r'|(?<![A-Z])EP?\s*(\d{1,3})(?!\d)',
);
final _bareNumber = RegExp(
  r'^[\s(\[【「『《〖]*(\d{1,3}(?:\.5)?)(?=$|[\s)\]】」』》〗_.·集话-])',
);

/// 一 to 九十九.
double? _chineseNumber(String text) {
  const digits = '一二三四五六七八九';
  final tens = text.indexOf('十');
  int? digit(String c) => c.isEmpty
      ? null
      : digits.contains(c) && c.length == 1
      ? digits.indexOf(c) + 1
      : -1;
  if (tens < 0) {
    final value = digit(text);
    return value == null || value < 0 ? null : value.toDouble();
  }
  final high = digit(text.substring(0, tens)) ?? 1;
  final low = digit(text.substring(tens + 1)) ?? 0;
  return high < 0 || low < 0 ? null : (high * 10 + low).toDouble();
}

final _charSounds = <int, Set<String>>{};

Set<String> _soundsForRune(int rune) {
  if (_charSounds[rune] case final cached?) return cached;
  if (_charSounds.length >= 4096) _charSounds.remove(_charSounds.keys.first);
  final c = String.fromCharCode(rune);
  if (rune < 0x3400 || rune > 0x9FFF) return _charSounds[rune] = {c};
  return _charSounds[rune] = {
    c,
    ...PinyinHelper.convertToPinyinArray(c, PinyinFormat.WITHOUT_TONE),
  };
}

/// Each character with its toneless readings, so homophones compare equal.
List<Set<String>> _sounds(String normalized) => [
  for (final rune in normalized.runes) _soundsForRune(rune),
];

bool _soundsOverlap(Set<String> a, Set<String> b) =>
    a.length <= b.length ? a.any(b.contains) : b.any(a.contains);

/// Fewest edits turning [pattern] into some part of [text], stopping early
/// once every column in a row exceeds [limit].
int _closestDistance(
  List<Set<String>> pattern,
  List<Set<String>> text,
  int limit,
) {
  final cols = text.length + 1;
  var previous = Int32List(cols);
  var current = Int32List(cols);
  for (var i = 1; i <= pattern.length; i++) {
    final pat = pattern[i - 1];
    current[0] = i;
    var rowMin = i;
    for (var j = 1; j <= text.length; j++) {
      final same = _soundsOverlap(pat, text[j - 1]);
      final cost = min(
        previous[j - 1] + (same ? 0 : 1),
        min(previous[j], current[j - 1]) + 1,
      );
      current[j] = cost;
      if (cost < rowMin) rowMin = cost;
    }
    if (rowMin > limit) return rowMin;
    final swap = previous;
    previous = current;
    current = swap;
  }
  var best = previous[0];
  for (var j = 1; j < cols; j++) {
    if (previous[j] < best) best = previous[j];
  }
  return best;
}
