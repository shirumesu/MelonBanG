import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'skin.dart';

bool motionReduced(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context);

Duration motionDuration(BuildContext context, [int milliseconds = 180]) =>
    motionReduced(context)
    ? Duration.zero
    : Duration(milliseconds: milliseconds);

Duration motionOpacityDuration(
  BuildContext context, [
  int milliseconds = 120,
]) => Duration(milliseconds: motionReduced(context) ? 100 : milliseconds);

int motionStaggerDelay(int index, {int step = 30, int cap = 8}) =>
    math.min(index, cap) * step;

/// Whether [animation] runs back or rests at its start, when builders play
/// the exit curves instead of the entrance ones.
bool motionReversing(Animation<double> animation) =>
    animation.status == AnimationStatus.reverse ||
    animation.status == AnimationStatus.dismissed;

class SpringCurve extends Curve {
  const SpringCurve({
    required this.stiffness,
    required this.damping,
    required this.durationSeconds,
  });
  final double stiffness;
  final double damping;
  final double durationSeconds;

  static final _simulations = <(double, double), SpringSimulation>{};

  @override
  double transformInternal(double t) {
    final simulation = _simulations.putIfAbsent(
      (stiffness, damping),
      () => SpringSimulation(
        SpringDescription(mass: 1, stiffness: stiffness, damping: damping),
        0,
        1,
        0,
      ),
    );
    return simulation.x(t * durationSeconds);
  }
}

/// The app's curves, by what moves; pages use these rather than [Curves].
abstract final class MotionCurves {
  /// Something moving, growing or arriving: quick, then settling softly.
  static const Curve standard = Cubic(0.22, 1, 0.36, 1);

  /// A fade, and the colour of a control changing state.
  static const Curve fade = Curves.easeOut;

  /// A press sinking in.
  static const Curve press = Curves.easeOut;

  /// A press let go, played in reverse: straight back, a slight overshoot,
  /// then still.
  static const Curve release = Curves.easeInBack;

  /// A selection gliding to another item, or a knob to its other side: a
  /// spring damped to about 1.5% overshoot.
  static const Curve selection = SpringCurve(
    stiffness: 800,
    damping: 45,
    durationSeconds: 0.3,
  );

  /// A drawer sliding in from the edge: fast, then settling with no bounce.
  static const Curve drawer = Cubic(0.32, 0.72, 0, 1);
  static const Curve menuBounce = Cubic(0.2, 1.45, 0.35, 1);
  static const Curve gentleBounce = Cubic(0.2, 1.22, 0.35, 1);

  /// An icon turning where it stands.
  static const Curve turn = Curves.easeInOutCubic;

  /// Something leaving, or running back to where it was.
  static const Curve exit = Curves.easeOutCubic;

  /// Something leaving by moving on, gathering speed as it goes.
  static const Curve exitForward = Curves.easeInCubic;
  static const Curve previewActionSpring = SpringCurve(
    stiffness: 1200,
    damping: 52,
    durationSeconds: 0.24,
  );
  static const Curve toastSpring = SpringCurve(
    stiffness: 1100,
    damping: 42,
    durationSeconds: 0.30,
  );
}

enum MotionDirection { down, up, right, left }

class DirectionalSpec {
  const DirectionalSpec({
    this.axisSquash = 0.86,
    this.crossSquash = 0.96,
    this.offset = 6,
    this.curve = MotionCurves.menuBounce,
    this.opacityShare = 0.48,
  });
  final double axisSquash;
  final double crossSquash;
  final double offset;
  final Curve curve;
  final double opacityShare;

  static const menu = DirectionalSpec();
  static const panel = DirectionalSpec(
    axisSquash: 0.90,
    crossSquash: 0.97,
    offset: 6,
    curve: MotionCurves.gentleBounce,
  );
  static const tooltip = DirectionalSpec(
    axisSquash: 0.97,
    crossSquash: 0.97,
    offset: 4,
    curve: MotionCurves.standard,
    opacityShare: 0.71,
  );
}

typedef DirectionalFrame = ({
  double opacity,
  Offset offset,
  double scaleX,
  double scaleY,
});

DirectionalFrame evaluateDirectional(
  Animation<double> animation, {
  required MotionDirection direction,
  required DirectionalSpec spec,
  required bool reduced,
}) {
  final t = animation.value.clamp(0.0, 1.0);
  final reversing = motionReversing(animation);
  if (reduced) {
    return (
      opacity: Curves.easeOut.transform(t),
      offset: Offset.zero,
      scaleX: 1,
      scaleY: 1,
    );
  }
  final opacity = reversing
      ? MotionCurves.exit.transform(t)
      : Curves.easeOut.transform((t / spec.opacityShare).clamp(0.0, 1.0));
  final p = reversing
      ? MotionCurves.exit.transform(t)
      : spec.curve.transform(t);
  final axisScale = spec.axisSquash + (1 - spec.axisSquash) * p;
  final crossScale = spec.crossSquash + (1 - spec.crossSquash) * p;
  final shift = spec.offset * (1 - p);
  return switch (direction) {
    MotionDirection.down => (
      opacity: opacity,
      offset: Offset(0, -shift),
      scaleX: crossScale,
      scaleY: axisScale,
    ),
    MotionDirection.up => (
      opacity: opacity,
      offset: Offset(0, shift),
      scaleX: crossScale,
      scaleY: axisScale,
    ),
    MotionDirection.right => (
      opacity: opacity,
      offset: Offset(-shift, 0),
      scaleX: axisScale,
      scaleY: crossScale,
    ),
    MotionDirection.left => (
      opacity: opacity,
      offset: Offset(shift, 0),
      scaleX: axisScale,
      scaleY: crossScale,
    ),
  };
}

class DirectionalEntrance extends StatelessWidget {
  const DirectionalEntrance({
    super.key,
    required this.animation,
    required this.direction,
    required this.alignment,
    this.spec = DirectionalSpec.menu,
    required this.child,
  });
  final Animation<double> animation;
  final MotionDirection direction;
  final Alignment alignment;
  final DirectionalSpec spec;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduced = motionReduced(context);
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final frame = evaluateDirectional(
          animation,
          direction: direction,
          spec: spec,
          reduced: reduced,
        );
        if (reduced) return Opacity(opacity: frame.opacity, child: child);
        return Opacity(
          opacity: frame.opacity,
          child: Transform.translate(
            offset: frame.offset,
            child: Transform(
              alignment: alignment,
              transform: Matrix4.diagonal3Values(frame.scaleX, frame.scaleY, 1),
              child: child,
            ),
          ),
        );
      },
    );
  }
}

/// How long a wait goes unmarked, so a quick answer shows no loader.
const busyDelay = Duration(milliseconds: 300);

/// How long a loader stays once shown, so it never flickers.
const busyMinimum = Duration(milliseconds: 500);

/// How long words shown in place stay before they go by themselves; notice
/// cards time themselves by their length.
abstract final class Linger {
  /// That something worked, such as 已清理 on its button.
  static const success = Duration(seconds: 3);

  /// An offer to take back what was just done.
  static const undo = Duration(seconds: 8);
}

/// Builds with whether a loader shows for [busy]: only once it has lasted
/// [busyDelay], then for [busyMinimum] at least, even past the end of the
/// wait. Until then, the caller shows what it had or the space the content
/// will take.
class DelayedBusy extends StatefulWidget {
  const DelayedBusy({
    super.key,
    required this.busy,
    required this.builder,
    this.immediate = false,
  });
  final bool busy;
  final Widget Function(BuildContext context, bool shown) builder;

  /// Shows the loader from the first frame, for a wait that continues one
  /// already shown elsewhere, as the home page's after the startup's.
  final bool immediate;

  @override
  State<DelayedBusy> createState() => _DelayedBusyState();
}

class _DelayedBusyState extends State<DelayedBusy> {
  bool _shown = false;
  late DateTime _shownAt;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (!widget.busy) return;
    if (widget.immediate) {
      _shown = true;
      _shownAt = DateTime.now();
    } else {
      _wait();
    }
  }

  @override
  void didUpdateWidget(DelayedBusy oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.busy == oldWidget.busy) return;
    if (widget.busy) {
      // Busy again while a loader is held: it simply stays.
      _timer?.cancel();
      if (!_shown) _wait();
    } else {
      _timer?.cancel();
      if (!_shown) return;
      final left = busyMinimum - DateTime.now().difference(_shownAt);
      if (left <= Duration.zero) {
        _shown = false;
      } else {
        _timer = Timer(left, () {
          if (mounted && !widget.busy) setState(() => _shown = false);
        });
      }
    }
  }

  void _wait() {
    _timer?.cancel();
    _timer = Timer(busyDelay, () {
      if (!mounted || !widget.busy) return;
      setState(() {
        _shown = true;
        _shownAt = DateTime.now();
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _shown);
}

/// A spinner for a wait in progress, [size] square, or a still hourglass
/// under reduced motion; primary unless [color] is given.
class BusyIndicator extends StatelessWidget {
  const BusyIndicator({super.key, this.size = 16, this.color});
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final color =
        this.color ??
        Theme.of(context).progressIndicatorTheme.color ??
        Theme.of(context).colorScheme.primary;
    return SizedBox.square(
      dimension: size,
      child: MediaQuery.disableAnimationsOf(context)
          ? Icon(Icons.hourglass_empty_rounded, size: size, color: color)
          : SkinScope.of(context)?.spinner(size, color) ??
                CircularProgressIndicator(
                  strokeWidth: size <= 12 ? 1.5 : 2,
                  color: color,
                ),
    );
  }
}

/// Builds on an animation that follows [shown]: forward over [enter]
/// milliseconds and back over [exit], 100 either way under reduced motion.
/// With [appear], a child shown from the start still plays its entrance.
class MotionToggle extends StatefulWidget {
  const MotionToggle({
    super.key,
    required this.shown,
    required this.enter,
    required this.exit,
    required this.builder,
    this.appear = false,
    this.child,
  });
  final bool shown;
  final int enter;
  final int exit;
  final bool appear;
  final Widget Function(
    BuildContext context,
    Animation<double> animation,
    Widget? child,
  )
  builder;
  final Widget? child;

  @override
  State<MotionToggle> createState() => _MotionToggleState();
}

class _MotionToggleState extends State<MotionToggle>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    value: widget.shown && !widget.appear ? 1 : 0,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncDurations();
    if (widget.shown && _controller.isDismissed) _controller.forward();
  }

  @override
  void didUpdateWidget(MotionToggle oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncDurations();
    if (widget.shown == oldWidget.shown) return;
    if (widget.shown) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  void _syncDurations() {
    final reduced = motionReduced(context);
    _controller
      ..duration = Duration(milliseconds: reduced ? 100 : widget.enter)
      ..reverseDuration = Duration(milliseconds: reduced ? 100 : widget.exit);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    child: widget.child,
    builder: (context, child) => widget.builder(context, _controller, child),
  );
}

/// Unfolds its child along [axis] while fading it in; folded away, the child
/// leaves the tree. [childBuilder] instead of [child] builds nothing until
/// first unfolded. Under reduced motion it only fades.
class MotionReveal extends StatefulWidget {
  const MotionReveal({
    super.key,
    required this.visible,
    this.child,
    this.childBuilder,
    this.axis = Axis.vertical,
    this.alignment = Alignment.topLeft,
    this.milliseconds = 240,
  }) : assert(
         (child != null) != (childBuilder != null),
         'Provide either child or childBuilder',
       );

  final bool visible;
  final Widget? child;
  final WidgetBuilder? childBuilder;
  final Axis axis;
  final AlignmentGeometry alignment;
  final int milliseconds;

  @override
  State<MotionReveal> createState() => _MotionRevealState();
}

class _MotionRevealState extends State<MotionReveal> {
  /// What [MotionReveal.childBuilder] built the last time it was visible,
  /// kept to fold away.
  Widget? _built;

  @override
  Widget build(BuildContext context) {
    final MotionReveal(:visible, :axis, :alignment, :milliseconds) = widget;
    if (widget.childBuilder case final builder? when visible) {
      _built = builder(context);
    }
    final content = widget.child ?? _built;
    final reduced = motionReduced(context);
    return MotionToggle(
      shown: visible,
      enter: milliseconds,
      exit: (milliseconds * 0.72).round(),
      child: content == null
          ? null
          : IgnorePointer(
              ignoring: !visible,
              child: ExcludeFocus(
                excluding: !visible,
                child: ExcludeSemantics(excluding: !visible, child: content),
              ),
            ),
      builder: (context, animation, child) {
        final t = animation.value;
        if (t == 0 && !visible) return const SizedBox.shrink();
        final reversing = motionReversing(animation);
        final sizeFactor = reduced
            ? 1.0
            : reversing
            ? MotionCurves.exit.transform(t)
            : MotionCurves.standard.transform(t);
        final contentT = reduced
            ? 1.0
            : reversing
            ? Curves.easeOut.transform(((t - 0.35) / 0.65).clamp(0.0, 1.0))
            : MotionCurves.standard.transform(
                ((t - 0.14) / 0.62).clamp(0.0, 1.0),
              );
        final opacity = reduced
            ? Curves.easeOut.transform(t)
            : reversing
            ? contentT
            : Curves.easeOut.transform(((t - 0.14) / 0.50).clamp(0.0, 1.0));
        final shift = 6 * (1 - contentT);
        final offset = axis == Axis.vertical
            ? Offset(0, -shift)
            : Offset(alignment == Alignment.centerRight ? shift : -shift, 0);
        // Clipped only while unfolding: settled, a child may paint past its
        // box, as a progress ring's stroke does by half its width.
        return ClipRect(
          clipBehavior: sizeFactor < 1 ? Clip.hardEdge : Clip.none,
          child: Align(
            alignment: alignment,
            widthFactor: axis == Axis.horizontal ? sizeFactor : null,
            heightFactor: axis == Axis.vertical ? sizeFactor : null,
            child: Opacity(
              opacity: opacity,
              child: Transform.translate(offset: offset, child: child),
            ),
          ),
        );
      },
    );
  }
}

/// A page arriving: it fades in and rises 8 pixels, on the compositor
/// alone; under reduced motion it only fades.
class PageEntrance extends StatelessWidget {
  const PageEntrance({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduced = motionReduced(context);
    return MotionToggle(
      shown: true,
      appear: true,
      enter: 240,
      exit: 240,
      child: child,
      builder: (context, animation, child) {
        final t = animation.value;
        final opacity = reduced
            ? Curves.easeOut.transform(t)
            : Curves.easeOut.transform((t / 0.67).clamp(0.0, 1.0));
        final rise = reduced
            ? 0.0
            : 8 * (1 - MotionCurves.standard.transform(t));
        return Opacity(
          opacity: opacity,
          child: Transform.translate(offset: Offset(0, rise), child: child),
        );
      },
    );
  }
}

/// Fades its child in once, rising [offset] pixels into place, when it is
/// first built. [delay] keeps brief states, such as a short buffering, from
/// flashing.
class MotionAppear extends StatelessWidget {
  const MotionAppear({
    super.key,
    required this.child,
    this.offset = 6,
    this.milliseconds = 240,
    this.delay = 0,
  });
  final Widget child;
  final double offset;
  final int milliseconds;
  final int delay;

  @override
  Widget build(BuildContext context) {
    if (motionReduced(context)) {
      return TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 100),
        curve: Curves.easeOut,
        child: child,
        builder: (_, value, child) => Opacity(opacity: value, child: child),
      );
    }
    final total = milliseconds + delay;
    final start = delay / total;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: total),
      child: child,
      builder: (context, raw, child) {
        final local = ((raw - start) / (1 - start)).clamp(0.0, 1.0);
        final move = MotionCurves.standard.transform(local);
        final opacity = Curves.easeOut.transform(
          (local / 0.55).clamp(0.0, 1.0),
        );
        return Opacity(
          opacity: opacity,
          child: Transform.translate(
            offset: Offset(0, offset * (1 - move)),
            child: child,
          ),
        );
      },
    );
  }
}

/// Cross-fades to a new child whenever [value] changes, the incoming one
/// growing from [scale] like one symbol replacing another.
class MotionSwap extends StatelessWidget {
  const MotionSwap({
    super.key,
    required this.value,
    required this.child,
    this.scale = .8,
    this.milliseconds = 180,
    this.alignment = Alignment.center,
  });
  final Object? value;
  final Widget child;
  final double scale;
  final int milliseconds;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    final reduced = motionReduced(context);
    return AnimatedSwitcher(
      duration: reduced
          ? const Duration(milliseconds: 100)
          : Duration(milliseconds: milliseconds),
      reverseDuration: reduced
          ? const Duration(milliseconds: 100)
          : const Duration(milliseconds: 120),
      switchInCurve: MotionCurves.standard,
      switchOutCurve: MotionCurves.exit,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: scale == 1 || reduced
            ? child
            : ScaleTransition(
                scale: animation.drive(Tween(begin: scale, end: 1)),
                child: child,
              ),
      ),
      layoutBuilder: (current, previous) =>
          Stack(alignment: alignment, children: [...previous, ?current]),
      child: KeyedSubtree(key: ValueKey(value), child: child),
    );
  }
}

/// Switches views along a horizontal travel [direction] (-1 or +1): outgoing
/// fades in 120ms moving 8px away, incoming enters 8px from travel over 240ms.
class MotionDirectionalSwitch extends StatelessWidget {
  const MotionDirectionalSwitch({
    super.key,
    required this.value,
    required this.direction,
    required this.child,
    this.alignment = Alignment.topCenter,
  });
  final Object? value;
  final int direction;
  final Widget child;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    final reduced = motionReduced(context);
    final currentKey = ValueKey(value);
    return AnimatedSwitcher(
      duration: reduced
          ? const Duration(milliseconds: 100)
          : const Duration(milliseconds: 240),
      reverseDuration: reduced
          ? const Duration(milliseconds: 100)
          : const Duration(milliseconds: 120),
      layoutBuilder: (current, previous) =>
          Stack(alignment: alignment, children: [...previous, ?current]),
      transitionBuilder: (child, animation) {
        final incoming = child.key == currentKey;
        return AnimatedBuilder(
          animation: animation,
          child: child,
          builder: (context, child) {
            final t = animation.value;
            if (reduced) {
              return Opacity(
                opacity: Curves.easeOut.transform(t),
                child: child,
              );
            }
            final opacity = incoming
                ? Curves.easeOut.transform((t / 0.67).clamp(0.0, 1.0))
                : MotionCurves.exit.transform(t);
            final p = incoming
                ? MotionCurves.standard.transform(t)
                : MotionCurves.exit.transform(t);
            final dir = direction == 0 ? 1 : direction;
            final dx = (incoming ? 8.0 : -8.0) * dir * (1 - p);
            return Opacity(
              opacity: opacity,
              child: Transform.translate(offset: Offset(dx, 0), child: child),
            );
          },
        );
      },
      child: KeyedSubtree(key: currentKey, child: child),
    );
  }
}

/// A list row, or an item of a wrap, that glides to its new place when the
/// ones around it are added or reordered, as when results arrive from
/// several sites. Only a change of [index] starts a glide, so rows pushed by
/// a resize or a row unfolding above follow at once. [enter] fades in a row
/// added after the first build.
class MotionSlide extends StatefulWidget {
  const MotionSlide({
    super.key,
    required this.index,
    required this.child,
    this.enter = false,
    this.delay = 0,
  });
  final int index;
  final bool enter;

  /// Milliseconds an entering row waits, so rows joining together arrive
  /// one after another.
  final int delay;
  final Widget child;

  @override
  State<MotionSlide> createState() => _MotionSlideState();
}

class _MotionSlideState extends State<MotionSlide> {
  late final bool _enter = widget.enter;
  late final int _delay = widget.delay;

  @override
  void didUpdateWidget(MotionSlide oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index == widget.index) return;
    final box = context.findRenderObject();
    if (box is _RenderSlide) box.reorder();
  }

  @override
  Widget build(BuildContext context) {
    final child = _SlideBox(
      duration: motionDuration(context, 260),
      position: Scrollable.maybeOf(context)?.position,
      child: widget.child,
    );
    return _enter
        ? MotionAppear(offset: 8, delay: _delay, child: child)
        : child;
  }
}

class _SlideBox extends SingleChildRenderObjectWidget {
  const _SlideBox({
    required this.duration,
    required this.position,
    required super.child,
  });
  final Duration duration;
  final ScrollPosition? position;

  @override
  _RenderSlide createRenderObject(BuildContext context) =>
      _RenderSlide(duration, position);

  @override
  void updateRenderObject(BuildContext context, _RenderSlide renderObject) =>
      renderObject
        ..duration = duration
        ..position = position;
}

/// Paints its child shifted from where layout put it back toward there,
/// driven by frame callbacks: an animation started during paint cannot ask
/// for a repaint, and the first shifted frame must not show the new place.
class _RenderSlide extends RenderProxyBox {
  _RenderSlide(this.duration, this.position);
  Duration duration;
  ScrollPosition? position;

  Offset? _before;
  Offset _from = Offset.zero;
  double _t = 1;
  Duration? _start;
  int? _frame;

  /// [contentOffset] at the end of the last frame. A reorder cannot measure
  /// it: the list forgets the place of each row it moves before rebuilding
  /// it.
  Offset? _settled;
  bool _settling = false;

  /// Where it sits in the scrolled content, so scrolling is not a move.
  Offset get contentOffset {
    final scrolled = position?.pixels ?? 0;
    return localToGlobal(Offset.zero) +
        (position?.axis == Axis.horizontal
            ? Offset(scrolled, 0)
            : Offset(0, scrolled));
  }

  /// Whether every list holding it knows its place: a row kept alive out of
  /// view and moved has none until it is laid out again.
  bool get _placed {
    for (RenderObject? node = this; node != null; node = node.parent) {
      if (node.parentData case SliverMultiBoxAdaptorParentData(
        layoutOffset: null,
      )) {
        return false;
      }
    }
    return true;
  }

  Offset get _offset => _from * (1 - MotionCurves.standard.transform(_t));

  void reorder() {
    _before = _settled;
    markNeedsPaint();
  }

  /// Runs after every frame while attached, without asking for frames: a
  /// row moves without laying out again when what is above it changes.
  void _settle(Duration _) {
    if (!attached) {
      _settling = false;
      return;
    }
    if (hasSize && _placed) _settled = contentOffset;
    SchedulerBinding.instance.addPostFrameCallback(_settle);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    if (_settling) return;
    _settling = true;
    SchedulerBinding.instance.addPostFrameCallback(_settle);
  }

  void _tick(Duration stamp) {
    _frame = null;
    _start ??= stamp;
    // Reduced motion turned on mid-glide ends it.
    _t = duration <= Duration.zero
        ? 1
        : math.min(
            1,
            (stamp - _start!).inMicroseconds / duration.inMicroseconds,
          );
    markNeedsPaint();
    if (_t < 1) _frame = SchedulerBinding.instance.scheduleFrameCallback(_tick);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_before case final before?) {
      _before = null;
      final moved = before - contentOffset;
      if (moved.distance > .5 && duration > Duration.zero) {
        _from = _offset + moved;
        _t = 0;
        _start = null;
        _frame ??= SchedulerBinding.instance.scheduleFrameCallback(_tick);
      }
    }
    super.paint(context, offset + _offset);
  }

  @override
  void detach() {
    if (_frame case final frame?) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(frame);
    }
    _frame = null;
    _t = 1;
    super.detach();
  }
}

/// Glides to each new [value] instead of jumping, e.g. a progress bar.
/// [from] animates the first value in too, once per page: such a bar needs a
/// [PageStorageKey], so one scrolled out of view and back does not replay.
class MotionValue extends StatefulWidget {
  const MotionValue({
    super.key,
    required this.value,
    required this.builder,
    this.from,
    this.milliseconds = 320,
  }) : assert(
         from == null || key is PageStorageKey,
         'MotionValue with `from` requires a PageStorageKey',
       );
  final double value;
  final double? from;
  final int milliseconds;
  final Widget Function(BuildContext context, double value) builder;

  @override
  State<MotionValue> createState() => _MotionValueState();
}

class _MotionValueState extends State<MotionValue> {
  late final double? _from = _introduce();

  double? _introduce() {
    if (widget.from == null) return null;
    final storage = PageStorage.of(context);
    if (storage.readState(context) == true) return null;
    storage.writeState(context, true);
    return widget.from;
  }

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: _from, end: widget.value),
    duration: motionDuration(context, widget.milliseconds),
    curve: Curves.easeOutCubic,
    builder: (context, value, _) => widget.builder(context, value),
  );
}

/// One [highlight] behind the selected child that slides from item to item.
/// [builder] marks each selectable child with `key: keyOf(value)`; the
/// highlight follows that child's bounds and fades out when nothing is
/// selected.
class MotionSelection<T> extends StatefulWidget {
  const MotionSelection({
    super.key,
    required this.selected,
    required this.highlight,
    required this.builder,
  });
  final T? selected;
  final Widget highlight;
  final Widget Function(BuildContext context, Key Function(T value) keyOf)
  builder;

  @override
  State<MotionSelection<T>> createState() => _MotionSelectionState<T>();
}

class _MotionSelectionState<T> extends State<MotionSelection<T>> {
  final _keys = <T, GlobalKey>{};
  Rect? _rect;
  T? _measured;
  bool _slide = false;
  bool _measureScheduled = false;

  Key _keyOf(T value) => _keys.putIfAbsent(value, GlobalKey.new);

  void _scheduleMeasure() {
    if (_measureScheduled) return;
    _measureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureScheduled = false;
      _measure();
    });
  }

  void _measure() {
    if (!mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    final target =
        _keys[widget.selected]?.currentContext?.findRenderObject()
            as RenderBox?;
    if (box == null || target == null || !target.attached) return;
    final rect = target.localToGlobal(Offset.zero, ancestor: box) & target.size;
    if (rect == _rect && widget.selected == _measured) return;
    setState(() {
      // Only a move to another child slides; a resize follows at once.
      _slide =
          _rect != null && _measured != null && _measured != widget.selected;
      _measured = widget.selected;
      _rect = rect;
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      _scheduleMeasure();
      final rect = _rect;
      return Stack(
        fit: StackFit.passthrough,
        children: [
          if (rect != null)
            AnimatedPositioned.fromRect(
              rect: rect,
              duration: _slide ? motionDuration(context, 300) : Duration.zero,
              curve: MotionCurves.selection,
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: widget.selected == null ? 0 : 1,
                  duration: motionOpacityDuration(context, 140),
                  curve: Curves.easeOut,
                  child: widget.highlight,
                ),
              ),
            ),
          widget.builder(context, _keyOf),
        ],
      );
    },
  );
}

/// Fades [child] back in whenever the width it gets crosses one of [widths],
/// where its layout changes all at once. What is inside keeps its state.
class MotionReflow extends StatelessWidget {
  const MotionReflow({super.key, required this.widths, required this.child});
  final List<double> widths;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _ReflowFade(
      layout: widths.where((w) => constraints.maxWidth >= w).length,
      child: child,
    ),
  );
}

class _ReflowFade extends StatefulWidget {
  const _ReflowFade({required this.layout, required this.child});

  /// How many of the widths fit.
  final int layout;
  final Widget child;

  @override
  State<_ReflowFade> createState() => _ReflowFadeState();
}

class _ReflowFadeState extends State<_ReflowFade>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, value: 1);
  late final Animation<double> _opacity = _controller
      .drive(CurveTween(curve: MotionCurves.fade))
      .drive(Tween<double>(begin: .4, end: 1));

  @override
  void didUpdateWidget(_ReflowFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.layout == oldWidget.layout) return;
    _controller
      ..duration = motionOpacityDuration(context, 220)
      ..forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: _opacity, child: widget.child);
}

/// Shakes [child] side to side once whenever [trigger] changes to a new
/// value other than null, as a field does when what was typed is refused:
/// 4 pixels each way, dying out over 260 ms without a bounce. A count of
/// refusals shakes on every one; an error's text, whenever it changes. Still
/// under reduced motion.
class MotionShake extends StatefulWidget {
  const MotionShake({super.key, required this.trigger, required this.child});
  final Object? trigger;
  final Widget child;

  @override
  State<MotionShake> createState() => _MotionShakeState();
}

class _MotionShakeState extends State<MotionShake>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );

  @override
  void didUpdateWidget(MotionShake oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.trigger == oldWidget.trigger || widget.trigger == null) return;
    if (!motionReduced(context)) _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    child: widget.child,
    builder: (context, child) {
      final t = _controller.value;
      return Transform.translate(
        offset: Offset(4 * (1 - t) * math.sin(4 * math.pi * t), 0),
        child: child,
      );
    },
  );
}

/// An expand arrow that turns over while [open].
class ExpandChevron extends StatelessWidget {
  const ExpandChevron({super.key, required this.open, this.size, this.color});
  final bool open;
  final double? size;
  final Color? color;

  @override
  Widget build(BuildContext context) => AnimatedRotation(
    turns: open ? .5 : 0,
    duration: motionDuration(context, open ? 240 : 180),
    curve: MotionCurves.standard,
    child: Icon(Icons.expand_more_rounded, size: size, color: color),
  );
}

/// How an icon answers the pointer arriving: [turn] advances a six-tooth cog
/// by one tooth, [back] and [forward] nudge toward where the button leads,
/// [swell] grows briefly outward. Each ends where it began.
enum IconGesture { turn, back, forward, swell }

/// Plays the [GestureIcon] inside [child] each time the pointer enters it, so
/// the whole button, not just its glyph, starts the motion.
class IconHover extends StatefulWidget {
  const IconHover({super.key, required this.child});
  final Widget child;

  /// Runs from 0 to 1 once per entry.
  static Animation<double> of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_IconHoverScope>()!.animation;

  @override
  State<IconHover> createState() => _IconHoverState();
}

class _IconHoverState extends State<IconHover>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    opaque: false,
    onEnter: (_) {
      final duration = motionDuration(context, 420);
      // A pass over the button mid-motion lets the motion finish.
      if (duration == Duration.zero || _controller.isAnimating) return;
      _controller.duration = duration;
      _controller.forward(from: 0);
    },
    child: _IconHoverScope(animation: _controller, child: widget.child),
  );
}

class _IconHoverScope extends InheritedWidget {
  const _IconHoverScope({required this.animation, required super.child});
  final Animation<double> animation;

  @override
  bool updateShouldNotify(_IconHoverScope old) => false;
}

/// An icon that moves by [gesture] when its [IconHover] is entered.
class GestureIcon extends StatelessWidget {
  const GestureIcon(this.gesture, {super.key, required this.child});
  final IconGesture gesture;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: IconHover.of(context),
    child: child,
    builder: (context, child) {
      final t = IconHover.of(context).value;
      // Out and back for the nudges and the swell.
      final bump = math.sin(math.pi * Curves.easeOutCubic.transform(t));
      return switch (gesture) {
        IconGesture.turn => Transform.rotate(
          angle: MotionCurves.turn.transform(t) * math.pi / 3,
          child: child,
        ),
        IconGesture.back => Transform.translate(
          offset: Offset(-2.5 * bump, 0),
          child: child,
        ),
        IconGesture.forward => Transform.translate(
          offset: Offset(2.5 * bump, 0),
          child: child,
        ),
        IconGesture.swell => Transform.scale(
          scale: 1 + .12 * bump,
          child: child,
        ),
      };
    },
  );
}

/// An [Image.frameBuilder] body: the picture fades in over [placeholder]
/// once decoded, and shows at once when it was already in memory. Until then
/// the placeholder keeps the pointer, so its tooltip and tap handling apply.
class ImageFadeIn extends StatelessWidget {
  const ImageFadeIn({
    super.key,
    required this.frame,
    required this.synchronous,
    required this.placeholder,
    required this.child,
  });
  final int? frame;
  final bool synchronous;
  final Widget placeholder;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (synchronous) return child;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        ExcludeSemantics(excluding: frame != null, child: placeholder),
        IgnorePointer(
          ignoring: frame == null,
          child: AnimatedOpacity(
            opacity: frame == null ? 0 : 1,
            duration: motionOpacityDuration(context, 240),
            curve: MotionCurves.fade,
            child: child,
          ),
        ),
      ],
    );
  }
}
