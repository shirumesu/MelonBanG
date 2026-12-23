import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'floating_surface.dart';
import 'motion.dart';
import 'theme.dart';

/// Opens a menu where a secondary click landed, [position] in global
/// coordinates, and gives the chosen value, or null when dismissed. [theme]
/// draws it in another theme, such as the overlay's over the video.
Future<T?> showContextMenu<T>(
  BuildContext context, {
  required Offset position,
  required List<PopupMenuEntry<T>> items,
  ThemeData? theme,
  BorderRadius borderRadius = panelBorderRadius,
}) {
  final navigator = Navigator.of(context);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  return navigator.push<T>(
    _ContextMenuRoute<T>(
      position: position,
      items: items,
      themes: themes,
      theme: theme,
      reduced: motionReduced(context),
      borderRadius: borderRadius,
      padding:
          PopupMenuTheme.of(context).menuPadding ??
          const EdgeInsets.all(Gap.xs),
    ),
  );
}

class _ContextMenuRoute<T> extends PopupRoute<T> {
  _ContextMenuRoute({
    required this.position,
    required this.items,
    required this.themes,
    required this.theme,
    required this.reduced,
    required this.borderRadius,
    required this.padding,
  });
  final Offset position;
  final List<PopupMenuEntry<T>> items;
  final CapturedThemes themes;
  final ThemeData? theme;
  final bool reduced;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry padding;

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
  BorderRadius get _itemCorner =>
      insetRadius(borderRadius, padding.resolve(TextDirection.ltr).left);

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
    Widget panel = FloatingSurface(
      borderRadius: borderRadius,
      child: IntrinsicWidth(
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 120, maxWidth: 280),
          child: FloatingScroll(
            child: SingleChildScrollView(
              padding: padding,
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
      ),
    );
    if (theme case final theme?) panel = Theme(data: theme, child: panel);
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

/// Sets groups of a context menu's entries apart.
const contextMenuDivider = PopupMenuDivider(height: Gap.sm + Stroke.hairline);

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
  height: ControlHeight.regular,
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
          child: checked
              ? const Icon(Icons.check_rounded, size: IconSize.small)
              : null,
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
