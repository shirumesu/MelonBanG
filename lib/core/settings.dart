import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'app_log.dart';
import 'labeled.dart';
import 'settings_file.dart';

export 'labeled.dart';

/// Whether a setting follows the account to other devices.
enum SettingSync {
  /// A preference that means the same on another device: uploaded and
  /// merged by settings sync.
  synced,

  /// Tied to this device (paths, proxy, ports, hardware), or state the app
  /// keeps for itself (recent searches, the last volume): never uploaded.
  local,
}

/// One persisted setting: its key, its value when unset, and whether it
/// syncs. Every setting is declared once next to the feature that owns it
/// and listed in the app's catalog; [Settings] refuses keys it was not given.
///
/// Credentials never live here: they are in the keychain (`Credentials`).
sealed class Setting<T> {
  const Setting(this.key, this.fallback, {required this.sync, this.label});

  final String key;

  /// The value while nothing is saved.
  final T fallback;
  final SettingSync sync;

  /// What the setting is called where it is changed, shown when a sync
  /// conflict asks which side to keep; without one the dialog shows [key].
  final String? label;

  T read(SettingsFile storage);

  Future<void> write(SettingsFile storage, T value);

  /// The saved value as JSON for sync; null while unset.
  Object? exported(SettingsFile storage) =>
      storage.get(key) == null ? null : _export(storage);
  Object? _export(SettingsFile storage);

  /// Saves [value] from sync, or forgets the setting for null. Returns
  /// whether the value was of this setting's type.
  Future<bool> imported(SettingsFile storage, Object? value) async {
    if (value == null) {
      await storage.put(key, null);
      return true;
    }
    return await _import(storage, value);
  }

  Future<bool> _import(SettingsFile storage, Object value);

  /// A synced [value] as the conflict dialog shows it.
  String describe(Object? value) => describeValue(value);
}

/// A JSON value as people read it: 开 / 关, numbers, text, or a count.
String describeValue(Object? value) => switch (value) {
  null => '默认',
  true => '开',
  false => '关',
  final num number when number == number.roundToDouble() => '${number.toInt()}',
  final num number => number.toStringAsFixed(2),
  final String text when text.isEmpty => '（空）',
  final String text => text,
  final List<Object?> list => '${list.length} 项',
  _ => '另一组值',
};

class BoolSetting extends Setting<bool> {
  const BoolSetting(
    super.key,
    super.fallback, {
    required super.sync,
    super.label,
  });
  @override
  bool read(SettingsFile storage) => switch (storage.get(key)) {
    final bool value => value,
    _ => fallback,
  };
  @override
  Future<void> write(SettingsFile storage, bool value) =>
      storage.put(key, value);
  @override
  Object? _export(SettingsFile storage) => read(storage);
  @override
  Future<bool> _import(SettingsFile storage, Object value) async {
    if (value is! bool) return false;
    await storage.put(key, value);
    return true;
  }
}

class IntSetting extends Setting<int> {
  const IntSetting(
    super.key,
    super.fallback, {
    required super.sync,
    super.label,
  });
  @override
  int read(SettingsFile storage) => switch (storage.get(key)) {
    final int value => value,
    _ => fallback,
  };
  @override
  Future<void> write(SettingsFile storage, int value) =>
      storage.put(key, value);
  @override
  Object? _export(SettingsFile storage) => read(storage);
  @override
  Future<bool> _import(SettingsFile storage, Object value) async {
    if (value is! num || !value.isFinite || value != value.roundToDouble()) {
      return false;
    }
    await storage.put(key, value.toInt());
    return true;
  }
}

class DoubleSetting extends Setting<double> {
  const DoubleSetting(
    super.key,
    super.fallback, {
    required super.sync,
    super.label,
  });
  @override
  double read(SettingsFile storage) => switch (storage.get(key)) {
    final num value => value.toDouble(),
    _ => fallback,
  };
  @override
  Future<void> write(SettingsFile storage, double value) =>
      storage.put(key, value);
  @override
  Object? _export(SettingsFile storage) => read(storage);
  @override
  Future<bool> _import(SettingsFile storage, Object value) async {
    // JSON reads a number too large for a double as infinite, and cannot write
    // it.
    if (value is! num || !value.isFinite) return false;
    await storage.put(key, value.toDouble());
    return true;
  }
}

class StringSetting extends Setting<String> {
  const StringSetting(
    super.key,
    super.fallback, {
    required super.sync,
    super.label,
    this.valueLabels = const {},
  });

  /// Names of the values offered, as the settings page shows them.
  final Map<String, String> valueLabels;
  @override
  String describe(Object? value) =>
      (value is String ? valueLabels[value] : null) ?? describeValue(value);
  @override
  String read(SettingsFile storage) => switch (storage.get(key)) {
    final String value => value,
    _ => fallback,
  };
  @override
  Future<void> write(SettingsFile storage, String value) =>
      storage.put(key, value);
  @override
  Object? _export(SettingsFile storage) => read(storage);
  @override
  Future<bool> _import(SettingsFile storage, Object value) async {
    if (value is! String) return false;
    await storage.put(key, value);
    return true;
  }
}

/// A choice saved by its enum name; an unknown name reads as [fallback].
class EnumSetting<T extends Enum> extends Setting<T> {
  const EnumSetting(
    super.key,
    this.values,
    super.fallback, {
    required super.sync,
    super.label,
  });
  final List<T> values;
  @override
  String describe(Object? value) {
    final choice = values.where((item) => item.name == value).firstOrNull;
    return switch (choice) {
      final Labeled labeled => labeled.label,
      null => describeValue(value),
      final choice => choice.name,
    };
  }

  @override
  T read(SettingsFile storage) => readOrNull(storage) ?? fallback;

  /// The saved choice, null while unset or unknown.
  T? readOrNull(SettingsFile storage) {
    final name = storage.get(key);
    if (name is! String) return null;
    for (final value in values) {
      if (value.name == name) return value;
    }
    return null;
  }

  @override
  Future<void> write(SettingsFile storage, T value) =>
      storage.put(key, value.name);
  @override
  Object? _export(SettingsFile storage) => storage.get(key);
  @override
  Future<bool> _import(SettingsFile storage, Object value) async {
    if (value is! String) return false;
    await storage.put(key, value);
    return true;
  }
}

class StringListSetting extends Setting<List<String>> {
  const StringListSetting(
    super.key,
    super.fallback, {
    required super.sync,
    super.label,
  });
  @override
  List<String> read(SettingsFile storage) => switch (storage.get(key)) {
    final List<Object?> value when value.every((item) => item is String) =>
      value.cast<String>(),
    _ => fallback,
  };
  @override
  Future<void> write(SettingsFile storage, List<String> value) =>
      storage.put(key, value);
  @override
  Object? _export(SettingsFile storage) => read(storage);
  @override
  Future<bool> _import(SettingsFile storage, Object value) async {
    if (value is! List || value.any((item) => item is! String)) return false;
    await storage.put(key, value.cast<String>());
    return true;
  }
}

/// A JSON object or list saved as text. Sync merges an object field by
/// field; [localFields] stay on this device and keep their value when a
/// synced copy arrives.
class JsonSetting extends Setting<Object?> {
  const JsonSetting(
    String key, {
    required SettingSync sync,
    Object? fallback,
    String? label,
    this.localFields = const {},
    this.fieldLabels = const {},
    this.fieldDescriptions = const {},
  }) : super(key, fallback, sync: sync, label: label);
  final Set<String> localFields;

  /// Names of an object's fields for the conflict dialog, by field.
  final Map<String, String> fieldLabels;

  /// How a field's value reads in the conflict dialog, for fields that
  /// [describeValue] cannot put in words; given [Settings.sourceName].
  final Map<String, FieldDescription> fieldDescriptions;

  @override
  Object? read(SettingsFile storage) {
    final text = storage.get(key);
    if (text is! String) return fallback;
    try {
      return jsonDecode(text);
    } on FormatException catch (error) {
      appLog.ignored('读取设置 $key', error);
      return fallback;
    }
  }

  @override
  Future<void> write(SettingsFile storage, Object? value) =>
      storage.put(key, value == null ? null : jsonEncode(value));
  @override
  Object? _export(SettingsFile storage) => switch (read(storage)) {
    final Map<String, dynamic> map when localFields.isNotEmpty => {
      for (final MapEntry(:key, :value) in map.entries)
        if (!localFields.contains(key)) key: value,
    },
    final value => value,
  };
  @override
  Future<bool> _import(SettingsFile storage, Object value) async {
    if (value is! Map && value is! List) return false;
    var merged = value;
    if (value is Map && localFields.isNotEmpty) {
      final current = read(storage);
      merged = {
        for (final MapEntry(:key, :value) in value.entries)
          if (!localFields.contains('$key')) '$key': value,
        if (current is Map)
          for (final field in localFields)
            if (current.containsKey(field)) field: current[field],
      };
    }
    await storage.put(key, jsonEncode(merged));
    return true;
  }
}

typedef FieldDescription = String Function(
  Object? value,
  String Function(String id) sourceName,
);

/// Settings named by a prefix and an id, one per source or episode:
/// `source-enabled-<id>`.
class SettingFamily<T> {
  const SettingFamily(this.prefix, this.make, {required this.sync, this.label});
  final String prefix;
  final Setting<T> Function(String key) make;
  final SettingSync sync;

  /// What a member is called in a sync conflict, given its id and
  /// [Settings.sourceName].
  final String Function(String id, String Function(String id) sourceName)?
  label;

  Setting<T> of(String id) => make('$prefix$id');

  String? idOf(String key) =>
      key.startsWith(prefix) ? key.substring(prefix.length) : null;
}

/// Every setting the app saves, behind one [SettingsFile]: reads and
/// writes go through declared [Setting]s, and listeners learn which keys
/// changed and whether the change came from sync.
class Settings extends ChangeNotifier {
  Settings(
    this.storage, {
    required List<Setting<Object?>> settings,
    List<SettingFamily<Object?>> families = const [],
  }) : _settings = {for (final setting in settings) setting.key: setting},
       _families = List.unmodifiable(families) {
    assert(
      _settings.length == settings.length,
      'A settings key is declared twice',
    );
  }

  final SettingsFile storage;

  /// The name of a video or danmaku source by its id, for a sync conflict
  /// about it; set by the app once the sources are built.
  late String Function(String id) sourceName;

  final Map<String, Setting<Object?>> _settings;
  final List<SettingFamily<Object?>> _families;
  final _keyWatchers = <String, Set<VoidCallback>>{};
  final _prefixWatchers = <(String, VoidCallback)>[];

  /// Keys changed by the latest notification.
  Set<String> changed = const {};

  /// Whether the latest notification came from sync rather than this device.
  bool changedBySync = false;

  final _local = StreamController<Set<String>>.broadcast(sync: true);

  /// Keys of synced settings changed on this device, as they change.
  Stream<Set<String>> get localChanges => _local.stream;

  Iterable<Setting<Object?>> get declared => _settings.values;

  /// The declared setting behind [key], a family member included.
  Setting<Object?>? declaration(String key) {
    if (_settings[key] case final setting?) return setting;
    for (final family in _families) {
      if (family.idOf(key) != null) return family.make(key);
    }
    return null;
  }

  SettingFamily<Object?>? familyOf(String key) =>
      _families.where((family) => family.idOf(key) != null).firstOrNull;

  bool _known(Setting<Object?> setting) =>
      _settings.containsKey(setting.key) || familyOf(setting.key) != null;

  T get<T>(Setting<T> setting) {
    assert(_known(setting), 'Undeclared setting ${setting.key}');
    return setting.read(storage);
  }

  bool isSet(Setting<Object?> setting) => storage.get(setting.key) != null;

  Future<void> set<T>(Setting<T> setting, T value) async {
    assert(_known(setting), 'Undeclared setting ${setting.key}');
    final existing = storage.get(setting.key);
    if (existing != null &&
        (value is bool || value is int || value is double || value is String) &&
        existing == value) {
      return;
    }
    if (value is Enum && existing == value.name) return;
    // In effect from here on, whether or not the disk takes it.
    final saving = setting.write(storage, value);
    _notify({setting.key}, bySync: false);
    await saving;
  }

  Future<void> remove(Setting<Object?> setting) async {
    assert(_known(setting), 'Undeclared setting ${setting.key}');
    if (storage.get(setting.key) == null) return;
    final saving = storage.put(setting.key, null);
    _notify({setting.key}, bySync: false);
    await saving;
  }

  /// The keys saved on this device that [where] accepts.
  List<String> savedWhere(bool Function(String key) where) => [
    for (final key in storage.keys)
      if (declaration(key) != null && where(key)) key,
  ];

  /// Forgets every saved setting [where] accepts, as [remove] does for one.
  Future<void> removeWhere(bool Function(String key) where) async {
    final keys = savedWhere(where).toSet();
    if (keys.isEmpty) return;
    final saving = storage.putAll({for (final key in keys) key: null});
    _notify(keys, bySync: false);
    await saving;
  }

  bool _synced(String key) =>
      (familyOf(key)?.sync ?? _settings[key]?.sync) == SettingSync.synced;

  void _notify(Set<String> keys, {required bool bySync}) {
    changed = keys;
    changedBySync = bySync;
    notifyListeners();
    final fired = Set<VoidCallback>.identity();
    for (final key in keys) {
      if (_keyWatchers[key] case final listeners?) {
        for (final listener in listeners.toList()) {
          if (fired.add(listener)) listener();
        }
      }
    }
    if (_prefixWatchers.isNotEmpty) {
      for (final (prefix, listener) in _prefixWatchers.toList()) {
        if (keys.any((key) => key.startsWith(prefix)) && fired.add(listener)) {
          listener();
        }
      }
    }
    if (!bySync) {
      final synced = keys.where(_synced).toSet();
      if (synced.isNotEmpty) _local.add(synced);
    }
  }

  /// Calls [listener] when any of [keys] changes; returns the remover.
  VoidCallback watch(Iterable<String> keys, VoidCallback listener) {
    final watched = keys.toList();
    for (final key in watched) {
      (_keyWatchers[key] ??= {}).add(listener);
    }
    return () {
      for (final key in watched) {
        final set = _keyWatchers[key];
        set?.remove(listener);
        if (set != null && set.isEmpty) _keyWatchers.remove(key);
      }
    };
  }

  /// Like [watch], for every key starting with [prefix].
  VoidCallback watchPrefix(String prefix, VoidCallback listener) {
    final entry = (prefix, listener);
    _prefixWatchers.add(entry);
    return () => _prefixWatchers.remove(entry);
  }

  /// Every synced setting saved on this device, as JSON values by key.
  Map<String, Object?> syncedValues() => {
    for (final setting in _settings.values)
      if (setting.sync == SettingSync.synced)
        setting.key: ?setting.exported(storage),
    for (final key in storage.keys.toList())
      if (familyOf(key) case final family?
          when family.sync == SettingSync.synced)
        key: ?family.make(key).exported(storage),
  };

  /// Saves values that arrived by sync, null removing a setting. Keys that
  /// are not synced settings here, or values of the wrong type, are left
  /// alone; returns the keys that were saved. A failed write throws, after
  /// telling listeners about the keys saved before it.
  Future<Set<String>> applySynced(Map<String, Object?> values) async {
    final applied = <String>{};
    try {
      for (final MapEntry(:key, :value) in values.entries) {
        final setting = declaration(key);
        if (setting == null || setting.sync != SettingSync.synced) continue;
        if (await setting.imported(storage, value)) applied.add(key);
      }
    } finally {
      if (applied.isNotEmpty) _notify(applied, bySync: true);
    }
    return applied;
  }

  /// What [key] (and its [field], for an object) is called where it is
  /// changed, for a sync conflict.
  String labelOf(String key, [String? field]) {
    if (familyOf(key) case final family?) {
      return family.label?.call(family.idOf(key)!, sourceName) ?? key;
    }
    final setting = _settings[key];
    if (field != null && setting is JsonSetting) {
      if (setting.fieldLabels[field] case final label?) return label;
    }
    final name = setting?.label ?? key;
    return field == null ? name : '$name › $field';
  }

  /// How [value] of [key] (and its [field], for an object) reads in a sync
  /// conflict.
  String describe(String key, String? field, Object? value) {
    final setting = declaration(key);
    if (field == null) return setting?.describe(value) ?? describeValue(value);
    if (setting is JsonSetting) {
      if (setting.fieldDescriptions[field] case final description?) {
        return description(value, sourceName);
      }
    }
    return describeValue(value);
  }

  @override
  void dispose() {
    unawaited(_local.close());
    super.dispose();
  }
}
