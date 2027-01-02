/// What next.bgm.tv answers, in the shape api.bgm.tv gives the same things,
/// so that one mapping reads both.
library;

import '../../core/json.dart';

/// A subject, whole or as lists name it: those tell its episodes and date
/// only in a line such as `28话 / 2023年9月29日 / 斎藤圭一郎`.
Json subjectFromNext(Json subject) {
  final info = '${subject['info'] ?? ''}';
  final collection = object(subject['collection']);
  return {
    'id': subject['id'],
    'type': subject['type'],
    'name': subject['name'],
    'name_cn': subject['nameCN'],
    'images': subject['images'],
    'summary': subject['summary'],
    'date': _airDate(object(subject['airtime'])['date'] as String? ?? info),
    'platform': object(subject['platform'])['typeCN'],
    'eps': subject['eps'] ?? _episodesIn(info),
    'nsfw': subject['nsfw'],
    'rating': {
      ...object(subject['rating']),
      'score': scoreFromNext(subject['rating']),
    },
    'tags': subject['tags'],
    'meta_tags': subject['metaTags'],
    'infobox': _infobox(subject['infobox']),
    if (collection.isNotEmpty)
      'collection': {
        for (final (index, name) in const [
          'wish',
          'collect',
          'doing',
          'on_hold',
          'dropped',
        ].indexed)
          name: collection['${index + 1}'] ?? 0,
      },
  };
}

/// The user's entry of a [subject] that carries it, null for one that is not
/// collected.
Json? collectedFromNext(Json subject) {
  final interest = object(subject['interest']);
  if (interest.isEmpty) return null;
  final value = subjectFromNext(subject);
  return {
    'subject_id': subject['id'],
    'type': interest['type'],
    'rate': interest['rate'],
    'tags': interest['tags'],
    'comment': interest['comment'],
    'ep_status': interest['epStatus'],
    'updated_at': DateTime.fromMillisecondsSinceEpoch(
      number(interest['updatedAt']).toInt() * 1000,
      isUtc: true,
    ).toIso8601String(),
    'subject': {
      ...value,
      'score': object(value['rating'])['score'],
      'short_summary': String.fromCharCodes(
        '${subject['summary'] ?? ''}'.runes.take(120),
      ),
      'collection_total': object(value['collection']).values
          .fold<num>(0, (total, count) => total + (count as num)),
    },
  };
}

/// An episode of a show whose first main one is numbered [first].
Json episodeFromNext(Json episode, {required double first}) => {
  'id': episode['id'],
  'subject_id': episode['subjectID'],
  'type': episode['type'],
  'sort': episode['sort'],
  'ep': number(episode['type']) == 0
      ? _whole(number(episode['sort']) - first + 1)
      : 0,
  'name': episode['name'],
  'name_cn': episode['nameCN'],
  'airdate': episode['airdate'],
  'duration_seconds': _seconds('${episode['duration'] ?? ''}'),
};

/// A character or person.
Json creditFromNext(Json credit) => {
  'id': credit['id'],
  'name': credit['name'],
  'images': _portrait(credit['images']),
  'summary': credit['summary'],
  'infobox': _infobox(credit['infobox']),
};

/// A character of a subject, with who plays it.
Json characterFromNext(Json row) => {
  ...creditFromNext(object(row['character'])),
  'relation': _roles[intOrNull(row['type'])],
  'actors': actorsFromNext(row),
};

/// Who plays the character of a [row].
List<Json> actorsFromNext(Json row) => byId([
  for (final cast in objects(row['casts']))
    creditFromNext(object(cast['person'])),
]);

/// [rows] in the order api.bgm.tv lists them.
List<Json> byId(List<Json> rows, [String id = 'id']) =>
    rows..sort((a, b) => number(a[id]).compareTo(number(b[id])));

/// Those who held the position of a [row] in a subject.
Iterable<Json> staffFromNext(Json row) => [
  for (final staff in objects(row['staffs']))
    {
      ...creditFromNext(object(staff['person'])),
      'relation': object(row['position'])['cn'],
    },
];

/// A subject [row] of a character's page, with the role played in it, or of
/// a person's, once per position held.
Iterable<Json> workFromNext(Json row) {
  final subject = object(row['subject']);
  return [
    for (final role
        in row['positions'] is List
            ? objects(row['positions'])
                  .map((position) => object(position['type'])['cn'])
            : [_roles[intOrNull(row['type'])]])
      {
        'id': subject['id'],
        'type': subject['type'],
        'name': subject['name'],
        'name_cn': subject['nameCN'],
        'image': object(subject['images'])['large'],
        'staff': role,
      },
  ];
}

/// The characters a person [row] played, once per subject.
Iterable<Json> partFromNext(Json row) => [
  for (final relation in objects(row['relations']))
    {
      ...creditFromNext(object(row['character'])),
      'subject_id': object(relation['subject'])['id'],
      'subject_type': object(relation['subject'])['type'],
      'subject_name': object(relation['subject'])['name'],
      'subject_name_cn': object(relation['subject'])['nameCN'],
    },
];

const _roles = {1: '主角', 2: '配角', 3: '客串', 4: '闲角', 5: '旁白', 6: '声库'};

/// Only the filled-in rows and values; next lists the empty ones too.
List<Json> _infobox(Object? rows) => [
  for (final row in objects(rows))
    if ([
          for (final value in objects(row['values']))
            if ('${value['v'] ?? ''}'.isNotEmpty) value,
        ]
        case final values when values.isNotEmpty)
      {'key': row['key'], 'value': values},
];

/// next's `medium` is half the size of api's.
Json _portrait(Object? images) {
  final set = object(images);
  return {
    ...set,
    if (set['medium'] case final String medium)
      'medium': medium.replaceFirst('/r/200/', '/r/400/'),
  };
}

/// A [rating]'s score to one decimal, from its votes: next gives two, and
/// 8.446 rounded to 8.45 first would end up 8.5.
num? scoreFromNext(Object? rating) {
  final votes = object(rating)['count'] as List?;
  if (votes == null) return null;
  var total = 0;
  var sum = 0;
  for (final (index, count) in votes.cast<int>().indexed) {
    total += count;
    sum += (index + 1) * count;
  }
  return total == 0 ? 0 : (sum / total * 10).round() / 10;
}

num _whole(double value) =>
    value == value.truncateToDouble() ? value.toInt() : value;

final _infoEpisodes = RegExp(r'(?:^|/ )(\d+)话');

/// `2023年9月29日`, `2021-8-25`, `2014.02.27`.
final _fullDate = RegExp(r'(\d{4})[年./-](\d{1,2})[月./-](\d{1,2})');

int? _episodesIn(String info) =>
    int.tryParse(_infoEpisodes.firstMatch(info)?[1] ?? '');

/// Null without a full date, which next gives as `0000-00-00`.
String? _airDate(String text) => switch (_fullDate.firstMatch(text)) {
  final date? when date[1] != '0000' =>
    '${date[1]}-${date[2]!.padLeft(2, '0')}-${date[3]!.padLeft(2, '0')}',
  _ => null,
};

final _clock = RegExp(r'^(?:(\d+):)?(\d+):(\d+)$');
final _units = RegExp(r'^(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?$');

/// `00:26:00`, `24m` or `1h30m` in seconds, 0 for anything else.
int _seconds(String duration) {
  final match = _clock.firstMatch(duration) ?? _units.firstMatch(duration);
  if (match == null) return 0;
  final [hours, minutes, seconds] = [
    for (final part in match.groups([1, 2, 3])) int.parse(part ?? '0'),
  ];
  return hours * 3600 + minutes * 60 + seconds;
}
