import 'package:flutter/material.dart';

import '../core/byte_units.dart';
import '../core/motion.dart';
import '../core/selection_controls.dart';
import '../core/theme.dart';

/// Floats at the foot of the cache page while several rows are picked:
/// how many and how large, with the way to delete them or let them go. It
/// keeps showing where the page has scrolled away from the picks.
class CacheSelectionBar extends StatefulWidget {
  const CacheSelectionBar({
    super.key,
    required this.count,
    required this.bytes,
    required this.onDelete,
    required this.onClear,
  });

  /// Shown from two picks; one row is acted on from its own buttons.
  static bool shows(int count) => count > 1;

  final int count;
  final int bytes;
  final VoidCallback onDelete;
  final VoidCallback onClear;

  @override
  State<CacheSelectionBar> createState() => _CacheSelectionBarState();
}

class _CacheSelectionBarState extends State<CacheSelectionBar>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    value: CacheSelectionBar.shows(widget.count) ? 1 : 0,
  );
  int _lastCount = 0;
  int _lastBytes = 0;

  @override
  void initState() {
    super.initState();
    _syncSnapshot();
  }

  void _syncSnapshot() {
    if (CacheSelectionBar.shows(widget.count)) {
      _lastCount = widget.count;
      _lastBytes = widget.bytes;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncDurations();
  }

  @override
  void didUpdateWidget(CacheSelectionBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncDurations();
    _syncSnapshot();
    final visible = CacheSelectionBar.shows(widget.count);
    final wasVisible = CacheSelectionBar.shows(oldWidget.count);
    if (visible == wasVisible) return;
    if (visible) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  void _syncDurations() {
    final reduced = motionReduced(context);
    _controller
      ..duration = Duration(milliseconds: reduced ? 100 : 310)
      ..reverseDuration = Duration(milliseconds: reduced ? 100 : 140);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final visible = CacheSelectionBar.shows(widget.count);
    final reduced = motionReduced(context);
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = _controller.value.clamp(0.0, 1.0);
          if (t == 0 && !visible) return const SizedBox.shrink();
          final reversing =
              _controller.status == AnimationStatus.reverse ||
              _controller.status == AnimationStatus.dismissed;
          if (reduced) {
            return Opacity(
              opacity: Curves.easeOut.transform(t),
              child: _surface(scheme, 1, 1, 0),
            );
          }
          // Container leads (0-160ms), content follows 20ms later, buttons 30ms later.
          final surfaceOpacity = reversing
              ? MotionCurves.exit.transform(t)
              : Curves.easeOut.transform((t / 0.45).clamp(0.0, 1.0));
          final surfaceP = reversing
              ? MotionCurves.exit.transform(t)
              : MotionCurves.standard.transform((t / 0.52).clamp(0.0, 1.0));
          final buttonsRaw = reversing
              ? MotionCurves.exit.transform(t)
              : MotionCurves.standard.transform(
                  ((t - 0.10) / 0.90).clamp(0.0, 1.0),
                );
          final buttonsOpacity = reversing
              ? buttonsRaw
              : 0.72 + 0.28 * buttonsRaw;
          final buttonsSlide = reversing ? 0.0 : -8.0 * (1 - buttonsRaw);
          return Opacity(
            opacity: surfaceOpacity,
            child: Transform.translate(
              offset: Offset(0, 4 * (1 - surfaceP)),
              child: Transform.scale(
                scale: 0.96 + 0.04 * surfaceP,
                child: _surface(scheme, buttonsOpacity, 1, buttonsSlide),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _surface(
    ColorScheme scheme,
    double buttonsOpacity,
    double contentOpacity,
    double buttonsSlide,
  ) => Material(
    key: const ValueKey('cache-selection'),
    color: menuSurface(context),
    elevation: 3,
    shadowColor: Theme.of(context).popupMenuTheme.shadowColor,
    shape: const RoundedRectangleBorder(borderRadius: panelBorderRadius),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(Gap.lg, Gap.sm, Gap.sm, Gap.sm),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Opacity(
            opacity: contentOpacity,
            child: Text(
              _lastBytes > 0
                  ? '已选 $_lastCount 项 · ${ByteUnitsScope.of(context).format(_lastBytes)}'
                  : '已选 $_lastCount 项',
              style: const TextStyle(fontSize: FontSize.body),
            ),
          ),
          const SizedBox(width: Gap.lg),
          Opacity(
            opacity: buttonsOpacity,
            child: Transform.translate(
              offset: Offset(buttonsSlide, 0),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: widget.onClear,
                    child: const Text('取消选择'),
                  ),
                  const SizedBox(width: Gap.xs),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: scheme.errorContainer,
                      foregroundColor: scheme.onErrorContainer,
                    ),
                    onPressed: widget.onDelete,
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('删除'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
