import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

/// What the desktop does for the app while its window is closed to the
/// background: keeping macOS from napping, Windows efficiency mode, and the
/// runner's requests to quit or to end the session.
abstract final class Background {
  static const _channel = MethodChannel('org.melonbang/system');

  /// Takes the runners' requests: [onQuit] for any macOS quit (Command-Q,
  /// Dock, menu bar, log out, shut down), [onEndSession] while Windows logs
  /// out or shuts down, which ends the process once it returns.
  static void listen({
    required void Function() onQuit,
    required Future<void> Function() onEndSession,
  }) {
    if (!Platform.isMacOS && !Platform.isWindows) return;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'quit':
          onQuit();
        case 'endSession':
          await onEndSession();
        default:
          throw MissingPluginException();
      }
    });
  }

  /// Keeps macOS App Nap from stretching timers to minutes while [on];
  /// the computer may still sleep.
  static Future<void> keepAwake(bool on) async {
    if (!Platform.isMacOS) return;
    await _channel.invokeMethod<void>('keepAwake', on);
  }

  /// On Windows, runs the process in efficiency mode (EcoQoS) at background
  /// CPU, disk and memory priority while [on], so games and other foreground
  /// apps come first; downloads continue, only slower when contended.
  /// Entering background also trims the working set so idle tray sessions hold
  /// minimal resident memory.
  static void yieldResources(bool on) {
    if (!Platform.isWindows || _yielding == on) return;
    _yielding = on;
    final process = _getCurrentProcess();
    _setPriorityClass(process, on ? 0x00100000 : 0x00200000);
    final throttling = calloc<Uint32>(3);
    // PROCESS_POWER_THROTTLING_STATE: version 1, execution speed.
    throttling[0] = 1;
    throttling[1] = 1;
    throttling[2] = on ? 1 : 0;
    _setProcessInformation(process, 4, throttling.cast(), 12);
    calloc.free(throttling);
    if (on) _setProcessWorkingSetSize(process, -1, -1);
  }

  static bool _yielding = false;
  static final _kernel32 = DynamicLibrary.open('kernel32.dll');
  static final int Function() _getCurrentProcess = _kernel32
      .lookupFunction<IntPtr Function(), int Function()>('GetCurrentProcess');
  static final int Function(int, int) _setPriorityClass = _kernel32
      .lookupFunction<Int32 Function(IntPtr, Uint32), int Function(int, int)>(
        'SetPriorityClass',
      );
  static final int Function(int, int, Pointer<Void>, int)
  _setProcessInformation = _kernel32
      .lookupFunction<
        Int32 Function(IntPtr, Int32, Pointer<Void>, Uint32),
        int Function(int, int, Pointer<Void>, int)
      >('SetProcessInformation');
  static final int Function(int, int, int) _setProcessWorkingSetSize = _kernel32
      .lookupFunction<
        Int32 Function(IntPtr, IntPtr, IntPtr),
        int Function(int, int, int)
      >('SetProcessWorkingSetSize');

  /// Quits the macOS or Windows runner, once the services are closed. The
  /// runner quits after this call returns, since closing the window shuts
  /// the engine down, which cannot happen while Dart runs.
  static Future<void> quit() async {
    if (!Platform.isMacOS && !Platform.isWindows) return;
    await _channel.invokeMethod<void>('quit');
  }
}
