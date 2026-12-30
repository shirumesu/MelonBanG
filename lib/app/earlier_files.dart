import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/settings_file.dart';

/// Moves what versions up to 0.4.3 kept outside the data folder into it: the
/// settings, from the system's preferences to [settings], which has none
/// yet. The super-resolution shaders are copied from the app again when
/// used, so theirs are only removed.
Future<void> adoptEarlierFiles(SettingsFile settings) async {
  final preferences = await SharedPreferences.getInstance();
  final keys = preferences.getKeys();
  if (keys.isNotEmpty) {
    await settings.putAll({for (final key in keys) key: preferences.get(key)});
    await preferences.clear();
  }
  final support = (await getApplicationSupportDirectory()).path;
  final shaders = Directory(p.join(support, 'shaders'));
  if (shaders.existsSync()) await shaders.delete(recursive: true);
}
