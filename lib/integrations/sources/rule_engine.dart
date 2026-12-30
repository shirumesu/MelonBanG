import 'dart:convert';

import 'package:html/dom.dart' show Element;
import 'package:html/parser.dart' as html;

import '../../core/json.dart';
import '../../core/network.dart';
import '../../domain/sources.dart';

final _templateVar = RegExp(r'\{(\w+)\}');
final _jsonPathRoot = RegExp(r'^\$\.?');
final _jsonPathIndex = RegExp(r'\[(\d+|\*)\]');
final _ruleWhitespace = RegExp(r'\s+');
final _titleStemPattern = RegExp(r'^[\u3400-\u9fff]{2,}?(?=[与與和的之及、，,：:·・\s])');
final _unicodeEscape = RegExp('%u([a-fA-F0-9]{4})');
final _compiledRegex = <String, RegExp>{};

List<Object?> array(Object? value) => value is List<Object?> ? value : [];

/// Shared HTTP mechanics of declarative rules: ordered base-URL fallback,
/// `{field}` templates, verification detection, extraction and decoding.
abstract class HttpRuleEngine implements SourceEngine {
  HttpRuleEngine(this.api, this.instance);
  final ApiClient api;
  @override
  final SourceInstance instance;
  String? _base;
  @override
  String get currentBase => _base ?? instance.baseUrls.firstOrNull ?? '';
  Json get config => instance.config;
  Map<String, String> get headers =>
      object(config['headers']).map((key, value) => MapEntry(key, '$value'));

  String template(String text, Json values) => text.replaceAllMapped(
    _templateVar,
    (match) => Uri.encodeComponent('${values[match[1]] ?? ''}'),
  );

  /// Rejects a response body that does not carry the expected payload, so
  /// the next base URL is tried.
  void validate(String body) {
    // Subclasses override to reject invalid response bodies.
    return;
  }

  static final _strongChallenge = RegExp(
    r'cf-chl-|challenge-platform|Attention Required!\s*\|\s*Cloudflare'
    r'|<title>\s*(?:Just a moment|请稍候|人机验证|安全验证|访问验证)',
    caseSensitive: false,
  );
  static final _weakChallenge = RegExp(
    '人机验证|安全验证|cf-turnstile|g-recaptcha|h-captcha',
    caseSensitive: false,
  );

  static bool _isChallengePage(String body) {
    final trimmed = body.trimLeft();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) return false;
    if (_strongChallenge.hasMatch(body)) return true;
    return body.length < 32768 && _weakChallenge.hasMatch(body);
  }

  Future<(String, Uri)> request(
    Json step,
    Json values, {
    RequestCancellation? cancel,
  }) async {
    final bases = <String>{?_base, ...instance.baseUrls};
    Object? issue;
    StackTrace? issueStack;
    SourceVerificationRequired? verification;
    for (final base in bases) {
      final Uri uri;
      try {
        uri = Uri.parse(base).resolve(template('${step['url']}', values));
      } on FormatException catch (error, stackTrace) {
        issue = error;
        issueStack = stackTrace;
        continue;
      }
      try {
        final response = await api.send(
          uri,
          cancel: cancel,
          headers: {
            ...headers,
            ...object(step['headers']).map((k, v) => MapEntry(k, '$v')),
          },
        );
        // A few stray bytes outside UTF-8 must not fail the whole page.
        final body = utf8.decode(response.bodyBytes, allowMalformed: true);
        if (_isChallengePage(body)) {
          throw SourceVerificationRequired(uri.toString());
        }
        validate(body);
        _base = base;
        return (body, uri);
      } on SourceVerificationRequired catch (error) {
        // Another mirror may not challenge.
        verification ??= error;
      } on ApiException catch (error, stackTrace) {
        if (error.status == 403 || error.status == 429) {
          verification ??= SourceVerificationRequired(uri.toString());
        } else {
          issue = error;
          issueStack = stackTrace;
        }
      } on Object catch (error, stackTrace) {
        cancel?.throwIfCancelled();
        issue = error;
        issueStack = stackTrace;
      }
    }
    // A challenge is what the user can act on, ahead of a mirror that is
    // merely down.
    if (verification != null) throw verification;
    if (issue != null) Error.throwWithStackTrace(issue, issueStack!);
    throw StateError('视频源没有可用的网址');
  }

  /// [address] through the rule's decode chain.
  String decoded(String address) {
    var current = address;
    for (final decoder in array(config['decode'])) {
      current = switch ('$decoder') {
        'base64' => utf8.decode(base64.decode(current)),
        'unescape' => unescapeAddress(current),
        'url' => Uri.decodeComponent(current),
        'json' => '${jsonDecode(current)}',
        _ => throw FormatException('该视频源需要更新应用', decoder),
      };
    }
    return current;
  }

  /// The stream at [address], once checked to be a direct media address.
  ResolvedStream stream(String address, StreamRef ref) {
    final uri = Uri.tryParse(address);
    if (uri == null || !['https', 'http'].contains(uri.scheme)) {
      throw StateError('视频源没有给出可以播放的地址');
    }
    return ResolvedStream(
      url: address,
      format: uri.path.toLowerCase().contains('.m3u8')
          ? StreamFormat.hls
          : StreamFormat.file,
      headers: headers,
      sourceId: instance.id,
      line: ref.data['line'] as String?,
    );
  }

  List<Json> rows(String body, Json step, Uri uri) {
    final items = object(step['items']);
    final fields = object(step['fields']);
    final values = extract(body, items);
    return (values is List ? values : [values])
        .where((value) => value != null)
        .map((value) {
          final row = <String, dynamic>{};
          for (final field in fields.entries) {
            row[field.key] = extract(value, field.value);
          }
          if (row['url'] case final link?) {
            row['url'] = resolveLink(uri, '$link')?.toString();
          }
          return row;
        })
        .toList();
  }

  Object? extract(Object? input, Object? specification) {
    final spec = object(specification);
    final path = '${spec['path'] ?? ''}';
    return switch (spec['type']) {
      'css' => _css(input, spec, path),
      'regex' => _regex(input, spec, path),
      'jsonpath' => _jsonPath(input, spec, path),
      _ => input is Map ? input[path] : input,
    };
  }

  static Object? _css(Object? input, Json spec, String path) {
    final root = input is Element ? input : html.parse('$input');
    final nodes = path.isEmpty && input is Element
        ? [input]
        : root.querySelectorAll(path);
    String? value(Element node) => spec['attribute'] != null
        ? node.attributes['${spec['attribute']}']
        : node.text.trim();
    return spec['all'] == true || spec['nodes'] == true
        ? nodes
              .map((node) => spec['nodes'] == true ? node : value(node))
              .toList()
        : nodes.firstOrNull == null
        ? null
        : value(nodes.first);
  }

  static Object? _regex(Object? input, Json spec, String path) {
    if (!_compiledRegex.containsKey(path) && _compiledRegex.length >= 64) {
      _compiledRegex.remove(_compiledRegex.keys.first);
    }
    final pattern = _compiledRegex[path] ??= RegExp(
      path,
      dotAll: true,
      multiLine: true,
    );
    final matches = pattern.allMatches('$input');
    final group = spec['group'] == null ? 1 : number(spec['group']).toInt();
    return spec['all'] == true
        ? matches.map((m) => m.group(group)).toList()
        : matches.firstOrNull?.group(group);
  }

  static Object? _jsonPath(Object? input, Json spec, String path) {
    var values = <Object?>[if (input is String) jsonDecode(input) else input];
    for (final token
        in path
            .replaceFirst(_jsonPathRoot, '')
            .replaceAllMapped(_jsonPathIndex, (m) => '.${m[1]}')
            .split('.')
            .where((e) => e.isNotEmpty)) {
      values = values
          .expand<Object?>((value) => _jsonStep(value, token))
          .where((value) => value != null)
          .toList();
    }
    return spec['all'] == true || path.contains('*')
        ? values
        : values.firstOrNull;
  }

  /// What one `.token` of a JSON path reaches from [value].
  static Iterable<Object?> _jsonStep(Object? value, String token) {
    if (token == '*') {
      return value is List
          ? value
          : value is Map
          ? value.values
          : const <Object?>[];
    }
    if (value is Map) return <Object?>[value[token]];
    final index = int.tryParse(token);
    return value is List && index != null && index < value.length
        ? <Object?>[value[index]]
        : const <Object?>[];
  }
}

/// A title search that, finding nothing, retries with whitespace removed,
/// which some sites need for spaced names such as `FX 战士久留美`, then with
/// the [titleStem]: sites search their own title only, and translate a
/// show's title differently.
Future<List<SourceSubject>> searchWithFallbacks(
  String name,
  Future<List<SourceSubject>> Function(String) query,
) async {
  final compact = name.replaceAll(_ruleWhitespace, '');
  for (final text in {name, compact, ?titleStem(name)}) {
    final rows = await query(text);
    if (rows.isNotEmpty) return rows;
  }
  return const [];
}

/// The words a Chinese title starts with, before its first 与, 和, 的, 之,
/// 及 or punctuation: `黑猫与魔女的教室` is `黑猫和魔女的课堂` on some sites,
/// and searching `黑猫` finds it. Null without such a lead of two or more
/// characters.
String? titleStem(String name) => _titleStemPattern.firstMatch(name.trim())?[0];

/// [link] as found on the page at [page]. Null when it is empty, which would
/// lead back to the page itself, or no address.
Uri? resolveLink(Uri page, String link) {
  final uri = link.trim().isEmpty ? null : Uri.tryParse(link.trim());
  return uri == null ? null : page.resolveUri(uri);
}

String unescapeAddress(String input) {
  final unicode = input.replaceAllMapped(
    _unicodeEscape,
    (m) => String.fromCharCode(int.parse(m[1]!, radix: 16)),
  );
  return Uri.decodeComponent(unicode);
}
