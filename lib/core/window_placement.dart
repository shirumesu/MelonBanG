import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:nativeapi/nativeapi.dart' show DisplayManager;
import 'package:window_manager/window_manager.dart';

import 'settings.dart';

/// Opens the window where it was last left, while [remember] is on. Screens
/// differ between devices, so neither the switch nor the place syncs.
class WindowPlacement extends ChangeNotifier {
  WindowPlacement(this._settings, this._window) {
    _settings.watch([rememberSetting.key], notifyListeners);
  }
  final Settings _settings;
  final Window _window;

  /// The player's video area under the title bar is then 16:9.
  static const defaultSize = Size(1360, 809);
  static const minimumSize = Size(960, 640);

  static const rememberSetting = BoolSetting(
    'window-remember',
    true,
    sync: SettingSync.local,
  );
  static const placeSetting = JsonSetting(
    'window-place',
    sync: SettingSync.local,
  );

  /// The window's place while neither maximized nor full screen.
  late Rect _bounds;
  bool _maximized = false;
  Timer? _settling;

  bool get remember => _settings.get(rememberSetting);

  /// Turned off, the place is forgotten too, so turning it on again does
  /// not bring back an old one.
  Future<void> setRemember(bool value) async {
    await _settings.set(rememberSetting, value);
    if (value) {
      await _save();
    } else {
      await _settings.remove(placeSetting);
    }
  }

  /// Puts the window where it was left; before it is shown.
  void restore() {
    // Null without any screen, as in a disconnected remote session.
    final primary = DisplayManager.instance.getPrimary();
    if (_saved() case (final bounds, final maximized)
        when remember &&
            primary != null &&
            bounds.isFinite &&
            !bounds.isEmpty) {
      _window.bounds = placeOn(bounds, [
        for (final screen in DisplayManager.instance.getAll())
          screen.workArea.toRect(),
      ], primary: primary.workArea.toRect()).toNative();
      if (maximized) _window.maximize();
      _maximized = maximized;
      // Kept as saved: a screen missing now may be back next time.
      _bounds = bounds;
    } else {
      _bounds = _window.bounds.toRect();
    }
  }

  (Rect, bool)? _saved() => switch (_settings.get(placeSetting)) {
    {
      'x': final num x,
      'y': final num y,
      'width': final num width,
      'height': final num height,
      'maximized': final bool maximized,
    } =>
      (
        Rect.fromLTWH(
          x.toDouble(),
          y.toDouble(),
          width.toDouble(),
          height.toDouble(),
        ),
        maximized,
      ),
    _ => null,
  };

  /// Notes the window's place after it moved or changed size, and saves it
  /// once it rests.
  void follow() {
    if (_window.isFullScreen || _window.isMinimized) return;
    // A zoomed macOS window is an ordinary one that fills the screen.
    _maximized = !Platform.isMacOS && _window.isMaximized;
    if (!_maximized) _bounds = _window.bounds.toRect();
    _settling?.cancel();
    _settling = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(_save()),
    );
  }

  /// Saves the last place noted at once: quitting is over before the window
  /// has rested.
  Future<void> settle() {
    _settling?.cancel();
    return _save();
  }

  Future<void> _save() async {
    if (!remember) return;
    await _settings.set(placeSetting, {
      'x': _bounds.left,
      'y': _bounds.top,
      'width': _bounds.width,
      'height': _bounds.height,
      'maximized': _maximized,
    });
  }

  @override
  void dispose() {
    _settling?.cancel();
    super.dispose();
  }
}

/// [saved] on the screens connected now, given by their work areas. It stays
/// where it was as long as its title bar can be reached, shrunk to a screen
/// that became smaller; otherwise it is centred on the [primary] one.
Rect placeOn(Rect saved, List<Rect> screens, {required Rect primary}) {
  final bar = Rect.fromLTWH(saved.left, saved.top, saved.width, 44);
  double reach(Rect screen) {
    final seen = bar.intersect(screen);
    return seen.height < 24 ? 0 : seen.width;
  }

  Rect? screen;
  for (final other in screens) {
    if (reach(other) < 120) continue;
    if (screen == null || reach(other) > reach(screen)) screen = other;
  }
  final area = screen ?? primary;
  final width = min(saved.width, area.width);
  final height = min(saved.height, area.height);
  if (screen == null) {
    return Rect.fromCenter(center: area.center, width: width, height: height);
  }
  return Rect.fromLTWH(
    saved.width > area.width ? area.left : saved.left,
    saved.height > area.height ? area.top : saved.top,
    width,
    height,
  );
}
