import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'motion.dart';
import 'theme.dart';

/// A ? mark whose tooltip also opens on click, for how-to notes beside a
/// title. The note shows to its right, so it never covers the subtitle under
/// the title; write it as short lines. [size] is the mark's, in a button
/// 10 wider.
class HelpHint extends StatefulWidget {
  const HelpHint({super.key, required this.message, this.size = 14});
  final String message;
  final double size;

  @override
  State<HelpHint> createState() => _HelpHintState();
}

class _HelpHintState extends State<HelpHint>
    with SingleTickerProviderStateMixin {
  final _portal = OverlayPortalController();
  late final _anim = AnimationController(vsync: this);
  Timer? _timer;
  bool _open = false;
  bool _pinned = false;

  @override
  void dispose() {
    _timer?.cancel();
    _anim.dispose();
    super.dispose();
  }

  void _show({bool pinned = false}) {
    _timer?.cancel();
    _pinned = _pinned || pinned;
    if (_open) return;
    _open = true;
    final reduced = motionReduced(context);
    _anim
      ..duration = Duration(milliseconds: reduced ? 100 : 130)
      ..reverseDuration = const Duration(milliseconds: 90);
    _portal.show();
    _anim.forward();
  }

  void _hide() {
    _timer?.cancel();
    _pinned = false;
    if (!_open) return;
    _open = false;
    unawaited(
      _anim.reverse().whenComplete(() {
        if (mounted && !_open) _portal.hide();
      }),
    );
  }

  void _scheduleShow() {
    _timer?.cancel();
    if (_open) return;
    _timer = Timer(const Duration(milliseconds: 350), _show);
  }

  void _scheduleHide() {
    _timer?.cancel();
    if (_pinned || !_open) return;
    _timer = Timer(const Duration(milliseconds: 120), _hide);
  }

  @override
  Widget build(BuildContext context) => TapRegion(
    groupId: this,
    onTapOutside: (_) => _hide(),
    child: OverlayPortal.overlayChildLayoutBuilder(
      controller: _portal,
      overlayChildBuilder: _buildTip,
      child: MouseRegion(
        onEnter: (_) => _scheduleShow(),
        onExit: (_) => _scheduleHide(),
        // The note drawn in the overlay is hidden from screen readers; they
        // read it here, as they did a tooltip's.
        child: Semantics(
          tooltip: widget.message,
          child: IconButton(
            onPressed: () => _open && _pinned ? _hide() : _show(pinned: true),
            icon: const Icon(Icons.help_outline_rounded),
            iconSize: widget.size,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            padding: EdgeInsets.zero,
            constraints: BoxConstraints.tightFor(
              width: widget.size + 10,
              height: widget.size + 10,
            ),
            visualDensity: VisualDensity.compact,
          ),
        ),
      ),
    ),
  );

  static const _maxWidth = 320.0;

  Widget _buildTip(BuildContext context, OverlayChildLayoutInfo info) {
    final anchor = MatrixUtils.transformRect(
      info.childPaintTransform,
      Offset.zero & info.childSize,
    );
    // The side is settled on the widest note, so the entrance and the
    // placement agree whatever the note's size.
    final right =
        anchor.right + _BesideAnchor.gap + _maxWidth <=
        info.overlaySize.width - _BesideAnchor.margin;
    final theme = TooltipTheme.of(context);
    return CustomSingleChildLayout(
      delegate: _BesideAnchor(anchor, right: right),
      child: IgnorePointer(
        child: DirectionalEntrance(
          animation: _anim,
          direction: right ? MotionDirection.right : MotionDirection.left,
          alignment: right ? Alignment.centerLeft : Alignment.centerRight,
          spec: DirectionalSpec.tooltip,
          child: Container(
            constraints: const BoxConstraints(maxWidth: _maxWidth),
            padding: const EdgeInsets.symmetric(
              horizontal: Gap.sm,
              vertical: Gap.xs,
            ),
            decoration: theme.decoration,
            child: Text(
              widget.message,
              textAlign: TextAlign.start,
              style: theme.textStyle,
            ),
          ),
        ),
      ),
    );
  }
}

/// Beside the mark on the [right] or left, vertically centred on it.
class _BesideAnchor extends SingleChildLayoutDelegate {
  _BesideAnchor(this.anchor, {required this.right});
  final Rect anchor;
  final bool right;
  static const gap = 6.0;
  static const margin = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(
        Size(
          math.max(0, constraints.maxWidth - 2 * margin),
          math.max(0, constraints.maxHeight - 2 * margin),
        ),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = right
        ? anchor.right + gap
        : math.max(margin, anchor.left - gap - childSize.width);
    final y = (anchor.center.dy - childSize.height / 2)
        .clamp(
          margin,
          math.max(margin, size.height - childSize.height - margin),
        )
        .toDouble();
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(_BesideAnchor old) =>
      old.anchor != anchor || old.right != right;
}
