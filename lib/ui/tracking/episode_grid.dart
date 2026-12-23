import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/notices.dart';
import '../../domain/catalog.dart';
import '../core/context_menu.dart';
import '../core/focus_ring.dart';
import '../core/help_hint.dart';
import '../core/motion.dart';
import '../core/page_widgets.dart';
import '../core/selection_controls.dart';
import '../core/skin.dart';
import '../core/theme.dart';
import '../core/tone.dart';

/// All episodes as numbered cells, the specials on rows of their own after
/// the main episodes, behind an SP label; past 100 main episodes, fifty at
/// a time with the specials on a page of their own. A click plays the
/// episode's cache or opens its resources, a right-click offers more and a
/// long press marks, the cell filling while it is held; still pressed,
/// dragging selects the range from the pressed cell to the pointer.
/// Releasing well outside the cells, the right button or Escape cancels the
/// mark. From the keyboard the arrows move between cells, Enter plays and
/// the menu key or Shift+F10 offers the rest, marking included.
class EpisodeGrid extends StatefulWidget {
  const EpisodeGrid({
    super.key,
    required this.episodes,
    required this.nextId,
    required this.statusOf,
    required this.aired,
    required this.cached,
    required this.onSelect,
    required this.onOpen,
    required this.onPlay,
    required this.onMark,
    required this.onHover,
  });
  final List<Episode> episodes;

  /// The episode the collapsed grid keeps in view.
  final int? nextId;

  final EpisodeStatus Function(Episode) statusOf;
  final bool Function(Episode) aired;

  /// Whether the episode has a playable cache, shown as a primary outline.
  final bool Function(Episode) cached;
  final ValueChanged<Episode> onSelect;
  final ValueChanged<Episode> onOpen;
  final ValueChanged<Episode> onPlay;
  final void Function(List<Episode> episodes, EpisodeStatus status) onMark;
  final ValueChanged<Episode?> onHover;

  @override
  State<EpisodeGrid> createState() => _EpisodeGridState();
}

class _EpisodeGridState extends State<EpisodeGrid>
    with SingleTickerProviderStateMixin {
  static const _gap = 8.0;
  static const _minWidth = 40.0;
  static const _height = 32.0;
  static const _rows = 4;
  static const _cancelMargin = 48.0;
  static const _holdDuration = Duration(milliseconds: 600);

  /// Main episodes past which the grid pages, and how many a page holds:
  /// a year-round show's thousand episodes would fill screens.
  static const _pagedFrom = 100;
  static const _pageSize = 50;
  bool expanded = false;

  /// The page chosen; until then the one holding [EpisodeGrid.nextId].
  int? page;

  /// The cell under the pointer. Its outline is drawn over the cells, so
  /// moving between them rebuilds none.
  final hovered = ValueNotifier<int?>(null);

  /// The cell held down, filling over [_holdDuration] until it marks.
  final pressing = ValueNotifier<int?>(null);
  late final _hold = AnimationController(vsync: this, duration: _holdDuration);

  /// Pending mark while a long press is held: the range between the pressed
  /// and the current episode, by id so it survives data refreshes.
  EpisodeStatus? dragStatus;
  int? anchorId;
  int? currentId;
  bool outside = false;

  /// Main episodes in order, then the specials by number as Bangumi lists
  /// them.
  late List<Episode> ordered = _order();

  List<Episode> _order() => [
    for (final episode in widget.episodes)
      if (episode.main) episode,
    ...widget.episodes.where((e) => !e.main).toList()
      ..sort((a, b) => a.sort.compareTo(b.sort)),
  ];

  @override
  void didUpdateWidget(covariant EpisodeGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.episodes, widget.episodes)) ordered = _order();
  }

  Set<int> get dragIds {
    if (dragStatus == null) return const {};
    final ids = [for (final episode in ordered) episode.id];
    final a = ids.indexOf(anchorId!);
    final b = ids.indexOf(currentId!);
    if (a < 0 || b < 0) return const {};
    return ids.sublist(math.min(a, b), math.max(a, b) + 1).toSet();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    hovered.dispose();
    pressing.dispose();
    _hold.dispose();
    super.dispose();
  }

  void _startHold(int index) {
    pressing.value = index;
    _hold.forward(from: 0);
  }

  void _endHold() {
    pressing.value = null;
    _hold.value = 0;
  }

  void _turn(int value) {
    hovered.value = null;
    setState(() => page = value);
  }

  /// The page holding the next episode to watch, else the latest aired.
  int _autoPage(List<Episode> episodes, int main, int pages) {
    final next = episodes.indexWhere((e) => e.id == widget.nextId);
    if (next >= 0) return next < main ? next ~/ _pageSize : pages - 1;
    final aired = episodes.take(main).toList().lastIndexWhere(widget.aired);
    return aired < 0 ? 0 : aired ~/ _pageSize;
  }

  bool _onKey(KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      _cancel();
      return true;
    }
    return false;
  }

  void _start(Episode episode) {
    HardwareKeyboard.instance.addHandler(_onKey);
    setState(() {
      dragStatus = widget.statusOf(episode) == EpisodeStatus.watched
          ? EpisodeStatus.unwatched
          : EpisodeStatus.watched;
      outside = false;
      anchorId = currentId = episode.id;
    });
  }

  void _cancel() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    if (dragStatus == null) return;
    setState(() {
      dragStatus = null;
    });
  }

  void _end() {
    final status = dragStatus;
    final commit = status != null && !outside;
    final dragIds = this.dragIds;
    final episodes = [
      for (final episode in ordered)
        if (dragIds.contains(episode.id) && widget.statusOf(episode) != status)
          episode,
    ];
    _cancel();
    if (commit && episodes.isNotEmpty) widget.onMark(episodes, status);
  }

  Future<void> _menu(Offset position, Episode episode) async {
    final watched = widget.statusOf(episode) == EpisodeStatus.watched;
    final action = await showContextMenu<String>(
      context,
      position: position,
      items: [
        contextMenuItem('play', '观看'),
        contextMenuItem('resources', '查找资源'),
        contextMenuItem('mark', watched ? '标为未看' : '标为已看'),
      ],
    );
    switch (action) {
      case 'play':
        widget.onPlay(episode);
      case 'resources':
        widget.onOpen(episode);
      case 'mark':
        widget.onMark([
          episode,
        ], watched ? EpisodeStatus.unwatched : EpisodeStatus.watched);
    }
  }

  _GridLayout _layout(BoxConstraints constraints) {
    final columns = math.max(
      1,
      ((constraints.maxWidth + _gap) / (_minWidth + _gap)).floor(),
    );
    final episodes = ordered;
    final main = episodes.where((e) => e.main).length;
    final specials = episodes.length - main;
    final paged = main > _pagedFrom;
    final pages = [
      if (paged) ...[
        for (var i = 0; i < main; i += _pageSize)
          episodes.sublist(i, math.min(main, i + _pageSize)),
        if (specials > 0) episodes.sublist(main),
      ],
    ];
    final current = paged
        ? (page ?? _autoPage(episodes, main, pages.length)).clamp(
            0,
            pages.length - 1,
          )
        : 0;
    // Cells by position: the specials start a row after the main
    // episodes, behind the SP label at [label]; other gaps are null.
    // Paged, each page holds one kind.
    final slots = <Episode?>[
      if (paged)
        ...pages[current]
      else ...[
        ...episodes.take(main),
        if (specials > 0) ...[
          ...List.filled((columns - main % columns) % columns, null),
          null,
          ...episodes.skip(main),
        ],
      ],
    ];
    final label = specials > 0 && !paged ? slots.length - specials - 1 : -1;
    final rows = (slots.length / columns).ceil();
    final collapsible = !paged && rows > _rows;
    var first = 0;
    var count = slots.length;
    if (collapsible && !expanded) {
      final next = slots.indexWhere((e) => e?.id == widget.nextId);
      final row = ((next < 0 ? 0 : next) ~/ columns - 1).clamp(0, rows - _rows);
      first = row * columns;
      count = math.min(slots.length - first, _rows * columns);
    }
    return _GridLayout(
      columns: columns,
      width: (constraints.maxWidth - _gap * (columns - 1)) / columns - .01,
      maxWidth: constraints.maxWidth,
      main: main,
      specials: specials,
      paged: paged,
      pages: pages,
      current: current,
      first: first,
      label: label,
      collapsible: collapsible,
      visible: slots.sublist(first, first + count),
    );
  }

  void _drag(_GridLayout layout, Offset position) {
    if (dragStatus == null) return;
    final away = layout.away(position);
    final index = layout.indexAt(position);
    final id = index == null || away ? currentId : layout.visible[index]!.id;
    if (away == outside && id == currentId) return;
    setState(() {
      outside = away;
      currentId = id;
    });
  }

  void _hover(_GridLayout layout, Offset position) {
    final index = layout.indexAt(position);
    if (index != hovered.value) {
      hovered.value = index;
      widget.onHover(index == null ? null : layout.visible[index]!);
    }
  }

  void _cancelOnSecondary(PointerEvent event) {
    if (event.buttons & kSecondaryMouseButton != 0) _cancel();
  }

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return LayoutBuilder(
      builder: (context, constraints) {
        final layout = _layout(constraints);
        final selected = dragIds;
        final target = dragStatus == EpisodeStatus.watched ? '已看' : '未看';
        final hint = dragStatus == null
            ? null
            : outside
            ? '松开将取消'
            : '已选 ${selected.length} 话，松开标为$target，Esc 取消';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (layout.paged)
              _PageBar(
                pages: layout.pages,
                current: layout.current,
                main: layout.main,
                specials: layout.specials,
                onTurn: _turn,
              ),
            AnimatedSize(
              duration: motionDuration(context, 280),
              curve: MotionCurves.standard,
              alignment: Alignment.topLeft,
              child: Listener(
                onPointerDown: _cancelOnSecondary,
                onPointerMove: _cancelOnSecondary,
                child: RawGestureDetector(
                  gestures: _gestures(layout),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    onHover: (event) => _hover(layout, event.localPosition),
                    onExit: (_) {
                      hovered.value = null;
                      widget.onHover(null);
                    },
                    child: Stack(
                      children: [
                        Wrap(
                          spacing: _gap,
                          runSpacing: _gap,
                          children: [
                            for (var i = 0; i < layout.visible.length; i++)
                              _cell(layout, i, selected),
                          ],
                        ),
                        _hoverOutline(context, layout),
                        _holdFill(context, layout),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: Gap.md),
            DefaultTextStyle.merge(
              style: small?.copyWith(fontSize: FontSize.small),
              child: _Legend(
                anyCached: widget.episodes.any(widget.cached),
                hint: hint,
                outside: outside,
                expandLabel: layout.collapsible
                    ? (expanded ? '收起' : '展开全部 ${layout.main} 话')
                    : null,
                onExpand: () => setState(() => expanded = !expanded),
              ),
            ),
          ],
        );
      },
    );
  }

  Map<Type, GestureRecognizerFactory> _gestures(_GridLayout layout) => {
    TapGestureRecognizer:
        GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
          TapGestureRecognizer.new,
          (recognizer) => recognizer
            ..onTapUp = (details) {
              final index = layout.indexAt(details.localPosition);
              if (index != null) {
                widget.onSelect(layout.visible[index]!);
              }
            }
            ..onSecondaryTapUp = (details) {
              final index = layout.indexAt(details.localPosition);
              if (index != null && dragStatus == null) {
                unawaited(
                  _menu(details.globalPosition, layout.visible[index]!),
                );
              }
            },
        ),
    LongPressGestureRecognizer:
        GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
          () => LongPressGestureRecognizer(duration: _holdDuration),
          (recognizer) => recognizer
            ..onLongPressDown = (details) {
              final index = layout.indexAt(details.localPosition);
              if (index != null) _startHold(index);
            }
            ..onLongPressStart = (details) {
              _endHold();
              final index = layout.indexAt(details.localPosition);
              if (index != null) _start(layout.visible[index]!);
            }
            ..onLongPressMoveUpdate = (details) {
              _drag(layout, details.localPosition);
            }
            ..onLongPressEnd = (_) {
              _end();
            }
            ..onLongPressCancel = () {
              _endHold();
              _cancel();
            },
        ),
  };

  Widget _cell(_GridLayout layout, int index, Set<int> selected) {
    final episode = layout.visible[index];
    if (episode == null) {
      return _EmptySlot(
        width: layout.width,
        label: layout.first + index == layout.label,
      );
    }
    final status = selected.contains(episode.id)
        ? dragStatus!
        : widget.statusOf(episode);
    return _EpisodeCell(
      episode: episode,
      width: layout.width,
      watched: status == EpisodeStatus.watched,
      aired: widget.aired(episode),
      cached: widget.cached(episode),
      onSelect: () => widget.onSelect(episode),
      onMenu: (position) => unawaited(_menu(position, episode)),
    );
  }

  /// The held cell filling toward its mark: after a quarter of the hold, so
  /// a click shows nothing; under reduced motion it brightens in place.
  Widget _holdFill(BuildContext context, _GridLayout layout) {
    final scheme = Theme.of(context).colorScheme;
    final reduced = motionReduced(context);
    return ValueListenableBuilder<int?>(
      valueListenable: pressing,
      builder: (context, index, _) {
        if (index == null || index >= layout.visible.length) {
          return const SizedBox.shrink();
        }
        final unmarking =
            widget.statusOf(layout.visible[index]!) == EpisodeStatus.watched;
        final color = unmarking
            ? scheme.surface.withValues(alpha: .6)
            : scheme.primary.withValues(alpha: .3);
        return Positioned(
          left: index % layout.columns * (layout.width + _gap),
          top: index ~/ layout.columns * (_height + _gap),
          width: layout.width,
          height: _height,
          child: IgnorePointer(
            child: ClipRRect(
              borderRadius: badgeBorderRadius,
              child: AnimatedBuilder(
                animation: _hold,
                builder: (context, _) {
                  final t = const Interval(.25, 1).transform(_hold.value);
                  if (reduced) {
                    return ColoredBox(
                      color: color.withValues(alpha: color.a * t),
                    );
                  }
                  return FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: t,
                    child: ColoredBox(color: color),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  /// The outline of the cell under the pointer, while not marking.
  Widget _hoverOutline(BuildContext context, _GridLayout layout) {
    final scheme = Theme.of(context).colorScheme;
    final visible = layout.visible;
    return ValueListenableBuilder<int?>(
      valueListenable: hovered,
      builder: (context, index, _) {
        if (index == null || index >= visible.length || dragStatus != null) {
          return const SizedBox.shrink();
        }
        return Positioned(
          left: index % layout.columns * (layout.width + _gap),
          top: index ~/ layout.columns * (_height + _gap),
          width: layout.width,
          height: _height,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: badgeBorderRadius,
                border: Border.all(
                  color: scheme.primary,
                  width: widget.cached(visible[index]!) ? 1.5 : 1,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Where [EpisodeGrid]'s cells go for the width it has, and which it shows.
class _GridLayout {
  const _GridLayout({
    required this.columns,
    required this.width,
    required this.maxWidth,
    required this.main,
    required this.specials,
    required this.paged,
    required this.pages,
    required this.current,
    required this.first,
    required this.label,
    required this.collapsible,
    required this.visible,
  });
  final int columns;

  /// A cell's width.
  final double width;
  final double maxWidth;
  final int main;
  final int specials;
  final bool paged;

  /// Paged, the main episodes [_EpisodeGridState._pageSize] at a time and
  /// then the specials; else empty.
  final List<List<Episode>> pages;
  final int current;

  /// Where [visible] starts among all the cells.
  final int first;

  /// Where the SP label goes among all the cells, else -1.
  final int label;
  final bool collapsible;
  final List<Episode?> visible;

  double get gridHeight =>
      (visible.length / columns).ceil() *
          (_EpisodeGridState._height + _EpisodeGridState._gap) -
      _EpisodeGridState._gap;

  int? indexAt(Offset position) {
    if (position.dx < 0 || position.dy < 0) return null;
    final column = (position.dx / (width + _EpisodeGridState._gap)).floor();
    final row =
        (position.dy / (_EpisodeGridState._height + _EpisodeGridState._gap))
            .floor();
    if (column >= columns) return null;
    final index = row * columns + column;
    return index < visible.length && visible[index] != null ? index : null;
  }

  /// Whether [position] is far enough outside the cells to cancel a mark.
  bool away(Offset position) {
    const margin = _EpisodeGridState._cancelMargin;
    return position.dx < -margin ||
        position.dy < -margin ||
        position.dx > maxWidth + margin ||
        position.dy > gridHeight + margin;
  }
}

/// Turns [EpisodeGrid]'s pages: by one, or to a range picked from a menu.
class _PageBar extends StatelessWidget {
  const _PageBar({
    required this.pages,
    required this.current,
    required this.main,
    required this.specials,
    required this.onTurn,
  });
  final List<List<Episode>> pages;
  final int current;
  final int main;
  final int specials;
  final ValueChanged<int> onTurn;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: Gap.md),
    child: Row(
      children: [
        IconButton(
          tooltip: '前 ${_EpisodeGridState._pageSize} 话',
          onPressed: current > 0 ? () => onTurn(current - 1) : null,
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        MelonChoiceMenu<int>(
          tooltip: '选择话数范围',
          options: {
            for (final (i, range) in pages.indexed)
              i: range.first.main
                  ? '第 ${range.first.number}–${range.last.number} 话'
                  : '番外与特别篇  ${range.length}',
          },
          value: current,
          onSelected: onTurn,
        ),
        IconButton(
          tooltip: '后 ${_EpisodeGridState._pageSize} 话',
          onPressed: current < pages.length - 1
              ? () => onTurn(current + 1)
              : null,
          icon: const Icon(Icons.chevron_right_rounded),
        ),
        const SizedBox(width: Gap.sm),
        Flexible(
          child: Text(
            specials > 0 ? '共 $main 话  番外 $specials' : '共 $main 话',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    ),
  );
}

/// A gap among the cells, holding the SP label when [label].
class _EmptySlot extends StatelessWidget {
  const _EmptySlot({required this.width, required this.label});
  final double width;
  final bool label;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: _EpisodeGridState._height,
    child: !label
        ? null
        : Tooltip(
            message: specialsHelp,
            child: Center(
              child: Text(
                'SP',
                style: TextStyle(
                  fontSize: FontSize.small,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
  );
}

class _MenuIntent extends Intent {
  const _MenuIntent();
}

/// A cell, also a keyboard stop: Enter and Space play it like a click, the
/// menu key and Shift+F10 open its menu at the cell.
class _EpisodeCell extends StatefulWidget {
  const _EpisodeCell({
    required this.episode,
    required this.width,
    required this.watched,
    required this.aired,
    required this.cached,
    required this.onSelect,
    required this.onMenu,
  });
  final Episode episode;
  final double width;
  final bool watched;
  final bool aired;

  /// Has a playable cache, shown as a primary outline.
  final bool cached;
  final VoidCallback onSelect;

  /// Opens the cell's menu at a point of the window.
  final ValueChanged<Offset> onMenu;

  @override
  State<_EpisodeCell> createState() => _EpisodeCellState();
}

class _EpisodeCellState extends State<_EpisodeCell> {
  bool _focused = false;

  void _openMenu() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    widget.onMenu(box.localToGlobal(box.size.center(Offset.zero)));
  }

  @override
  Widget build(BuildContext context) => FocusableActionDetector(
    shortcuts: const {
      SingleActivator(LogicalKeyboardKey.contextMenu): _MenuIntent(),
      SingleActivator(LogicalKeyboardKey.f10, shift: true): _MenuIntent(),
    },
    actions: {
      ActivateIntent: CallbackAction<ActivateIntent>(
        onInvoke: (_) => widget.onSelect(),
      ),
      _MenuIntent: CallbackAction<_MenuIntent>(onInvoke: (_) => _openMenu()),
    },
    onShowFocusHighlight: (value) => setState(() => _focused = value),
    child: FocusRing(
      focused: _focused,
      borderRadius: badgeBorderRadius,
      child: _face(context),
    ),
  );

  Widget _face(BuildContext context) {
    final _EpisodeCell(:episode, :width, :watched, :aired, :cached) = widget;
    final scheme = Theme.of(context).colorScheme;
    final (background, foreground, outline) = watched
        ? (
            scheme.primaryContainer,
            scheme.onPrimaryContainer,
            scheme.primaryContainer,
          )
        : aired
        ? (Colors.transparent, scheme.onSurfaceVariant, scheme.outlineVariant)
        : (
            scheme.surfaceContainerHigh,
            scheme.onSurfaceVariant.withValues(alpha: .6),
            scheme.surfaceContainerHigh,
          );
    final border = cached ? scheme.primary.withValues(alpha: .45) : outline;
    return Semantics(
      button: true,
      label: episodeCellLabel(
        episode,
        watched: watched,
        aired: aired,
        cached: cached,
      ),
      onTap: widget.onSelect,
      child: SkinSurface(
        role: SkinRole.cell,
        radius: badgeBorderRadius,
        child: AnimatedContainer(
          duration: motionDuration(context, 120),
          width: width,
          height: _EpisodeGridState._height,
          decoration: BoxDecoration(
            color: background,
            borderRadius: badgeBorderRadius,
            border: Border.all(color: border, width: cached ? 1.5 : 1),
          ),
          child: Center(
            child: AnimatedDefaultTextStyle(
              duration: motionDuration(context, 120),
              style: appFont.copyWith(
                fontSize: FontSize.small,
                color: foreground,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
              child: EpisodeNumber(episode),
            ),
          ),
        ),
      ),
    );
  }
}

/// What the cells' colors mean, then how to use them or the pending mark,
/// and a way to expand or collapse the grid when given [expandLabel].
class _Legend extends StatelessWidget {
  const _Legend({
    required this.anyCached,
    required this.hint,
    required this.outside,
    required this.expandLabel,
    required this.onExpand,
  });
  final bool anyCached;

  /// The pending mark, if any.
  final String? hint;

  /// The pointer is far enough out for releasing to cancel the mark.
  final bool outside;
  final String? expandLabel;
  final VoidCallback onExpand;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: Gap.lg,
      runSpacing: Gap.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _LegendEntry(
          fill: scheme.primaryContainer,
          border: scheme.primaryContainer,
          text: '已看',
        ),
        _LegendEntry(
          fill: Colors.transparent,
          border: scheme.outlineVariant,
          text: '未看',
        ),
        _LegendEntry(
          fill: scheme.surfaceContainerHigh,
          border: scheme.surfaceContainerHigh,
          text: '未更新',
        ),
        if (anyCached)
          _LegendEntry(
            fill: Colors.transparent,
            border: scheme.primary.withValues(alpha: .45),
            borderWidth: 1.5,
            text: '已缓存',
          ),
        if (hint case final hint?)
          Text(
            hint,
            style: TextStyle(
              color: outside
                  ? toneColor(context, NoticeTone.warning)
                  : scheme.primary,
            ),
          )
        else
          const HelpHint(
            message:
                '点击观看已缓存的一话，未缓存时选择资源\n'
                '长按标为已看，按住拖动可选多话\n'
                '右键查看更多操作；用键盘时方向键选择，Enter 观看，菜单键打开更多操作',
          ),
        if (expandLabel case final label?)
          TextButton(
            style: compactTextButtonStyle,
            onPressed: onExpand,
            child: Text(label),
          ),
      ],
    );
  }
}

class _LegendEntry extends StatelessWidget {
  const _LegendEntry({
    required this.fill,
    required this.border,
    required this.text,
    this.borderWidth = 1,
  });
  final Color fill;
  final Color border;
  final double borderWidth;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 12,
        height: 12,
        margin: const EdgeInsets.only(right: Gap.xs),
        decoration: BoxDecoration(
          color: fill,
          borderRadius: badgeBorderRadius,
          border: Border.all(color: border, width: borderWidth),
        ),
      ),
      Text(text),
    ],
  );
}

/// What a screen reader says of an episode's cell, whose state sighted users
/// read from its colours.
String episodeCellLabel(
  Episode episode, {
  required bool watched,
  required bool aired,
  required bool cached,
}) =>
    '${episode.placedLabel} ${watched ? '已看' : (aired ? '未看' : '未更新')}'
    '${cached ? ' 已缓存' : ''}';

/// Explains the specials under the main episodes.
const specialsHelp = '番外与特别篇\n小字为放送位置，17.5 表示在第 17、18 话之间播出';

/// An episode's number in a grid cell, with where a special aired beneath
/// it in smaller type.
class EpisodeNumber extends StatelessWidget {
  const EpisodeNumber(this.episode, {super.key});
  final Episode episode;

  @override
  Widget build(BuildContext context) {
    final between = episode.between;
    if (between == null) return Text(episode.number, maxLines: 1);
    final color = DefaultTextStyle.of(context).style.color;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(episode.number, maxLines: 1, style: const TextStyle(height: 1.1)),
        Text(
          between,
          maxLines: 1,
          style: TextStyle(
            fontSize: FontSize.caption,
            height: 1.1,
            color: color?.withValues(alpha: .7),
          ),
        ),
      ],
    );
  }
}

/// [EpisodeGrid]'s cells in grey while the episodes load, as many as the
/// collapsed grid would show; until [shown], only the space.
class EpisodeGridSkeleton extends StatelessWidget {
  const EpisodeGridSkeleton({super.key, this.count, this.shown = true});

  /// The subject's episode count; a dozen when unknown.
  final int? count;
  final bool shown;

  @override
  Widget build(BuildContext context) {
    const gap = _EpisodeGridState._gap;
    const height = _EpisodeGridState._height;
    final small = Theme.of(context).textTheme.bodySmall;
    return SkeletonGroup(
      label: '正在加载剧集',
      shown: shown,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final columns = math.max(
            1,
            ((constraints.maxWidth + gap) / (_EpisodeGridState._minWidth + gap))
                .floor(),
          );
          final width =
              (constraints.maxWidth - gap * (columns - 1)) / columns - .01;
          final cells = (count ?? 12).clamp(
            1,
            _EpisodeGridState._rows * columns,
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (var i = 0; i < cells; i++)
                    SkeletonBlock(width: width, height: height),
                ],
              ),
              const SizedBox(height: Gap.md),
              SkeletonLine(
                style: small?.copyWith(fontSize: FontSize.small),
                width: 180,
              ),
            ],
          );
        },
      ),
    );
  }
}
