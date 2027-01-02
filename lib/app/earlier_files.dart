import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/files.dart';
import '../core/settings_file.dart';

/// Moves the settings that versions up to 0.4.3 kept in the system's
/// preferences into the data folder, and removes their super-resolution
/// shaders, which are copied from the app again when used.
Future<void> adoptEarlierFiles(SettingsFile settings) async {
  final preferences = await SharedPreferences.getInstance();
  final keys = preferences.getKeys();
  if (keys.isNotEmpty) {
    await settings.putAll({for (final key in keys) key: preferences.get(key)});
    await preferences.clear();
  }
  final support = (await getApplicationSupportDirectory()).path;
  await deleteFolder(p.join(support, 'shaders'));
}
