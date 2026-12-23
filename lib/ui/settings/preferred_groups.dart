import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/playback/playback_preferences.dart';
import '../core/floating_surface.dart';
import '../core/focus_ring.dart';
import '../core/motion.dart';
import '../core/notice_cards.dart';
import '../core/scroll_edge_fade.dart';
import '../core/theme.dart';
import 'setting_rows.dart';

/// The preferred release groups as numbered tags, dragged into order, and a
/// field adding more: groups resource searches found, or any typed name.
class PreferredGroupsSetting extends StatefulWidget {
  const PreferredGroupsSetting({
    super.key,
    required this.prefs,
    required this.cachedGroups,
  });
  final PlaybackPreferences prefs;

  /// Groups credited on cache tasks.
  final Iterable<String> Function() cachedGroups;

  @override
  State<PreferredGroupsSetting> createState() => _PreferredGroupsSettingState();
}

class _PreferredGroupsSettingState extends State<PreferredGroupsSetting> {
  /// The order while a tag is dragged; saved when it is dropped.
  List<String>? dragging;

  /// The order the drag began with, back in place once Escape cancels it.
  List<String>? _original;
  bool _cancelled = false;

  /// Where the pointer is while dragging, to tell which half of a tag it
  /// is over.
  Offset? _pointer;

  List<String> get groups => dragging ?? widget.prefs.preferredGroups;

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  void _startDrag() {
    final original = [...groups];
    _original = original;
    _cancelled = false;
    HardwareKeyboard.instance.addHandler(_onKey);
    setState(() => dragging = [...original]);
  }

  /// Escape puts the tags back as they were; the drop then saves nothing.
  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return false;
    }
    final original = _original;
    if (original == null) return false;
    setState(() {
      dragging = original;
      _cancelled = true;
    });
    return true;
  }

  void _endDrag() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    final order = _cancelled ? null : dragging;
    setState(() {
      dragging = _original = null;
      _cancelled = false;
    });
    if (order != null) save(order);
  }

  /// Puts [dragged] before or after [name] by which half of [name]'s tag,
  /// laid out in [target], the pointer is over. A pointer that stays then
  /// keeps the same order, however different the tags' widths, instead of
  /// swapping them back and forth.
  void _dragOver(String dragged, String name, BuildContext target) {
    final box = target.findRenderObject();
    final pointer = _pointer;
    if (_cancelled || dragged == name || box is! RenderBox || pointer == null) {
      return;
    }
    final after = box.globalToLocal(pointer).dx > box.size.width / 2;
    final order = [...groups]..remove(dragged);
    order.insert(order.indexOf(name) + (after ? 1 : 0), dragged);
    if (!listEquals(order, groups)) setState(() => dragging = order);
  }

  void save(List<String> value) => widget.prefs.setPreferredGroups(value);

  void add(String name) {
    final value = name.trim();
    if (value.isEmpty ||
        groups.any((e) => e.toLowerCase() == value.toLowerCase())) {
      return;
    }
    save([...groups, value]);
  }

  /// Removes [name], with a way back to where it was.
  void remove(String name) {
    final index = groups.indexOf(name);
    if (index < 0) return;
    save([...groups]..removeAt(index));
    showMessage(
      NoticesScope.of(context),
      '已移除 $name',
      actionLabel: '撤销',
      onAction: () {
        final current = widget.prefs.preferredGroups;
        if (current.any((e) => e.toLowerCase() == name.toLowerCase())) return;
        save([...current]..insert(index.clamp(0, current.length), name));
      },
    );
  }

  void move(String name, int step) {
    final order = [...groups];
    final from = order.indexOf(name);
    final to = from + step;
    if (from < 0 || to < 0 || to >= order.length) return;
    order.insert(to, order.removeAt(from));
    save(order);
  }

  /// Seen groups not yet preferred, with how often they were found and
  /// whether a cache task credits them, the most found first.
  List<(String, int, bool)> suggestions() {
    final seen = widget.prefs.seenGroups;
    final cached = widget.cachedGroups().toSet();
    final taken = {for (final name in groups) name.toLowerCase()};
    return [
      for (final name in {...seen.keys, ...cached})
        if (!taken.contains(name.toLowerCase()))
          (name, seen[name] ?? 0, cached.contains(name)),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.prefs,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SettingRow(
          title: '字幕组偏好',
          subtitle: '越靠前越优先，拖动调整顺序',
          help:
              'BT 和 PikPak 资源里这些字幕组的发布排在前面并优先推荐\n'
              '订阅选“偏好字幕组”时缓存最先发布的，同时发布时按这个顺序挑\n'
              '拖动时按 Esc 取消；选中后按 Alt + ← / → 移动，Delete 移除',
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(panelInset, 0, panelInset, Gap.md),
          child: Listener(
            onPointerMove: (event) => _pointer = event.position,
            child: Wrap(
              spacing: Gap.sm,
              runSpacing: Gap.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final (index, name) in groups.indexed) _tag(index, name),
                _AddGroup(suggestions: suggestions, onAdd: add),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Widget _tag(int index, String name) {
    final tag = _GroupTag(
      index: index,
      name: name,
      onRemove: () => remove(name),
    );
    // Keyed by name, so a tag moved from the keyboard keeps its focus; the
    // others glide aside as it moves.
    return MotionSlide(
      key: ValueKey(name),
      index: index,
      child: Builder(
        builder: (target) => DragTarget<String>(
          onWillAcceptWithDetails: (_) => true,
          onMove: (details) => _dragOver(details.data, name, target),
          builder: (context, _, _) => Draggable<String>(
            data: name,
            onDragStarted: _startDrag,
            onDragEnd: (_) => _endDrag(),
            feedback: MouseRegion(
              cursor: SystemMouseCursors.grabbing,
              child: FloatingSurface(
                borderRadius: controlBorderRadius,
                child: tag,
              ),
            ),
            // Where it lands: the tag faint inside an outline.
            childWhenDragging: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: controlBorderRadius,
                border: Border.all(
                  color: Theme.of(context).colorScheme.primary,
                  width: Stroke.mark,
                ),
              ),
              child: Opacity(opacity: .35, child: tag),
            ),
            child: MouseRegion(
              cursor: SystemMouseCursors.grab,
              child: _GroupKeys(
                onMove: (step) => move(name, step),
                onRemove: () => remove(name),
                child: tag,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MoveIntent extends Intent {
  const _MoveIntent(this.step);
  final int step;
}

/// Makes a group tag a keyboard stop that moves and removes it.
class _GroupKeys extends StatefulWidget {
  const _GroupKeys({
    required this.onMove,
    required this.onRemove,
    required this.child,
  });
  final ValueChanged<int> onMove;
  final VoidCallback onRemove;
  final Widget child;

  @override
  State<_GroupKeys> createState() => _GroupKeysState();
}

class _GroupKeysState extends State<_GroupKeys> {
  bool highlighted = false;

  @override
  Widget build(BuildContext context) => FocusableActionDetector(
    shortcuts: const {
      SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): _MoveIntent(-1),
      SingleActivator(LogicalKeyboardKey.arrowRight, alt: true): _MoveIntent(1),
      SingleActivator(LogicalKeyboardKey.delete): DismissIntent(),
      SingleActivator(LogicalKeyboardKey.backspace): DismissIntent(),
    },
    actions: {
      _MoveIntent: CallbackAction<_MoveIntent>(
        onInvoke: (intent) => widget.onMove(intent.step),
      ),
      DismissIntent: CallbackAction<DismissIntent>(
        onInvoke: (_) => widget.onRemove(),
      ),
    },
    onShowFocusHighlight: (value) => setState(() => highlighted = value),
    child: Semantics(
      hint: 'Alt 加左右方向键调整顺序，Delete 移除',
      child: FocusRing(
        focused: highlighted,
        borderRadius: controlBorderRadius,
        child: widget.child,
      ),
    ),
  );
}

class _GroupTag extends StatelessWidget {
  const _GroupTag({
    required this.index,
    required this.name,
    required this.onRemove,
  });
  final int index;
  final String name;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: ControlHeight.small,
      padding: const EdgeInsets.only(left: Gap.md),
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: controlBorderRadius,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${index + 1}',
            style: TextStyle(
              fontSize: FontSize.caption,
              fontWeight: FontWeight.w400,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: Gap.sm),
          Text(
            name,
            style: TextStyle(
              fontSize: FontSize.body,
              color: scheme.onPrimaryContainer,
            ),
          ),
          // The tag itself takes the keyboard, where Delete removes it.
          ExcludeFocus(
            child: IconButton(
              tooltip: '移除',
              onPressed: onRemove,
              icon: const Icon(Icons.close_rounded),
              iconSize: 14,
              color: scheme.onPrimaryContainer.withValues(alpha: .7),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(
                width: ControlHeight.compact,
                height: ControlHeight.compact,
              ),
              style: IconButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: insetRadius(controlBorderRadius, Gap.xxs),
                ),
              ),
            ),
          ),
          const SizedBox(width: Gap.xxs),
        ],
      ),
    );
  }
}

/// A field suggesting seen groups as its text is typed; a name no
/// suggestion holds is added as typed.
class _AddGroup extends StatefulWidget {
  const _AddGroup({required this.suggestions, required this.onAdd});
  final List<(String, int, bool)> Function() suggestions;
  final ValueChanged<String> onAdd;

  @override
  State<_AddGroup> createState() => _AddGroupState();
}

class _AddGroupState extends State<_AddGroup> {
  final input = TextEditingController();
  final focus = FocusNode();

  @override
  void dispose() {
    input.dispose();
    focus.dispose();
    super.dispose();
  }

  void add(String name) {
    widget.onAdd(name);
    input.clear();
  }

  List<_Option> _options(TextEditingValue value) {
    final text = value.text.trim();
    final query = text.toLowerCase();
    final found = widget
        .suggestions()
        .where((e) => e.$1.toLowerCase().contains(query))
        .take(8)
        .toList();
    return [
      for (final (name, count, cached) in found) _Option(name, count, cached),
      if (text.isNotEmpty && !found.any((e) => e.$1.toLowerCase() == query))
        _Option(text, -1, false),
    ];
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 220,
    child: RawAutocomplete<_Option>(
      textEditingController: input,
      focusNode: focus,
      displayStringForOption: (option) => option.name,
      optionsBuilder: _options,
      onSelected: (option) => add(option.name),
      fieldViewBuilder: (context, controller, focus, submit) => TextField(
        controller: controller,
        focusNode: focus,
        style: TextRole.body,
        decoration: const InputDecoration(
          hintText: '添加字幕组',
          prefixIcon: Icon(Icons.add_rounded, size: IconSize.control),
          prefixIconConstraints: BoxConstraints(minWidth: 36),
        ),
        // Enter takes the highlighted suggestion, which the arrow keys
        // move; with the suggestions closed it adds the typed name.
        onSubmitted: (text) {
          submit();
          if (input.text == text) add(text);
        },
      ),
      optionsViewBuilder: (context, select, options) =>
          _OptionsMenu(options: options, onSelect: select),
    ),
  );
}

class _OptionsMenu extends StatelessWidget {
  const _OptionsMenu({required this.options, required this.onSelect});
  final Iterable<_Option> options;
  final AutocompleteOnSelected<_Option> onSelect;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topLeft,
    child: FloatingSurface(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 300, maxHeight: 340),
        child: ScrollEdgeFade(
          color: menuSurface(context),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(Gap.xs),
            children: [
              if (options.any((e) => e.count >= 0))
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    Gap.sm,
                    Gap.xs,
                    Gap.sm,
                    Gap.xs,
                  ),
                  child: Text(
                    '搜到过的字幕组',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              for (final (index, option) in options.indexed)
                _OptionTile(
                  option: option,
                  index: index,
                  onTap: () => onSelect(option),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({
    required this.option,
    required this.index,
    required this.onTap,
  });
  final _Option option;
  final int index;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall;
    final highlighted = AutocompleteHighlightedOption.of(context) == index;
    final _Option(:name, :count, :cached) = option;
    final corner = insetRadius(panelBorderRadius, Gap.xs);
    return InkWell(
      borderRadius: corner,
      onTap: onTap,
      child: Container(
        height: ControlHeight.small,
        padding: const EdgeInsets.symmetric(horizontal: Gap.sm),
        decoration: BoxDecoration(
          color: highlighted ? scheme.primary.withValues(alpha: .08) : null,
          borderRadius: corner,
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                count < 0 ? '添加“$name”' : name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: FontSize.body,
                  color: count < 0 ? scheme.primary : null,
                ),
              ),
            ),
            if (count > 0)
              Text(
                '$count 条',
                style: small?.copyWith(fontFeatures: tabularFigures),
              ),
            if (count >= 0 && cached) ...[
              if (count > 0) const SizedBox(width: Gap.xs),
              Tooltip(
                message: '缓存过',
                child: Icon(
                  Icons.download_done_rounded,
                  size: IconSize.inline,
                  color: scheme.onSurfaceVariant,
                  semanticLabel: '缓存过',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// A suggestion, or the typed name when [count] is negative. Compared by
/// identity: the autocomplete ignores selecting an option equal to the last
/// one, which would stop a group removed and typed again from being added.
class _Option {
  _Option(this.name, this.count, this.cached);
  final String name;
  final int count;
  final bool cached;
}
