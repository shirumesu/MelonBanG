import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Something that moves with the [SkinClock].
abstract interface class Moving {
  /// Moves on by [dt] seconds; false once it has come to rest, until the
  /// clock is woken for it.
  bool move(double dt);
}

/// Moves everything in the skin about 30 times a second: snow this slow
/// looks the same at 60, for half the work of every frame. A ticker would
/// have the window drawn at every refresh, moved or not, so a timer asks for
/// the frames instead. Nothing asks while all is at rest or the window is
/// out of sight.
class SkinClock with WidgetsBindingObserver {
  SkinClock() {
    final binding = WidgetsBinding.instance..addObserver(this);
    _see(binding.lifecycleState);
  }

  /// Short of a thirtieth of a second, so the frame asked for is the refresh
  /// that ends it on 60 and 120 Hz screens.
  static const _pause = Duration(milliseconds: 25);

  final _moving = <Moving>{};
  Timer? _timer;
  int? _frame;
  Duration? _last;
  bool _seen = true;

  /// Whether the window is the one in use. What moves for its own sake
  /// comes to rest while it is not.
  bool get inUse => _inUse;
  bool _inUse = true;

  void add(Moving moving) {
    _moving.add(moving);
    wake();
  }

  void remove(Moving moving) => _moving.remove(moving);

  /// Runs until everything is at rest again.
  void wake() {
    if (_timer != null || _frame != null || !_seen || _moving.isEmpty) return;
    _timer = Timer(_pause, () {
      _timer = null;
      _frame = SchedulerBinding.instance.scheduleFrameCallback(_beat);
    });
  }

  void _beat(Duration now) {
    _frame = null;
    final last = _last;
    // After a rest, or a frame that took long, as if one beat had passed.
    final dt = last == null
        ? 1 / 30
        : ((now - last).inMicroseconds / 1e6).clamp(0.0, .1);
    _last = now;
    var any = false;
    for (final moving in _moving.toList()) {
      if (moving.move(dt)) any = true;
    }
    if (any) {
      wake();
    } else {
      _last = null;
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    if (_frame case final frame?) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(frame);
      _frame = null;
    }
    _last = null;
  }

  void _see(AppLifecycleState? state) {
    // None is reported until the window first changes.
    _inUse = state == null || state == AppLifecycleState.resumed;
    _seen = _inUse || state == AppLifecycleState.inactive;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _see(state);
    if (_seen) {
      wake();
    } else {
      _stop();
    }
  }

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
  }
}
