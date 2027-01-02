import 'package:material_ui/material_ui.dart';

import '../core/help_hint.dart';
import '../core/melon_switch.dart';
import '../core/page_widgets.dart';
import '../core/press.dart';
import '../core/theme.dart';

class SettingsItem {
  const SettingsItem(this.keywords, this.child);

  /// Words the search matches, including the visible labels.
  final String keywords;
  final Widget child;
}

class SettingsGroup {
  const SettingsGroup(this.items, {this.title});
  final String? title;
  final List<SettingsItem> items;
}

class SettingsSection {
  const SettingsSection({
    required this.id,
    required this.title,
    required this.icon,
    required List<SettingsGroup> this._groups,
  }) : _build = null,
       listenable = null;

  /// Builds its groups again when [listenable] changes.
  const SettingsSection.watching({
    required this.id,
    required this.title,
    required this.icon,
    required Listenable this.listenable,
    required List<SettingsGroup> Function() groups,
  }) : _groups = null,
       _build = groups;

  final String id;
  final String title;
  final IconData icon;
  final Listenable? listenable;
  final List<SettingsGroup>? _groups;
  final List<SettingsGroup> Function()? _build;

  List<SettingsGroup> get groups => _build?.call() ?? _groups!;
}

Widget watch(Listenable listenable, WidgetBuilder builder) =>
    ShownListenableBuilder(listenable: listenable, builder: builder);

class SettingsSearchQuery extends InheritedWidget {
  const SettingsSearchQuery({
    super.key,
    required this.text,
    required super.child,
  });
  final String text;

  static String of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsSearchQuery>()?.text ??
      '';

  @override
  bool updateShouldNotify(SettingsSearchQuery oldWidget) =>
      text != oldWidget.text;
}

/// A row found by its other keywords marks nothing.
Widget _marked(BuildContext context, String text, TextStyle? style) {
  final query = SettingsSearchQuery.of(context).toLowerCase();
  final lower = text.toLowerCase();
  if (query.isEmpty || !lower.contains(query)) return Text(text, style: style);
  final mark = BoxDecoration(
    color: Theme.of(context).colorScheme.primary.withValues(alpha: .2),
    borderRadius: tightBorderRadius,
  );
  final spans = <InlineSpan>[];
  var start = 0;
  for (
    var at = lower.indexOf(query);
    at >= 0;
    at = lower.indexOf(query, start)
  ) {
    if (at > start) spans.add(TextSpan(text: text.substring(start, at)));
    spans.add(
      WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: DecoratedBox(
          decoration: mark,
          child: Text(text.substring(at, at + query.length), style: style),
        ),
      ),
    );
    start = at + query.length;
  }
  if (start < text.length) spans.add(TextSpan(text: text.substring(start)));
  return Text.rich(TextSpan(children: spans), style: style);
}

class SettingRow extends StatelessWidget {
  const SettingRow({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.onTap,
    this.subtitleColor,
    this.help,
    this.toggled,
  });
  final String title;
  final String? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final Color? subtitleColor;

  final String? help;

  /// Set when the row is a switch: the whole row is then one switch for the
  /// keyboard and screen readers, [trailing] only shows its state.
  final bool? toggled;

  Widget _label(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: _marked(context, title, TextRole.bodyStrong)),
          if (help != null) ...[
            const SizedBox(width: Gap.xs),
            ExcludeSemantics(
              excluding: toggled != null,
              child: HelpHint(message: help!),
            ),
          ],
        ],
      ),
      if (subtitle != null) ...[
        const SizedBox(height: Gap.xs),
        _marked(
          context,
          subtitle!,
          Theme.of(context).textTheme.bodySmall?.copyWith(color: subtitleColor),
        ),
      ],
    ],
  );

  @override
  Widget build(BuildContext context) {
    final switches = toggled != null;
    final label = _label(context);
    final trailing = switch (this.trailing) {
      final control? when switches => ExcludeSemantics(
        child: ExcludeFocus(child: control),
      ),
      final control? when onTap != null => RowActions(child: control),
      final control => control,
    };
    final row = InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: panelInset,
          vertical: Gap.md,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (trailing != null && constraints.maxWidth < 520) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (leading != null) ...[
                        leading!,
                        const SizedBox(width: Gap.lg),
                      ],
                      Expanded(child: label),
                    ],
                  ),
                  const SizedBox(height: Gap.md),
                  trailing,
                ],
              );
            }
            return Row(
              children: [
                if (leading != null) ...[
                  leading!,
                  const SizedBox(width: Gap.lg),
                ],
                Expanded(child: label),
                if (trailing != null) ...[
                  const SizedBox(width: Gap.xl),
                  trailing,
                ],
              ],
            );
          },
        ),
      ),
    );
    return switches
        ? MergeSemantics(
            child: Semantics(toggled: toggled, hint: help, child: row),
          )
        : row;
  }
}

/// Null [onChanged] holds it, such as while the system decides.
class SettingSwitch extends StatelessWidget {
  const SettingSwitch({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.help,
  });
  final String title;
  final String? subtitle;
  final String? help;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => SettingRow(
    title: title,
    subtitle: subtitle,
    help: help,
    toggled: value,
    onTap: switch (onChanged) {
      final changed? => () => changed(!value),
      null => null,
    },
    trailing: MelonSwitch(value: value, onChanged: onChanged),
  );
}

class SettingSlider extends StatelessWidget {
  const SettingSlider({
    super.key,
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.label,
    required this.onChanged,
    this.divisions,
    this.onChangeEnd,
    this.semanticFormatterCallback,
  });
  final String title;
  final String label;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;
  final SemanticFormatterCallback? semanticFormatterCallback;

  @override
  Widget build(BuildContext context) => SettingRow(
    title: title,
    trailing: SizedBox(
      width: 300,
      child: Row(
        children: [
          Expanded(
            child: Slider(
              padding: const EdgeInsets.symmetric(horizontal: Gap.sm),
              value: value.clamp(min, max),
              min: min,
              max: max,
              divisions: divisions,
              onChanged: onChanged,
              onChangeEnd: onChangeEnd,
              semanticFormatterCallback: semanticFormatterCallback,
            ),
          ),
          SizedBox(
            width: 52,
            child: Text(
              label,
              textAlign: TextAlign.right,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(fontFeatures: tabularFigures),
            ),
          ),
        ],
      ),
    ),
  );
}
