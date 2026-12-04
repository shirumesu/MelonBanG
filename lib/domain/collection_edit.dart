import 'package:characters/characters.dart';

import '../core/json.dart';

const collectionTagLimit = 10;
const collectionCommentLimit = 380;

final _tagSeparator = RegExp('[,，]');

/// Bangumi keeps collections in a three-byte utf8 MySQL table, so characters
/// past U+FFFF, most emoji among them, are saved as "?".
bool _beyondThreeBytes(int rune) => rune > 0xFFFF;

/// What Go's unicode.IsPrint refuses, tab and line breaks aside; Bangumi
/// rejects comments and tags holding any of it.
final _unprintable = RegExp(
  r'[^\t\n\r \p{L}\p{M}\p{N}\p{P}\p{S}]',
  unicode: true,
);

const _unprintableNames = {0x3000: '全角空格', 0xA0: '不换行空格'};

/// Why Bangumi would garble or refuse [text] in a 吐槽 or tag, or null when
/// it keeps the text as typed.
String? collectionTextIssue(String text) {
  final garbled = text.characters
      .where((character) => character.runes.any(_beyondThreeBytes))
      .toSet();
  if (garbled.isNotEmpty) {
    final shown = garbled.take(5).join(' ');
    return '含有 Bangumi 不支持的字符 $shown，保存后会变成「?」';
  }
  // Bangumi trims the ends before checking.
  final unprintable = {
    for (final rune in text.trim().runes)
      if (_unprintable.hasMatch(String.fromCharCode(rune)))
        _unprintableNames[rune] ?? '不可见字符',
  };
  if (unprintable.isEmpty) return null;
  return '含有 Bangumi 不接受的${unprintable.join('、')}';
}

/// Tags typed into one field, separated by half- or full-width commas.
List<String> splitCollectionTags(String text) => text.split(_tagSeparator);

/// Typing a comma adds the tags typed so far.
bool endsWithTagSeparator(String text) =>
    text.endsWith(',') || text.endsWith('，');

List<String> normalizeCollectionTags(Iterable<String> values) {
  final tags = values
      .map((value) => value.trim())
      .where((value) => value.isNotEmpty)
      .toSet()
      .toList();
  if (tags.length > collectionTagLimit) {
    throw const FormatException('最多 $collectionTagLimit 个标签');
  }
  if (tags.any((tag) => RegExp(r'\s').hasMatch(tag))) {
    throw const FormatException('标签不能包含空白字符');
  }
  if (tags.any((tag) => tag.runes.length < 2)) {
    throw const FormatException('标签至少两个字');
  }
  for (final tag in tags) {
    if (collectionTextIssue(tag) case final issue?) {
      throw FormatException('标签$issue');
    }
  }
  return tags;
}

/// The Bangumi fields a queued subject edit changes.
Json collectionMutationFields(Json mutation) => object(mutation['fields']);

const collectionFieldNames = {
  'type': 'status',
  'rate': 'userScore',
  'tags': 'collectionTags',
  'comment': 'comment',
};
