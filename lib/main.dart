import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'app/app.dart';
import 'app/app_services.dart';
import 'app/settings_catalog.dart';
import 'core/debug_diagnostics.dart';
import 'core/launch_at_login.dart';
import 'core/proxy.dart';
import 'core/service_configuration.dart';

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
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
    // Release its old outputs before media_kit sends quit to the old players.
    await const MethodChannel('com.alexmercerind/media_kit_video')
        .invokeMethod<void>('VideoOutputManager.Reset');
  }
  final settings = openSettings(await SharedPreferences.getInstance());
  // Before any HTTP client is created: each one asks the proxy per request.
  final proxy = NetworkProxy(settings);
  await proxy.initialize();
  final configuration = await ServiceConfiguration.load();
  MediaKit.ensureInitialized(libmpv: Platform.isLinux ? _linkedLibmpv() : null);
  // Taken now, while it is the app's only window: a later lookup can find the
  // menu bar icon's window instead.
  final window = WindowManager.instance.getCurrent()!
    ..titleBarStyle = TitleBarStyle.hidden
    // The hidden style hides the macOS window buttons too; keep them.
    ..isWindowControlButtonsVisible = true
    ..title = 'MelonBanG'
    ..backgroundColor = const Color(0xfff4f5f7).toNative()
    ..minimumSize = const Size(960, 640).toNative()
    ..setSize(const Size(1360, 860).toNative(), false)
    ..center();
  // Started at sign-in, the window waits until the app knows whether it has
  // subscriptions to keep in the background.
  final atLogin = arguments.contains(LaunchAtLogin.argument);
  if (!atLogin) {
    window
      ..show()
      ..focus();
  }
  runApp(
    MelonApp(
      window: window,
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

/// The libmpv the video plugin links, already loaded. media_kit would
/// otherwise open `libmpv.so`, which can be the system's copy beside the
/// AppImage's, and mpv aborts when handles cross the two.
String? _linkedLibmpv() {
  final library = RegExp(r'\s(/\S*/libmpv\.so[.\d]*)$');
  for (final line in File('/proc/self/maps').readAsLinesSync()) {
    if (library.firstMatch(line) case final match?) return match[1];
  }
  return null;
}
