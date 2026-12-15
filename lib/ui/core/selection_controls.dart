import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../core/notices.dart';
import 'floating_surface.dart';
import 'motion.dart';
import 'press.dart';
import 'theme.dart';
import 'tone.dart';

class MelonSegmentedControl<T> extends StatefulWidget {
  const MelonSegmentedControl({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.allowDrag = false,
    this.semanticLabel,
    this.dense = false,
  });

  final Map<T, String> options;
  final T? value;
  final ValueChanged<T>? onChanged;
  final bool allowDrag;
  final String? semanticLabel;

  /// 28 high instead of 44, for a popover over the video.
  final bool dense;

  double get _height => dense ? 28 : 44;

  /// The gap round the thumb inside the track.
  double get _inset => dense ? 2 : 3;

  @override
  State<MelonSegmentedControl<T>> createState() =>
      _MelonSegmentedControlState<T>();
}

class _MelonSegmentedControlState<T> extends State<MelonSegmentedControl<T>> {
  final _focus = <T, FocusNode>{};
  double? _dragPosition;
  int? _dragTarget;
  bool _dragInside = true;

  @override
  void didUpdateWidget(covariant MelonSegmentedControl<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    for (final key in _focus.keys.toList()) {
      if (!widget.options.containsKey(key)) _focus.remove(key)!.dispose();
    }
    if (widget.onChanged == null ||
        oldWidget.options.length != widget.options.length) {
      _dragPosition = null;
      _dragTarget = null;
    }
  }

  @override
  void dispose() {
    for (final node in _focus.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _drag(Offset point, double width, bool rtl) {
    final inset = widget._inset;
    final segmentWidth = (width - 2 * inset) / widget.options.length;
    final physical = ((point.dx - inset) / segmentWidth - .5).clamp(
      0.0,
      widget.options.length - 1.0,
    );
    final target = ((point.dx - inset) / segmentWidth).floor().clamp(
      0,
      widget.options.length - 1,
    );
    setState(() {
      _dragInside =
          point.dy >= -12 &&
          point.dy <= widget._height + 12 &&
          point.dx >= -12 &&
          point.dx <= width + 12;
      _dragPosition = physical;
      _dragTarget = rtl ? widget.options.length - 1 - target : target;
    });
  }

  void _finishDrag({bool cancelled = false}) {
    final target = _dragTarget;
    final commit = !cancelled && _dragInside && target != null;
    setState(() {
      _dragPosition = null;
      _dragTarget = null;
    });
    if (commit) {
      final value = widget.options.keys.elementAt(target);
      if (value != widget.value) widget.onChanged?.call(value);
    }
  }

  /// Arrow keys, Home and End move the focus between segments.
  KeyEventResult _moveFocus(
    List<MapEntry<T, String>> entries,
    int index,
    KeyEvent event,
    bool rtl,
  ) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    var next = index;
    if (key == LogicalKeyboardKey.arrowLeft) {
      next += rtl ? 1 : -1;
    } else if (key == LogicalKeyboardKey.arrowRight) {
      next += rtl ? -1 : 1;
    } else if (key == LogicalKeyboardKey.home) {
      next = 0;
    } else if (key == LogicalKeyboardKey.end) {
      next = entries.length - 1;
    } else {
      return KeyEventResult.ignored;
    }
    _focus[entries[next.clamp(0, entries.length - 1)].key]?.requestFocus();
    return KeyEventResult.handled;
  }

  Widget _segments(List<MapEntry<T, String>> entries, int selected, bool rtl) =>
      Padding(
        padding: EdgeInsets.all(widget._inset),
        child: Row(
          children: [
            for (var i = 0; i < entries.length; i++)
              Expanded(
                child: _Segment(
                  label: entries[i].value,
                  selected: selected == i,
                  radius: _thumbRadius,
                  focusNode: _focus.putIfAbsent(entries[i].key, FocusNode.new),
                  onKeyEvent: (_, event) => _moveFocus(entries, i, event, rtl),
                  onTap: widget.onChanged == null
                      ? null
                      : () {
                          if (widget.value != entries[i].key) {
                            widget.onChanged!(entries[i].key);
                          }
                        },
                ),
              ),
          ],
        ),
      );

  BorderRadius get _thumbRadius =>
      insetRadius(controlBorderRadius, widget._inset);

  @override
  Widget build(BuildContext context) {
    if (widget.options.isEmpty) return const SizedBox.shrink();
    final entries = widget.options.entries.toList();
    final selected = entries.indexWhere((e) => e.key == widget.value);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final draggable = widget.allowDrag && widget.onChanged != null;
    return Semantics(
      label: widget.semanticLabel,
      container: true,
      explicitChildNodes: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final inset = widget._inset;
          final width = constraints.hasBoundedWidth
              ? constraints.maxWidth
              : entries.length * 84.0 + 2 * inset;
          final segmentWidth = (width - 2 * inset) / entries.length;
          final physical = selected < 0
              ? 0
              : rtl
              ? entries.length - 1 - selected
              : selected;
          return GestureDetector(
            onHorizontalDragStart: draggable
                ? (details) => _drag(details.localPosition, width, rtl)
                : null,
            onHorizontalDragUpdate: draggable
                ? (details) => _drag(details.localPosition, width, rtl)
                : null,
            onHorizontalDragEnd: draggable ? (_) => _finishDrag() : null,
            onHorizontalDragCancel: draggable
                ? () => _finishDrag(cancelled: true)
                : null,
            // The track is filled like the fields and filter buttons beside
            // it; the thumb is lighter than the track in either theme.
            child: Material(
              color: Theme.of(context).colorScheme.surfaceContainerHigh,
              borderRadius: controlBorderRadius,
              child: SizedBox(
                width: width,
                height: widget._height,
                child: Stack(
                  children: [
                    if (selected >= 0 || _dragPosition != null)
                      _SegmentIndicator(
                        key: const ValueKey('selection-indicator'),
                        dragging: _dragPosition != null,
                        left:
                            inset +
                            (_dragPosition ?? physical.toDouble()) *
                                segmentWidth,
                        inset: inset,
                        width: segmentWidth,
                        radius: _thumbRadius,
                      ),
                    _segments(entries, selected, rtl),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The thumb under the selected segment: raised off the track on a close
/// shadow, lit along its top in the dark theme. It glides to a new segment
/// on a spring, follows a drag at once and gives a little while dragged.
class _SegmentIndicator extends StatelessWidget {
  const _SegmentIndicator({
    super.key,
    required this.dragging,
    required this.left,
    required this.inset,
    required this.width,
    required this.radius,
  });
  final bool dragging;
  final double left;
  final double inset;
  final double width;
  final BorderRadius radius;

  @override
  Widget build(BuildContext context) {
    final surfaces = surfacesOf(context);
    return AnimatedPositioned(
      duration: dragging ? Duration.zero : motionDuration(context, 300),
      curve: MotionCurves.selection,
      left: left,
      top: inset,
      bottom: inset,
      width: width,
      child: AnimatedScale(
        scale: dragging ? .97 : 1,
        duration: motionDuration(context, dragging ? 90 : 220),
        curve: dragging ? MotionCurves.press : MotionCurves.standard,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: surfaces.raised,
            borderRadius: radius,
            boxShadow: controlShadows(context),
          ),
          child: CustomPaint(
            foregroundPainter: EdgeLight(
              color: surfaces.edgeLight,
              radius: radius,
              depth: 8,
            ),
          ),
        ),
      ),
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment({
    required this.label,
    required this.selected,
    required this.radius,
    required this.focusNode,
    required this.onKeyEvent,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final BorderRadius radius;
  final FocusNode focusNode;
  final FocusOnKeyEventCallback onKeyEvent;

  /// Null when the control is disabled.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Focus(
      canRequestFocus: false,
      onKeyEvent: onKeyEvent,
      child: Semantics(
        selected: selected,
        inMutuallyExclusiveGroup: true,
        button: true,
        child: InkWell(
          focusNode: focusNode,
          onTap: onTap,
          borderRadius: radius,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: AnimatedDefaultTextStyle(
                duration: motionDuration(context, 140),
                curve: MotionCurves.fade,
                style: Theme.of(context).textTheme.labelMedium!.copyWith(
                  color: onTap == null
                      ? scheme.onSurfaceVariant.withValues(alpha: .5)
                      : selected
                      ? surfacesOf(context).onRaised
                      : scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w400,
                ),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class MelonChoiceMenu<T> extends StatelessWidget {
  const MelonChoiceMenu({
    super.key,
    required this.options,
    required this.value,
    required this.onSelected,
    this.icon,
    this.label,
    this.tooltip,
  });

  final Map<T, String> options;
  final T value;
  final ValueChanged<T>? onSelected;
  final IconData? icon;
  final String? label;
  final String? tooltip;

  @override
  Widget build(BuildContext context) => MelonMenuAnchor(
    crossAxisUnconstrained: false,
    menuChildren: [
      for (final entry in options.entries)
        MenuItemButton(
          onPressed: onSelected == null ? null : () => onSelected!(entry.key),
          leadingIcon: SizedBox.square(
            dimension: 18,
            child: entry.key == value
                ? Icon(
                    Icons.check_rounded,
                    size: 17,
                    color: Theme.of(context).colorScheme.primary,
                  )
                : null,
          ),
          child: Text(entry.value),
        ),
    ],
    builder: (context, controller, _) => Tooltip(
      message: tooltip ?? label ?? options[value] ?? '',
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          textStyle: appFont.copyWith(
            fontSize: FontSize.body,
            fontWeight: FontWeight.w400,
          ),
        ),
        onPressed: onSelected == null
            ? null
            : () => controller.isOpen ? controller.close() : controller.open(),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 16),
              const SizedBox(width: Gap.sm),
            ],
            Flexible(
              child: Text(
                label ?? options[value] ?? '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: Gap.sm),
            ExpandChevron(open: controller.isOpen, size: 17),
          ],
        ),
      ),
    ),
  );
}

/// A choice as a small rounded button: [icon], [label], then [count]
/// quieter, filled when [selected]. [tinted] fills it while unselected too
/// and makes it [tintedHeight] tall, for chips on a menu or panel rather
/// than in a toolbar. Its fill and label fade between states, and it gives
/// a little under a press.
class MelonChip extends StatefulWidget {
  const MelonChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onPressed,
    this.count,
    this.icon,
    this.tinted = false,
    this.tooltip,
  });
  final String label;
  final String? count;
  final String? tooltip;
  final IconData? icon;
  final bool selected;
  final bool tinted;

  /// Null disables it, dimmed.
  final VoidCallback? onPressed;

  static const height = 32.0;
  static const tintedHeight = 28.0;

  @override
  State<MelonChip> createState() => _MelonChipState();
}

class _MelonChipState extends State<MelonChip> {
  final _states = WidgetStatesController();

  @override
  void dispose() {
    _states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final MelonChip(:selected, :tinted, :count, :icon) = widget;
    final enabled = widget.onPressed != null;
    final ink = !enabled
        ? scheme.onSurface.withValues(alpha: .38)
        : selected
        ? scheme.onPrimaryContainer
        : scheme.onSurface;
    final duration = motionDuration(context, 140);
    final chip = Semantics(
      button: true,
      selected: selected,
      child: PressScale(
        states: _states,
        enabled: enabled,
        child: AnimatedContainer(
          duration: duration,
          curve: MotionCurves.fade,
          decoration: BoxDecoration(
            color: selected
                ? scheme.primaryContainer
                : tinted
                ? scheme.surfaceContainer
                : scheme.surfaceContainer.withValues(alpha: 0),
            borderRadius: controlBorderRadius,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              statesController: _states,
              onTap: widget.onPressed,
              borderRadius: controlBorderRadius,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: tinted ? MelonChip.tintedHeight : MelonChip.height,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: AnimatedDefaultTextStyle(
                    duration: duration,
                    curve: MotionCurves.fade,
                    style: appFont.copyWith(
                      fontSize: FontSize.body,
                      color: ink,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (icon != null) ...[
                          Icon(icon, size: 16, color: ink),
                          const SizedBox(width: 6),
                        ],
                        Text(widget.label),
                        if (count != null) ...[
                          const SizedBox(width: 6),
                          Text(
                            count,
                            style: TextStyle(
                              fontSize: FontSize.small,
                              color: selected || !enabled
                                  ? ink
                                  : scheme.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final tooltip = widget.tooltip;
    return tooltip == null ? chip : Tooltip(message: tooltip, child: chip);
  }
}

class MelonFilterOption<T> {
  const MelonFilterOption(
    this.value,
    this.label, {
    this.detail,
    this.detailColor,
    this.subtitle,
    this.enabled = true,
    this.more = const [],
    this.mixed = false,
    this.help,
  });
  final T value;
  final String label;
  final String? detail;

  /// What the option means, behind a question mark after [label].
  final String? help;

  /// Unselected with some of the choices it stands for selected.
  final bool mixed;

  /// A second line under [label], such as what a group's files are like;
  /// a menu with one is wider.
  final String? subtitle;
  final Color? detailColor;
  final bool enabled;

  /// Finer choices shown in a row under the grid once this one is picked,
  /// such as a year's quarters.
  final List<MelonFilterOption<T>> more;
}

class MelonFilterSection<T> {
  const MelonFilterSection(this.options, {this.title});
  final String? title;
  final List<MelonFilterOption<T>> options;
}

/// Multi-select filter: a compact button that opens a checklist and stays open
/// while toggling. [active] fills the button so applied filters stand out.
/// Without [multiple] it picks one option, marked by a check, and closes.
class MelonFilterMenu<T> extends StatefulWidget {
  const MelonFilterMenu({
    super.key,
    required this.label,
    required this.sections,
    required this.selected,
    required this.onToggle,
    this.active,
    this.summary,
    this.icon,
    this.warning = false,
    this.tooltip,
    this.actions = const [],
    this.compact = false,
    this.multiple = true,
    this.columns = 1,
    this.panel,
    this.finerHint,
  });

  final String label;
  final List<MelonFilterSection<T>> sections;
  final Set<T> selected;
  final void Function(T value, bool selected) onToggle;

  /// Defaults to "anything selected".
  final bool? active;

  /// Shown after the label when active, e.g. "1080p" or "2 项".
  final String? summary;
  final IconData? icon;
  final bool warning;
  final String? tooltip;

  /// Menu footer actions such as "清除".
  final List<(String, VoidCallback)> actions;

  /// Text-only trigger for use inside a field.
  final bool compact;
  final bool multiple;

  /// Options per row, for long lists of short names.
  final int columns;

  /// Menu content in place of [sections], such as options the user orders.
  final Widget? panel;

  /// Under a grid with finer choices until an option holding some is
  /// picked, saying how to reach them.
  final String? finerHint;

  @override
  State<MelonFilterMenu<T>> createState() => _MelonFilterMenuState<T>();
}

class _MelonFilterMenuState<T> extends State<MelonFilterMenu<T>> {
  final _menu = MenuController();
  bool _open = false;

  /// The option whose finer choices show under the grid: the one last
  /// picked while the menu is open, else the one holding the selection.
  T? _finerOf;

  void _pick(T value) {
    widget.onToggle(value, !widget.selected.contains(value));
    if (!widget.multiple) _menu.close();
  }

  /// Picks an option with finer choices and keeps the menu open on them.
  void _pickHolder(T value) {
    setState(() => _finerOf = value);
    widget.onToggle(value, !widget.selected.contains(value));
  }

  MelonFilterOption<T>? _finerHolder() {
    final holders = [
      for (final section in widget.sections)
        for (final option in section.options)
          if (option.more.isNotEmpty) option,
    ];
    return holders.where((option) => option.value == _finerOf).firstOrNull ??
        holders
            .where(
              (option) =>
                  widget.selected.contains(option.value) ||
                  option.more.any(
                    (finer) => widget.selected.contains(finer.value),
                  ),
            )
            .firstOrNull;
  }

  List<Widget> _buildMenuChildren({
    required bool cells,
    required double width,
    required bool described,
  }) {
    if (!_open) return const [];
    Widget item(MelonFilterOption<T> option) => _FilterMenuItem<T>(
      option: option,
      selected: widget.selected,
      multiple: widget.multiple,
      wide: widget.columns == 1,
      described: described,
      onToggle: widget.onToggle,
    );
    return [
      ?widget.panel,
      if (widget.panel == null)
        for (final (index, section) in widget.sections.indexed) ...[
          if (index > 0)
            const Divider(height: 9, indent: Gap.sm, endIndent: Gap.sm),
          if (section.title case final title?) _FilterSectionTitle(title),
          if (widget.columns == 1)
            for (final option in section.options) item(option)
          else
            for (var i = 0; i < section.options.length; i += widget.columns)
              Row(
                children: [
                  for (final option
                      in section.options.skip(i).take(widget.columns))
                    SizedBox(
                      width: width,
                      child: cells
                          ? Padding(
                              padding: const EdgeInsets.all(2),
                              child: _FilterMenuCell<T>(
                                option: option,
                                selected: widget.selected,
                                width: width,
                                onPick: option.more.isEmpty
                                    ? _pick
                                    : _pickHolder,
                              ),
                            )
                          : item(option),
                    ),
                ],
              ),
        ],
      if (_finer(cells) case final finer?) ...[
        const Divider(height: 9, indent: Gap.sm, endIndent: Gap.sm),
        finer,
      ],
      if (widget.actions.isNotEmpty) ...[
        const Divider(height: 9, indent: Gap.sm, endIndent: Gap.sm),
        _FilterMenuActions(widget.actions),
      ],
    ];
  }

  /// Under the grid: the finer choices of the option holding them, or how
  /// to reach them.
  Widget? _finer(bool cells) {
    if (!cells) return null;
    if (_finerHolder() case final holder?) {
      return _FinerRow<T>(
        holder: holder,
        selected: widget.selected,
        onPick: _pick,
      );
    }
    return switch (widget.finerHint) {
      final hint? => _FilterSectionTitle(hint),
      null => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final on = widget.active ?? widget.selected.isNotEmpty;
    // Options with finer choices sit in a grid of centred cells, the finer
    // choices in a row under it.
    final cells = widget.sections.any(
      (section) => section.options.any((option) => option.more.isNotEmpty),
    );
    final width = cells ? 120.0 : 112.0;
    final described = widget.sections.any(
      (section) => section.options.any((option) => option.subtitle != null),
    );
    return MelonMenuAnchor(
      controller: _menu,
      crossAxisUnconstrained: false,
      onOpen: () {
        if (!_open) {
          setState(() {
            _open = true;
            _finerOf = null;
          });
        }
      },
      onClose: () {
        if (_open) setState(() => _open = false);
      },
      maxWidth: widget.columns > 1
          ? widget.columns * width + 10
          : described
          ? 460
          : 360,
      menuChildren: _buildMenuChildren(
        cells: cells,
        width: width,
        described: described,
      ),
      builder: (context, controller, _) => _FilterMenuButton(
        controller: controller,
        text: on && widget.summary != null
            ? '${widget.label} ${widget.summary}'
            : widget.label,
        icon: widget.icon,
        warning: widget.warning,
        on: on,
        compact: widget.compact,
        tooltip: widget.tooltip,
      ),
    );
  }
}

class _FilterSectionTitle extends StatelessWidget {
  const _FilterSectionTitle(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Gap.md, Gap.sm, Gap.md, 2),
    child: Text(
      title,
      style: Theme.of(context).textTheme.bodySmall
          ?.copyWith(fontSize: FontSize.small),
    ),
  );
}

/// Footer actions of a [MelonFilterMenu], such as "清除".
class _FilterMenuActions extends StatelessWidget {
  const _FilterMenuActions(this.actions);
  final List<(String, VoidCallback)> actions;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.end,
    children: [
      for (final (text, action) in actions)
        TextButton(onPressed: action, child: Text(text)),
    ],
  );
}

/// One row of a [MelonFilterMenu]'s list: its mark, label and detail.
class _FilterMenuItem<T> extends StatelessWidget {
  const _FilterMenuItem({
    required this.option,
    required this.selected,
    required this.multiple,
    required this.wide,
    required this.described,
    required this.onToggle,
  });
  final MelonFilterOption<T> option;
  final Set<T> selected;
  final bool multiple;

  /// One option per row, which keeps the row at least 200 wide.
  final bool wide;
  final bool described;
  final void Function(T value, bool selected) onToggle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall;
    final value = selected.contains(option.value);
    return MenuItemButton(
      closeOnActivate: !multiple,
      style: ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(wide ? 200 : 0, 38)),
      ),
      onPressed: option.enabled || selected.contains(option.value)
          ? () => onToggle(option.value, !selected.contains(option.value))
          : null,
      leadingIcon: multiple
          ? FilterCheck(value, mixed: option.mixed)
          : SizedBox.square(
              dimension: 16,
              child: value
                  ? Icon(Icons.check_rounded, size: 16, color: scheme.primary)
                  : null,
            ),
      trailingIcon: option.detail == null
          ? null
          : Padding(
              padding: const EdgeInsets.only(left: Gap.lg),
              child: Text(
                option.detail!,
                style: small?.copyWith(
                  color: option.detailColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: described ? 320 : 220),
        child: _FilterOptionLabel(option),
      ),
    );
  }
}

/// An option's label, with its help behind a question mark or its subtitle
/// on a second line.
class _FilterOptionLabel extends StatelessWidget {
  const _FilterOptionLabel(this.option);
  final MelonFilterOption<Object?> option;

  @override
  Widget build(BuildContext context) {
    final subtitle = option.subtitle;
    if (subtitle == null && option.help != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              option.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: Gap.xs),
          Tooltip(
            message: option.help,
            child: Icon(
              Icons.help_outline_rounded,
              size: 15,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    }
    if (subtitle == null) {
      return Text(option.label, maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Gap.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(option.label, maxLines: 1, overflow: TextOverflow.ellipsis),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(fontSize: FontSize.small),
          ),
        ],
      ),
    );
  }
}

/// A centred cell of a [MelonFilterMenu]'s grid. One with finer choices
/// keeps the menu open when picked and shows them in a row under the grid,
/// rather than in a submenu that would cover the cells below; its label
/// takes the accent while one of them is picked.
class _FilterMenuCell<T> extends StatelessWidget {
  const _FilterMenuCell({
    required this.option,
    required this.selected,
    required this.width,
    required this.onPick,
  });
  final MelonFilterOption<T> option;
  final Set<T> selected;
  final double width;
  final ValueChanged<T> onPick;

  @override
  Widget build(BuildContext context) {
    final on = selected.contains(option.value);
    final picked = option.more.any((finer) => selected.contains(finer.value));
    return MenuItemButton(
      closeOnActivate: option.more.isEmpty,
      // Grid cells sit Gap.xs + 2 inside the panel.
      style: _pillStyle(
        Theme.of(context).colorScheme,
        on,
        insetRadius(panelBorderRadius, Gap.xs + 2),
        picked: picked,
      ),
      onPressed: () => onPick(option.value),
      child: _CentredLabel(option.label, width: width - 4),
    );
  }
}

/// The finer choices of [holder] under a [MelonFilterMenu]'s grid, such as
/// a year's quarters, after its label.
class _FinerRow<T> extends StatelessWidget {
  const _FinerRow({
    required this.holder,
    required this.selected,
    required this.onPick,
  });
  final MelonFilterOption<T> holder;
  final Set<T> selected;
  final ValueChanged<T> onPick;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.md, 0, 2, 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              holder.label,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          for (final finer in holder.more)
            Padding(
              padding: const EdgeInsets.all(2),
              child: MenuItemButton(
                style: _pillStyle(
                  scheme,
                  selected.contains(finer.value),
                  insetRadius(panelBorderRadius, Gap.xs + 2),
                ),
                onPressed: () => onPick(finer.value),
                child: _CentredLabel(finer.label, width: 56),
              ),
            ),
        ],
      ),
    );
  }
}

ButtonStyle _pillStyle(
  ColorScheme scheme,
  bool on,
  BorderRadius radius, {
  bool picked = false,
}) => ButtonStyle(
  padding: const WidgetStatePropertyAll(EdgeInsets.zero),
  minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
  backgroundColor: on ? WidgetStatePropertyAll(scheme.primaryContainer) : null,
  foregroundColor: on || picked
      ? WidgetStatePropertyAll(on ? scheme.onPrimaryContainer : scheme.primary)
      : null,
  shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: radius)),
);

/// A choice's label, the same weight selected or not, so the text never
/// shifts as it is picked.
class _CentredLabel extends StatelessWidget {
  const _CentredLabel(this.label, {required this.width});
  final String label;
  final double width;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: Center(child: Text(label)),
  );
}

/// The button opening a [MelonFilterMenu], filled when [on].
class _FilterMenuButton extends StatelessWidget {
  const _FilterMenuButton({
    required this.controller,
    required this.text,
    required this.icon,
    required this.warning,
    required this.on,
    required this.compact,
    required this.tooltip,
  });
  final MenuController controller;
  final String text;
  final IconData? icon;
  final bool warning;
  final bool on;
  final bool compact;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    void toggle() => controller.isOpen ? controller.close() : controller.open();
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 16),
          const SizedBox(width: Gap.sm),
        ],
        Flexible(
          child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        if (warning) ...[
          const SizedBox(width: Gap.xs),
          Icon(
            toneIcon(NoticeTone.warning),
            size: 15,
            color: toneColor(context, NoticeTone.warning),
          ),
        ],
        const SizedBox(width: Gap.xs),
        ExpandChevron(open: controller.isOpen, size: 17),
      ],
    );
    return Tooltip(
      message: tooltip ?? '',
      child: compact
          ? TextButton(
              style: TextButton.styleFrom(
                foregroundColor: on ? scheme.primary : scheme.onSurfaceVariant,
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: Gap.md),
              ),
              onPressed: toggle,
              child: content,
            )
          : TextButton(
              style: filterButtonStyle(scheme, on: on),
              onPressed: toggle,
              child: content,
            ),
    );
  }
}

/// A button among a row of filters, such as [MelonFilterMenu]'s or a
/// filter of its own: filled, in the primary container while [on].
ButtonStyle filterButtonStyle(ColorScheme scheme, {required bool on}) =>
    TextButton.styleFrom(
      backgroundColor: on
          ? scheme.primaryContainer
          : scheme.surfaceContainerHigh,
      foregroundColor: on ? scheme.onPrimaryContainer : scheme.onSurface,
      minimumSize: const Size(0, 36),
      padding: const EdgeInsets.symmetric(horizontal: Gap.md),
      textStyle: appFont.copyWith(
        fontSize: FontSize.body,
        fontWeight: FontWeight.w400,
      ),
    );

/// The check box of a multi-select filter option; [mixed] marks one whose
/// choices are partly selected.
class FilterCheck extends StatelessWidget {
  const FilterCheck(this.value, {super.key, this.mixed = false});
  final bool value;
  final bool mixed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final value = this.value || mixed;
    return AnimatedContainer(
      duration: motionDuration(context, 120),
      width: 16,
      height: 16,
      decoration: BoxDecoration(
        color: value ? scheme.primary : Colors.transparent,
        borderRadius: tightBorderRadius,
        border: Border.all(
          color: value ? scheme.primary : scheme.onSurfaceVariant,
          width: 1.5,
        ),
      ),
      child: AnimatedScale(
        scale: value ? 1 : 0,
        duration: motionDuration(context, 160),
        curve: value ? MotionCurves.gentleBounce : MotionCurves.exitForward,
        child: Icon(
          mixed && !this.value ? Icons.remove_rounded : Icons.check_rounded,
          size: 12,
          color: scheme.onPrimary,
        ),
      ),
    );
  }
}

/// A [MenuAnchor] whose panel settles in from just above as it fades in,
/// instead of appearing at once. It draws the panel itself: MenuAnchor's own
/// can only open with Material's 500 ms unfolding. MenuAnchor removes a
/// closed panel at once, so a picture of it fades out in its place, as a
/// context menu does.
class MelonMenuAnchor extends StatefulWidget {
  const MelonMenuAnchor({
    super.key,
    required this.menuChildren,
    required this.builder,
    this.controller,
    this.crossAxisUnconstrained = true,
    this.alignmentOffset = Offset.zero,
    this.maxWidth,
    this.maxHeight = 440,
    this.footer,
    this.onOpen,
    this.onClose,
  });
  final List<Widget> menuChildren;
  final MenuAnchorChildBuilder builder;
  final MenuController? controller;
  final bool crossAxisUnconstrained;
  final Offset alignmentOffset;
  final double? maxWidth;

  /// Taller content scrolls inside the panel.
  final double maxHeight;

  /// Stays at the foot of the panel while [menuChildren] scroll above it,
  /// such as the buttons that apply a choice.
  final Widget? footer;
  final VoidCallback? onOpen;
  final VoidCallback? onClose;

  /// Room around the panel for its shadow, which MenuAnchor's own scroll
  /// view would clip; the anchor offset takes it back out.
  static const _margin = EdgeInsets.fromLTRB(14, 6, 14, 20);

  @override
  State<MelonMenuAnchor> createState() => _MelonMenuAnchorState();
}

class _MelonMenuAnchorState extends State<MelonMenuAnchor> {
  final _panel = GlobalKey<_MenuPanelState>();

  /// Lays a picture of the panel just closed over where it was and fades it
  /// out. MenuAnchor calls onClose before the panel leaves the screen.
  void _fadeOut() {
    final panel = _panel.currentState;
    final shot = panel?.snapshot();
    if (panel == null || shot == null) return;
    final overlay = Overlay.of(context, rootOverlay: true);
    final origin = (overlay.context.findRenderObject()! as RenderBox)
        .globalToLocal(shot.rect.topLeft);
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _MenuGhost(
        image: shot.image,
        rect: origin & shot.rect.size,
        direction: panel._direction,
        alignment: panel._alignment,
        onDone: () {
          entry
            ..remove()
            ..dispose();
          shot.image.dispose();
        },
      ),
    );
    overlay.insert(entry);
  }

  @override
  Widget build(BuildContext context) {
    const margin = MelonMenuAnchor._margin;
    final maxWidth = widget.maxWidth;
    return MenuAnchor(
      controller: widget.controller,
      crossAxisUnconstrained: widget.crossAxisUnconstrained,
      clipBehavior: Clip.none,
      alignmentOffset: widget.alignmentOffset - Offset(margin.left, margin.top),
      onOpen: widget.onOpen,
      onClose: () {
        _fadeOut();
        widget.onClose?.call();
      },
      style: MenuStyle(
        // The panel below draws the menu; the theme's own outline would
        // ring the margin round it.
        shape: const WidgetStatePropertyAll(RoundedRectangleBorder()),
        backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
        shadowColor: const WidgetStatePropertyAll(Colors.transparent),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(0),
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        maximumSize: WidgetStatePropertyAll(
          Size(
            maxWidth == null ? double.infinity : maxWidth + margin.horizontal,
            double.infinity,
          ),
        ),
      ),
      menuChildren: [
        _MenuPanel(
          key: _panel,
          margin: margin,
          maxHeight: widget.maxHeight,
          footer: widget.footer,
          // Read when the menu opens: by then the anchor may have scrolled.
          anchor: () => mounted ? _anchorOf(context) : null,
          children: widget.menuChildren,
        ),
      ],
      builder: widget.builder,
    );
  }

  static Rect? _anchorOf(BuildContext context) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }
}

/// The picture of a closed [MelonMenuAnchor] panel, leaving as a context
/// menu does: 120 ms back toward its anchor, 100 ms fading under reduced
/// motion. It takes no pointer.
class _MenuGhost extends StatefulWidget {
  const _MenuGhost({
    required this.image,
    required this.rect,
    required this.direction,
    required this.alignment,
    required this.onDone,
  });
  final ui.Image image;
  final Rect rect;
  final MotionDirection direction;
  final Alignment alignment;
  final VoidCallback onDone;

  @override
  State<_MenuGhost> createState() => _MenuGhostState();
}

class _MenuGhostState extends State<_MenuGhost>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, value: 1);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller.isAnimating || _controller.isDismissed) return;
    _controller.reverseDuration = Duration(
      milliseconds: motionReduced(context) ? 100 : 120,
    );
    unawaited(_controller.reverse().whenComplete(widget.onDone));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Positioned.fromRect(
    rect: widget.rect,
    child: IgnorePointer(
      child: DirectionalEntrance(
        animation: _controller,
        direction: widget.direction,
        alignment: widget.alignment,
        child: RawImage(
          image: widget.image,
          width: widget.rect.width,
          height: widget.rect.height,
          fit: BoxFit.fill,
        ),
      ),
    ),
  );
}

class _MenuPanel extends StatefulWidget {
  const _MenuPanel({
    super.key,
    required this.margin,
    required this.maxHeight,
    required this.footer,
    required this.anchor,
    required this.children,
  });
  final EdgeInsets margin;
  final double maxHeight;
  final Widget? footer;
  final Rect? Function() anchor;
  final List<Widget> children;

  @override
  State<_MenuPanel> createState() => _MenuPanelState();
}

class _MenuPanelState extends State<_MenuPanel> {
  bool _resolved = false;
  MotionDirection _direction = MotionDirection.down;
  Alignment _alignment = Alignment.topLeft;
  final GlobalKey _boundary = GlobalKey();

  /// Set once a frame has painted the panel, which a picture needs.
  bool _painted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _painted = true);
  }

  /// The panel as last painted and where it sits in the window; null when
  /// it is not on screen yet. A debug build skips a panel waiting to
  /// repaint, which it may not picture.
  ({ui.Image image, Rect rect})? snapshot() {
    final box = _boundary.currentContext?.findRenderObject();
    if (!_painted ||
        box is! RenderRepaintBoundary ||
        !box.attached ||
        !box.hasSize) {
      return null;
    }
    if (kDebugMode && box.debugNeedsPaint) return null;
    return (
      image: box.toImageSync(
        pixelRatio: MediaQuery.devicePixelRatioOf(context),
      ),
      rect: box.localToGlobal(Offset.zero) & box.size,
    );
  }

  /// Which way the panel grows, settled once as it opens: up when the
  /// anchor sits low, from the right when it sits at the right edge.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_resolved) return;
    _resolved = true;
    final window = MediaQuery.sizeOf(context);
    final rect = widget.anchor();
    if (rect == null || window.isEmpty) return;
    final below = window.height - rect.bottom;
    final up = below < 220 && rect.top > below;
    final right =
        window.width - rect.left < 240 && rect.right > window.width * 0.5;
    _direction = up ? MotionDirection.up : MotionDirection.down;
    _alignment = Alignment(right ? 1 : -1, up ? 1 : -1);
  }

  @override
  Widget build(BuildContext context) {
    final style = MenuTheme.of(context).style!;
    final none = <WidgetState>{};
    final list = SingleChildScrollView(
      padding: style.padding!.resolve(none),
      child: MotionAppear(
        offset: _direction == MotionDirection.up ? -4 : 4,
        milliseconds: 200,
        delay: 25,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: widget.children,
        ),
      ),
    );
    final footer = widget.footer;
    // A footer must stay in sight, so the panel also fits the window rather
    // than leaving MenuAnchor to scroll it whole.
    final maxHeight = footer == null
        ? widget.maxHeight
        : math.min(
            widget.maxHeight,
            math.max(
              160.0,
              MediaQuery.sizeOf(context).height - widget.margin.vertical - 32,
            ),
          );
    // Pictured as it closes, shadow included.
    return RepaintBoundary(
      key: _boundary,
      child: Padding(
        padding: widget.margin,
        child: MotionToggle(
          shown: true,
          appear: true,
          enter: 230,
          exit: 230,
          builder: (context, animation, child) => DirectionalEntrance(
            animation: animation,
            direction: _direction,
            alignment: _alignment,
            child: child!,
          ),
          child: FloatingSurface(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: footer == null
                  ? list
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Its own Material keeps the hover of a row
                        // scrolled half under the footer from showing
                        // through it: ink paints on the nearest Material.
                        Flexible(
                          child: Material(
                            type: MaterialType.transparency,
                            clipBehavior: Clip.hardEdge,
                            child: list,
                          ),
                        ),
                        footer,
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
