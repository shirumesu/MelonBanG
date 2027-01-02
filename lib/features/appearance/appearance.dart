import 'dart:ui' show Brightness, Color;

import 'package:flutter/foundation.dart';

import '../../core/app_log.dart';
import '../../core/settings.dart';
import '../../core/system_settings.dart';

enum ThemeChoice implements Labeled {
  light('浅色'),
  dark('深色'),
  system('跟随系统');

  const ThemeChoice(this.label);
  @override
  final String label;
}

enum ByteUnits implements Labeled {
  binary('KiB、MiB', 1024, ['KiB', 'MiB', 'GiB', 'TiB']),
  decimal('KB、MB', 1000, ['KB', 'MB', 'GB', 'TB']);

  const ByteUnits(this.label, this.base, this.names);
  @override
  final String label;
  final int base;
  final List<String> names;

  String format(int bytes) {
    if (bytes < base) return '$bytes B';
    var value = bytes / base;
    var unit = 0;
    while (value >= base && unit < names.length - 1) {
      value /= base;
      unit++;
    }
    return '${value.toStringAsFixed(1)} ${names[unit]}';
  }

  String rate(int bytes) => '${format(bytes)}/s';
}

typedef AccentPreset = ({String id, String name, Color color});

/// The default first; mint is the brand colour.
const accentPresets = <AccentPreset>[
  (id: 'mint', name: '薄荷', color: Color(0xff22b388)),
  (id: 'ocean', name: '海蓝', color: Color(0xff3b82e6)),
  (id: 'grape', name: '葡萄', color: Color(0xff8b6cf0)),
  (id: 'sakura', name: '樱花', color: Color(0xffe8628a)),
  (id: 'orange', name: '橘子', color: Color(0xffef8a2f)),
  (id: 'ink', name: '墨灰', color: Color(0xff6b7a8f)),
];

/// The system accent and reduced motion are reread when the window regains
/// focus, since they can change while the app runs.
class Appearance extends ChangeNotifier {
  Appearance(this.settings) {
    settings.watch([for (final setting in all) setting.key], notifyListeners);
  }
  final Settings settings;

  static const EnumSetting<ThemeChoice> modeSetting = EnumSetting(
    'theme-mode',
    ThemeChoice.values,
    ThemeChoice.light,
    sync: SettingSync.synced,
    label: '外观 › 主题模式',
  );
  static const accentSetting = StringSetting(
    'theme-accent',
    'mint',
    sync: SettingSync.synced,
    label: '外观 › 主题色',
  );
  static const coverColorSetting = BoolSetting(
    'theme-cover-color',
    false,
    sync: SettingSync.synced,
    label: '外观 › 封面取色',
  );
  static const EnumSetting<ByteUnits> byteUnitsSetting = EnumSetting(
    'byte-units',
    ByteUnits.values,
    ByteUnits.decimal,
    sync: SettingSync.synced,
    label: '外观 › 容量单位',
  );
  static const reduceMotionSetting = BoolSetting(
    'reduce-motion',
    false,
    sync: SettingSync.synced,
    label: '外观 › 减弱动效',
  );
  static const all = <Setting<Object?>>[
    modeSetting,
    accentSetting,
    coverColorSetting,
    byteUnitsSetting,
    reduceMotionSetting,
  ];

  ThemeChoice get mode => settings.get(modeSetting);

  /// The id of a preset or a skin, or `system` for the system accent colour.
  String get accent => settings.get(accentSetting);

  bool get coverColor => settings.get(coverColorSetting);

  ByteUnits get byteUnits => settings.get(byteUnitsSetting);

  bool get reduceMotion => settings.get(reduceMotionSetting);

  /// Null until read, or where there is none.
  Color? systemAccent;

  /// Read here on Windows and macOS, where Flutter does not pass it on.
  bool _systemReducedMotion = false;

  /// [platform] is what Flutter reports, which only Linux sets.
  bool systemReducesMotion(bool platform) => _systemReducedMotion || platform;

  bool reducesMotion(bool platform) =>
      reduceMotion || systemReducesMotion(platform);

  /// The theme's seed outside cover-coloured pages.
  Color get seed {
    if (accent == 'system') return systemAccent ?? accentPresets.first.color;
    return accentPresets
        .firstWhere(
          (preset) => preset.id == accent,
          orElse: () => accentPresets.first,
        )
        .color;
  }

  bool dark(Brightness platform) => switch (mode) {
    ThemeChoice.light => false,
    ThemeChoice.dark => true,
    ThemeChoice.system => platform == Brightness.dark,
  };

  Future<void> refreshSystemAccent() async {
    final Color? value;
    try {
      value = await SystemSettings.accentColor();
    } on Exception catch (error) {
      // The colour last read stays.
      appLog.ignored('读取系统强调色', error);
      return;
    }
    if (value == systemAccent) return;
    systemAccent = value;
    notifyListeners();
  }

  Future<void> refreshSystemMotion() async {
    final bool value;
    try {
      value = await SystemSettings.reduceMotion() ?? false;
    } on Exception catch (error) {
      appLog.ignored('读取系统的动画设置', error);
      return;
    }
    if (value == _systemReducedMotion) return;
    _systemReducedMotion = value;
    notifyListeners();
  }

  Future<void> setReduceMotion(bool value) =>
      settings.set(reduceMotionSetting, value);

  Future<void> setMode(ThemeChoice value) => settings.set(modeSetting, value);

  Future<void> setAccent(String value) async {
    if (value == 'system') await refreshSystemAccent();
    await settings.set(accentSetting, value);
  }

  Future<void> setCoverColor(bool value) =>
      settings.set(coverColorSetting, value);

  Future<void> setByteUnits(ByteUnits value) =>
      settings.set(byteUnitsSetting, value);
}
