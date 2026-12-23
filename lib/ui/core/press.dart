import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'motion.dart';
import 'skin.dart';
import 'theme.dart';

/// How far something gives under a press, by what it is: the smaller it
/// is, the further it gives, so each press reads about the same.
abstract final class PressDepth {
  /// A card or panel that opens something.
  static const card = .985;

  /// A prominent button.
  static const prominent = .98;

  /// A button's label, a chip.
  static const control = .96;

  /// An icon button's glyph.
  static const icon = .9;
}

/// The controls at the end of a row that is pressed as a whole: a press
/// between them, or on one that is disabled, does nothing rather than reach
/// the row.
class RowActions extends StatelessWidget {
  const RowActions({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    excludeFromSemantics: true,
    onTap: () {
      // Taken here, so that the row does not get it.
      return;
    },
    child: child,
  );
}

/// A press that sinks in over 90 ms and comes back over 220 ms with a
/// slight overshoot. One let go before it has sunk in still plays out, so a
/// quick click shows as much as a held one. [animation] runs from 0 at rest
/// to 1 pressed, a little below 0 as it overshoots. Still under reduced
/// motion, where [press] does nothing.
class PressMotion {
  PressMotion(TickerProvider vsync)
    : _controller = AnimationController(
        vsync: vsync,
        duration: const Duration(milliseconds: 90),
        reverseDuration: const Duration(milliseconds: 220),
      ) {
    animation = CurvedAnimation(
      parent: _controller,
      curve: MotionCurves.press,
      reverseCurve: MotionCurves.release,
    );
  }
  final AnimationController _controller;
  late final CurvedAnimation animation;
  bool _held = false;

  void press(BuildContext context) {
    if (_held || motionReduced(context)) return;
    _held = true;
    _controller.forward();
  }

  void release() {
    if (!_held) return;
    _held = false;
    if (!_controller.isAnimating) {
      _controller.reverse();
      return;
    }
    // Still sinking: finish, then come back unless pressed again. A quick
    // click may close what was pressed first; [then] is not told of that.
    unawaited(
      _controller.forward().then((_) {
        if (!_held) _controller.reverse();
      }),
    );
  }

  void dispose() {
    animation.dispose();
    _controller.dispose();
  }
}

/// Sinks [child] to [scale] under a press and springs it back when let go,
/// by [PressMotion]. It follows [states] when given, the pressed state of an
/// [InkWell] or button, which leaves alone a press that lands on a button
/// nested inside; otherwise any primary-button press on [child].
class PressScale extends StatefulWidget {
  const PressScale({
    super.key,
    required this.child,
    this.scale = PressDepth.control,
    this.states,
    this.enabled = true,
  });
  final Widget child;
  final double scale;
  final WidgetStatesController? states;
  final bool enabled;

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale>
    with SingleTickerProviderStateMixin {
  late final _press = PressMotion(this);

  @override
  void initState() {
    super.initState();
    widget.states?.addListener(_statesChanged);
  }

  @override
  void didUpdateWidget(PressScale oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.states != widget.states) {
      oldWidget.states?.removeListener(_statesChanged);
      widget.states?.addListener(_statesChanged);
    }
    if (!widget.enabled) _press.release();
  }

  @override
  void dispose() {
    widget.states?.removeListener(_statesChanged);
    _press.dispose();
    super.dispose();
  }

  void _statesChanged() {
    if (widget.states!.value.contains(WidgetState.pressed)) {
      _down();
    } else {
      _press.release();
    }
  }

  void _down() {
    if (widget.enabled) _press.press(context);
  }

  @override
  Widget build(BuildContext context) {
    final scaled = ScaleTransition(
      scale: _press.animation.drive(Tween(begin: 1, end: widget.scale)),
      child: widget.child,
    );
    if (widget.states != null) return scaled;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        if (event.buttons == kPrimaryButton) _down();
      },
      onPointerUp: (_) => _press.release(),
      onPointerCancel: (_) => _press.release(),
      child: scaled,
    );
  }
}

/// A [ButtonStyle.backgroundBuilder] whose label gives by [depth] under a
/// press; the theme sets it on every kind of button. [solid] for one with a
/// fill or an outline, which stands on the page like a panel does.
ButtonLayerBuilder pressedLabel(double depth, {bool solid = false}) =>
    (context, states, child) {
      final label = PressScale(
        scale: depth,
        enabled: !states.contains(WidgetState.disabled),
        child: child!,
      );
      return solid
          ? SkinSurface(
              role: SkinRole.button,
              radius: controlBorderRadius,
              child: label,
            )
          : label;
    };
