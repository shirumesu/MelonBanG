import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/release_traits.dart';
import '../../features/playback/playback_preferences.dart';
import '../core/floating_surface.dart';
import '../core/scroll_edge_fade.dart';
import '../core/selection_controls.dart';
import '../core/theme.dart';

/// The release group filter's menu: the preferred groups in their order, then
/// the others by result count. Dragging a group across the line, or within the
/// preferred ones, sets the preference and its order; hovering offers the same
/// as text. Names are compared as the filter compares them, so a preferred 喵萌
/// stands for 喵萌奶茶屋 with its results.
class GroupFilterPanel extends StatefulWidget {
  const GroupFilterPanel({
    super.key,
    required this.prefs,
    required this.names,
    required this.counts,
    required this.selected,
    required this.onToggle,
    required this.onSelect,
  });
  final PlaybackPreferences prefs;

  /// The most common first.
  final List<String> names;
  final Map<String, int> counts;
  final Set<String> selected;
  final void Function(String name, bool selected) onToggle;

  /// Replaces the whole selection.
  final ValueChanged<Set<String>> onSelect;

  @override
  State<GroupFilterPanel> createState() => _GroupFilterPanelState();
}

class _GroupFilterPanelState extends State<GroupFilterPanel> {
  static const _line = '\u0000line';
  static const _rowHeight = 38.0;

  /// Leaves room in the menu for the caption, the last row and its 清除.
  static const _listHeight = 300.0;

  /// For the result count or the preference button in its place, so a name
  /// keeps its width on hover.
  static const _sideWidth = 68.0;

  /// The rows under the pointer and the keyboard: either offers its
  /// preference button.
  String? hovered;
  String? focused;

  void prefer(List<String> preferred) =>
      widget.prefs.setPreferredGroups(preferred);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.prefs,
    builder: (context, _) {
      final preferred = widget.prefs.preferredGroups;
      final others = [
        for (final name in widget.names)
          if (!groupsMatch([name], preferred)) name,
      ];
      final rows = [...preferred, _line, ...others];
      final onlyPreferred =
          preferred.isNotEmpty &&
          preferred.every(_selected) &&
          widget.selected.every((name) => groupsMatch([name], preferred));
      return SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Caption(
              preferred.isEmpty ? '偏好：拖到这条线上方的字幕组优先推荐' : '偏好：优先推荐，拖动调整顺序',
            ),
            SizedBox(
              height: math.min(rows.length * _rowHeight + 8, _listHeight),
              child: ScrollEdgeFade(
                color: menuSurface(context),
                child: _list(rows, preferred, others),
              ),
            ),
            const Divider(height: Gap.sm, indent: Gap.sm, endIndent: Gap.sm),
            _OnlyPreferredRow(
              on: onlyPreferred,
              onTap: preferred.isEmpty
                  ? null
                  : () => widget.onSelect(
                      onlyPreferred ? const {} : preferred.toSet(),
                    ),
            ),
          ],
        ),
      );
    },
  );

  Widget _list(
    List<String> rows,
    List<String> preferred,
    List<String> others,
  ) => ReorderableListView.builder(
    buildDefaultDragHandles: false,
    proxyDecorator: (child, index, animation) => MouseRegion(
      cursor: SystemMouseCursors.grabbing,
      child: FloatingSurface(borderRadius: controlBorderRadius, child: child),
    ),
    itemCount: rows.length,
    onReorderItem: (from, to) {
      final order = [...rows];
      order.insert(to, order.removeAt(from));
      prefer(order.takeWhile((name) => name != _line).toList());
    },
    itemBuilder: (context, index) => rows[index] == _line
        ? Column(
            key: const ValueKey(_line),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Divider(height: Gap.sm, indent: Gap.sm, endIndent: Gap.sm),
              _Caption(others.isEmpty ? '没有其他字幕组' : '其他字幕组'),
            ],
          )
        : _row(index, rows[index], preferred),
  );

  /// Alt+↑ and Alt+↓ move a preferred group, as in Settings.
  KeyEventResult _moveByKey(KeyEvent event, int index) {
    if (event is KeyUpEvent || !HardwareKeyboard.instance.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final to = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => index - 1,
      LogicalKeyboardKey.arrowDown => index + 1,
      _ => null,
    };
    if (to == null) return KeyEventResult.ignored;
    final order = [...widget.prefs.preferredGroups];
    if (to >= 0 && to < order.length) {
      order.insert(to, order.removeAt(index));
      prefer(order);
    }
    return KeyEventResult.handled;
  }

  bool _selected(String name) => groupsMatch(widget.selected, [name]);

  int _count(String name) => widget.counts.entries
      .where((entry) => groupsMatch([entry.key], [name]))
      .fold(0, (sum, entry) => sum + entry.value);

  Widget _row(int index, String name, List<String> preferred) {
    final isPreferred = index < preferred.length;
    final count = _count(name);
    final on = _selected(name);
    return MouseRegion(
      key: ValueKey(name),
      onEnter: (_) => setState(() => hovered = name),
      onExit: (_) => setState(() {
        if (hovered == name) hovered = null;
      }),
      // Round the row and its button, so focus on either keeps the button
      // shown and Alt+arrows working.
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) =>
            isPreferred ? _moveByKey(event, index) : KeyEventResult.ignored,
        onFocusChange: (value) => setState(() {
          if (value) {
            focused = name;
          } else if (focused == name) {
            focused = null;
          }
        }),
        // The drag starts only once the pointer moves, so taps reach the
        // row and its button.
        child: ReorderableDragStartListener(
          index: index,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: controlBorderRadius,
              onTap: count > 0 || on ? () => widget.onToggle(name, !on) : null,
              child: _GroupRowContent(
                name: name,
                count: count,
                on: on,
                rank: isPreferred ? index + 1 : null,
                hovered: hovered == name || focused == name,
                onPrefer: () => prefer(
                  isPreferred
                      ? (List.of(preferred)..remove(name))
                      : [...preferred, name],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Caption extends StatelessWidget {
  const _Caption(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Gap.md, Gap.sm, Gap.md, Gap.xs),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodySmall
          ?.copyWith(fontSize: FontSize.small),
    ),
  );
}

/// Hovering turns the result count into the button that sets or clears the
/// preference.
class _GroupRowContent extends StatelessWidget {
  const _GroupRowContent({
    required this.name,
    required this.count,
    required this.on,
    required this.rank,
    required this.hovered,
    required this.onPrefer,
  });
  final String name;
  final int count;
  final bool on;

  /// Null when not preferred.
  final int? rank;
  final bool hovered;
  final VoidCallback onPrefer;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rank = this.rank;
    return SizedBox(
      height: _GroupFilterPanelState._rowHeight,
      child: Row(
        children: [
          const SizedBox(width: Gap.md),
          Opacity(
            opacity: count > 0 || on ? 1 : Dim.disabled,
            child: FilterCheck(on),
          ),
          const SizedBox(width: Gap.sm),
          if (rank != null) ...[
            Container(
              width: 18,
              height: 18,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: accentOf(context).accent.withValues(alpha: .16),
                borderRadius: badgeBorderRadius,
              ),
              child: Text(
                '$rank',
                style: TextStyle(
                  fontSize: FontSize.caption,
                  color: scheme.primary,
                ),
              ),
            ),
            const SizedBox(width: Gap.sm),
          ],
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: FontSize.body,
                color: count > 0 || on ? null : scheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: Gap.sm),
          SizedBox(
            width: _GroupFilterPanelState._sideWidth,
            child: Align(
              alignment: Alignment.centerRight,
              child: hovered
                  ? TextButton(
                      style: compactTextButtonStyle.copyWith(
                        textStyle: WidgetStatePropertyAll(
                          appFont.copyWith(fontSize: FontSize.small),
                        ),
                      ),
                      onPressed: onPrefer,
                      child: Text(rank != null ? '取消偏好' : '设为偏好'),
                    )
                  : Padding(
                      padding: const EdgeInsets.only(right: Gap.sm),
                      child: Text(
                        '$count',
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(fontFeatures: tabularFigures),
                      ),
                    ),
            ),
          ),
          const SizedBox(width: Gap.xs),
        ],
      ),
    );
  }
}

class _OnlyPreferredRow extends StatelessWidget {
  const _OnlyPreferredRow({required this.on, required this.onTap});
  final bool on;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: InkWell(
      borderRadius: controlBorderRadius,
      onTap: onTap,
      child: SizedBox(
        height: _GroupFilterPanelState._rowHeight,
        child: Opacity(
          opacity: onTap == null ? Dim.disabled : 1,
          child: Row(
            children: [
              const SizedBox(width: Gap.md),
              FilterCheck(on),
              const SizedBox(width: Gap.sm),
              const Text('只显示偏好字幕组', style: TextRole.body),
            ],
          ),
        ),
      ),
    ),
  );
}
