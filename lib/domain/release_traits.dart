import 'chinese_script.dart';
import 'resource_title.dart';

final _groupWhitespace = RegExp(r'\s+');

/// Ignores script, case and spacing.
String groupKey(String name) =>
    simplifiedChinese(name).toLowerCase().replaceAll(_groupWhitespace, '');

/// The site's groups, then the title's leading bracket, since sites without
/// group pages leave only that.
List<String> creditedGroups(ResourceTitleInfo info) =>
    {...info.groups, ?info.credit}.toList();

/// Names match when one holds the other, so 银色子弹 finds 银色子弹字幕组; names
/// of a single character only match whole.
bool groupsMatch(Iterable<String> credited, Iterable<String> wanted) {
  final keys = [for (final name in wanted) groupKey(name)];
  for (final name in credited) {
    final key = groupKey(name);
    if (key.isEmpty) continue;
    for (final want in keys) {
      if (want.isEmpty) continue;
      if (key == want) return true;
      final shorter = key.length < want.length ? key : want;
      if (shorter.length >= 2 && (key.contains(want) || want.contains(key))) {
        return true;
      }
    }
  }
  return false;
}

/// Null when none matches.
int? preferredGroupIndex(Iterable<String> credited, List<String> preferred) {
  for (final (index, name) in preferred.indexed) {
    if (groupsMatch(credited, [name])) return index;
  }
  return null;
}

final _rebroadcast = RegExp('重映|重播|补档|再放送|数码重制');
final _revision = RegExp(
  r'(?:(?<![a-z0-9])|(?<=\d))v([2-9])(?![a-z0-9])',
  caseSensitive: false,
);

/// A rebroadcast, such as 数码重映第689集, whose number is not the week's.
bool releaseRebroadcast(String title) =>
    _rebroadcast.hasMatch(simplifiedChinese(title));

/// A corrected release of an episode: `v2`, `03v2`.
bool releaseRevision(String title) => _revision.hasMatch(title);
