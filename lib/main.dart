import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'app/app.dart';
import 'app/app_services.dart';
import 'app/settings_catalog.dart';
import 'core/debug_diagnostics.dart';
import 'core/launch_at_login.dart';
import 'core/proxy.dart';
import 'core/service_configuration.dart';
import 'core/window_placement.dart';
import 'features/playback/playback.dart';

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Cap decoded image memory so long browsing sessions stay compact while
  // keeping ~300 resized covers warm.
  PaintingBinding.instance.imageCache
    ..maximumSize = 300
    ..maximumSizeBytes = 96 << 20;
  configureDebugDiagnostics();
  if (kReleaseMode) {
    // Every failure the user should know of is shown where it happens; one
    // that escapes is not printed to the console either.
    FlutterError.onError = (_) {
      // Intentionally ignored in release mode.
      return;
    };
    PlatformDispatcher.instance.onError = (_, _) => true;
    // A part that fails to build says so instead of leaving a grey box.
    ErrorWidget.builder = (_) => const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: Text(
          '这部分内容显示失败',
          style: TextStyle(color: Color(0xff8a8f98), fontSize: 12),
        ),
      ),
    );
  }
  if (kDebugMode && (Platform.isWindows || Platform.isMacOS)) {
    // Hot restart replaces Dart isolates, but keeps the native video plugin.
    // Release its old outputs, then let media_kit send quit to the old
    // players, which it does when it initializes.
    await const MethodChannel('com.alexmercerind/media_kit_video')
        .invokeMethod<void>('VideoOutputManager.Reset');
    Playback.ensureMediaKitInitialized();
  }
  final (prefs, configuration) = await (
    SharedPreferences.getInstance(),
    ServiceConfiguration.load(),
  ).wait;
  final settings = openSettings(prefs);
  // Install HTTP overrides synchronously before any client exists; probe local
  // proxies concurrently with app startup rather than stalling the first frame.
  final proxy = NetworkProxy(settings)..install();
  unawaited(proxy.initialize());
  // Taken now, while it is the app's only window: a later lookup can find the
  // menu bar icon's window instead.
  final window = WindowManager.instance.getCurrent()!
    ..titleBarStyle = TitleBarStyle.hidden
    // The hidden style hides the macOS window buttons too; keep them.
    ..isWindowControlButtonsVisible = true
    ..title = 'MelonBanG'
    ..backgroundColor = const Color(0xfff4f5f7).toNative()
    ..minimumSize = WindowPlacement.minimumSize.toNative();
  if (!Platform.isWindows) {
    window
      ..setSize(WindowPlacement.defaultSize.toNative(), false)
      ..center();
  }
  final placement = WindowPlacement(settings, window)..restore();
  // Started at sign-in, the window waits until the app knows whether it has
  // subscriptions to keep in the background. On Windows, the runner reveals
  // the window on the first rendered frame (SetNextFrameCallback), avoiding a
  // blank flash before runApp().
  final atLogin = arguments.contains(LaunchAtLogin.argument);
  if (!atLogin && !Platform.isWindows) {
    window
      ..show()
      ..focus();
  }
  runApp(
    MelonApp(
      window: window,
      placement: placement,
      startHidden: atLogin,
      service: AppServices(
        configuration: configuration,
        proxy: proxy,
        settings: settings,
      ),
      settings: settings,
    ),
  );
}
