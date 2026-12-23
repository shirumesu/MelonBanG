import 'package:material_ui/material_ui.dart';

import 'pointer_lamp.dart';
import 'press.dart';
import 'rolling_text.dart';
import 'skin.dart';
import 'theme.dart';

/// A rounded panel on the page. With [onTap] the whole panel opens
/// something, and gives a little under a press.
class MelonPanel extends StatelessWidget {
  const MelonPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(panelInset),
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
            padding: const EdgeInsets.fromLTRB(
              panelInset,
              Gap.xs,
              Gap.xs,
              Gap.xs,
            ),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: IconSize.control,
                  color: scheme.onSurfaceVariant,
                ),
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
          const Divider(),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// The heading row of a panel that takes the height of its content: [title],
/// [detail] after it, then [trailing] at the end, whose words end at the
/// panel's inset when it is a text button.
class PanelHeading extends StatelessWidget {
  const PanelHeading(this.title, {super.key, this.detail, this.trailing});
  final String title;
  final Widget? detail;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      panelInset,
      Gap.sm,
      trailing == null ? panelInset : Gap.xs,
      0,
    ),
    child: SizedBox(
      height: ControlHeight.small,
      child: Row(
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(width: Gap.sm),
          Expanded(
            child: Align(alignment: Alignment.centerLeft, child: detail),
          ),
          ?trailing,
        ],
      ),
    ),
  );
}

/// A panel under a [PanelHeading], with no rule between it and [child].
class TitledPanel extends StatelessWidget {
  const TitledPanel({
    super.key,
    required this.title,
    required this.child,
    this.detail,
    this.trailing,
    this.padding = const EdgeInsets.fromLTRB(
      panelInset,
      Gap.sm,
      panelInset,
      panelInset,
    ),
  });

  /// The [padding] around rows that open something: each adds [Gap.sm] on
  /// every side for its hover highlight, whose corner is [rowRadius].
  static const rows = EdgeInsets.fromLTRB(Gap.sm, 0, Gap.sm, Gap.sm);
  static final BorderRadius rowRadius = insetRadius(panelBorderRadius, Gap.sm);

  final String title;
  final Widget? detail;
  final Widget? trailing;

  /// Around [child].
  final EdgeInsetsGeometry padding;
  final Widget child;

  @override
  Widget build(BuildContext context) => MelonPanel(
    padding: EdgeInsets.zero,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PanelHeading(title, detail: detail, trailing: trailing),
        Padding(padding: padding, child: child),
      ],
    ),
  );
}

/// The rule between the rows of a panel, as wide as what they show.
class InsetDivider extends StatelessWidget {
  const InsetDivider({super.key});

  @override
  Widget build(BuildContext context) =>
      const Divider(indent: panelInset, endIndent: panelInset);
}
