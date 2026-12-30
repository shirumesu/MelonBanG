import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import '../core/app_log.dart';
import '../domain/catalog.dart';
import '../features/update/app_update.dart';
import '../ui/core/cut_text.dart';
import '../ui/core/floating_surface.dart';
import '../ui/core/motion.dart';
import '../ui/core/theme.dart';

class AppTitleBar extends StatelessWidget {
  const AppTitleBar({
    super.key,
    required this.window,
    required this.dark,
    required this.sidebarVisible,
    required this.onToggleSidebar,
    required this.onToggleTheme,
    required this.search,
    required this.searchFocusNode,
    required this.onSearch,
    required this.recentSearches,
    required this.onClearRecentSearches,
    required this.onRemoveRecentSearch,
    this.suggest,
    this.onOpenSubject,
    this.onBack,
    this.backLabel = '返回',
    this.immersive = false,
    this.update,
    this.onRestartToUpdate,
  });
  final String backLabel;
  final Window window;

  final bool dark;
  final bool sidebarVisible;
  final bool immersive;
  final VoidCallback onToggleSidebar;
  final VoidCallback onToggleTheme;
  final VoidCallback onClearRecentSearches;
  final VoidCallback? onBack;
  final TextEditingController search;
  final FocusNode searchFocusNode;
  final ValueChanged<String> onSearch;
  final List<String> recentSearches;
  final ValueChanged<String> onRemoveRecentSearch;

  /// Titles matching the typed text, offered under the field; null while
  /// the catalogue cannot be asked.
  final Future<List<Subject>> Function(String keyword)? suggest;
  final ValueChanged<Subject>? onOpenSubject;

  /// Offers a restart while a downloaded update waits to be installed.
  final AppUpdate? update;
  final VoidCallback? onRestartToUpdate;

  @override
  Widget build(BuildContext context) {
    final macOS = Theme.of(context).platform == TargetPlatform.macOS;
    return Container(
      height: titleBarHeight,
      color: Theme.of(context).scaffoldBackgroundColor,
      child: LayoutBuilder(
        builder: (context, constraints) => Stack(
          children: [
            Positioned.fill(
              child: DragToMoveArea(window: window, child: const SizedBox()),
            ),
            Row(
              children: [
                SizedBox(width: macOS ? 78 : Gap.sm),
                if (!immersive) ...[
                  _SidebarToggle(
                    visible: sidebarVisible,
                    onPressed: onToggleSidebar,
                  ),
                  IconHover(
                    child: IconButton(
                      tooltip: backLabel,
                      onPressed: onBack,
                      icon: const GestureIcon(
                        IconGesture.back,
                        child: Icon(Icons.arrow_back, size: IconSize.control),
                      ),
                    ),
                  ),
                ],
                const Spacer(),
                if (update case final update? when !immersive)
                  _RestartToUpdate(
                    update: update,
                    onRestart: onRestartToUpdate,
                  ),
                if (!immersive)
                  IconButton(
                    tooltip: '切换主题',
                    onPressed: onToggleTheme,
                    icon: _ThemeGlyph(dark: dark),
                  ),
                if (!macOS) ...[
                  IconButton(
                    tooltip: '最小化',
                    onPressed: window.minimize,
                    icon: const Icon(Icons.remove, size: IconSize.small),
                  ),
                  _MaximizeButton(window: window),
                  IconButton(
                    tooltip: '关闭窗口',
                    onPressed: window.close,
                    // local: drawn as heavy as the two glyphs beside it.
                    icon: const Icon(Icons.close, size: 17),
                  ),
                  const SizedBox(width: Gap.xs),
                ],
              ],
            ),
            if (!immersive)
              Center(
                child: SizedBox(
                  // Both sides reserve room for the toolbar buttons.
                  width: math.min(420, constraints.maxWidth - 2 * 190),
                  height: 32,
                  child: _CatalogueSearch(
                    controller: search,
                    focusNode: searchFocusNode,
                    onSearch: onSearch,
                    recent: recentSearches,
                    onClearRecent: onClearRecentSearches,
                    onRemoveRecent: onRemoveRecentSearch,
                    suggest: suggest,
                    onOpenSubject: onOpenSubject,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SidebarToggle extends StatelessWidget {
  const _SidebarToggle({required this.visible, required this.onPressed});
  final bool visible;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: visible ? '收起侧栏' : '展开侧栏',
    onPressed: onPressed,
    // Material's sidebar is on the right; mirror it for ours.
    icon: Transform.flip(
      flipX: true,
      child: const Icon(Icons.view_sidebar_outlined, size: IconSize.control),
    ),
  );
}

/// Slides in once a downloaded update waits to be installed.
class _RestartToUpdate extends StatelessWidget {
  const _RestartToUpdate({required this.update, required this.onRestart});
  final AppUpdate update;
  final VoidCallback? onRestart;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: update,
    builder: (context, _) => MotionReveal(
      visible: update.phase == UpdatePhase.ready,
      axis: Axis.horizontal,
      alignment: Alignment.centerRight,
      child: Tooltip(
        message: '新版本 ${update.readyVersion} 已下载',
        child: Padding(
          padding: const EdgeInsets.only(right: Gap.xs),
          child: FilledButton.tonalIcon(
            onPressed: onRestart,
            style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
            icon: const Icon(Icons.restart_alt, size: IconSize.small),
            label: const Text('重启以更新'),
          ),
        ),
      ),
    ),
  );
}

/// Maximises or restores the window; its tooltip names what a click does.
class _MaximizeButton extends StatefulWidget {
  const _MaximizeButton({required this.window});
  final Window window;

  @override
  State<_MaximizeButton> createState() => _MaximizeButtonState();
}

class _MaximizeButtonState extends State<_MaximizeButton> {
  late bool maximized = widget.window.isMaximized;
  ListenerId? listener;

  @override
  void initState() {
    super.initState();
    listener = widget.window.addListener(windowEvent);
  }

  void windowEvent(WindowEvent event) {
    if (event
        case WindowMaximizedEvent() ||
            WindowRestoredEvent() ||
            WindowResizedEvent()) {
      final now = widget.window.isMaximized;
      if (now != maximized && mounted) setState(() => maximized = now);
    }
  }

  @override
  void dispose() {
    if (listener case final id?) widget.window.removeListener(id);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: maximized ? '还原' : '最大化',
    onPressed: () => widget.window.isMaximized
        ? widget.window.unmaximize()
        : widget.window.maximize(),
    // local: drawn as large as the two glyphs beside it.
    icon: const Icon(Icons.crop_square, size: 15),
  );
}

/// The theme switch's sun or moon, turning in as it replaces the other.
class _ThemeGlyph extends StatelessWidget {
  const _ThemeGlyph({required this.dark});
  final bool dark;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: motionDuration(context, 320),
    switchInCurve: MotionCurves.standard,
    switchOutCurve: MotionCurves.exitForward,
    transitionBuilder: (child, animation) => FadeTransition(
      opacity: animation,
      child: RotationTransition(
        turns: animation.drive(Tween(begin: -.25, end: 0)),
        child: ScaleTransition(
          scale: animation.drive(Tween(begin: .5, end: 1)),
          child: child,
        ),
      ),
    ),
    child: Icon(
      dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
      key: ValueKey(dark),
      size: IconSize.control,
    ),
  );
}

class _CatalogueSearch extends StatefulWidget {
  const _CatalogueSearch({
    required this.controller,
    required this.focusNode,
    required this.onSearch,
    required this.recent,
    required this.onClearRecent,
    required this.onRemoveRecent,
    required this.suggest,
    required this.onOpenSubject,
  });
  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onSearch;
  final List<String> recent;
  final VoidCallback onClearRecent;
  final ValueChanged<String> onRemoveRecent;
  final Future<List<Subject>> Function(String keyword)? suggest;
  final ValueChanged<Subject>? onOpenSubject;

  @override
  State<_CatalogueSearch> createState() => _CatalogueSearchState();
}

class _CatalogueSearchState extends State<_CatalogueSearch>
    with SingleTickerProviderStateMixin {
  final suggestions = OverlayPortalController();
  final anchor = LayerLink();
  late final _anim = AnimationController(vsync: this);
  bool _visible = false;

  String get typed => widget.controller.text.trim();

  List<String> get options {
    final text = typed.toLowerCase();
    return widget.recent
        .where((item) => text.isEmpty || item.toLowerCase().contains(text))
        .toList();
  }

  /// Typed text can also be searched as a tag, written `#text`.
  bool get offersTag => typed.isNotEmpty && !typed.startsWith('#');

  /// Titles the catalogue matched to the typed text, kept until the next
  /// answer replaces them so the list does not flicker while typing.
  List<Subject> _matches = const [];
  String? _matchIssue;
  Timer? _matchTimer;
  int _matchTicket = 0;

  /// What each suggestion does, in the order shown: text searches, a
  /// subject opens.
  List<Object> get picks => [if (offersTag) '#$typed', ...options, ..._matches];

  void _choose(int index) {
    switch (picks[index]) {
      case final Subject subject:
        widget.onOpenSubject?.call(subject);
      case final query:
        widget.onSearch('$query');
    }
  }

  /// Asks the catalogue for titles once typing rests, from two characters
  /// on; a tag is not looked up, nor what an input method is still
  /// composing, such as pinyin.
  void _askMatches() {
    _matchTimer?.cancel();
    final ticket = ++_matchTicket;
    if (widget.controller.value.composing.isValid) return;
    final text = typed;
    final suggest = widget.suggest;
    if (suggest == null || text.characters.length < 2 || text.startsWith('#')) {
      _matches = const [];
      _matchIssue = null;
      return;
    }
    _matchTimer = Timer(
      const Duration(milliseconds: 350),
      () => unawaited(_fetchMatches(suggest, text, ticket)),
    );
  }

  /// Shows what the catalogue matched to [text], unless typing went on.
  Future<void> _fetchMatches(
    Future<List<Subject>> Function(String keyword) suggest,
    String text,
    int ticket,
  ) async {
    try {
      final found = await suggest(text);
      if (!mounted || ticket != _matchTicket) return;
      _matches = found.take(5).toList();
      _matchIssue = null;
    } on Object catch (error) {
      if (!mounted || ticket != _matchTicket) return;
      _matches = const [];
      _matchIssue = appLog.failed('搜索番剧', error);
    }
    sync(force: true);
  }

  /// The suggestion the arrow keys moved to; -1 leaves Enter to search the
  /// typed text.
  int highlight = -1;

  /// Closed with Esc; typing or ↓ opens the suggestions again.
  bool dismissed = false;
  late String _text = widget.controller.text;
  bool _focused = false;
  bool _composing = false;

  bool get open => _visible;

  @override
  void initState() {
    super.initState();
    _focused = widget.focusNode.hasFocus;
    _composing = widget.controller.value.composing.isValid;
    widget.focusNode.addListener(sync);
    widget.controller.addListener(sync);
  }

  @override
  void didUpdateWidget(_CatalogueSearch oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Recent searches change during a build; the overlay updates afterwards.
    if (identical(oldWidget.recent, widget.recent)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) sync(force: true);
    });
  }

  @override
  void dispose() {
    _matchTimer?.cancel();
    _anim.dispose();
    widget.focusNode.removeListener(sync);
    widget.controller.removeListener(sync);
    super.dispose();
  }

  void sync({bool force = false}) {
    final focused = widget.focusNode.hasFocus;
    final text = widget.controller.text;
    final composing = widget.controller.value.composing.isValid;
    final textChanged = text != _text;
    final focusChanged = focused != _focused;
    final composingChanged = composing != _composing;
    if (!force && !textChanged && !focusChanged && !composingChanged) return;
    var nextHighlight = highlight;
    var nextDismissed = dismissed;
    if (textChanged || !focused) {
      nextHighlight = -1;
      nextDismissed = false;
    }
    if (textChanged || composingChanged) _askMatches();
    final visible =
        focused && !nextDismissed && (picks.isNotEmpty || _matchIssue != null);
    if (!visible || nextHighlight >= picks.length) nextHighlight = -1;
    setState(() {
      _text = text;
      _focused = focused;
      _composing = composing;
      highlight = nextHighlight;
      dismissed = nextDismissed;
    });
    if (visible == _visible) return;
    _visible = visible;
    final reduced = motionReduced(context);
    _anim
      ..duration = Duration(milliseconds: reduced ? 100 : 230)
      ..reverseDuration = Duration(milliseconds: reduced ? 100 : 120);
    if (visible) {
      suggestions.show();
      _anim.forward();
    } else {
      unawaited(
        _anim.reverse().whenComplete(() {
          if (mounted && !_visible) suggestions.hide();
        }),
      );
    }
  }

  /// Moves the highlight by [step], through the typed text after the last
  /// suggestion; ↓ on closed suggestions opens them.
  void _move(int step) {
    if (!open) {
      dismissed = false;
      sync(force: true);
      return;
    }
    final slots = picks.length + 1;
    setState(() => highlight = (highlight + 1 + step + slots) % slots - 1);
  }

  void _dismiss() {
    dismissed = true;
    sync(force: true);
  }

  /// The arrow keys, Enter on a highlighted suggestion and Esc, only while
  /// they act on the suggestions; otherwise the field keeps its own keys,
  /// as it does for an input method choosing among its candidates.
  Map<ShortcutActivator, VoidCallback> get _keys {
    if (widget.controller.value.composing.isValid) return const {};
    return {
      if (open) ...{
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
        const SingleActivator(LogicalKeyboardKey.escape): _dismiss,
      },
      if (open || (dismissed && picks.isNotEmpty))
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
      if (open && highlight >= 0) ...{
        const SingleActivator(LogicalKeyboardKey.enter): () =>
            _choose(highlight),
        const SingleActivator(LogicalKeyboardKey.numpadEnter): () =>
            _choose(highlight),
      },
    };
  }

  Widget _suggestion({
    required int index,
    required IconData icon,
    required String label,
    VoidCallback? onRemove,
  }) {
    final highlighted = index == highlight;
    return Builder(
      builder: (context) {
        // The highlighted row scrolls into view as the arrow keys reach it.
        if (highlighted) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted) context.findRenderObject()?.showOnScreen();
          });
        }
        return ListTile(
          dense: true,
          visualDensity: VisualDensity.compact,
          contentPadding: const EdgeInsets.fromLTRB(Gap.md, 0, Gap.xs, 0),
          tileColor: highlighted
              ? Theme.of(context).colorScheme.primary.withValues(alpha: .08)
              : null,
          leading: Icon(icon, size: IconSize.control),
          title: CutText(label),
          trailing: onRemove == null
              ? null
              : IconButton(
                  tooltip: '删除这条记录',
                  visualDensity: VisualDensity.compact,
                  onPressed: onRemove,
                  icon: const Icon(Icons.close_rounded, size: IconSize.small),
                ),
          onTap: () => _choose(index),
        );
      },
    );
  }

  List<Widget> _suggestionRows() {
    final recentFrom = offersTag ? 1 : 0;
    final matchesFrom = recentFrom + options.length;
    return [
      if (offersTag)
        _suggestion(
          index: 0,
          icon: Icons.sell_outlined,
          label: '按标签搜索 #$typed',
        ),
      if (options.isNotEmpty)
        _PanelHeader('最近搜索', onClear: widget.onClearRecent),
      for (final (index, option) in options.indexed)
        _suggestion(
          index: recentFrom + index,
          icon: option.startsWith('#') ? Icons.sell_outlined : Icons.history,
          label: option,
          onRemove: () => widget.onRemoveRecent(option),
        ),
      if (_matches.isNotEmpty || _matchIssue != null) const _PanelHeader('番剧'),
      for (final (index, subject) in _matches.indexed)
        _suggestion(
          index: matchesFrom + index,
          icon: Icons.movie_outlined,
          label: subject.title,
        ),
      if (_matchIssue case final issue?)
        Padding(
          padding: const EdgeInsets.fromLTRB(Gap.md, 0, Gap.md, Gap.sm),
          child: Text(
            '暂时无法联想番剧：$issue',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final focused = widget.focusNode.hasFocus;
    return LayoutBuilder(
      builder: (context, constraints) => CompositedTransformTarget(
        link: anchor,
        child: OverlayPortal(
          controller: suggestions,
          overlayChildBuilder: (context) => CompositedTransformFollower(
            link: anchor,
            targetAnchor: Alignment.bottomLeft,
            offset: const Offset(0, 6),
            child: Align(
              alignment: Alignment.topLeft,
              child: IgnorePointer(
                ignoring: !_visible,
                child: TextFieldTapRegion(
                  child: DirectionalEntrance(
                    animation: _anim,
                    direction: MotionDirection.down,
                    alignment: Alignment.topCenter,
                    child: _SuggestionPanel(
                      width: constraints.maxWidth,
                      children: _suggestionRows(),
                    ),
                  ),
                ),
              ),
            ),
          ),
          child: CallbackShortcuts(
            bindings: _keys,
            child: TextField(
              key: const PageStorageKey('catalogue-search-input'),
              controller: widget.controller,
              focusNode: widget.focusNode,
              textAlignVertical: TextAlignVertical.center,
              style: const TextStyle(fontSize: FontSize.body, height: 1.25),
              onSubmitted: (value) => widget.onSearch(value.trim()),
              decoration: InputDecoration(
                // On the page rather than a panel, it stands up off it.
                fillColor: scheme.surface,
                hintText: '搜索番剧或 #标签',
                contentPadding: const EdgeInsets.symmetric(horizontal: Gap.md),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 34,
                  minHeight: 32,
                ),
                suffixIconConstraints: const BoxConstraints(minHeight: 32),
                prefixIcon: const Icon(Icons.search, size: IconSize.control),
                suffixIcon: Padding(
                  padding: EdgeInsets.only(right: focused ? Gap.xs : Gap.sm),
                  child: _SearchSuffix(
                    focused: focused,
                    onSearch: () =>
                        widget.onSearch(widget.controller.text.trim()),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The suggestions under the search field, drawn like the app's menus: a
/// panel whose rows are inset by Gap.xs with controlBorderRadius corners.
class _SuggestionPanel extends StatelessWidget {
  const _SuggestionPanel({required this.width, required this.children});
  final double width;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: FloatingSurface(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 340),
        child: FloatingScroll(
          child: ListView(
            padding: const EdgeInsets.all(Gap.xs),
            shrinkWrap: true,
            children: children,
          ),
        ),
      ),
    ),
  );
}

/// The caption over a kind of suggestion, with 清除 when [onClear] is set.
class _PanelHeader extends StatelessWidget {
  const _PanelHeader(this.label, {this.onClear});
  final String label;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: Gap.md),
    child: SizedBox(
      // As tall as the row with the button, so the captions line up.
      height: 36,
      child: Row(
        children: [
          Text(label, style: Theme.of(context).textTheme.bodySmall),
          const Spacer(),
          if (onClear case final clear?)
            TextButton(onPressed: clear, child: const Text('清除')),
        ],
      ),
    ),
  );
}

/// The search button while the field has focus, its shortcut otherwise.
class _SearchSuffix extends StatelessWidget {
  const _SearchSuffix({required this.focused, required this.onSearch});
  final bool focused;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shortcut = Theme.of(context).platform == TargetPlatform.macOS
        ? '⌘ F'
        : 'Ctrl F';
    return MotionSwap(
      value: focused,
      alignment: Alignment.centerRight,
      child: focused
          // Out of the Tab order: it shows only while the field has the
          // focus, so reaching it would hide it and hand the focus back to
          // the field. Enter searches from the keyboard.
          ? ExcludeFocus(
              child: IconHover(
                child: IconButton(
                  tooltip: '搜索番剧',
                  style: IconButton.styleFrom(
                    visualDensity: VisualDensity.standard,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    minimumSize: const Size.square(24),
                    padding: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(
                      borderRadius: insetRadius(controlBorderRadius, Gap.xs),
                    ),
                  ),
                  onPressed: onSearch,
                  icon: const GestureIcon(
                    IconGesture.forward,
                    child: Icon(Icons.arrow_forward, size: IconSize.small),
                  ),
                ),
              ),
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHigh,
                    borderRadius: tightBorderRadius,
                  ),
                  child: Text(
                    shortcut,
                    style: TextStyle(
                      fontSize: FontSize.caption,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
