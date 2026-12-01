import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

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
      ..duration = Duration(milliseconds: reduced ? 100 : 140)
      ..reverseDuration = const Duration(milliseconds: 100);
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
  );

  Widget _buildTip(BuildContext context, OverlayChildLayoutInfo info) {
    final anchor = MatrixUtils.transformRect(
      info.childPaintTransform,
      Offset.zero & info.childSize,
    );
    final rightFits = anchor.right + 6 + 320 <= info.overlaySize.width - 8;
    final direction = rightFits ? MotionDirection.right : MotionDirection.left;
    final alignment = rightFits ? Alignment.centerLeft : Alignment.centerRight;
    final theme = TooltipTheme.of(context);
    return CustomSingleChildLayout(
      delegate: _BesideAnchor(anchor),
      child: IgnorePointer(
        child: DirectionalEntrance(
          animation: _anim,
          direction: direction,
          alignment: alignment,
          spec: DirectionalSpec.tooltip,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 320),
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

/// Right of the mark and vertically centred on it; left when the window
/// is too narrow.
class _BesideAnchor extends SingleChildLayoutDelegate {
  _BesideAnchor(this.anchor);
  final Rect anchor;
  static const _gap = 6.0;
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
    final right = anchor.right + _gap;
    final x = right + childSize.width <= size.width - _margin
        ? right
        : math.max(_margin, anchor.left - _gap - childSize.width);
    final y = (anchor.center.dy - childSize.height / 2)
        .clamp(
          _margin,
          math.max(_margin, size.height - childSize.height - _margin),
        )
        .toDouble();
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(_BesideAnchor old) => old.anchor != anchor;
}
