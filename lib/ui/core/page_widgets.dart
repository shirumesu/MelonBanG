import 'dart:async';

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'motion.dart';
import 'pointer_lamp.dart';
import 'press.dart';
import 'rolling_text.dart';
import 'skin.dart';
import 'theme.dart';

/// A [ListenableBuilder] for a page kept while another is shown: hidden,
/// its tickers muted, it skips [listenable]'s changes and builds once on
/// showing again, so a hidden page never asks for frames.
class ShownListenableBuilder extends StatefulWidget {
  const ShownListenableBuilder({
    super.key,
    required this.listenable,
    required this.builder,
  });
  final Listenable listenable;
  final WidgetBuilder builder;

  @override
  State<ShownListenableBuilder> createState() => _ShownListenableBuilderState();
}

class _ShownListenableBuilderState extends State<ShownListenableBuilder> {
  ValueListenable<TickerModeData>? _shown;
  bool _missed = false;

  @override
  void initState() {
    super.initState();
    widget.listenable.addListener(_changed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shown = TickerMode.getValuesNotifier(context);
    if (shown == _shown) return;
    _shown?.removeListener(_shownChanged);
    _shown = shown..addListener(_shownChanged);
  }

  @override
  void didUpdateWidget(ShownListenableBuilder old) {
    super.didUpdateWidget(old);
    if (old.listenable == widget.listenable) return;
    old.listenable.removeListener(_changed);
    widget.listenable.addListener(_changed);
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_changed);
    _shown?.removeListener(_shownChanged);
    super.dispose();
  }

  void _changed() {
    if (_shown!.value.enabled) {
      setState(() {
        // Rebuild because the listenable changed while visible.
        return;
      });
    } else {
      _missed = true;
    }
  }

  void _shownChanged() {
    if (!_shown!.value.enabled || !_missed) return;
    setState(() {
      _missed = false;
    });
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

/// Builds again every [period], for text that follows the time; on a page
/// kept while another is shown, the ticks wait and it builds once on
/// showing again.
class ShownClock extends StatefulWidget {
  const ShownClock({super.key, required this.period, required this.builder});
  final Duration period;
  final WidgetBuilder builder;

  @override
  State<ShownClock> createState() => _ShownClockState();
}

class _ShownClockState extends State<ShownClock> {
  ValueListenable<TickerModeData>? _shown;
  Timer? _timer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shown = TickerMode.getValuesNotifier(context);
    if (shown != _shown) {
      _shown?.removeListener(_shownChanged);
      _shown = shown..addListener(_shownChanged);
    }
    _configureTimer();
  }

  void _shownChanged() {
    final started = _configureTimer();
    if (started && mounted) _tick();
  }

  void _tick() {
    if (!mounted) return;
    setState(() {
      // Periodic clock refresh while visible.
      return;
    });
  }

  /// Starts or stops the timer to match visibility; returns true when it just
  /// resumed.
  bool _configureTimer() {
    final enabled = _shown!.value.enabled;
    if (!enabled) {
      _timer?.cancel();
      _timer = null;
      return false;
    }
    if (_timer != null) return false;
    _timer = Timer.periodic(widget.period, (_) => _tick());
    return true;
  }

  @override
  void didUpdateWidget(ShownClock old) {
    super.didUpdateWidget(old);
    if (old.period == widget.period) return;
    _timer?.cancel();
    _timer = null;
    _configureTimer();
  }

  @override
  void dispose() {
    _shown?.removeListener(_shownChanged);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

class PageScroll extends StatelessWidget {
  const PageScroll({super.key, required this.children, this.controller});
  final List<Widget> children;
  final ScrollController? controller;
  @override
  Widget build(BuildContext context) {
    final slivers = <Widget>[];
    var boxes = <Widget>[];
    void flush() {
      if (boxes.isEmpty) return;
      slivers.add(SliverList.list(children: boxes));
      boxes = [];
    }

    for (final child in children) {
      if (child is PageSliver) {
        flush();
        slivers.add(child);
      } else {
        boxes.add(child);
      }
    }
    flush();
    return CustomScrollView(
      key: const PageStorageKey('page-scroll'),
      controller: controller,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(
            pageGutter,
            Gap.sm,
            pageGutter,
            40,
          ),
          sliver: SliverMainAxisGroup(slivers: slivers),
        ),
      ],
    );
  }
}

class PageSliver extends StatelessWidget {
  const PageSliver({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => child;
}

/// A rounded panel on the page. With [onTap] the whole panel opens
/// something, and gives a little under a press.
class MelonPanel extends StatelessWidget {
  const MelonPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.onTap,
    this.role = SkinRole.panel,
  });
  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final SkinRole role;
  @override
  Widget build(BuildContext context) {
    final onTap = this.onTap;
    if (onTap == null) return _panel(context, null);
    return _PressablePanel(onTap: onTap, builder: _panel);
  }

  Widget _panel(BuildContext context, WidgetStatesController? states) {
    Widget content = Padding(padding: padding, child: child);
    if (states != null) {
      content = InkWell(
        statesController: states,
        onTap: onTap,
        customBorder: CardTheme.of(context).shape,
        child: content,
      );
    }
    // Dark panels sit close to the page; light along the top edge gives
    // them thickness.
    if (Theme.of(context).brightness == Brightness.dark) {
      content = CustomPaint(
        foregroundPainter: EdgeLight(
          color: Colors.white.withValues(alpha: .055),
          radius: panelBorderRadius,
        ),
        child: content,
      );
    }
    return SkinSurface(
      role: role,
      radius: panelBorderRadius,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: panelBorderRadius,
          boxShadow: panelShadows(context),
        ),
        child: Card(
          child: PointerLamp(radius: panelBorderRadius, child: content),
        ),
      ),
    );
  }
}

/// Holds the pressed state of a [MelonPanel] that opens something.
class _PressablePanel extends StatefulWidget {
  const _PressablePanel({required this.onTap, required this.builder});
  final VoidCallback onTap;
  final Widget Function(BuildContext context, WidgetStatesController states)
  builder;

  @override
  State<_PressablePanel> createState() => _PressablePanelState();
}

class _PressablePanelState extends State<_PressablePanel> {
  final _states = WidgetStatesController();

  @override
  void dispose() {
    _states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PressScale(
    states: _states,
    scale: PressDepth.card,
    child: widget.builder(context, _states),
  );
}

/// A panel that fills its height under a heading row: [icon], [title],
/// [detail], then [action] at the end, ruled off from [child].
class HeadedPanel extends StatelessWidget {
  const HeadedPanel({
    super.key,
    required this.icon,
    required this.title,
    required this.child,
    this.detail,
    this.action,
  });
  final IconData icon;
  final String title;
  final String? detail;
  final Widget? action;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return MelonPanel(
      role: SkinRole.headedPanel,
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.lg, Gap.sm, Gap.xs, 0),
            child: Row(
              children: [
                Icon(icon, size: 18, color: scheme.onSurfaceVariant),
                const SizedBox(width: Gap.sm),
                Text(title, style: text.titleSmall),
                const SizedBox(width: Gap.sm),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: RollingText(detail ?? '', style: text.bodySmall),
                  ),
                ),
                ?action,
              ],
            ),
          ),
          Divider(height: 1, color: scheme.outlineVariant),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle({
    super.key,
    required this.title,
    this.count,
    this.trailing,
    this.subtitle,
    this.icon,
    this.color,
    this.top = Gap.xl,
  });
  final String title;

  /// How many the section holds, after the title.
  final int? count;
  final double top;
  final String? subtitle;
  final Widget? trailing;
  final IconData? icon;

  /// The secondary text colour by default; section icons stay neutral.
  final Color? color;
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: top, bottom: Gap.md),
    child: Row(
      children: [
        if (icon != null) ...[
          Icon(
            icon,
            size: 20,
            color: color ?? Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: Gap.sm),
        ],
        Expanded(
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Gap.sm,
            runSpacing: Gap.xs,
            children: [
              if (count case final count?)
                RollingText(
                  '$title $count',
                  style: Theme.of(context).textTheme.titleMedium,
                )
              else
                Text(title, style: Theme.of(context).textTheme.titleMedium),
              if (subtitle != null)
                Text(subtitle!, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

/// The heading of a folding group: a turning chevron, [title], the member
/// [count], then [trailing] at the end.
class FoldHeader extends StatelessWidget {
  const FoldHeader({
    super.key,
    required this.title,
    required this.count,
    required this.open,
    required this.onTap,
    required this.padding,
    this.trailing,
    this.borderRadius,
    this.chevronColor,
  });
  final String title;
  final int count;
  final bool open;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;
  final Widget? trailing;
  final BorderRadius? borderRadius;
  final Color? chevronColor;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return InkWell(
      borderRadius: borderRadius,
      onTap: onTap,
      child: Padding(
        padding: padding,
        child: Row(
          children: [
            AnimatedRotation(
              turns: open ? .25 : 0,
              duration: motionDuration(context, 200),
              curve: MotionCurves.standard,
              child: Icon(Icons.chevron_right, size: 18, color: chevronColor),
            ),
            const SizedBox(width: Gap.xs),
            Text(title, style: text.titleSmall),
            const SizedBox(width: Gap.sm),
            RollingText('$count', style: text.bodySmall),
            const Spacer(),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

class MelonBadge extends StatelessWidget {
  const MelonBadge(
    this.text, {
    super.key,
    this.color,
    this.onTap,
    this.tooltip,
  });
  final String text;

  /// The theme's accent by default.
  final Color? color;

  /// Makes the badge a link, such as a tag that searches the catalogue.
  final VoidCallback? onTap;
  final String? tooltip;
  @override
  Widget build(BuildContext context) {
    final color = this.color ?? accentOf(context).accent;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final theme = BadgeTheme.of(context);
    final duration = motionDuration(context, 200);
    // A status that changes, such as a finished download, shifts colour.
    final badge = AnimatedContainer(
      duration: duration,
      constraints: BoxConstraints(minHeight: theme.largeSize!),
      padding: theme.padding,
      decoration: BoxDecoration(
        color: color.withValues(alpha: dark ? .2 : .13),
        borderRadius: badgeBorderRadius,
      ),
      child: AnimatedDefaultTextStyle(
        duration: duration,
        style: theme.textStyle!.copyWith(
          color: badgeInk(
            dark
                ? Color.lerp(color, Colors.white, .25)!
                : Color.lerp(color, Colors.black, .28)!,
            dark,
          ),
        ),
        child: RollingText(text),
      ),
    );
    if (onTap == null) {
      return tooltip == null ? badge : Tooltip(message: tooltip, child: badge);
    }
    return Tooltip(
      message: tooltip ?? '',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: badgeBorderRadius,
          hoverColor: color.withValues(alpha: dark ? .16 : .1),
          child: badge,
        ),
      ),
    );
  }
}

/// Why a page or part of one is empty, failed or found nothing, with one
/// [action] where something can be done: a panel under the hopping melon
/// mark, or with [EmptyState.compact] a quiet line or two inside a panel.
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.text,
    this.detail,
    this.action,
    this.actionLabel = '重试',
    this.secondaryAction,
    this.secondaryActionLabel,
  }) : compact = false,
       center = true;

  /// No panel and no mark; [center] false starts it at the left, as a line
  /// in a list.
  const EmptyState.compact({
    super.key,
    required this.text,
    this.detail,
    this.action,
    this.actionLabel = '重试',
    this.secondaryAction,
    this.secondaryActionLabel,
    this.center = true,
  }) : compact = true;
  final String text;
  final String? detail;
  final VoidCallback? action;
  final String actionLabel;
  final VoidCallback? secondaryAction;
  final String? secondaryActionLabel;
  final bool compact;
  final bool center;

  @override
  Widget build(BuildContext context) =>
      compact ? _line(context) : _panel(context);

  Widget _line(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    final align = center ? TextAlign.center : TextAlign.start;
    final column = Padding(
      padding: const EdgeInsets.symmetric(vertical: Gap.md),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: center
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        children: [
          Text(text, textAlign: align, style: small),
          if (detail != null)
            Padding(
              padding: const EdgeInsets.only(top: Gap.xs),
              child: Text(detail!, textAlign: align, style: small),
            ),
          if (action != null)
            TextButton(onPressed: action, child: Text(actionLabel)),
        ],
      ),
    );
    return center ? Center(child: column) : column;
  }

  Widget _panel(BuildContext context) => MotionAppear(
    child: MelonPanel(
      padding: const EdgeInsets.all(32),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SkinSlot(SkinSpot.emptyMark, child: _MarkHop()),
            const SizedBox(height: Gap.md),
            Text(
              text,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: FontSize.emphasis,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (detail != null)
              Padding(
                padding: const EdgeInsets.only(top: Gap.xs, bottom: Gap.sm),
                child: Text(
                  detail!,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            if (action != null || secondaryAction != null)
              Wrap(
                spacing: Gap.sm,
                alignment: WrapAlignment.center,
                children: [
                  if (action != null)
                    TextButton(onPressed: action, child: Text(actionLabel)),
                  if (secondaryAction != null && secondaryActionLabel != null)
                    TextButton(
                      onPressed: secondaryAction,
                      child: Text(secondaryActionLabel!),
                    ),
                ],
              ),
          ],
        ),
      ),
    ),
  );
}

/// The melon mark of an empty state, hopping once as it appears.
class _MarkHop extends StatelessWidget {
  const _MarkHop();

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: motionDuration(context, 520),
    // Waits for the panel to settle first.
    curve: const Interval(.27, 1),
    builder: (context, t, child) {
      final bump = math.sin(math.pi * Curves.easeOutCubic.transform(t));
      return Transform.translate(
        offset: Offset(0, -7 * bump),
        child: Transform.rotate(angle: -.07 * bump, child: child),
      );
    },
    child: Image.asset(
      'assets/images/mark.png',
      width: 56,
      height: 56,
      excludeFromSemantics: true,
    ),
  );
}

/// The page's one leading action, such as playing the next episode: solid
/// primary with light along its top edge, giving a little under a press.
/// Disabled, it looks like any disabled [FilledButton].
class ProminentButton extends StatefulWidget {
  const ProminentButton({
    super.key,
    required this.onPressed,
    required this.icon,
    required this.label,
  });
  final VoidCallback? onPressed;
  final Widget icon;
  final Widget label;

  @override
  State<ProminentButton> createState() => _ProminentButtonState();
}

class _ProminentButtonState extends State<ProminentButton> {
  final _states = WidgetStatesController();

  @override
  void dispose() {
    _states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final button = FilledButton.icon(
      statesController: _states,
      onPressed: widget.onPressed,
      style:
          FilledButton.styleFrom(
            backgroundColor: scheme.primary,
            foregroundColor: scheme.onPrimary,
            shadowColor: Theme.of(context).shadowColor.withValues(alpha: 1),
          ).copyWith(
            elevation: WidgetStateProperty.resolveWith(
              (states) =>
                  states.contains(WidgetState.disabled) ||
                      states.contains(WidgetState.pressed)
                  ? 0
                  : states.contains(WidgetState.hovered)
                  ? 2
                  : 1,
            ),
            // The whole button gives instead of its label.
            backgroundBuilder: (context, states, child) => SkinSurface(
              role: SkinRole.button,
              radius: controlBorderRadius,
              child: child!,
            ),
          ),
      icon: widget.icon,
      label: widget.label,
    );
    return PressScale(
      states: _states,
      scale: PressDepth.prominent,
      enabled: widget.onPressed != null,
      // Along the button's own edge: a foregroundBuilder only wraps the
      // label, and would draw a second outline inside.
      child: CustomPaint(
        foregroundPainter: EdgeLight(
          color: Colors.white.withValues(
            alpha: widget.onPressed == null ? 0 : .22,
          ),
          radius: controlBorderRadius,
          depth: 10,
        ),
        child: button,
      ),
    );
  }
}

/// [SkeletonBlock]s and [SkeletonLine]s standing in for loading content:
/// read out as [label], a faint light sweeping across them all together,
/// fading in over 200 ms once [shown] and only taking the space until then.
/// [DelayedBusy] decides [shown].
class SkeletonGroup extends StatelessWidget {
  const SkeletonGroup({
    super.key,
    required this.label,
    required this.child,
    this.shown = true,
  });
  final String label;
  final Widget child;
  final bool shown;

  @override
  Widget build(BuildContext context) => Semantics(
    label: shown ? label : null,
    child: ExcludeSemantics(
      child: shown
          ? MotionAppear(
              offset: 0,
              milliseconds: 200,
              child: _Shimmer(child: child),
            )
          : Opacity(opacity: 0, child: child),
    ),
  );
}

/// Runs the light across a [SkeletonGroup]'s blocks: one sweep every
/// 1.6 s, then a pause; none under reduced motion.
class _Shimmer extends StatefulWidget {
  const _Shimmer({required this.child});
  final Widget child;

  @override
  State<_Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<_Shimmer>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (motionReduced(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _ShimmerScope(
    sweep: motionReduced(context) ? null : _controller,
    group: context,
    child: RepaintBoundary(child: widget.child),
  );
}

class _ShimmerScope extends InheritedWidget {
  const _ShimmerScope({
    required this.sweep,
    required this.group,
    required super.child,
  });
  final Animation<double>? sweep;

  /// The group the light crosses, so every block takes its share of one
  /// band rather than a band of its own.
  final BuildContext group;

  static _ShimmerScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ShimmerScope>();

  @override
  bool updateShouldNotify(_ShimmerScope old) =>
      old.sweep != sweep || old.group != group;
}

/// A grey block standing in for content that is loading, in its layout;
/// put a group of them in one [SkeletonGroup].
class SkeletonBlock extends StatelessWidget {
  const SkeletonBlock({
    super.key,
    this.width,
    this.height,
    this.radius = badgeBorderRadius,
    this.color,
  });
  final double? width;
  final double? height;
  final BorderRadius radius;

  /// [ColorScheme.surfaceContainerHigh] by default.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final shimmer = _ShimmerScope.maybeOf(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _SkeletonPainter(
          color: color ?? Theme.of(context).colorScheme.surfaceContainerHigh,
          light: Colors.white.withValues(alpha: dark ? .05 : .55),
          radius: radius,
          sweep: shimmer?.sweep,
          block: context,
          group: shimmer?.group,
        ),
      ),
    );
  }
}

class _SkeletonPainter extends CustomPainter {
  _SkeletonPainter({
    required this.color,
    required this.light,
    required this.radius,
    required this.sweep,
    required this.block,
    required this.group,
  }) : super(repaint: sweep);
  final Color color;
  final Color light;
  final BorderRadius radius;
  final Animation<double>? sweep;
  final BuildContext block;
  final BuildContext? group;

  /// The band runs 15° off vertical, leaning like the light from above.
  static final _across = Offset(math.cos(math.pi / 12), math.sin(math.pi / 12));

  static final _fill = Paint();
  static final _band = Paint();

  @override
  void paint(Canvas canvas, Size size) {
    final shape = radius.toRRect(Offset.zero & size);
    canvas.drawRRect(shape, _fill..color = color);
    final sweep = this.sweep;
    final area = group?.findRenderObject();
    final self = block.findRenderObject();
    if (sweep == null ||
        area is! RenderBox ||
        self is! RenderBox ||
        !area.hasSize ||
        !self.attached) {
      return;
    }
    // Across the first three quarters of each cycle, then a rest.
    final t = (sweep.value / .75).clamp(0.0, 1.0);
    if (t == 1) return;
    final span = area.size;
    final half = math.max(120, span.width * .18);
    final reach = span.width * _across.dx + span.height * _across.dy;
    final centre = -half + t * (reach + 2 * half);
    final origin = self.localToGlobal(Offset.zero, ancestor: area);
    _band.shader = ui.Gradient.linear(
      _across * (centre - half) - origin,
      _across * (centre + half) - origin,
      [light.withValues(alpha: 0), light, light.withValues(alpha: 0)],
      const [0, .5, 1],
    );
    canvas.drawRRect(shape, _band);
  }

  @override
  bool shouldRepaint(_SkeletonPainter old) =>
      old.color != color ||
      old.light != light ||
      old.radius != radius ||
      old.sweep != sweep ||
      old.group != group;
}

/// A line of text in [style] still loading: as tall as that line, so the
/// text takes its place without a jump, with a grey bar three quarters of
/// the font size high across [width], or [widthFactor] of the line. Until
/// [shown], only the space.
class SkeletonLine extends StatelessWidget {
  const SkeletonLine({
    super.key,
    required this.style,
    this.width,
    this.widthFactor = 1,
    this.shown = true,
  });
  final TextStyle? style;
  final double? width;
  final double widthFactor;
  final bool shown;

  @override
  Widget build(BuildContext context) {
    final size = (style ?? DefaultTextStyle.of(context).style).fontSize ?? 14;
    // Without [width], as wide as the parent allows, which must be bounded.
    return SizedBox(
      width: width ?? double.infinity,
      child: Stack(
        children: [
          // The invisible glyph sets the line's height in this font.
          Opacity(opacity: 0, child: Text('国', style: style)),
          if (shown)
            Positioned.fill(
              child: Align(
                alignment: Alignment.centerLeft,
                child: width != null
                    ? SkeletonBlock(width: width, height: size * .75)
                    : FractionallySizedBox(
                        widthFactor: widthFactor,
                        child: SkeletonBlock(height: size * .75),
                      ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Fades the edges of a scrolling [child] into [color] wherever more
/// content lies beyond, so a list cut off by its panel reads as one that
/// scrolls. Drawn over the list rather than masking it, which would need an
/// offscreen layer.
class ScrollEdgeFade extends StatefulWidget {
  const ScrollEdgeFade({super.key, required this.child, this.color});
  final Widget child;

  /// The panel behind the list; [ColorScheme.surface] by default.
  final Color? color;

  @override
  State<ScrollEdgeFade> createState() => _ScrollEdgeFadeState();
}

class _ScrollEdgeFadeState extends State<ScrollEdgeFade> {
  final ValueNotifier<bool> _before = ValueNotifier(false);
  final ValueNotifier<bool> _after = ValueNotifier(false);

  bool _update(ScrollMetrics metrics) {
    if (metrics.axis == Axis.vertical) {
      _before.value = metrics.extentBefore > 1;
      _after.value = metrics.extentAfter > 1;
    }
    return false;
  }

  @override
  void dispose() {
    _before.dispose();
    _after.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? Theme.of(context).colorScheme.surface;
    Widget edge(ValueNotifier<bool> shown, bool top) => Positioned(
      left: 0,
      right: 0,
      top: top ? 0 : null,
      bottom: top ? null : 0,
      height: 18,
      child: IgnorePointer(
        child: ValueListenableBuilder(
          valueListenable: shown,
          builder: (context, value, child) => AnimatedOpacity(
            opacity: value ? 1 : 0,
            duration: motionOpacityDuration(context, 150),
            child: child,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: top ? Alignment.topCenter : Alignment.bottomCenter,
                end: top ? Alignment.bottomCenter : Alignment.topCenter,
                colors: [color, color.withValues(alpha: 0)],
              ),
            ),
          ),
        ),
      ),
    );
    return Stack(
      children: [
        NotificationListener<ScrollMetricsNotification>(
          onNotification: (notification) => _update(notification.metrics),
          child: NotificationListener<ScrollUpdateNotification>(
            onNotification: (notification) => _update(notification.metrics),
            child: widget.child,
          ),
        ),
        edge(_before, true),
        edge(_after, false),
      ],
    );
  }
}
