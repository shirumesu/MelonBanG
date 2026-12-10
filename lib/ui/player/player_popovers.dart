import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../core/motion.dart';
import '../core/overlay_glass.dart';
import '../core/theme.dart';

/// A control whose popover rises above it while the pointer rests on either,
/// and closes shortly after leaving both. Clicking the control toggles it as
/// well, for the keyboard; a click elsewhere closes it.
class HoverPopover extends StatefulWidget {
  const HoverPopover({
    super.key,
    required this.onPopupChanged,
    required this.anchor,
    required this.popover,
    this.onPointerSignal,
    this.borderRadius = controlBorderRadius,
  });
  final ValueChanged<bool> onPopupChanged;
  final Widget Function(HoverPopoverState popover) anchor;
  final Widget Function(HoverPopoverState popover) popover;
  final void Function(PointerSignalEvent)? onPointerSignal;
  final BorderRadius borderRadius;

  @override
  State<HoverPopover> createState() => HoverPopoverState();
}

class HoverPopoverState extends State<HoverPopover>
    with SingleTickerProviderStateMixin {
  final _portal = OverlayPortalController();
  late final _fade = AnimationController(vsync: this);
  Timer? _timer;
  bool open = false;
  bool _overAnchor = false;
  bool _overPopover = false;
  bool _held = false;

  /// The popover up now; another control takes over from it at once rather
  /// than both showing while one fades.
  static HoverPopoverState? _shown;

  @override
  void dispose() {
    _timer?.cancel();
    if (_shown == this) _shown = null;
    _fade.dispose();
    // A popover still open would keep the controls from ever hiding.
    if (open) {
      final changed = widget.onPopupChanged;
      scheduleMicrotask(() => changed(false));
    }
    super.dispose();
  }

  void _show() {
    _timer?.cancel();
    if (open) return;
    if (_shown != this) _shown?.close();
    _shown = this;
    setState(() => open = true);
    _portal.show();
    final reduced = motionReduced(context);
    _fade
      ..duration = Duration(milliseconds: reduced ? 100 : 220)
      ..reverseDuration = Duration(milliseconds: reduced ? 100 : 120)
      ..forward();
    widget.onPopupChanged(true);
  }

  void close() {
    _timer?.cancel();
    // The popover's region disappears without an exit event.
    _overPopover = _held = false;
    if (_shown == this) _shown = null;
    if (!open) return;
    setState(() => open = false);
    widget.onPopupChanged(false);
    unawaited(
      _fade.reverse().whenComplete(() {
        if (mounted && !open) _portal.hide();
      }),
    );
  }

  void toggle() => open ? close() : _show();

  /// Keeps the popover open while a slider in it is dragged past its edge.
  void hold(bool value) {
    _held = value;
    _update();
  }

  /// Opens after a short rest so sweeping across the bar does not flash
  /// every popover on the way. With another already up the pointer is
  /// browsing them, so it switches almost at once, unless a slider there is
  /// held or the pointer, crossing this control on its way to that popover,
  /// reaches it first.
  void _update() {
    _timer?.cancel();
    final wanted = _overAnchor || _overPopover || _held;
    if (wanted == open) return;
    if (_shown case final other? when wanted && other != this) {
      if (other._held) return;
      _timer = Timer(const Duration(milliseconds: 90), () {
        final shown = _shown;
        if (shown == null || !(shown._overPopover || shown._held)) _show();
      });
      return;
    }
    _timer = Timer(
      Duration(milliseconds: wanted ? 150 : 180),
      () => wanted ? _show() : close(),
    );
  }

  @override
  Widget build(BuildContext context) => TapRegion(
    groupId: this,
    onTapOutside: (_) => close(),
    child: Listener(
      onPointerSignal: widget.onPointerSignal,
      child: OverlayPortal.overlayChildLayoutBuilder(
        controller: _portal,
        overlayChildBuilder: (context, info) => CustomSingleChildLayout(
          delegate: _AboveAnchor(
            MatrixUtils.transformRect(
              info.childPaintTransform,
              Offset.zero & info.childSize,
            ),
          ),
          child: _popover(),
        ),
        child: MouseRegion(
          onEnter: (_) {
            _overAnchor = true;
            _update();
          },
          onExit: (_) {
            _overAnchor = false;
            _update();
          },
          child: widget.anchor(this),
        ),
      ),
    ),
  );

  // Fading out, it no longer catches the pointer, which would reopen it.
  Widget _popover() => TapRegion(
    groupId: this,
    child: IgnorePointer(
      ignoring: !open,
      child: Listener(
        onPointerSignal: widget.onPointerSignal,
        child: MouseRegion(
          hitTestBehavior: HitTestBehavior.opaque,
          onEnter: (_) {
            _overPopover = true;
            _update();
          },
          onExit: (_) {
            _overPopover = false;
            _update();
          },
          child: Padding(
            // Bridges the gap to the control so the pointer never falls between.
            padding: const EdgeInsets.only(bottom: Gap.sm),
            child: AnimatedBuilder(
              animation: _fade,
              builder: (context, child) {
                final reduced = motionReduced(context);
                final frame = evaluateDirectional(
                  _fade,
                  direction: MotionDirection.up,
                  spec: DirectionalSpec.menu,
                  reduced: reduced,
                );
                final glass = OverlayGlass(
                  borderRadius: widget.borderRadius,
                  visibility: frame.opacity,
                  child: child!,
                );
                if (reduced) return glass;
                return Transform.translate(
                  offset: frame.offset,
                  child: Transform(
                    alignment: Alignment.bottomCenter,
                    transform: Matrix4.diagonal3Values(
                      frame.scaleX,
                      frame.scaleY,
                      1,
                    ),
                    child: glass,
                  ),
                );
              },
              child: Theme(data: overlayTheme, child: widget.popover(this)),
            ),
          ),
        ),
      ),
    ),
  );
}

/// A panel held open above its control by the page, such as the danmaku
/// settings; unlike [HoverPopover] it stays until closed, or until a tap
/// lands outside it, its control and whatever else shares [tapGroup].
class AnchoredPanel extends StatefulWidget {
  const AnchoredPanel({
    super.key,
    required this.open,
    required this.panel,
    required this.child,
    this.tapGroup,
    this.onTapOutside,
  });
  final bool open;
  final Widget Function(double visibility) panel;
  final Widget child;
  final Object? tapGroup;
  final VoidCallback? onTapOutside;

  @override
  State<AnchoredPanel> createState() => _AnchoredPanelState();
}

class _AnchoredPanelState extends State<AnchoredPanel>
    with SingleTickerProviderStateMixin {
  final _portal = OverlayPortalController();
  late final _fade = AnimationController(vsync: this);

  @override
  void initState() {
    super.initState();
    if (widget.open) {
      _fade.value = 1;
      _portal.show();
    }
  }

  @override
  void didUpdateWidget(AnchoredPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open == oldWidget.open) return;
    final reduced = motionReduced(context);
    _fade
      ..duration = Duration(milliseconds: reduced ? 100 : 240)
      ..reverseDuration = Duration(milliseconds: reduced ? 100 : 130);
    if (widget.open) {
      // The transport builds this inside a LayoutBuilder, and the overlay
      // cannot change during layout.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.open) return;
        _portal.show();
        _fade.forward();
      });
    } else {
      unawaited(
        _fade.reverse().whenComplete(() {
          if (mounted && !widget.open) _portal.hide();
        }),
      );
    }
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  Object get _group => widget.tapGroup ?? this;

  @override
  Widget build(BuildContext context) => TapRegion(
    groupId: _group,
    onTapOutside: widget.open && widget.onTapOutside != null
        ? (_) => widget.onTapOutside!()
        : null,
    child: OverlayPortal.overlayChildLayoutBuilder(
      controller: _portal,
      overlayChildBuilder: (context, info) => CustomSingleChildLayout(
        delegate: _AboveAnchor(
          MatrixUtils.transformRect(
            info.childPaintTransform,
            Offset.zero & info.childSize,
          ),
        ),
        child: TapRegion(groupId: _group, child: _panel()),
      ),
      child: widget.child,
    ),
  );

  Widget _panel() => Padding(
    padding: const EdgeInsets.only(bottom: Gap.sm),
    child: IgnorePointer(
      ignoring: !widget.open,
      child: AnimatedBuilder(
        animation: _fade,
        builder: (context, _) {
          final reduced = motionReduced(context);
          final frame = evaluateDirectional(
            _fade,
            direction: MotionDirection.up,
            spec: DirectionalSpec.panel,
            reduced: reduced,
          );
          // The panel fades its own glass ([OverlayGlass.visibility]).
          final body = SizedBox(width: 312, child: widget.panel(frame.opacity));
          if (reduced) return body;
          return Transform.translate(
            offset: frame.offset,
            child: Transform(
              alignment: Alignment.bottomCenter,
              transform: Matrix4.diagonal3Values(frame.scaleX, frame.scaleY, 1),
              child: body,
            ),
          );
        },
      ),
    ),
  );
}

/// Centres the popover above its control, kept inside the window.
class _AboveAnchor extends SingleChildLayoutDelegate {
  _AboveAnchor(this.anchor);
  final Rect anchor;
  static const _margin = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(
        Size(
          math.max(0, constraints.maxWidth - 2 * _margin),
          math.max(0, anchor.top - _margin),
        ),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    (anchor.center.dx - childSize.width / 2).clamp(
      _margin,
      math.max(_margin, size.width - childSize.width - _margin),
    ),
    anchor.top - childSize.height,
  );

  @override
  bool shouldRelayout(_AboveAnchor old) => old.anchor != anchor;
}

typedef PopoverChoice = ({String label, bool selected, VoidCallback onPressed});

/// The choices in a popover; the current one is filled white like the
/// segmented choices in the danmaku settings. Choosing closes the popover.
class ChoiceList extends StatelessWidget {
  const ChoiceList({super.key, required this.items, required this.popover});
  final List<PopoverChoice> items;
  final HoverPopoverState popover;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minWidth: 76, maxWidth: 220),
    child: IntrinsicWidth(
      child: Padding(
        padding: const EdgeInsets.all(Gap.xs),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final item in items)
              Material(
                color: item.selected ? Colors.white : Colors.transparent,
                borderRadius: insetRadius(popover.widget.borderRadius, Gap.xs),
                child: InkWell(
                  borderRadius: insetRadius(
                    popover.widget.borderRadius,
                    Gap.xs,
                  ),
                  overlayColor: WidgetStatePropertyAll(
                    (item.selected ? overlayInk : Colors.white).withValues(
                      alpha: .1,
                    ),
                  ),
                  onTap: () {
                    item.onPressed();
                    popover.close();
                  },
                  child: Container(
                    height: 30,
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: Gap.md),
                    child: Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: FontSize.body,
                        fontWeight: FontWeight.w400,
                        color: item.selected ? overlayInk : Colors.white,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

/// A compact segmented choice for the dark popover.
class OverlayChoice extends StatelessWidget {
  const OverlayChoice({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
  });
  final int value;
  final List<String> options;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Container(
    height: 28,
    padding: const EdgeInsets.all(2),
    decoration: const BoxDecoration(
      color: overlayFill,
      borderRadius: badgeBorderRadius,
    ),
    child: Row(
      children: [
        for (final (index, option) in options.indexed)
          Expanded(
            child: Material(
              color: index == value ? Colors.white : Colors.transparent,
              borderRadius: insetRadius(badgeBorderRadius, 2),
              child: InkWell(
                borderRadius: insetRadius(badgeBorderRadius, 2),
                onTap: () => onChanged(index),
                child: Center(
                  child: Text(
                    option,
                    style: TextStyle(
                      fontSize: FontSize.small,
                      color: index == value ? overlayInk : overlayMuted,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}
