import 'package:material_ui/material_ui.dart';

import 'scroll_edge_fade.dart';
import 'theme.dart';

/// The outline of something floating over the page: [edge] all round, so it
/// shows on a surface of its own colour, and [light] fading from its top.
class FloatingBorder extends OutlinedBorder {
  const FloatingBorder({
    this.borderRadius = panelBorderRadius,
    this.edge = Colors.transparent,
    this.light = Colors.transparent,
    super.side,
  });
  final BorderRadius borderRadius;
  final Color edge;
  final Color light;

  RRect _shape(Rect rect) => borderRadius.toRRect(rect);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(_shape(rect).deflate(side.strokeInset));

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(_shape(rect));

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    paintEdge(canvas, rect, borderRadius, hairline: edge, light: light);
    if (side.style != BorderStyle.none && side.width > 0) {
      canvas.drawRRect(
        _shape(rect).deflate(side.strokeInset + side.width / 2),
        side.toPaint(),
      );
    }
  }

  @override
  FloatingBorder copyWith({BorderSide? side}) => FloatingBorder(
    borderRadius: borderRadius,
    edge: edge,
    light: light,
    side: side ?? this.side,
  );

  @override
  ShapeBorder scale(double t) => FloatingBorder(
    borderRadius: borderRadius * t,
    edge: edge,
    light: light,
    side: side.scale(t),
  );

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) =>
      a is FloatingBorder ? _lerp(a, this, t) : super.lerpFrom(a, t);

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) =>
      b is FloatingBorder ? _lerp(this, b, t) : super.lerpTo(b, t);

  static FloatingBorder _lerp(FloatingBorder a, FloatingBorder b, double t) =>
      FloatingBorder(
        borderRadius: BorderRadius.lerp(a.borderRadius, b.borderRadius, t)!,
        edge: Color.lerp(a.edge, b.edge, t)!,
        light: Color.lerp(a.light, b.light, t)!,
        side: BorderSide.lerp(a.side, b.side, t),
      );

  @override
  bool operator ==(Object other) =>
      other is FloatingBorder &&
      other.borderRadius == borderRadius &&
      other.edge == edge &&
      other.light == light &&
      other.side == side;

  @override
  int get hashCode => Object.hash(borderRadius, edge, light, side);
}

final _lightFloatingShadows = <BoxShadow>[
  BoxShadow(
    color: shadowTint.withValues(alpha: .08),
    blurRadius: 3,
    offset: const Offset(0, 1),
  ),
  BoxShadow(
    color: shadowTint.withValues(alpha: .12),
    blurRadius: 14,
    offset: const Offset(0, 4),
  ),
];

final _darkFloatingShadows = <BoxShadow>[
  BoxShadow(
    color: Colors.black.withValues(alpha: .3),
    blurRadius: 3,
    offset: const Offset(0, 1),
  ),
  BoxShadow(
    color: Colors.black.withValues(alpha: .36),
    blurRadius: 14,
    offset: const Offset(0, 4),
  ),
];

List<BoxShadow> floatingShadows(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? _darkFloatingShadows
    : _lightFloatingShadows;

/// The surface of what floats over the page without a route to draw it, such
/// as menus, notice cards and drawers. [child] is clipped and can show ink.
class FloatingSurface extends StatelessWidget {
  const FloatingSurface({
    super.key,
    required this.child,
    this.borderRadius = panelBorderRadius,
    this.color,
  });
  final Widget child;
  final BorderRadius borderRadius;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final surfaces = surfacesOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: floatingShadows(context),
      ),
      child: Material(
        color: color ?? surfaces.floating,
        surfaceTintColor: Colors.transparent,
        shape: FloatingBorder(
          borderRadius: borderRadius,
          edge: surfaces.edge,
          light: surfaces.edgeLight,
        ),
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    );
  }
}

/// What scrolls inside a [FloatingSurface]: its edges fade where more lies
/// beyond, and the scrollbar is narrow enough to cover no rows.
class FloatingScroll extends StatelessWidget {
  const FloatingScroll({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ScrollbarTheme(
    data: ScrollbarTheme.of(context).copyWith(
      thickness: const WidgetStatePropertyAll(Gap.xs),
      crossAxisMargin: 0,
    ),
    child: ScrollEdgeFade(color: surfacesOf(context).floating, child: child),
  );
}
