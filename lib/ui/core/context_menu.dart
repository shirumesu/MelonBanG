import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'motion.dart';
import 'selection_controls.dart';
import 'theme.dart';

/// Opens a menu where a secondary click landed, [position] in global
/// coordinates, and gives the chosen value, or null when dismissed.
Future<T?> showContextMenu<T>(
  BuildContext context, {
  required Offset position,
  required List<PopupMenuEntry<T>> items,
  Color? color,
  ShapeBorder? shape,
}) {
  final navigator = Navigator.of(context);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  final popupTheme = PopupMenuTheme.of(context);
  return navigator.push<T>(
    _ContextMenuRoute<T>(
      position: position,
      items: items,
      themes: themes,
      reduced: motionReduced(context),
      style: _ContextMenuStyle(
        color: color ?? menuSurface(context),
        shadowColor: popupTheme.shadowColor ?? Theme.of(context).shadowColor,
        elevation: popupTheme.elevation ?? 4,
        shape:
            shape ??
            popupTheme.shape ??
            const RoundedRectangleBorder(borderRadius: panelBorderRadius),
        padding: popupTheme.menuPadding ?? const EdgeInsets.all(Gap.xs),
      ),
    ),
  );
}

class _ContextMenuStyle {
  const _ContextMenuStyle({
    required this.color,
    required this.shadowColor,
    required this.elevation,
    required this.shape,
    required this.padding,
  });
  final Color color;
  final Color shadowColor;
  final double elevation;
  final ShapeBorder shape;
  final EdgeInsetsGeometry padding;
}

class _ContextMenuRoute<T> extends PopupRoute<T> {
  _ContextMenuRoute({
    required this.position,
    required this.items,
    required this.themes,
    required this.reduced,
    required this.style,
  });
  final Offset position;
  final List<PopupMenuEntry<T>> items;
  final CapturedThemes themes;
  final bool reduced;
  final _ContextMenuStyle style;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => null;

  @override
  Duration get transitionDuration =>
      Duration(milliseconds: reduced ? 100 : 230);

  @override
  Duration get reverseTransitionDuration =>
      Duration(milliseconds: reduced ? 100 : 120);

  /// The panel's corner less its inset, so both share a centre.
  BorderRadius get _itemCorner {
    final inset = style.padding.resolve(TextDirection.ltr).left;
    return switch (style.shape) {
      RoundedRectangleBorder(:final BorderRadius borderRadius) => insetRadius(
        borderRadius,
        inset,
      ),
      _ => insetRadius(panelBorderRadius, inset),
    };
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final size = MediaQuery.sizeOf(context);
    final up = position.dy > size.height * 0.65;
    final left = position.dx > size.width * 0.65;
    final alignment = Alignment(left ? 1 : -1, up ? 1 : -1);
    final direction = up ? MotionDirection.up : MotionDirection.down;
    final panel = Material(
      color: style.color,
      shadowColor: style.shadowColor,
      surfaceTintColor: Colors.transparent,
      elevation: style.elevation,
      shape: style.shape,
      clipBehavior: Clip.antiAlias,
      child: IntrinsicWidth(
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 120, maxWidth: 280),
          child: SingleChildScrollView(
            padding: style.padding,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Each its own Material, so an item's highlight takes the
                // corner inset in the panel's, as menu items do elsewhere:
                // ink paints on the nearest Material, clipped to its shape.
                for (final item in items)
                  Material(
                    type: MaterialType.transparency,
                    borderRadius: _itemCorner,
                    clipBehavior: Clip.antiAlias,
                    child: item,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    return themes.wrap(
      CustomSingleChildLayout(
        delegate: _ContextMenuLayout(position, up: up, left: left),
        child: DirectionalEntrance(
          animation: animation,
          direction: direction,
          alignment: alignment,
          child: panel,
        ),
      ),
    );
  }
}

/// Opens toward the side the entrance grows to ([up], [left]), turning to
/// the other only where the menu would not fit.
class _ContextMenuLayout extends SingleChildLayoutDelegate {
  _ContextMenuLayout(this.position, {required this.up, required this.left});
  final Offset position;
  final bool up;
  final bool left;
  static const _margin = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(
        Size(
          math.max(0, constraints.maxWidth - 2 * _margin),
          math.max(0, constraints.maxHeight - 2 * _margin),
        ),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    double side(double at, double extent, double room, bool before) {
      final ahead = at, behind = at - extent;
      final fitsAhead = ahead + extent <= room - _margin;
      final fitsBehind = behind >= _margin;
      final start = before
          ? (fitsBehind || !fitsAhead ? behind : ahead)
          : (fitsAhead || !fitsBehind ? ahead : behind);
      return start.clamp(_margin, math.max(_margin, room - extent - _margin));
    }

    return Offset(
      side(position.dx, childSize.width, size.width, left),
      side(position.dy, childSize.height, size.height, up),
    );
  }

  @override
  bool shouldRelayout(_ContextMenuLayout old) =>
      old.position != position || old.up != up || old.left != left;
}

/// An entry of a context menu. With [checked] set, every entry of the menu
/// should set it, so the labels line up after the room kept for the mark.
/// [destructive] ones, such as deleting, read in the failure colour.
PopupMenuItem<T> contextMenuItem<T>(
  T value,
  String label, {
  bool enabled = true,
  bool? checked,
  bool destructive = false,
}) => PopupMenuItem<T>(
  value: value,
  enabled: enabled,
  height: 36,
  child: _ContextMenuLabel(
    label,
    checked: checked,
    destructive: destructive && enabled,
  ),
);

class _ContextMenuLabel extends StatelessWidget {
  const _ContextMenuLabel(
    this.label, {
    required this.checked,
    required this.destructive,
  });
  final String label;
  final bool? checked;
  final bool destructive;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      if (checked case final checked?) ...[
        SizedBox(
          width: 20,
          child: checked ? const Icon(Icons.check_rounded, size: 16) : null,
        ),
        const SizedBox(width: Gap.xs),
      ],
      Text(
        label,
        style: TextStyle(
          fontSize: FontSize.body,
          color: destructive ? Theme.of(context).colorScheme.error : null,
        ),
      ),
    ],
  );
}
