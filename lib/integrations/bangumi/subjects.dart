import '../../core/json.dart';
import '../../core/network.dart';
import '../../domain/catalog.dart';
import 'next_shapes.dart';
import 'paging.dart';
import 'servers.dart';

/// Public Bangumi subject reads, mapped to the stored catalogue shapes that
/// `Subject.fromJson` and saved detail documents use.
class BangumiSubjects {
  BangumiSubjects(this.api, this.servers, {this.authToken});
  final ApiClient api;
  final BangumiServers servers;
  final Future<String?> Function()? authToken;
  static const _episodePage = 200;

  /// Reads as a guest, whom both servers tell that an R18 subject does not
  /// exist: one not found is asked for again as the user.
  Future<dynamic> _get(BangumiCall call, String path) =>
      call.send(path, (uri, cancel) async {
        try {
          return await api.json(uri, cancel: cancel);
        } on ApiException catch (e) {
          if (e.status != 404) rethrow;
          final token = await authToken?.call();
          if (token == null || token.isEmpty) rethrow;
          return await api.json(
            uri,
            headers: {'Authorization': 'Bearer $token'},
            cancel: cancel,
          );
        }
      });

  /// Every row of a list next.bgm.tv pages; [path] ends in its query.
  Future<List<Json>> _all(BangumiCall call, String path) =>
      everyRow(100, (offset) => _get(call, '${path}limit=100&offset=$offset'));

  Future<Json> subject(int id) async => _subject(
    await servers.read(
      api: (call) async => object(await _get(call, '/v0/subjects/$id')),
      next: (call) async =>
          subjectFromNext(object(await _get(call, '/p1/subjects/$id'))),
    ),
  );

  /// One page of anime matching [query], as `data/total/offset/hasMore`.
  /// Kind, source, region and genres are Bangumi's public tags (`meta_tags`);
  /// [SubjectQuery.tag] is a user tag. Air dates are only for the public API:
  /// next.bgm.tv compares them as text with the index's numbers, and answers
  /// that nothing matches.
  Future<Json> search(
    SubjectQuery query, {
    required int limit,
    required int offset,
  }) async {
    final metaTags = [
      ?query.kind,
      ?query.source,
      ?query.region,
      ...query.genres,
    ];
    final token = await authToken?.call();
    Future<Json> ask(BangumiCall call, String version, Json filter) async {
      Future<Json> send(Map<String, String> headers) => call.send(
        '/$version/search/subjects?limit=$limit&offset=$offset',
        (uri, cancel) => api.ask(
          uri,
          {
            'keyword': query.keyword,
            'sort': query.order.name,
            'filter': {
              'type': [2],
              'nsfw': true,
              // Unranked subjects would otherwise lead the ranking.
              if (query.order == SubjectSort.rank) 'rank': ['>0'],
              ...filter,
            },
          },
          headers: headers,
          cancel: cancel,
        ),
      );
      if (token != null && token.isNotEmpty) {
        try {
          return await send({'Authorization': 'Bearer $token'});
        } on ApiException catch (e) {
          if (e.status != 401 && e.status != 403) rethrow;
        }
      }
      return await send(const {});
    }

    final response = await servers.read(
      api: (call) => ask(call, 'v0', {
        if (query.tag case final tag?) 'tag': [tag],
        if (metaTags.isNotEmpty) 'meta_tags': metaTags,
        if (query.airDates.isNotEmpty) 'air_date': query.airDates,
      }),
      next: query.airDates.isNotEmpty
          ? null
          : (call) async {
              final found = await ask(call, 'p1', {
                if (query.tag case final tag?) 'tags': [tag],
                if (metaTags.isNotEmpty) 'metaTags': metaTags,
              });
              // It once found nothing by date where api.bgm.tv found
              // hundreds, so finding nothing is for that one to say.
              if (number(found['total']) == 0) {
                throw const BangumiUnsettled();
              }
              return {
                ...found,
                'data': objects(found['data']).map(subjectFromNext).toList(),
              };
            },
    );
    final data = objects(response['data']).map(_subject).toList();
    final total = number(response['total']).toInt();
    return {
      'data': data,
      'total': total,
      'offset': offset,
      'hasMore': offset + limit < total && offset + limit <= 5000,
    };
  }

  /// Main episodes in order, the first page then the remaining pages, and
  /// last the specials ([_specials]), requested alongside the main ones.
  Stream<List<Json>> episodes(int id) async* {
    final specials = _episodePages(id, 1).expand((page) => page).toList()
      ..ignore();
    final main = <Json>[];
    await for (final page in _episodePages(id, 0)) {
      main.addAll(page);
      yield page;
    }
    yield _specials(main, await specials);
  }

  Stream<List<Json>> _episodePages(int id, int type) async* {
    // The number of the first main episode, which api.bgm.tv counts from.
    double? start;
    Future<Json> page(int offset) => servers.read(
      api: (call) async => object(
        await _get(
          call,
          '/v0/episodes?subject_id=$id&type=$type&limit=$_episodePage&offset=$offset',
        ),
      ),
      next: (call) async {
        final found = object(
          await _get(
            call,
            '/p1/subjects/$id/episodes?type=$type&limit=$_episodePage&offset=$offset',
          ),
        );
        // It takes type 0 for every type: the main ones come first, and
        // what follows them is left out here.
        final rows = objects(found['data'])
            .where((episode) => number(episode['type']) == type)
            .toList();
        final first = start ?? number(rows.firstOrNull?['sort']);
        return {
          'total': found['total'],
          'data': [for (final row in rows) episodeFromNext(row, first: first)],
        };
      },
    );
    final first = await page(0);
    if (objects(first['data']).firstOrNull case final episode?) {
      start = number(episode['sort']) - number(episode['ep']) + 1;
    }
    yield _episodes(first, id);
    final total = number(first['total']).toInt();
    final rest = await Future.wait([
      for (var offset = _episodePage; offset < total; offset += _episodePage)
        page(offset),
    ]);
    for (final response in rest) {
      yield _episodes(response, id);
    }
  }

  /// Every special (SP, OVA, 番外, 总集篇) by Bangumi's number, placed in
  /// broadcast order by its air date: `order` puts it after the last main
  /// episode aired before that day, and `follows` names that episode when
  /// another main episode comes after it (SP1 aired between 17 and 18
  /// follows 17). Specials without a date come last.
  List<Json> _specials(List<Json> main, List<Json> specials) {
    final run = [...main]
      ..sort((a, b) => number(a['absolute']).compareTo(number(b['absolute'])));
    final found = <Json>[];
    for (final e in specials) {
      final date = _text(e['airdate']);
      final special = {...e, 'type': 'special', 'ep': e['sort']};
      found.add(special);
      if (date == null || run.isEmpty) continue;
      final before = run.lastIndexWhere(
        (m) => (_text(m['airdate']) ?? '9999').compareTo(date) < 0,
      );
      if (before < 0) {
        special['order'] = number(run.first['absolute']) - .5;
        continue;
      }
      special['order'] = number(run[before]['absolute']) + .5;
      if (before < run.length - 1) special['follows'] = run[before]['sort'];
    }
    return found;
  }

  Future<List<Json>> characters(int id) async => [
    for (final character in await servers.read(
      api: (call) async =>
          objects(await _get(call, '/v0/subjects/$id/characters')),
      next: (call) async => byId([
        for (final row in await _all(call, '/p1/subjects/$id/characters?'))
          characterFromNext(row),
      ]),
    ))
      {
        'characterId': character['id'],
        'name': character['name'],
        'role': character['relation'],
        'imageUrl': ?_image(character['images']),
        'actors': objects(character['actors']).map(_person).toList(),
      },
  ];

  Future<List<Json>> persons(int id) async => [
    for (final person in await servers.read(
      api: (call) async =>
          objects(await _get(call, '/v0/subjects/$id/persons')),
      // By position: its pages of persons repeat some and leave out others.
      next: (call) async => [
        for (final row in await _all(
          call,
          '/p1/subjects/$id/staffs/positions?',
        ))
          ...staffFromNext(row),
      ],
    ))
      _person(person),
  ];

  /// A character's or person's page. Bangumi lists every kind of subject;
  /// only anime are kept.
  Future<CreditProfile> credit(int id, {required bool character}) async {
    final kind = character ? 'characters' : 'persons';
    final [profile, subjects, parts] = await servers.read(
      api: (call) => Future.wait([
        for (final part in [
          '',
          '/subjects',
          if (character) '/persons' else '/characters',
        ])
          _get(call, '/v0/$kind/$id$part'),
      ]),
      next: (call) => _creditOnNext(call, id, character: character),
    );
    final value = object(profile);
    final facts = [
      for (final row in objects(value['infobox']))
        if ((_text(row['key']), _infoValue(row['value'])) case (
          final key?,
          final text?,
        ))
          (key: key, value: text),
    ];
    // A person lists an anime once per position held in it.
    final works = <Object?, (Json, List<String>)>{};
    for (final subject in objects(subjects)) {
      if (number(subject['type']) != 2) continue;
      final (_, roles) = works[subject['id']] ??= (subject, []);
      if (_text(subject['staff']) case final role? when !roles.contains(role)) {
        roles.add(role);
      }
    }
    final seen = <Object?>{};
    return CreditProfile(
      name: _text(value['name']) ?? '',
      nameCn: facts.where((row) => row.key == '简体中文名').firstOrNull?.value,
      imageUrl: [
        object(value['images'])['large'],
        _image(value['images']),
      ].map(_text).nonNulls.firstOrNull,
      summary: _text(value['summary']),
      facts: facts.where((row) => row.key != '简体中文名').toList(),
      works: [
        for (final (subject, roles) in works.values)
          Subject(
            id: number(subject['id']).toInt(),
            name: _text(subject['name']),
            nameCn: _text(subject['name_cn']),
            coverUrl: _text(subject['image']),
            relation: roles.join('、'),
          ),
      ],
      parts: [
        for (final part in objects(parts))
          // A character's actor lists once per anime; keep one.
          if ((character || number(part['subject_type']) == 2) &&
              seen.add(part['id']))
            Credit(
              id: number(part['id']).toInt(),
              name: _text(part['name']) ?? '',
              imageUrl: _image(part['images']),
              role: character
                  ? null
                  : _text(part['subject_name_cn']) ??
                        _text(part['subject_name']),
            ),
      ],
    );
  }

  /// [credit]'s three answers from next.bgm.tv, in api.bgm.tv's order.
  Future<List<Object?>> _creditOnNext(
    BangumiCall call,
    int id, {
    required bool character,
  }) async {
    final path = '/p1/${character ? 'characters' : 'persons'}/$id';
    final [profile, casts, works] = await Future.wait([
      _get(call, path),
      // Who plays a character may be known from its games alone.
      _all(call, '$path/casts?${character ? '' : 'subjectType=2&'}'),
      if (character)
        Future<List<Json>>.value(const [])
      else
        _all(call, '$path/works?subjectType=2&'),
    ]);
    final rows = objects(casts);
    return [
      creditFromNext(object(profile)),
      // A character's casts name both its subjects and who played it there.
      if (character)
        byId([for (final row in rows) ...workFromNext(row)])
      else
        [for (final row in objects(works)) ...workFromNext(row)],
      if (character)
        byId([for (final row in rows) ...actorsFromNext(row)])
      else
        byId([for (final row in rows) ...partFromNext(row)], 'subject_id'),
    ];
  }

  Json _person(Json person) => {
    'personId': person['id'],
    'name': person['name'],
    if (person['relation'] case final role when role != 'unknown') 'role': role,
    'imageUrl': ?_image(person['images']),
  };

  List<Json> _episodes(Json response, int subjectId) => [
    for (final episode in objects(response['data']))
      if (number(episode['id']) > 0)
        {
          'episodeId': episode['id'],
          'subjectId': episode['subject_id'] ?? subjectId,
          'type': 'main',
          'sort': number(episode['ep']) > 0 ? episode['ep'] : episode['sort'],
          'ep': episode['ep'],
          'absolute': episode['sort'],
          'name': episode['name'],
          'nameCn': ?_text(episode['name_cn']),
          'airdate': ?_text(episode['airdate']),
          if (number(episode['duration_seconds']) > 0)
            'duration': episode['duration_seconds'],
        },
  ];

  Json _subject(Json subject) {
    final rating = object(subject['rating']);
    final collection = subject['collection'];
    final nameCn = _text(subject['name_cn']);
    final airDate = _text(subject['date']);
    return {
      'subjectId': subject['id'],
      'name': subject['name'],
      'nameCn': ?nameCn,
      'displayName': nameCn ?? subject['name'],
      'coverUrl': ?_image(subject['images']),
      'summary': ?_text(subject['summary']) ?? _text(subject['short_summary']),
      'airDate': ?airDate,
      'season': ?_season(airDate),
      'platform': ?_text(subject['platform']),
      'episodeTotal': ?_positive(subject['eps'] ?? subject['total_episodes']),
      'score': ?_positive(rating['score']),
      'rank': ?_positive(rating['rank']),
      'ratingCount': ?_positive(rating['total']),
      if (subject['nsfw'] == true) 'nsfw': true,
      'tags': [
        for (final tag in objects(subject['tags']))
          if (_text(tag['name']) != null)
            {'name': tag['name'], 'count': tag['count']},
      ],
      // api.bgm.tv lists those of some subjects twice.
      'metaTags': {
        for (final tag in subject['meta_tags'] as List? ?? const [])
          ?_text(tag),
      }.toList(),
      'infoBox': [
        for (final row in objects(subject['infobox']))
          if (_infoValue(row['value']) case final value?)
            {'key': row['key'], 'value': value},
      ],
      if (collection is Map)
        'collectionStats': {
          'wish': collection['wish'] ?? 0,
          'watching': collection['doing'] ?? 0,
          'completed': collection['collect'] ?? 0,
          'on_hold': collection['on_hold'] ?? 0,
          'dropped': collection['dropped'] ?? 0,
        },
    };
  }

  String? _infoValue(Object? value) {
    final text = value is String
        ? value.trim()
        : [
            for (final entry in objects(value))
              if (_text(entry['k']) case final key?)
                '$key: ${entry['v'] ?? ''}'
              else
                '${entry['v'] ?? ''}',
          ].where((entry) => entry.isNotEmpty).join(' / ');
    return text.isEmpty ? null : text;
  }

  static final _isoDate = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  Json? _season(String? date) {
    final match = _isoDate.firstMatch(date ?? '');
    if (match == null) return null;
    final season = SubjectQuery.season(DateTime.parse(match[0]!));
    return {
      'year': season.year,
      'label':
          '${season.year} ${const ['冬', '春', '夏', '秋'][season.month! ~/ 3]}',
    };
  }

  String? _image(Object? images) {
    final set = object(images);
    return [
      set['common'],
      set['medium'],
      set['large'],
      set['small'],
      set['grid'],
    ].map(_text).nonNulls.firstOrNull;
  }

  num? _positive(Object? value) => value is num && value > 0 ? value : null;
  String? _text(Object? value) =>
      value is String && value.trim().isNotEmpty ? value : null;
}
