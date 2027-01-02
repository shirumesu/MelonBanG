import 'dart:math' as math;
import 'dart:ui' show ClipOp;

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// [borderSide] as a ring just inside the edge and [halo] as a soft band just
/// outside; both animate between the field's states.
class FieldBorder extends InputBorder {
  const FieldBorder({
    super.borderSide = BorderSide.none,
    this.borderRadius = controlBorderRadius,
    this.halo = Colors.transparent,
  });
  final BorderRadius borderRadius;
  final Color halo;

  static const _haloWidth = 3.0;

  /// Room on either side of a floating label, which breaks the outline.
  static const _gapPadding = 4.0;

  @override
  bool get isOutline => true;

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.all(borderSide.width);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(borderRadius.toRRect(rect).deflate(borderSide.width));

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(borderRadius.toRRect(rect));

  @override
  void paint(
    Canvas canvas,
    Rect rect, {
    double? gapStart,
    double gapExtent = 0,
    double gapPercentage = 0,
    TextDirection? textDirection,
  }) {
    final shape = borderRadius.toRRect(rect);
    final ring =
        borderSide.style != BorderStyle.none &&
        borderSide.width > 0 &&
        borderSide.color.a > 0;
    if (!ring && halo.a == 0) return;
    canvas.save();
    if (gapStart != null && gapExtent > 0 && gapPercentage > 0) {
      final extent = (gapExtent + 2 * _gapPadding) * gapPercentage;
      final start = textDirection == TextDirection.rtl
          ? rect.right - gapStart - gapExtent - _gapPadding
          : rect.left + gapStart - _gapPadding;
      canvas.clipRect(
        Rect.fromLTWH(
          start,
          rect.top - _haloWidth,
          extent,
          math.max(borderSide.width, 1) + _haloWidth,
        ),
        clipOp: ClipOp.difference,
      );
    }
    if (halo.a > 0) {
      canvas.drawRRect(
        shape.inflate(_haloWidth / 2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = _haloWidth
          ..color = halo,
      );
    }
    if (ring) {
      canvas.drawRRect(
        shape.deflate(borderSide.width / 2),
        borderSide.toPaint(),
      );
    }
    canvas.restore();
  }

  @override
  FieldBorder copyWith({BorderSide? borderSide}) => FieldBorder(
    borderSide: borderSide ?? this.borderSide,
    borderRadius: borderRadius,
    halo: halo,
  );

  @override
  ShapeBorder scale(double t) => FieldBorder(
    borderSide: borderSide.scale(t),
    borderRadius: borderRadius * t,
    halo: halo,
  );

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) =>
      a is FieldBorder ? _lerp(a, this, t) : super.lerpFrom(a, t);

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) =>
      b is FieldBorder ? _lerp(this, b, t) : super.lerpTo(b, t);

  static FieldBorder _lerp(FieldBorder a, FieldBorder b, double t) =>
      FieldBorder(
        borderSide: BorderSide.lerp(a.borderSide, b.borderSide, t),
        borderRadius: BorderRadius.lerp(a.borderRadius, b.borderRadius, t)!,
        halo: Color.lerp(a.halo, b.halo, t)!,
      );

  @override
  bool operator ==(Object other) =>
      other is FieldBorder &&
      other.borderSide == borderSide &&
      other.borderRadius == borderRadius &&
      other.halo == halo;

  @override
  int get hashCode => Object.hash(borderSide, borderRadius, halo);
}
