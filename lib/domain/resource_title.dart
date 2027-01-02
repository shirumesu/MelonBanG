import 'chinese_script.dart';
import 'release_traits.dart';
import 'sources.dart';

class ResourceTitleInfo {
  const ResourceTitleInfo({
    required this.title,
    required this.displayTitle,
    required this.labels,
    required this.warnings,
    required this.sourceGroups,
    required this.titleCredits,
    this.languages = const {},
    this.subtitleForms = const {},
    this.bilingual = false,
    this.noChinese = false,
    this.quality,
    this.episodeLabel,
    this.episodeConflict = false,
    this.episode,
    this.absoluteEpisode,
    this.season,
    this.credit,
    this.series,
    this.platforms = const [],
    this.subtitles = '',
  });

  final String title;
  final String displayTitle;
  final String? quality;
  final String? episodeLabel;
  final List<String> labels;
  final List<String> sourceGroups;
  final List<String> titleCredits;

  bool get batch => episodeLabel?.contains('–') ?? false;

  /// Doubts about the title's annotations, such as several qualities.
  final List<String> warnings;
  final bool episodeConflict;

  /// 简体, 繁体, 日文, and the forms 内封, 内嵌, 外挂, as far as the title states
  /// them.
  final Set<String> languages;
  final Set<String> subtitleForms;

  /// Japanese lines beside Chinese ones, as in 简日, 简繁日 and 中日双语; the last
  /// leaves the script unstated.
  final bool bilingual;

  /// The title says so: 无中文字幕, 生肉, 【生】. A platform's name does not tell,
  /// since its rips carry Chinese for some shows and not others.
  final bool noChinese;

  List<String> get subtitleChoices => [
    ...resourceLanguages.where(languages.contains),
    if (bilingual) resourceBilingual,
    ...resourceSubtitleForms.where(subtitleForms.contains),
  ];

  /// As written, and the number some groups add in parentheses across seasons:
  /// `03(51)`.
  final double? episode;
  final double? absoluteEpisode;

  /// The season the title names: 第二季, S2, 2nd Season.
  final int? season;

  /// The leading bracket crediting the release: `[北宇治字幕组]`.
  final String? credit;

  /// The site's, else the title's, since sites without group pages, or whose
  /// pages have not arrived, leave only that.
  List<String> get groups => sourceGroups.isNotEmpty
      ? sourceGroups
      : titleCredits.isNotEmpty
      ? titleCredits
      : [?credit];

  /// What one group's releases of a series share across episodes, batches
  /// included. Quality, platform and encoding are left out, as groups release
  /// several side by side and change encoding mid-season. Null without a group,
  /// or without an episode or range.
  final String? series;

  /// The platforms the title names as ripped from, such as `Baha`; one group's
  /// rips of a series differ by them.
  final List<String> platforms;

  /// The subtitle wording of the title; empty when it states none.
  final String subtitles;
}

const resourceQualities = ['4K', '1080p', '720p'];

/// Selecting both takes either, and 简繁 releases meet both.
const resourceLanguages = ['简体', '繁体'];

/// Selected among the languages but met on its own, besides the scripts.
const resourceBilingual = '中日双语';

/// External files are left out: streams from a torrent do not load them.
const resourceSubtitleForms = ['内封'];

const List<String> resourceSubtitleChoices = [
  ...resourceLanguages,
  resourceBilingual,
  ...resourceSubtitleForms,
];

/// A saved selection in today's choices: 日文 reads as 中日双语, 内嵌 and 外挂
/// are dropped.
Set<String> resourceSubtitleSelection(Iterable<String> saved) => {
  for (final value in saved)
    if (value == '日文')
      resourceBilingual
    else if (resourceSubtitleChoices.contains(value))
      value,
};

final Map<String, List<RegExp>> _languagePatterns = {
  '简体': [
    RegExp(r'简(?:繁|日|体|中|英)|[繁中]简|(?:^|[\[【(（\s_/&])简(?=$|[\]】)）\s_/&])'),
    _token('CHS|SC|JPSC|ZHS|ZH-?HANS'),
    // "GB" is also a size unit ("1.2 GB").
    RegExp(r'(?<![a-z0-9.]|\d\s{1,2})GB(?![a-z0-9])', caseSensitive: false),
  ],
  '繁体': [
    RegExp(r'繁(?:简|日|体|中|英)|[简中]繁|(?:^|[\[【(（\s_/&])繁(?=$|[\]】)）\s_/&])'),
    _token('CHT|BIG5|TC|JPTC|ZHT|ZH-?HANT'),
  ],
  '日文': [
    RegExp('[简繁中]日|日[语文]|日(?:简|繁)'),
    _token('JP|JPN|JPSC|JPTC|JA'),
    // A fansub's 简体双语 puts Japanese lines beside its script.
    RegExp('(?:简体|繁体|简中|繁中)双语'),
  ],
};

RegExp _token(String pattern) =>
    RegExp('(?<![a-z0-9])(?:$pattern)(?![a-z0-9])', caseSensitive: false);

/// `[无中文字幕]`, `(1080P 无中文 多国字幕)`, `生肉`, `无字幕`, `【生】`.
final _noChinese = RegExp(r'无中文|生肉|无字幕|[\[【(（]生[\]】)）]');

final Map<String, int> _numerals = {
  for (final (i, c) in '一二三四五六七八九十'.split('').indexed) c: i + 1,
};
final List<RegExp> _seasons = [
  RegExp(r'第([一二三四五六七八九十]|\d{1,2})[季期]'),
  _token(r'S(\d{1,2})(?:E\d{1,3})?'),
  RegExp(
    r'(\d{1,2})(?:st|nd|rd|th)\s+Season|Season\s*(\d{1,2})',
    caseSensitive: false,
  ),
];

int? resourceSeason(String text) {
  final normalized = simplifiedChinese(text);
  for (final pattern in _seasons) {
    if (pattern.firstMatch(normalized) case final match?) {
      final value = match
          .groups([1, if (match.groupCount > 1) 2])
          .nonNulls
          .first;
      return int.tryParse(value) ?? _numerals[value];
    }
  }
  return null;
}

const _platforms = [
  'ABEMA',
  'Baha',
  'B-Global',
  'Bilibili',
  'CR',
  'Crunchyroll',
  'NF',
  'Netflix',
  'AMZN',
  'CATCHPLAY',
  'Disney+',
  'Disney',
  'U-NEXT',
  'iQIYI',
  'Viu',
  'KKTV',
  'MUSE',
  'Hulu',
  'YouTube',
];
final RegExp _platform = _token(_platforms.map(RegExp.escape).join('|'));
final Map<String, String> _platformByLower = {
  for (final name in _platforms) name.toLowerCase(): name,
};
final RegExp _bahaToken = _token('Baha');
final RegExp _bilingualPair = RegExp('中日|日中');
final RegExp _quality720 = _token(r'720p|1280\s*[x×*]\s*720');
final RegExp _quality1080 = _token(r'1080p|1920\s*[x×*]\s*1080');
final RegExp _quality4k = _token(
  r'(?:AI)?(?:2160p|4k)|(?:3840|4096)\s*[x×*]\s*2160',
);
final RegExp _aiUpscale = _token('AI(?:2160p|4k)');
final List<(String, RegExp)> _codecPatterns = [
  ('HEVC', _token('HEVC|x265|H[ ._-]?265')),
  ('AVC', _token('AVC|x264|H[ ._-]?264')),
  ('AV1', _token('AV1')),
  ('10bit', _token('10[- ]?bit|yuv420p10')),
  ('8bit', _token('8[- ]?bit|yuv420p8')),
];
final List<(String, RegExp)> _fallbackSubtitleTokens = [
  for (final language in const ['CHS', 'CHT', 'GB', 'BIG5', 'VOSTFR'])
    (language, _token(language)),
];
final _creditAmpersand = RegExp('[&＆]');
final _creditSeparator = RegExp(r'\s*[&＆]\s*');
final RegExp _specialToken = _token(r'SP(?:v\d+)?');
final _seasonEpisodePattern = RegExp(
  r'\bS(\d{1,2})E(\d{1,3})\b',
  caseSensitive: false,
);
final _longSingleEpisode = RegExp(r'[\[【〖]\s*第(\d{4})[话集]');
final RegExp _movieToken = _token('MOVIE');
final _creditMarker = RegExp(
  '字幕组|字幕組|汉化组|漢化組|工作室|Raws|Studio',
  caseSensitive: false,
);
final _episodeBlockPattern = RegExp(
  r'^(?:第?\d{1,3}(?:\s*[-–~～]\s*\d{1,3})?(?:话|集)?(?:\s*\+\s*SP[x×]?\d+)?|20\d{2})$',
  caseSensitive: false,
);
final _parenSource = RegExp(r'\((?:BD|WEB)\s[^)]*\)', caseSensitive: false);
final _trailingTech = RegExp(
  r'\s+(?:10[- ]?bit|8[- ]?bit|1080p|720p|2160p|4k|HEVC|AVC|AV1|BDRip|BD|WebRip|x26[45]|AAC|FLAC|OPUS|\d\.\d)(?:\s+(?:10[- ]?bit|8[- ]?bit|1080p|720p|2160p|4k|HEVC|AVC|AV1|BDRip|BD|WebRip|x26[45]|AAC|FLAC|OPUS|\d\.\d))*\s*$',
  caseSensitive: false,
);

final _brackets = RegExp(r'\[([^\]]+)\]|【([^】]+)】|〖([^〗]+)〗');
final _sourceQuality = RegExp(
  r'4k\s*(?:重扫(?:版)?|扫描(?:版)?|片源|母带|修复(?:版)?|重制(?:版)?)',
  caseSensitive: false,
);
final _repost = RegExp(r'^[\[【〖]\s*(?:搬运|转载)\s*[\]】〗]$');
final RegExp _format = _token('BDRemux|BDRip|BD|WebRip|WEB[- ]DL');
final _technical = RegExp(
  r'^(?:(?:BDRemux|BDRip|BD|WEBRip|WEB(?:[- ]DL)?|HDTV|REMUX|HEVC|AVC|AV1|H[ ._-]?26[45]|x26[45]|AAC|FLAC|OPUS|TRUEHD|DTS|MP4|MKV|PGS|SRT|ASS|1080p|720p|2160p|(?:3840|1920|1280)\s*[x×*]\s*\d+|4K|10[- ]?BIT|8[- ]?BIT|GB|BIG5|CHS|CHT|JPN|FIN|END|V\d|RESEED|MOVIE|SP|OVA|ONA)(?=$|[\s_/+(.-])|(?:REMAKE重制版|国漫|合集|搬运|转载|生)$|(?:简繁|简体|繁体|简中|繁中|简日|繁日|粤日|内封|外挂|无中文|生肉|无字幕))',
  caseSensitive: false,
);

/// A search ranks and filters its results again on every update, so each
/// title is parsed once.
final _described = <String, ResourceTitleInfo>{};

ResourceTitleInfo describeResource(
  String original, {
  Iterable<String> releaseGroups = const [],
}) {
  final key = _describedKey(original, releaseGroups);
  if (_described[key] case final info?) return info;
  if (_described.length >= 4096) _described.clear();
  return _described[key] = _describe(original, releaseGroups);
}

String _describedKey(String original, Iterable<String> releaseGroups) =>
    releaseGroups.isEmpty
    ? original
    : [original, ...releaseGroups].join('\u0000');

/// Worked out off the UI isolate, for that isolate to [keepDescribed].
Map<String, ResourceTitleInfo> describeReleases(
  Iterable<TorrentRelease> releases,
) => {
  for (final release in releases)
    _describedKey(release.title, release.releaseGroups): describeResource(
      release.title,
      releaseGroups: release.releaseGroups,
    ),
};

void keepDescribed(Map<String, ResourceTitleInfo> described) {
  if (_described.length + described.length > 4096) _described.clear();
  _described.addAll(described);
}

ResourceTitleInfo _describe(String original, Iterable<String> releaseGroups) {
  final title = original.trim();
  final normalized = simplifiedChinese(title);
  final sourceGroups = releaseGroups
      .map((value) => value.trim())
      .where((value) => value.isNotEmpty)
      .toSet()
      .toList();
  final outputText = normalized.replaceAll(_sourceQuality, '');
  final qualities = _qualities(outputText);
  final quality = qualities.length == 1 ? qualities.single : null;
  final noChinese = _noChinese.hasMatch(normalized);
  final languages = _languages(normalized, noChinese: noChinese);
  final subtitleForms = {
    if (!noChinese)
      for (final form in const ['内封', '内嵌', '外挂'])
        if (normalized.contains(form)) form,
  };
  final subtitleLabels = noChinese ? ['无中文字幕'] : _subtitleLabels(normalized);
  // Bahamut streams carry burned-in traditional subtitles, which rips of
  // them seldom state in full.
  if (!noChinese && _bahaToken.hasMatch(normalized)) {
    _assumeBahaSubtitles(languages, subtitleForms, subtitleLabels);
  }
  final labels = [
    ..._qualityLabels(normalized, outputText, qualities),
    ?_formatLabel(normalized),
    ..._codecLabels(normalized),
    ...subtitleLabels,
  ];
  final first = _leadBlock(title);
  final prefix = _creditPrefix(title, first);
  final titleCredits = _titleCredits(prefix);
  final episode = _episodeOf(normalized, first?.start);
  final display = _displayTitle(
    title,
    first?.start,
    titleCredits: titleCredits,
    sourceGroups: sourceGroups,
  );
  final season = resourceSeason(normalized);
  final credit =
      prefix == null || _technical.hasMatch(simplifiedChinese(prefix))
      ? null
      : prefix.trim();
  return ResourceTitleInfo(
    title: title,
    displayTitle: display,
    quality: quality,
    languages: languages,
    subtitleForms: subtitleForms,
    bilingual:
        !noChinese &&
        languages.contains('日文') &&
        (languages.any(resourceLanguages.contains) ||
            _bilingualPair.hasMatch(normalized)),
    noChinese: noChinese,
    labels: labels.toSet().toList(),
    warnings: [
      if (qualities.length > 1) '画质不确定',
      if (episode.conflict) '集数范围有误',
    ],
    sourceGroups: sourceGroups,
    titleCredits: titleCredits,
    episodeLabel: episode.label,
    episodeConflict: episode.conflict,
    episode: episode.number,
    absoluteEpisode: episode.absolute,
    season: season,
    credit: credit,
    series: _series(credit ?? sourceGroups.firstOrNull, season, episode),
    platforms: _platformsOf(normalized),
    subtitles: ([
      ...languages,
      ...subtitleForms,
      ...subtitleLabels.toSet(),
    ]..sort()).join('|'),
  );
}

Set<String> _qualities(String outputText) => {
  if (_quality720.hasMatch(outputText)) '720p',
  if (_quality1080.hasMatch(outputText)) '1080p',
  if (_quality4k.hasMatch(outputText)) '4K',
};

Set<String> _languages(String normalized, {required bool noChinese}) => {
  for (final entry in _languagePatterns.entries)
    if (entry.value.any((pattern) => pattern.hasMatch(normalized)))
      if (!(noChinese && resourceLanguages.contains(entry.key))) entry.key,
};

List<String> _qualityLabels(
  String normalized,
  String outputText,
  Set<String> qualities,
) => [
  ...qualities,
  // Upscaled rips: `[CR WebRip AI2160p]` beside the group's own 1080p.
  if (_aiUpscale.hasMatch(outputText)) 'AI 超分',
  if (_sourceQuality.firstMatch(normalized) case final source?)
    '${source.group(0)}（片源）',
];

String? _formatLabel(String normalized) =>
    switch (_format.firstMatch(normalized)?.group(0)?.toUpperCase()) {
      null => null,
      'BDRIP' => 'BDRip',
      'BDREMUX' => 'BDRemux',
      'WEBRIP' => 'WebRip',
      'WEB DL' => 'WEB-DL',
      final format => format,
    };

List<String> _codecLabels(String normalized) => [
  for (final (label, pattern) in _codecPatterns)
    if (pattern.hasMatch(normalized)) label,
];

final _subtitleWording = RegExp(
  '(?:内封)?(?:简繁日|简繁|简日|繁日|简体中文|繁体中文|简体|繁体|简中|繁中|粤日)(?:中文)?(?:双语|多语)?(?:内封|内嵌|外挂)?(?:字幕)?',
);

List<String> _subtitleLabels(String normalized) {
  final matches = [
    for (final match in _subtitleWording.allMatches(normalized))
      match.group(0)!,
  ];
  if (matches.isNotEmpty) return matches;
  return [
    for (final (language, pattern) in _fallbackSubtitleTokens)
      if (pattern.hasMatch(normalized)) language,
  ];
}

void _assumeBahaSubtitles(
  Set<String> languages,
  Set<String> subtitleForms,
  List<String> subtitleLabels,
) {
  final stated = [if (languages.isEmpty) '繁体', if (subtitleForms.isEmpty) '内嵌'];
  if (languages.isEmpty) languages.add('繁体');
  if (subtitleForms.isEmpty) subtitleForms.add('内嵌');
  if (stated.isNotEmpty) subtitleLabels.add(stated.join());
}

RegExpMatch? _leadBlock(String title) {
  final blocks = _brackets.allMatches(title).toList();
  // Reposts lead with a marker before the group's own title: [搬運][ANi].
  var lead = 0;
  while (lead < blocks.length - 1 &&
      _repost.hasMatch(simplifiedChinese(blocks[lead].group(0)!)) &&
      title
          .substring(blocks[lead].end, blocks[lead + 1].start)
          .trim()
          .isEmpty) {
    lead++;
  }
  return blocks.elementAtOrNull(lead);
}

String? _creditPrefix(String title, RegExpMatch? first) =>
    first != null &&
        title.substring(0, first.start).replaceAll(_brackets, '').trim().isEmpty
    ? (first.group(1) ?? first.group(2) ?? first.group(3))!
    : null;

List<String> _titleCredits(String? prefix) =>
    prefix != null &&
        !_technical.hasMatch(simplifiedChinese(prefix)) &&
        _creditAmpersand.hasMatch(prefix)
    ? prefix.split(_creditSeparator).where((e) => e.isNotEmpty).toList()
    : <String>[];

class _Episode {
  const _Episode({
    this.label,
    this.number,
    this.absolute,
    this.conflict = false,
    this.ranged = false,
  });

  final String? label;
  final double? number;
  final double? absolute;
  final bool conflict;
  final bool ranged;
}

// Long-running shows reach four digits, which only count written as
// 第1218集 so a year such as [2026] is not taken for an episode.
final _episodeRange = RegExp(
  r'(?:[\[【〖|]\s*第?)(\d{1,3})\s*[-–~～]\s*(\d{1,3})(?:话|集)?(?:\s*\+\s*SP[x×]?(\d+))?',
  caseSensitive: false,
);
final _longEpisodeRange = RegExp(
  r'[\[【〖|]\s*第(\d{4})\s*[-–~～]\s*(\d{4})\s*[话集](?:\s*\+\s*SP[x×]?(\d+))?',
  caseSensitive: false,
);

_Episode _episodeOf(String normalized, int? firstStart) {
  final range =
      _episodeRange.firstMatch(normalized) ??
      _longEpisodeRange.firstMatch(normalized);
  if (range != null) {
    return _Episode(
      label:
          '${range.group(1)}–${range.group(2)}'
          '${range.group(3) == null ? '' : ' + SP×${range.group(3)}'}',
      conflict: int.parse(range.group(1)!) > int.parse(range.group(2)!),
      ranged: true,
    );
  }
  if (_specialToken.firstMatch(normalized) case final special?) {
    return _Episode(label: '特别篇 ${special.group(0)}');
  }
  return _singleEpisode(normalized, firstStart);
}

// [12] [第12话] [03(51)] [12 END], [07+ES07] with an extra short after
// the episode, " - 12", " - 03(51) " and EP12.
final _singleEpisodePattern = RegExp(
  r'[\[【〖]\s*第?(\d{1,3}(?:\.5)?)(?:\((\d{1,4})\))?(?:话|集|(?:\s*(?:v\d|END|完))?(?:\s*\+\s*[a-z]{1,3}\d{0,3})?(?:\s*[\]】〗]|\s*[-–]\s*[^\d]))|\s-\s?(\d{1,3}(?:\.5)?)(?:\((\d{1,4})\))?(?:\s*(?:v\d|END|完))?(?=[\s\[(【]|$)|(?<![a-z])EP\s?(\d{1,3})(?!\d)',
  caseSensitive: false,
);

_Episode _singleEpisode(String normalized, int? firstStart) {
  final seasonEpisode = _seasonEpisodePattern.firstMatch(normalized);
  if (seasonEpisode != null) {
    return _Episode(
      label: 'S${seasonEpisode.group(1)} 第 ${seasonEpisode.group(2)} 话',
      number: double.parse(seasonEpisode.group(2)!),
    );
  }
  final single = _singleEpisodePattern
      .allMatches(normalized)
      .where((match) => match.start != firstStart)
      .firstOrNull;
  if (single != null) {
    final number = single.group(1) ?? single.group(3) ?? single.group(5)!;
    final across = single.group(2) ?? single.group(4);
    return _Episode(
      label: across == null ? '第 $number 话' : '$number($across)',
      number: double.parse(number),
      absolute: across == null ? null : double.parse(across),
    );
  }
  final long = _longSingleEpisode
      .allMatches(normalized)
      .where((match) => match.start != firstStart)
      .firstOrNull;
  if (long != null) {
    return _Episode(
      label: '第 ${long.group(1)} 话',
      number: double.parse(long.group(1)!),
    );
  }
  if (_movieToken.hasMatch(normalized) || normalized.contains('剧场版')) {
    return const _Episode(label: '剧场版');
  }
  return const _Episode();
}

String _displayTitle(
  String title,
  int? firstStart, {
  required List<String> titleCredits,
  required List<String> sourceGroups,
}) {
  var display = title.replaceAllMapped(_brackets, (match) {
    final text = (match.group(1) ?? match.group(2) ?? match.group(3))!.trim();
    final normalizedBlock = simplifiedChinese(text);
    final credit =
        match.start == firstStart &&
        (titleCredits.isNotEmpty ||
            sourceGroups.contains(text) ||
            _creditMarker.hasMatch(text));
    final episodeBlock =
        match.start != firstStart &&
        _episodeBlockPattern.hasMatch(normalizedBlock);
    return credit || episodeBlock || _technical.hasMatch(normalizedBlock)
        ? ' '
        : ' $text ';
  });
  display = display.replaceAll(_parenSource, ' ');
  display = display.replaceAll(_trailingTech, '');
  display = display.replaceAll(_spaces, ' ').trim();
  return display.isEmpty ? title : display;
}

String? _series(String? releaser, int? season, _Episode episode) =>
    (episode.number == null && !episode.ranged) ||
        releaser == null ||
        releaser.isEmpty
    ? null
    : [simplifiedChinese(releaser).toLowerCase(), season ?? ''].join('|');

List<String> _platformsOf(String normalized) => {
  for (final match in _platform.allMatches(normalized))
    _platformByLower[match.group(0)!.toLowerCase()]!,
}.toList()..sort();

/// The names of the selections [info] states nothing for, so such titles can
/// follow confirmed ones; null when it fails one. Every subtitle choice is of
/// Chinese subtitles, so a title saying it has none fails any.
List<String>? resourceSelectionGaps(
  ResourceTitleInfo info, {
  Set<String> qualities = const {},
  Set<String> groups = const {},
  Set<String> languages = const {},
  Set<String> subtitleForms = const {},
}) {
  if (info.noChinese && (languages.isNotEmpty || subtitleForms.isNotEmpty)) {
    return null;
  }
  final gaps = <String>{};
  for (final (name, selected, values) in [
    ('画质', qualities, [?info.quality]),
    ('字幕组', groups, info.groups),
    (
      '字幕',
      languages.intersection(resourceLanguages.toSet()),
      info.bilingual
          ? info.languages.difference(const <String>{'日文'})
          : info.languages,
    ),
    // Releases stating their languages state whether they are bilingual.
    (
      '字幕',
      languages.intersection(const <String>{resourceBilingual}),
      [
        if (info.bilingual)
          resourceBilingual
        else if (info.languages.isNotEmpty)
          '单语',
      ],
    ),
    ('字幕', subtitleForms, info.subtitleForms),
  ]) {
    if (selected.isEmpty) continue;
    // So a typed 喵萌 finds 喵萌奶茶屋.
    if (name == '字幕组'
        ? groupsMatch(values, selected)
        : values.any(selected.contains)) {
      continue;
    }
    if (values.isNotEmpty) return null;
    gaps.add(name);
  }
  return gaps.toList();
}

/// `简繁内封`, as the title words it, or `未标明字幕`.
String subtitleName(ResourceTitleInfo info) {
  final stated = info.subtitles.split('|').toSet();
  final words = info.labels.where(stated.contains);
  if (words.isNotEmpty) return words.join(' ');
  final named = [...info.languages, ...info.subtitleForms];
  return named.isEmpty ? '未标明字幕' : named.join();
}

/// The display title without its episode, shared by a series' releases.
String resourceSeriesTitle(ResourceTitleInfo info) => info.displayTitle
    .replaceFirst(_episodeSuffix, ' ')
    .replaceAll(_spaces, ' ')
    .trim();

final _episodeSuffix = RegExp(
  r'\s-\s?\d{1,3}(?:\.5)?(?:\(\d{1,4}\))?(?:\s*(?:v\d|END|完))?(?=\s|$)|(?<![a-z])EP\s?\d{1,3}(?:\s*END)?|\bS\d{1,2}E\d{1,3}\b|(?<=^|\s)\d{1,3}\(\d{1,4}\)(?=\s|$)',
  caseSensitive: false,
);
final _spaces = RegExp(r'\s+');

/// A group leaves subtitles out of some titles of a series (`ASSx2` beside
/// `[简繁内封字幕]`), so a release stating none takes what the group's other
/// releases of the series from the same platform state, where they agree. The
/// release returned stands for the given one's subtitles only.
ResourceTitleInfo Function(ResourceTitleInfo) seriesSubtitles(
  Iterable<ResourceTitleInfo> releases,
) {
  String key(ResourceTitleInfo info) =>
      '${info.series}|${info.platforms.join(' ')}';
  bool states(ResourceTitleInfo info) =>
      info.noChinese ||
      info.languages.isNotEmpty ||
      info.subtitleForms.isNotEmpty;
  final stated = <String, Map<String, ResourceTitleInfo>>{};
  for (final info in releases) {
    if (info.series != null && states(info)) {
      (stated[key(info)] ??= {})[subtitleName(info)] ??= info;
    }
  }
  return (info) => info.series != null && !states(info)
      ? switch (stated[key(info)]) {
          final named? when named.length == 1 => named.values.single,
          _ => info,
        }
      : info;
}
