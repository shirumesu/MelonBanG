import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/notices.dart';
import 'floating_surface.dart';
import 'motion.dart';
import 'overlay_glass.dart';
import 'skin.dart';
import 'theme.dart';
import 'tone.dart';

/// Gives the pages the window's [Notices], so any of them can show one.
class NoticesScope extends InheritedWidget {
  const NoticesScope({super.key, required this.notices, required super.child});
  final Notices notices;

  static Notices of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<NoticesScope>()!.notices;

  @override
  bool updateShouldNotify(NoticesScope oldWidget) =>
      oldWidget.notices != notices;
}

/// Shows [text] as a notice, with a way back or onward when [actionLabel]
/// and [onAction] are given; the one place for messages that have no place
/// of their own on the page.
void showMessage(
  Notices notices,
  String text, {
  NoticeTone tone = NoticeTone.info,
  String? actionLabel,
  VoidCallback? onAction,
}) => notices.show(
  Notice(
    text,
    tone: tone,
    actions: [
      if (actionLabel != null && onAction != null)
        NoticeAction(actionLabel, onAction),
    ],
  ),
);

/// The notices as a column of cards, the newest at the bottom, nearest the
/// corner they sit in. Cards slide in from the side, a line along each one's
/// foot runs down the time it has left, and the others close up when one
/// goes. A card swiped toward the window's edge, by a drag or two fingers on
/// a trackpad, is dismissed as by its close button. Over the video they are the player's dark glass ([glass]);
/// elsewhere raised panels.
///
/// It may sit above the navigator, so it uses nothing that needs an
/// [Overlay]: no tooltips.
class NoticeStack extends StatefulWidget {
  const NoticeStack({super.key, required this.notices, this.glass = false});
  final Notices notices;
  final bool glass;

  /// The cards' width where the window has room.
  static const width = 340.0;

  @override
  State<NoticeStack> createState() => _NoticeStackState();
}

class _Item {
  _Item(this.entry);
  final ShownNotice entry;
  bool leaving = false;
}

class _NoticeStackState extends State<NoticeStack> {
  final _items = <_Item>[];

  @override
  void initState() {
    super.initState();
    widget.notices.addListener(_sync);
    _diff();
  }

  @override
  void didUpdateWidget(NoticeStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.notices != widget.notices) {
      oldWidget.notices.removeListener(_sync);
      widget.notices.addListener(_sync);
      _diff();
    }
  }

  @override
  void dispose() {
    widget.notices.removeListener(_sync);
    super.dispose();
  }

  void _sync() => setState(_diff);

  /// Marks the cards no longer shown as leaving and adds the new ones.
  void _diff() {
    final ids = {for (final entry in widget.notices.shown) entry.id};
    for (final item in _items) {
      if (!ids.contains(item.entry.id)) item.leaving = true;
    }
    final known = {for (final item in _items) item.entry.id};
    for (final entry in widget.notices.shown) {
      if (!known.contains(entry.id)) _items.add(_Item(entry));
    }
  }

  @override
  Widget build(BuildContext context) {
    // Takes no room with nothing to show, so it widens nothing around it.
    if (_items.isEmpty) return const SizedBox.shrink();
    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: NoticeStack.width),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final item in _items)
              _NoticeTile(
                key: ValueKey(item.entry.id),
                entry: item.entry,
                leaving: item.leaving,
                glass: widget.glass,
                onHold: (held) {
                  if (!item.leaving) widget.notices.hold(item.entry, held);
                },
                onClose: () => widget.notices.dismiss(item.entry),
                onGone: () => setState(() => _items.remove(item)),
              ),
          ],
        ),
      ),
    );
  }
}

class _NoticeTile extends StatefulWidget {
  const _NoticeTile({
    super.key,
    required this.entry,
    required this.leaving,
    required this.glass,
    required this.onHold,
    required this.onClose,
    required this.onGone,
  });
  final ShownNotice entry;
  final bool leaving;
  final bool glass;
  final ValueChanged<bool> onHold;
  final VoidCallback onClose;
  final VoidCallback onGone;

  @override
  State<_NoticeTile> createState() => _NoticeTileState();
}

class _NoticeTileState extends State<_NoticeTile>
    with TickerProviderStateMixin {
  late final controller = AnimationController(vsync: this);

  /// The share of its time the card has left, run down while it runs. It
  /// stands for the time itself, so reduced motion does not hurry it.
  late final countdown = AnimationController(
    vsync: this,
    value: 1,
    animationBehavior: AnimationBehavior.preserve,
  );
  bool started = false;

  /// How far the card has been swiped toward the window's right edge.
  late final swipe = AnimationController.unbounded(vsync: this);

  void _drag(DragUpdateDetails details) {
    if (widget.leaving) return;
    swipe.value = math.max(0, swipe.value + details.delta.dx);
  }

  /// Dismisses the card when it was swiped a third of its width or flung;
  /// otherwise it springs back.
  void _release(double velocity) {
    if (widget.leaving) return;
    final width = context.size!.width;
    if (velocity > 700 || swipe.value > width / 3) {
      widget.onClose();
      swipe.animateTo(
        width,
        duration: motionDuration(context, 160),
        curve: MotionCurves.exitForward,
      );
    } else {
      swipe.animateTo(
        0,
        duration: motionDuration(context, 220),
        curve: MotionCurves.standard,
      );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = motionReduced(context);
    controller
      ..duration = Duration(milliseconds: reduced ? 100 : 300)
      ..reverseDuration = Duration(milliseconds: reduced ? 100 : 140);
    if (!started) {
      started = true;
      if (!widget.leaving) {
        controller.forward();
        syncCountdown();
      } else {
        // Gone before it was shown; the stack is still building.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onGone();
        });
      }
    }
  }

  @override
  void didUpdateWidget(_NoticeTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.leaving && !oldWidget.leaving) {
      countdown.stop();
      unawaited(
        controller.reverse().whenComplete(() {
          if (mounted) widget.onGone();
        }),
      );
    } else if (!widget.leaving) {
      // The stack rebuilds whenever a card's time stops, runs again or
      // starts over.
      syncCountdown();
    }
  }

  void syncCountdown() {
    final entry = widget.entry;
    final total = entry.notice.duration.inMicroseconds;
    countdown.value = entry.left.inMicroseconds / total;
    if (entry.running) {
      countdown.animateTo(0, duration: entry.left);
    }
  }

  @override
  void dispose() {
    controller.dispose();
    countdown.dispose();
    swipe.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final notice = widget.entry.notice;
    final reduced = motionReduced(context);
    final card = Padding(
      padding: const EdgeInsets.only(top: Gap.sm),
      child: MouseRegion(
        onEnter: (_) => widget.onHold(true),
        onExit: (_) => widget.onHold(false),
        child: GestureDetector(
          onHorizontalDragUpdate: _drag,
          onHorizontalDragEnd: (details) =>
              _release(details.velocity.pixelsPerSecond.dx),
          onHorizontalDragCancel: () => _release(0),
          child: AnimatedBuilder(
            animation: swipe,
            builder: (context, child) => Opacity(
              opacity: 1 - (swipe.value / NoticeStack.width).clamp(0.0, 1.0),
              child: Transform.translate(
                offset: Offset(swipe.value, 0),
                child: child,
              ),
            ),
            child: NoticeCard(
              title: notice.title,
              detail: notice.detail,
              tone: notice.tone,
              actions: notice.actions,
              onOpen: notice.onOpen,
              onClose: widget.onClose,
              // A card waiting on a decision has no time to run down.
              remaining: notice.sticky ? null : countdown,
              glass: widget.glass,
            ),
          ),
        ),
      ),
    );
    return AnimatedBuilder(
      animation: controller,
      child: card,
      builder: (context, child) {
        final t = controller.value.clamp(0.0, 1.0);
        if (reduced) {
          return Opacity(opacity: MotionCurves.fade.transform(t), child: child);
        }
        final reversing = motionReversing(controller);
        final opacity = reversing
            ? MotionCurves.exit.transform(t)
            : MotionCurves.fade.transform((t / 0.36).clamp(0.0, 1.0));
        final p = reversing
            ? MotionCurves.exit.transform(t)
            : MotionCurves.toastSpring.transform(t);
        final heightFactor = p.clamp(0.0, 1.08);
        final scale = 0.96 + 0.04 * p;
        return Align(
          alignment: AlignmentDirectional.topStart,
          heightFactor: heightFactor,
          child: Opacity(
            opacity: opacity,
            child: Transform.translate(
              offset: Offset(12 * (1 - p), 0),
              child: Transform.scale(
                scale: scale,
                alignment: Alignment.centerRight,
                child: child,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A message card: [tone]'s icon, [title], [detail] and [actions]; an action
/// or a tap on the card ([onOpen]) also calls [onClose]. [remaining] runs a
/// line down its foot. Needs a bounded width ([NoticeStack.width]); shows no
/// tooltips, so it works outside any [Overlay]. [glass] is for the video.
class NoticeCard extends StatelessWidget {
  const NoticeCard({
    super.key,
    required this.title,
    this.detail,
    this.tone = NoticeTone.info,
    this.actions = const [],
    this.onOpen,
    this.onClose,
    this.remaining,
    this.glass = false,
  });
  final String title;
  final String? detail;
  final NoticeTone tone;
  final List<NoticeAction> actions;
  final VoidCallback? onOpen;

  /// Null for a card without a close button.
  final VoidCallback? onClose;

  /// From 1 to 0; null for no line.
  final Animation<double>? remaining;
  final bool glass;

  void _act(VoidCallback action) {
    onClose?.call();
    action();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = glass ? overlayMuted : scheme.onSurfaceVariant;
    final tint = toneColor(context, tone, glass: glass);
    final content = _NoticeContent(
      title: title,
      detail: detail,
      tone: tone,
      tint: tint,
      ink: glass ? Colors.white : scheme.onSurface,
      muted: muted,
      glass: glass,
      actions: actions,
      onAction: _act,
      onClose: onClose,
    );
    final open = onOpen;
    final remaining = this.remaining;
    final body = Stack(
      children: [
        AnimatedSize(
          duration: motionDuration(context),
          curve: MotionCurves.standard,
          alignment: Alignment.topCenter,
          child: open == null
              ? content
              : InkWell(onTap: () => _act(open), child: content),
        ),
        if (remaining != null)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 2,
            child: AnimatedBuilder(
              animation: remaining,
              builder: (_, _) => FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: remaining.value,
                child: ColoredBox(color: tint.withValues(alpha: .5)),
              ),
            ),
          ),
      ],
    );
    return Semantics(
      liveRegion: true,
      child: glass
          ? OverlayGlass(borderRadius: panelBorderRadius, child: body)
          : FloatingSurface(child: body),
    );
  }
}

class _NoticeContent extends StatelessWidget {
  const _NoticeContent({
    required this.title,
    required this.detail,
    required this.tone,
    required this.tint,
    required this.ink,
    required this.muted,
    required this.glass,
    required this.actions,
    required this.onAction,
    required this.onClose,
  });
  final String title;
  final String? detail;
  final NoticeTone tone;
  final Color tint;
  final Color ink;
  final Color muted;
  final bool glass;
  final List<NoticeAction> actions;
  final void Function(VoidCallback action) onAction;
  final VoidCallback? onClose;

  Widget _mark() {
    final icon = Icon(toneIcon(tone), size: IconSize.control, color: tint);
    return tone == NoticeTone.done
        ? SkinSlot(SkinSpot.doneMark, child: icon)
        : icon;
  }

  Widget _closeButton(VoidCallback close) => Semantics(
    button: true,
    label: '关闭',
    child: IconButton(
      onPressed: close,
      iconSize: IconSize.small,
      visualDensity: VisualDensity.standard,
      color: muted,
      style: IconButton.styleFrom(
        minimumSize: const Size.square(ControlHeight.compact),
        shape: RoundedRectangleBorder(
          borderRadius: insetRadius(panelBorderRadius, Gap.sm),
        ),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: const Icon(Icons.close_rounded),
    ),
  );

  /// The first action is filled, the way on; any other is quiet.
  ButtonStyle _actionStyle(BuildContext context, {required bool primary}) {
    final scheme = Theme.of(context).colorScheme;
    final style = glass
        ? overlayTextButtonStyle(primary: primary)
        : primary
        ? TextButton.styleFrom(
            foregroundColor: scheme.onPrimaryContainer,
            backgroundColor: scheme.primaryContainer,
            textStyle: appFont.merge(TextRole.bodyStrong),
          )
        : const ButtonStyle();
    return style.copyWith(
      minimumSize: const WidgetStatePropertyAll(Size(0, ControlHeight.compact)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: Gap.md),
      ),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }

  @override
  Widget build(BuildContext context) {
    final detail = this.detail;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.md, Gap.sm, Gap.sm, Gap.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            // Centred on the first line, as the close button is.
            padding: const EdgeInsets.only(top: Gap.xs + 1),
            child: _mark(),
          ),
          const SizedBox(width: Gap.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: Gap.xs),
                Text(
                  title,
                  style: appFont.copyWith(
                    fontSize: FontSize.body,
                    height: 1.45,
                    color: ink,
                    fontWeight: detail == null
                        ? FontWeight.w400
                        : FontWeight.w700,
                  ),
                ),
                if (detail != null) ...[
                  const SizedBox(height: Gap.xxs),
                  Text(
                    detail,
                    maxLines: 6,
                    overflow: TextOverflow.ellipsis,
                    style: appFont.copyWith(
                      fontSize: FontSize.small,
                      height: 1.45,
                      color: muted,
                    ),
                  ),
                ],
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: Gap.sm),
                  Wrap(
                    spacing: Gap.xs,
                    runSpacing: Gap.xs,
                    children: [
                      for (final (index, action) in actions.indexed)
                        TextButton(
                          style: _actionStyle(context, primary: index == 0),
                          onPressed: () => onAction(action.onPressed),
                          child: Text(action.label),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: Gap.xs),
          if (onClose case final close?) _closeButton(close),
        ],
      ),
    );
  }
}
