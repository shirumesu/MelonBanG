import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'app_log.dart';
import 'files.dart';
import 'json.dart';

/// The values of all settings by key, saved as one JSON file in the data
/// folder and read whole when the app starts.
class SettingsFile {
  SettingsFile._();

  static const _name = 'settings.json';

  /// The file in [folder], which names the data folder as it is at the time
  /// of each call. What keeps it from being read fails [ensureRead] rather
  /// than this, so that the window can open and say so.
  static Future<SettingsFile> open(
    Future<String Function()> Function() folder,
  ) async {
    final settings = SettingsFile._();
    try {
      settings._folder = await folder();
      final file = settings._file;
      settings._absent = !file.existsSync();
      if (!settings._absent) {
        settings._values.addAll(
          await readObject(file, damaged: '设置文件已损坏，删除它会恢复默认设置'),
        );
      }
    } on Object catch (error, stack) {
      settings._unread = (error, stack);
    }
    return settings;
  }

  late final String Function() _folder;
  final Json _values = {};
  (Object, StackTrace)? _unread;
  bool _absent = false;

  /// Told why values were not saved; most settings change in passing, with
  /// nothing waiting for the save.
  void Function(String issue)? onFailed;

  Future<void> _queue = Future.value();
  Future<void>? _waiting;

  File get _file => File(p.join(_folder(), _name));

  /// Whether nothing has been saved in the data folder yet.
  bool get absent => _absent && _unread == null;

  /// Fails with what kept the file from being read.
  void ensureRead() {
    if (_unread case (final error, final stack)?) {
      Error.throwWithStackTrace(error, stack);
    }
  }

  Iterable<String> get keys => _values.keys;
  Object? get(String key) => _values[key];

  /// Saves [value], or forgets [key] for null.
  Future<void> put(String key, Object? value) => putAll({key: value});

  Future<void> putAll(Json values) async {
    for (final MapEntry(:key, :value) in values.entries) {
      value == null ? _values.remove(key) : _values[key] = value;
    }
    try {
      await (_waiting ??= between(() {
        _waiting = null;
        return _write();
      }));
    } on Object catch (error, stack) {
      final issue = '设置没能保存：${appLog.failed('保存设置', error, stack)}';
      onFailed?.call(issue);
      Error.throwWithStackTrace(StateError(issue), stack);
    }
  }

  /// Runs [action] while nothing is being written, such as moving the folder
  /// the file is in. With nothing to do it waits for what is.
  Future<void> between([Future<void> Function()? action]) {
    final done = _queue.then((_) => action?.call());
    _queue = done.then(
      (_) {
        // Later writes wait for completion only.
        return;
      },
      onError: (Object _) {
        // [done] tells the caller.
        return;
      },
    );
    return done;
  }

  Future<void> _write() async {
    ensureRead();
    // The data folder was on a drive connected only since: its settings have
    // not been read, and the few set since would replace them all.
    if (_absent && _file.existsSync()) {
      throw StateError('数据文件夹在应用启动后才可用，请重新打开应用');
    }
    await replaceFile(_file.path, jsonEncode(_values));
    _absent = false;
  }
}
