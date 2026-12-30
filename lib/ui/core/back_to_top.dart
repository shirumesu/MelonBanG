import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/notices.dart';
import 'floating_surface.dart';
import 'motion.dart';
import 'notice_cards.dart';
import 'skin.dart';
import 'theme.dart';

/// [child], a page's scroll view, with a button in its lower right corner
/// that goes back to the top. It shows from the second page on.
///
/// It stands beside the notice cards while there are any, which take the
/// window's corner, and [lift] above its place while something else stands
/// along the foot.
class BackToTop extends StatefulWidget {
  const BackToTop({super.key, required this.child, this.lift = 0});
  final Widget child;
  final double lift;

  @override
  State<BackToTop> createState() => _BackToTopState();
}

class _BackToTopState extends State<BackToTop> {
  static const _size = 40.0;
  static const BorderRadius _round = BorderRadius.all(
    Radius.circular(_size / 2),
  );

  /// Tells of the scroll view without a build of its own while it is laid
  /// out.
  final ValueNotifier<bool> _shown = ValueNotifier(false);
  ScrollPosition? _position;
  Notices? _notices;
  double _right = pageGutter;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final notices = NoticesScope.of(context);
    if (notices == _notices) return;
    _notices?.removeListener(_makeRoom);
    _notices = notices..addListener(_makeRoom);
    // Cards may be up already, and this has no place before it is laid out.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _makeRoom();
    });
  }

  @override
  void dispose() {
    _notices?.removeListener(_makeRoom);
    _shown.dispose();
    super.dispose();
  }

  /// Steps aside for the notice cards, as far as they reach over this.
  void _makeRoom() {
    var right = pageGutter;
    final box = context.findRenderObject() as RenderBox?;
    if (_notices!.shown.isNotEmpty && box != null && box.hasSize) {
      final edge = box.localToGlobal(Offset(box.size.width, 0)).dx;
      final beside = MediaQuery.sizeOf(context).width - edge;
      right = (Gap.lg + NoticeStack.width + Gap.md - beside).clamp(
        pageGutter,
        math.max(pageGutter, box.size.width - _size - pageGutter),
      );
    }
    if (right != _right) setState(() => _right = right);
  }

  bool _follow(int depth, ScrollMetrics metrics, BuildContext? inside) {
    // The page's own scrolling, not that of a list or a row on it.
    if (depth != 0 || metrics.axis != Axis.vertical || inside == null) {
      return false;
    }
    _position = Scrollable.maybeOf(inside)?.position;
    _shown.value =
        _position != null &&
        metrics.extentBefore >= metrics.viewportDimension &&
        metrics.viewportDimension > 0;
    return false;
  }

  void _toTop() {
    final position = _position!;
    final top = position.minScrollExtent;
    if (motionReduced(context)) {
      position.jumpTo(top);
      return;
    }
    // Longer from further down, but never a wait.
    final pages = position.extentBefore / position.viewportDimension;
    unawaited(
      position.animateTo(
        top,
        duration: Duration(
          milliseconds: math.min(280 + 60 * pages, 600).round(),
        ),
        curve: MotionCurves.turn,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.passthrough,
    children: [
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) => _follow(
          notification.depth,
          notification.metrics,
          notification.context,
        ),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (notification) => _follow(
            notification.depth,
            notification.metrics,
            notification.context,
          ),
          child: widget.child,
        ),
      ),
      AnimatedPositioned(
        duration: motionDuration(context, 240),
        curve: MotionCurves.standard,
        right: _right,
        bottom: pageGutter + widget.lift,
        child: ValueListenableBuilder(
          valueListenable: _shown,
          builder: (context, shown, _) => IgnorePointer(
            ignoring: !shown,
            child: MotionToggle(
              shown: shown,
              enter: 220,
              exit: 140,
              builder: _appearing,
              child: _button(),
            ),
          ),
        ),
      ),
    ],
  );

  /// Comes up from the foot, and leaves the way the page went.
  Widget _appearing(
    BuildContext context,
    Animation<double> animation,
    Widget? button,
  ) {
    final t = animation.value;
    if (t == 0) return const SizedBox.shrink();
    final leaving = motionReversing(animation);
    final moved = leaving
        ? MotionCurves.exit.transform(t)
        : MotionCurves.standard.transform(t);
    return Opacity(
      opacity: leaving ? moved : MotionCurves.fade.transform(t),
      child: motionReduced(context)
          ? button
          : Transform.translate(
              offset: Offset(0, (leaving ? -Gap.sm : Gap.md) * (1 - moved)),
              child: button,
            ),
    );
  }

  Widget _button() => SkinSlot(
    SkinSpot.backToTop,
    child: SkinSurface(
      role: SkinRole.floating,
      radius: _round,
      child: FloatingSurface(
        borderRadius: _round,
        child: IconButton(
          tooltip: '回到顶部',
          onPressed: _toTop,
          style: IconButton.styleFrom(
            fixedSize: const Size.square(_size),
            minimumSize: const Size.square(_size),
            padding: EdgeInsets.zero,
            visualDensity: VisualDensity.standard,
            shape: const CircleBorder(),
          ),
          icon: const Icon(Icons.arrow_upward_rounded, size: IconSize.row),
        ),
      ),
    ),
  );
}
