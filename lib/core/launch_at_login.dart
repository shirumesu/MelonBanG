import 'dart:io';

import 'package:flutter/foundation.dart';

import 'windows_registry.dart';

/// Starting the app when the user signs in to Windows: a value under the
/// current user's Run key, which Task Manager's startup apps can switch off
/// without removing it.
class LaunchAtLogin extends ChangeNotifier {
  /// What the Run key starts the app with, so it stays in the background.
  static const argument = '--autostart';

  static bool get supported => Platform.isWindows;

  static const _runKey = r'Software\Microsoft\Windows\CurrentVersion\Run';
  static const _approvedKey =
      r'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run';
  static const _name = 'MelonBanG';

  String get _command => '"${Platform.resolvedExecutable}" $argument';

  /// Whether signing in starts this copy of the app: a Run value left by a
  /// copy installed elsewhere does not count.
  bool get enabled {
    if (WindowsRegistry.string(_runKey, _name) != _command) return false;
    // Task Manager marks a switched-off entry with an odd first byte.
    final approval = WindowsRegistry.binary(_approvedKey, _name);
    return approval == null || approval.isEmpty || approval.first.isEven;
  }

  void set(bool value) {
    if (value) {
      WindowsRegistry.setString(_runKey, _name, _command);
    } else {
      WindowsRegistry.delete(_runKey, _name);
    }
    // Turning it on again here overrides Task Manager having switched it off.
    WindowsRegistry.delete(_approvedKey, _name);
    notifyListeners();
  }
}
