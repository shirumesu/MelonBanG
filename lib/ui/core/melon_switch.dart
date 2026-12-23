import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'focus_ring.dart';
import 'motion.dart';
import 'press.dart';
import 'skin.dart';
import 'theme.dart';

/// An on/off switch sized for the desktop: a 40×22 track sunk into its
/// panel, with a knob that glides across on a spring, stretches toward
/// where it will go while pressed, and follows a drag; the knob ends up on
/// the side it was let go nearer. Its colours are the theme's
/// [SwitchThemeData], so over the video it takes the overlay's.
class MelonSwitch extends StatefulWidget {
  const MelonSwitch({super.key, required this.value, required this.onChanged});
  final bool value;

  /// Null holds it, such as while the system decides.
  final ValueChanged<bool>? onChanged;

  static const _width = 40.0;
  static const _height = 22.0;
  static const _inset = 2.0;
  static const double _knob = _height - 2 * _inset;
  static const double _travel = _width - 2 * _inset - _knob;

  /// Room round the track for the focus ring.
  static const _ringGap = 2.0;

  static const _glide = Duration(milliseconds: 300);

  @override
  State<MelonSwitch> createState() => _MelonSwitchState();
}

class _MelonSwitchState extends State<MelonSwitch>
    with TickerProviderStateMixin {
  late final AnimationController _position = AnimationController(
    vsync: this,
    value: widget.value ? 1 : 0,
  );
  late final PressMotion _press = PressMotion(this);
  bool _hovered = false;
  bool _focused = false;
  bool _dragging = false;

  bool get _enabled => widget.onChanged != null;

  @override
  void didUpdateWidget(MelonSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value && !_dragging) _settle(widget.value);
  }

  @override
  void dispose() {
    _position.dispose();
    _press.dispose();
    super.dispose();
  }

  void _settle(bool on) {
    final target = on ? 1.0 : 0.0;
    if (motionReduced(context)) {
      _position.value = target;
      return;
    }
    _position.animateTo(
      target,
      duration: MelonSwitch._glide,
      curve: MotionCurves.selection,
    );
  }

  void _toggle() {
    if (_enabled) widget.onChanged!(!widget.value);
  }

  void _hold() {
    if (_enabled) _press.press(context);
  }

  void _dragStart(DragStartDetails _) {
    if (!_enabled) return;
    _dragging = true;
    _position.stop();
    _hold();
  }

  void _dragUpdate(DragUpdateDetails details) {
    if (!_dragging) return;
    final step = details.primaryDelta! / MelonSwitch._travel;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    _position.value = (_position.value + (rtl ? -step : step)).clamp(0, 1);
  }

  Future<void> _dragEnd() async {
    if (!_dragging) return;
    _dragging = false;
    _press.release();
    final on = _enabled ? _position.value >= .5 : widget.value;
    _settle(on);
    if (on == widget.value) return;
    widget.onChanged!(on);
    // The knob crossed before the change was made; one that failed brings
    // it back.
    await Future<void>.delayed(MelonSwitch._glide);
    if (mounted && !_dragging && widget.value != on) _settle(widget.value);
  }

  Color _resolve(WidgetStateProperty<Color?>? property, bool on) =>
      property!.resolve({
        if (on) WidgetState.selected,
        if (!_enabled) WidgetState.disabled,
      })!;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final switches = SwitchTheme.of(context);
    final track = CustomPaint(
      size: const Size(MelonSwitch._width, MelonSwitch._height),
      painter: _SwitchPainter(
        position: _position,
        stretch: _press.animation,
        trackOff: _resolve(switches.trackColor, false),
        trackOn: _resolve(switches.trackColor, true),
        knobOff: _resolve(switches.thumbColor, false),
        knobOn: _resolve(switches.thumbColor, true),
        hover: _hovered && _enabled ? theme.hoverColor : Colors.transparent,
        rtl: Directionality.of(context) == TextDirection.rtl,
        face: SkinScope.lookOf(context)?.knob,
      ),
    );
    return Semantics(
      toggled: widget.value,
      enabled: _enabled,
      child: FocusableActionDetector(
        enabled: _enabled,
        mouseCursor: _enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onShowFocusHighlight: (value) => setState(() => _focused = value),
        onShowHoverHighlight: (value) => setState(() => _hovered = value),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) => _toggle(),
          ),
          ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
            onInvoke: (_) => _toggle(),
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => _hold(),
          onTapUp: (_) => _press.release(),
          onTapCancel: _press.release,
          onTap: _toggle,
          onHorizontalDragStart: _dragStart,
          onHorizontalDragUpdate: _dragUpdate,
          onHorizontalDragEnd: (_) => unawaited(_dragEnd()),
          onHorizontalDragCancel: () => unawaited(_dragEnd()),
          child: Opacity(
            opacity: _enabled ? 1 : Dim.disabled,
            child: FocusRing(
              focused: _focused,
              borderRadius: pillBorderRadius,
              child: Padding(
                padding: const EdgeInsets.all(MelonSwitch._ringGap),
                child: track,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SwitchPainter extends CustomPainter {
  _SwitchPainter({
    required this.position,
    required this.stretch,
    required this.trackOff,
    required this.trackOn,
    required this.knobOff,
    required this.knobOn,
    required this.hover,
    required this.rtl,
    required this.face,
  }) : super(repaint: Listenable.merge([position, stretch]));
  final Animation<double> position;
  final Animation<double> stretch;
  final Color trackOff;
  final Color trackOn;
  final Color knobOff;
  final Color knobOn;
  final Color hover;
  final bool rtl;

  /// What a skin draws on the knob.
  final KnobFace? face;

  static final _fill = Paint();
  static final _contact = Paint()
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1);
  static final _ambient = Paint()
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2);

  @override
  void paint(Canvas canvas, Size size) {
    final on = position.value;
    final track = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(size.height / 2),
    );
    canvas.drawRRect(
      track,
      _fill
        ..color = Color.alphaBlend(hover, Color.lerp(trackOff, trackOn, on)!),
    );

    const inset = MelonSwitch._inset;
    const knob = MelonSwitch._knob;
    // Wider while held, toward the far side; a touch narrower as it springs
    // back.
    final width = knob + 4 * stretch.value;
    final along = rtl ? 1 - on : on;
    final left = inset + along * (size.width - 2 * inset - width);
    final shape = RRect.fromLTRBR(
      left,
      inset,
      left + width,
      inset + knob,
      const Radius.circular(knob / 2),
    );
    final color = Color.lerp(knobOff, knobOn, on)!;
    canvas
      ..drawRRect(
        shape.shift(const Offset(0, .5)),
        _contact..color = Colors.black.withValues(alpha: .22),
      )
      ..drawRRect(
        shape.shift(const Offset(0, 1.5)),
        _ambient..color = Colors.black.withValues(alpha: .12),
      )
      ..drawRRect(shape, _fill..color = color);
    // A ball rolling that far turns about a third of the way round.
    face?.call(canvas, shape, color, along / 3);
  }

  @override
  bool shouldRepaint(_SwitchPainter old) =>
      old.position != position ||
      old.stretch != stretch ||
      old.trackOff != trackOff ||
      old.trackOn != trackOn ||
      old.knobOff != knobOff ||
      old.knobOn != knobOn ||
      old.hover != hover ||
      old.rtl != rtl ||
      old.face != face;
}
