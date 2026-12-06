import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../../core/json.dart';
import '../../core/settings.dart';
import '../../domain/danmaku.dart';

class DanmakuFilter {
  DanmakuFilter(this.pattern, {this.isRegex = false, this.enabled = true})
    : _lowered = pattern.toLowerCase() {
    if (isRegex) {
      try {
        expression = RegExp(pattern, caseSensitive: false);
      } on FormatException {
        invalid = true;
      }
    }
  }
  final String pattern;
  final bool isRegex;
  final bool enabled;
  final String _lowered;
  RegExp? expression;
  bool invalid = false;
  bool matches(String text) => _matches(text, text.toLowerCase());

  /// [matches] with [lowered], the text in lower case, worked out once for
  /// every rule.
  bool _matches(String text, String lowered) =>
      enabled &&
      !invalid &&
      (isRegex ? expression!.hasMatch(text) : lowered.contains(_lowered));
  Json toJson() => {'pattern': pattern, 'isRegex': isRegex, 'enabled': enabled};
}

class DanmakuPreferences extends ChangeNotifier {
  DanmakuPreferences(this.storage) {
    _load();
    sendStyle.addListener(_save);
    // Changed on another device: read again and lay the comments out anew.
    _unwatch = storage.watch([displaySetting.key, filtersSetting.key], () {
      if (!storage.changedBySync) return;
      _load();
      notifyListeners();
    });
  }

  late final VoidCallback _unwatch;
  String _savedFilterSignature = '';
  int _filterRevision = 0;

  /// The look, the sources and the sending style, one object saved as a
  /// whole and synced field by field.
  static const displaySetting = JsonSetting(
    'danmaku-preferences',
    fallback: <String, dynamic>{},
    sync: SettingSync.synced,
    label: '弹幕',
    fieldLabels: {
      'enabled': '弹幕 › 显示弹幕',
      'size': '弹幕 › 字号',
      'opacity': '弹幕 › 不透明度',
      'area': '弹幕 › 显示区域',
      'density': '弹幕 › 密度',
      'speed': '弹幕 › 速度',
      'limit': '弹幕 › 每集最多显示',
      'overlap': '弹幕 › 允许重叠',
      'shield': '弹幕 › 防挡字幕',
      'scroll': '弹幕 › 滚动弹幕',
      'top': '弹幕 › 顶部弹幕',
      'bottom': '弹幕 › 底部弹幕',
      'colorful': '弹幕 › 彩色弹幕',
      'stroke': '弹幕 › 描边',
      'merge': '弹幕 › 合并重复弹幕',
      'sendMode': '弹幕 › 发送位置',
      'sendColor': '弹幕 › 发送颜色',
      'providers': '数据源 › 弹幕来源开关',
    },
    fieldDescriptions: {'providers': describeProviders},
  );

  /// The danmaku sources switched off in a saved `providers` map; a source
  /// not in it is on.
  static String describeProviders(
    Object? value,
    String Function(String id) sourceName,
  ) {
    final off = [
      for (final MapEntry(:key, :value) in object(value).entries)
        if (value == false) sourceName(key),
    ];
    return off.isEmpty ? '全部开启' : '关闭 ${off.join('、')}';
  }

  static const filtersSetting = JsonSetting(
    'danmaku-filters',
    fallback: <Object?>[],
    sync: SettingSync.synced,
    label: '弹幕 › 屏蔽规则',
  );

  /// Set while [_load] fills [sendStyle], whose listener would save.
  bool _loading = false;

  void _load() {
    _loading = true;
    final saved = object(storage.get(displaySetting));
    _readDisplay(saved);
    sendStyle.value = (
      mode:
          DanmakuMode.values.asNameMap()[saved['sendMode']] ??
          DanmakuMode.scroll,
      color: number(saved['sendColor'] ?? 0xffffff).toInt() & 0xffffff,
    );
    providers = object(saved['providers'])
        .map((key, value) => MapEntry(key, value == true));
    filters = objects(storage.get(filtersSetting))
        .map(
          (rule) => DanmakuFilter(
            '${rule['pattern'] ?? ''}',
            isRegex: rule['isRegex'] == true,
            enabled: rule['enabled'] != false,
          ),
        )
        .where((rule) => rule.pattern.isNotEmpty)
        .toList();
    final signature = _filterSignature();
    if (signature != _savedFilterSignature) {
      _savedFilterSignature = signature;
      _filterRevision++;
    }
    _loading = false;
  }

  String _filterSignature() => [
    for (final rule in filters)
      '${rule.enabled ? 1 : 0}${rule.isRegex ? 1 : 0}${rule.pattern}',
  ].join('\u0000');

  final Settings storage;
  late bool enabled;
  late bool scroll;
  late bool top;
  late bool bottom;
  late bool colorful;
  late bool stroke;
  late bool merge;
  late bool overlap;
  late bool shield;
  late double size;
  late double opacity;
  late double area;
  late int density;
  late int speed;

  /// Comments shown per episode at most, 0 for all: thousands crowding the
  /// screen and the layout add little.
  late int limit;

  /// The limits offered, the last showing all.
  static const limits = [
    1000,
    2000,
    3000,
    4000,
    5000,
    6000,
    8000,
    10000,
    15000,
    20000,
    0,
  ];

  /// Reads the display preferences from [saved], the defaults where missing.
  void _readDisplay(Json saved) {
    enabled = saved['enabled'] as bool? ?? true;
    size = number(saved['size'] ?? 25).clamp(14, 36).toDouble();
    opacity = number(saved['opacity'] ?? .35).clamp(.1, 1).toDouble();
    area = number(saved['area'] ?? 1).clamp(.2, 1).toDouble();
    density = number(saved['density'] ?? 3).toInt().clamp(0, 3);
    speed = number(saved['speed'] ?? 2).toInt().clamp(0, 4);
    limit = switch (saved['limit']) {
      final int value when limits.contains(value) => value,
      _ => 6000,
    };
    overlap = saved['overlap'] as bool? ?? false;
    shield = saved['shield'] as bool? ?? false;
    scroll = saved['scroll'] as bool? ?? true;
    top = saved['top'] as bool? ?? true;
    bottom = saved['bottom'] as bool? ?? true;
    colorful = saved['colorful'] as bool? ?? true;
    stroke = saved['stroke'] as bool? ?? true;
    merge = saved['merge'] as bool? ?? true;
  }

  /// The look of comments sent from the player. It notifies on its own:
  /// the display preferences lay out the shown comments again on change.
  final sendStyle = ValueNotifier<({DanmakuMode mode, int color})>((
    mode: DanmakuMode.scroll,
    color: 0xffffff,
  ));

  /// Scroll speed multipliers from 极慢 to 极快, spanning Bilibili's 0.4–1.6.
  static const speeds = [.4, .7, 1.0, 1.3, 1.6];
  double get speedFactor => speeds[speed];
  Map<String, bool> providers = {};
  List<DanmakuFilter> filters = [];
  bool sourceEnabled(String provider) => providers[provider] ?? true;

  /// Everything [visible] depends on; equal while only the look or master
  /// on/off toggle changes.
  Object get shownBy =>
      (scroll, top, bottom, colorful, merge, limit, _filterRevision);

  /// Snapshot of filter and visibility rules safe to pass into an isolate.
  DanmakuVisibilityConfig visibilityConfig() => DanmakuVisibilityConfig(
    scroll: scroll,
    top: top,
    bottom: bottom,
    colorful: colorful,
    merge: merge,
    limit: limit,
    rules: [
      for (final rule in filters)
        if (rule.enabled && !rule.invalid)
          (pattern: rule.pattern, isRegex: rule.isRegex),
    ],
  );

  @override
  void dispose() {
    _pendingSave?.cancel();
    _unwatch();
    sendStyle.removeListener(_save);
    sendStyle.dispose();
    super.dispose();
  }

  void update(VoidCallback change) {
    change();
    _save();
    notifyListeners();
  }

  Timer? _pendingSave;

  /// Applies [change] at once and saves it once it settles, for a slider
  /// being dragged: every frame would otherwise rewrite the preferences.
  /// [flush] saves it when the drag ends.
  void preview(VoidCallback change) {
    change();
    notifyListeners();
    _pendingSave?.cancel();
    _pendingSave = Timer(const Duration(milliseconds: 300), _save);
  }

  /// Saves a [preview] still waiting.
  void flush() {
    if (_pendingSave?.isActive ?? false) _save();
  }

  void _save() {
    _pendingSave?.cancel();
    if (_loading) return;
    unawaited(
      storage.set(displaySetting, <String, dynamic>{
        'enabled': enabled,
        'size': size,
        'opacity': opacity,
        'area': area,
        'density': density,
        'speed': speed,
        'limit': limit,
        'overlap': overlap,
        'shield': shield,
        'scroll': scroll,
        'top': top,
        'bottom': bottom,
        'colorful': colorful,
        'stroke': stroke,
        'merge': merge,
        'sendMode': sendStyle.value.mode.name,
        'sendColor': sendStyle.value.color,
        'providers': providers,
      }),
    );
    final signature = _filterSignature();
    if (signature != _savedFilterSignature) {
      _savedFilterSignature = signature;
      _filterRevision++;
      unawaited(
        storage.set(filtersSetting, [
          for (final rule in filters) rule.toJson(),
        ]),
      );
    }
  }

  void setProvider(String provider, bool value) =>
      update(() => providers[provider] = value);
  void addFilter(String value) {
    final text = value.trim();
    if (text.isEmpty) return;
    final regex = text.length > 2 && text.startsWith('/') && text.endsWith('/');
    final pattern = regex ? text.substring(1, text.length - 1) : text;
    // Adding a rule again switches it back on rather than listing it twice.
    final index = filters.indexWhere(
      (rule) => rule.pattern == pattern && rule.isRegex == regex,
    );
    update(() {
      if (index < 0) {
        filters.add(DanmakuFilter(pattern, isRegex: regex));
      } else {
        filters[index] = DanmakuFilter(pattern, isRegex: regex);
      }
    });
  }

  /// Whether [item]'s display mode is currently turned off.
  bool modeHidden(DanmakuComment item) =>
      (item.mode == DanmakuMode.scroll && !scroll) ||
      (item.mode == DanmakuMode.top && !top) ||
      (item.mode == DanmakuMode.bottom && !bottom);

  /// Comments that pass mode/colour/filter rules, in time order, and how
  /// many [limit] left out. With [merge], a comment repeating one shown in
  /// the last [mergeWindow] seconds, from any source, is folded into it and
  /// counted as `×N`.
  ({List<DanmakuComment> shown, int thinned}) visible(
    List<DanmakuComment> comments,
  ) => filterVisibleDanmaku(comments, visibilityConfig());

  static const mergeWindow = 10.0;
}

/// Pure, isolate-transferable visibility and merge settings.
class DanmakuVisibilityConfig {
  const DanmakuVisibilityConfig({
    required this.scroll,
    required this.top,
    required this.bottom,
    required this.colorful,
    required this.merge,
    required this.limit,
    required this.rules,
  });

  final bool scroll;
  final bool top;
  final bool bottom;
  final bool colorful;
  final bool merge;
  final int limit;
  final List<({String pattern, bool isRegex})> rules;

  bool modeHidden(DanmakuComment item) =>
      (item.mode == DanmakuMode.scroll && !scroll) ||
      (item.mode == DanmakuMode.top && !top) ||
      (item.mode == DanmakuMode.bottom && !bottom);
}

/// Filters, merges nearby duplicates, and thins [comments] according to
/// [config]. Safe to run inside a background isolate.
({List<DanmakuComment> shown, int thinned}) filterVisibleDanmaku(
  List<DanmakuComment> comments,
  DanmakuVisibilityConfig config,
) {
  final result = <DanmakuComment>[];
  final shown = <String, int>{};
  final window = Queue<(double time, String key, int index)>();
  final counts = <int, int>{};
  final texts = <int, String>{};
  final rules = [
    for (final rule in config.rules)
      DanmakuFilter(rule.pattern, isRegex: rule.isRegex),
  ];
  for (final item in comments) {
    if (config.modeHidden(item)) continue;
    if (item.own) {
      result.add(item);
      continue;
    }
    if (_ruledOut(item, config.colorful, rules)) continue;
    if (config.merge) {
      while (window.isNotEmpty &&
          item.time - window.first.$1 > DanmakuPreferences.mergeWindow) {
        final expired = window.removeFirst();
        if (shown[expired.$2] == expired.$3) shown.remove(expired.$2);
      }
      final key = item.mergeKey;
      final index = shown[key];
      if (index != null &&
          item.time - result[index].time <= DanmakuPreferences.mergeWindow) {
        counts[index] = (counts[index] ?? 1) + 1;
        // Simplified and traditional spellings together show simplified.
        if (!texts.containsKey(index) &&
            result[index].traditional &&
            !item.traditional) {
          texts[index] = item.text;
        }
        continue;
      }
      shown[key] = result.length;
      window.addLast((item.time, key, result.length));
    }
    result.add(item);
  }
  for (final MapEntry(key: index, value: count) in counts.entries) {
    final item = result[index];
    result[index] = DanmakuComment(
      item.time,
      '${texts[index] ?? item.text} ×$count',
      source: item.source,
      mode: item.mode,
      color: item.color,
    );
  }
  return _thinDanmaku(result, config.limit);
}

bool _ruledOut(DanmakuComment item, bool colorful, List<DanmakuFilter> rules) {
  if (!colorful && item.color != 0xffffff) return true;
  if (rules.isEmpty) return false;
  final lowered = item.text.toLowerCase();
  return rules.any((rule) => rule._matches(item.text, lowered));
}

({List<DanmakuComment> shown, int thinned}) _thinDanmaku(
  List<DanmakuComment> comments,
  int limit,
) {
  final others = comments.where((item) => !item.own).length;
  if (limit == 0 || others <= limit) return (shown: comments, thinned: 0);
  final shown = <DanmakuComment>[];
  var seen = 0;
  for (final item in comments) {
    if (item.own) {
      shown.add(item);
      continue;
    }
    if (seen * limit ~/ others != (seen + 1) * limit ~/ others) {
      shown.add(item);
    }
    seen++;
  }
  return (shown: shown, thinned: others - limit);
}

/// A per-episode limit as shown: `6000`, or `不限`.
String danmakuLimitLabel(int limit) => limit == 0 ? '不限' : '$limit';
