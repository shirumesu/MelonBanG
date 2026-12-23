import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'motion.dart';

/// One line of text whose number rolls when it changes: the characters that
/// differ leave upwards while the new ones arrive from below, the other way
/// when the number falls. What stays the same stays put, and what follows
/// glides over as the width changes.
///
/// For counts that change now and then. A value that changes every second,
/// such as a speed, or under the pointer, as on a slider, is a plain [Text]:
/// rolling, it would never rest.
class RollingText extends StatefulWidget {
  const RollingText(this.text, {super.key, this.style});
  final String text;
  final TextStyle? style;

  @override
  State<RollingText> createState() => _RollingTextState();
}

class _RollingTextState extends State<RollingText>
    with SingleTickerProviderStateMixin {
  /// Made at the first change: most lines never see one.
  AnimationController? _controller;
  String _before = '';

  @override
  void didUpdateWidget(RollingText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text == widget.text) return;
    _before = oldWidget.text;
    // Words in place of others, such as a new status, are no count.
    final roll = _Change(_before, widget.text).counts;
    (_controller ??= AnimationController(vsync: this))
      ..duration = roll ? motionDuration(context, 280) : Duration.zero
      ..forward(from: 0);
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style
        .merge(widget.style)
        // Digits of one width, so those that stay do not shift.
        .copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    final line = Text(
      widget.text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
    final controller = _controller;
    if (controller == null) return line;
    return _Roll(
      animation: controller,
      before: _before,
      after: widget.text,
      style: style,
      scaler: MediaQuery.textScalerOf(context),
      child: line,
    );
  }
}

/// Paints its text child, or while [animation] runs the change to it.
class _Roll extends SingleChildRenderObjectWidget {
  const _Roll({
    required this.animation,
    required this.before,
    required this.after,
    required this.style,
    required this.scaler,
    required super.child,
  });
  final Animation<double> animation;
  final String before;
  final String after;
  final TextStyle style;
  final TextScaler scaler;

  @override
  _RenderRoll createRenderObject(BuildContext context) => _RenderRoll(this);

  @override
  void updateRenderObject(BuildContext context, _RenderRoll renderObject) =>
      renderObject.roll = this;
}

class _RenderRoll extends RenderProxyBox {
  _RenderRoll(this._roll);

  _Roll get roll => _roll;
  _Roll _roll;
  set roll(_Roll value) {
    if (_roll == value) return;
    final old = _roll;
    _roll = value;
    if (old.before == value.before &&
        old.after == value.after &&
        old.style == value.style &&
        old.scaler == value.scaler) {
      return;
    }
    _disposeParts();
    markNeedsLayout();
  }

  /// The pieces of the change, made while it plays.
  _RollParts? _parts;

  double get _t => _roll.animation.value;
  bool get _rolling => !_roll.animation.isCompleted;

  void _disposeParts() {
    _parts?.dispose();
    _parts = null;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _roll.animation.addListener(_tick);
  }

  @override
  void detach() {
    _roll.animation.removeListener(_tick);
    super.detach();
  }

  @override
  void dispose() {
    _disposeParts();
    super.dispose();
  }

  void _tick() {
    if (!_rolling) _disposeParts();
    markNeedsLayout();
  }

  @override
  void performLayout() {
    super.performLayout();
    if (!_rolling) return;
    final parts = _parts ??= _RollParts(_roll);
    // Cut short with an ellipsis, the line changes at once.
    if (parts.after.width > size.width + .5) return;
    size = constraints.constrain(
      Size(
        lerpDouble(
          parts.before.width,
          size.width,
          MotionCurves.standard.transform(_t),
        )!,
        size.height,
      ),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final parts = _rolling ? _parts : null;
    if (parts == null || parts.after.width > child!.size.width + .5) {
      super.paint(context, offset);
      return;
    }
    parts.paint(
      context.canvas,
      offset,
      height: size.height,
      t: MotionCurves.standard.transform(_t),
      // The old number is gone before the new one is all there.
      leaving: 1 - MotionCurves.fade.transform((_t / .45).clamp(0, 1)),
      arriving: MotionCurves.fade.transform((_t / .7).clamp(0, 1)),
    );
  }
}

/// Where one line differs from another: what they share at the start and the
/// end, by length.
class _Change {
  _Change(this.before, this.after) {
    final shorter = math.min(before.length, after.length);
    while (head < shorter && before[head] == after[head]) {
      head++;
    }
    while (tail < shorter - head &&
        before[before.length - 1 - tail] == after[after.length - 1 - tail]) {
      tail++;
    }
  }
  final String before;
  final String after;
  int head = 0;
  int tail = 0;

  String get old => before.substring(head, before.length - tail);
  String get fresh => after.substring(head, after.length - tail);

  static final _digit = RegExp(r'\d');
  static final _number = RegExp(r'\d[\d,]*');

  bool get counts => _digit.hasMatch(old) || _digit.hasMatch(fresh);

  /// Whether the number grew; the first one that differs decides.
  bool get rising {
    List<double> numbers(String text) => [
      for (final match in _number.allMatches(text))
        double.parse(match[0]!.replaceAll(',', '')),
    ];
    final (old, fresh) = (numbers(before), numbers(after));
    for (var i = 0; i < math.min(old.length, fresh.length); i++) {
      if (old[i] != fresh[i]) return fresh[i] > old[i];
    }
    return true;
  }
}

/// The pieces of a [_Change], laid out to paint.
class _RollParts {
  factory _RollParts(_Roll roll) {
    final change = _Change(roll.before, roll.after);
    TextPainter line(String text) => TextPainter(
      text: TextSpan(text: text, style: roll.style),
      textDirection: TextDirection.ltr,
      textScaler: roll.scaler,
      maxLines: 1,
    )..layout();
    final _Change(:before, :after, :head, :tail) = change;
    return _RollParts._(
      rising: change.rising,
      before: line(before),
      after: line(after),
      head: line(after.substring(0, head)),
      old: line(change.old),
      fresh: line(change.fresh),
      tail: line(after.substring(after.length - tail)),
      headEnd: head,
      oldEnd: before.length - tail,
      freshEnd: after.length - tail,
    );
  }

  _RollParts._({
    required this.rising,
    required this.before,
    required this.after,
    required this.head,
    required this.old,
    required this.fresh,
    required this.tail,
    required int headEnd,
    required int oldEnd,
    required int freshEnd,
  }) : _middle = _at(after, headEnd),
       _oldTail = _at(before, oldEnd),
       _freshTail = _at(after, freshEnd);

  final bool rising;
  final TextPainter before;
  final TextPainter after;
  final TextPainter head;
  final TextPainter old;
  final TextPainter fresh;
  final TextPainter tail;

  /// Where the middle begins, and the tail before and after.
  final double _middle;
  final double _oldTail;
  final double _freshTail;

  static double _at(TextPainter line, int offset) =>
      line.getOffsetForCaret(TextPosition(offset: offset), Rect.zero).dx;

  void paint(
    Canvas canvas,
    Offset offset, {
    required double height,
    required double t,
    required double leaving,
    required double arriving,
  }) {
    final travel = height * .6 * (rising ? 1 : -1);
    head.paint(canvas, offset);
    _faded(canvas, old, offset + Offset(_middle, -travel * t), leaving);
    _faded(canvas, fresh, offset + Offset(_middle, travel * (1 - t)), arriving);
    tail.paint(
      canvas,
      offset + Offset(lerpDouble(_oldTail, _freshTail, t)!, 0),
    );
  }

  static void _faded(
    Canvas canvas,
    TextPainter part,
    Offset offset,
    double opacity,
  ) {
    if (opacity == 0) return;
    canvas.saveLayer(
      (offset & part.size).inflate(2),
      Paint()..color = Colors.black.withValues(alpha: opacity),
    );
    part.paint(canvas, offset);
    canvas.restore();
  }

  void dispose() {
    for (final painter in [before, after, head, old, fresh, tail]) {
      painter.dispose();
    }
  }
}
