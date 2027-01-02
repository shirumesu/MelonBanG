import '../../domain/catalog.dart';
import '../../domain/chinese_script.dart';
import 'title_matching.dart';

String resourceEpisodeKeyword(Episode? episode) {
  if (episode == null) return '';
  final sort = episode.sort;
  return sort == sort.roundToDouble()
      ? '${episode.numberedApart ? 'SP' : ''}${sort.toInt().toString().padLeft(2, '0')}'
      : sort.toString();
}

/// The episode an episode term names: [chapter] for its own keyword, else read
/// as a site names its entries (`03`, `S01E03`, `第3话`, `SP03`). Null for an
/// empty or unrecognized term, which searches the whole subject.
Episode? keywordEpisode(Subject subject, String keyword, Episode? chapter) {
  final text = keyword.trim();
  if (text.isEmpty) return null;
  if (chapter != null && text == resourceEpisodeKeyword(chapter)) {
    return chapter;
  }
  return sourceEpisode(subject, text);
}

/// Resource names are catalogue aliases, never guessed from a release title.
List<String> resourceNames(Subject subject) {
  final values = <String>[
    subject.title,
    ?subject.name,
    ?subject.nameCn,
    ?subject.displayName,
    ...subject.aliases,
  ];
  final seen = <String>{};
  return values
      .where((value) {
        final key = simplifiedChinese(value.trim()).toLowerCase();
        return key.isNotEmpty && value != '未命名' && seen.add(key);
      })
      .map((value) => value.trim())
      .toList();
}

class ResourceTerms {
  const ResourceTerms({
    required this.keyword,
    this.names = const [],
    this.episodeKeyword = '',
  });

  ResourceTerms.of(Subject subject, Episode? episode)
    : keyword = subject.title,
      names = resourceNames(subject),
      episodeKeyword = resourceEpisodeKeyword(episode);

  final String keyword;
  final String episodeKeyword;
  final List<String> names;

  List<String> get searchNames => {
    keyword.trim(),
    ...names.map((e) => e.trim()),
  }.where((e) => e.isNotEmpty).toList();
}
