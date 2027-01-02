import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/back_to_top.dart';
import '../core/motion.dart';
import '../core/page_widgets.dart';
import '../core/sidebar_tile.dart';
import '../core/theme.dart';
import 'setting_rows.dart';

/// Compared by identity: a new one for the same section scrolls there again.
class SettingsTarget {
  SettingsTarget(this.section);

  final String section;
}

/// New settings join a section rather than adding pages.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.sections, this.target});
  final List<SettingsSection> sections;
  final SettingsTarget? target;
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final scroll = ScrollController();
  final query = TextEditingController();
  final GlobalKey<State<StatefulWidget>> viewport = GlobalKey();
  final keys = <String, GlobalKey>{};
  final _current = ValueNotifier<String?>(null);
  bool _followScheduled = false;
  late Listenable _sectionChanges = _mergeSections();

  /// The contents click still scrolling: sections passed do not flash by in the
  /// column.
  Object? _jump;

  /// The section a contents click landed on; [flashes] replays its wash.
  String? flashing;
  int flashes = 0;

  Listenable _mergeSections() => Listenable.merge([
    for (final section in widget.sections) ?section.listenable,
  ]);

  @override
  void initState() {
    super.initState();
    if (widget.target case final target?) unawaited(_show(target));
  }

  @override
  void didUpdateWidget(SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.sections, oldWidget.sections)) {
      _sectionChanges = _mergeSections();
    }
    if (widget.target case final target?
        when !identical(target, oldWidget.target)) {
      unawaited(_show(target));
    }
  }

  /// Drops a search, which may hide the section.
  Future<void> _show(SettingsTarget target) async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    if (query.text.isNotEmpty) {
      setState(query.clear);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    await jump(target.section, flash: true);
  }

  @override
  void dispose() {
    _current.dispose();
    scroll.dispose();
    query.dispose();
    super.dispose();
  }

  List<SettingsSection> get visible {
    final text = query.text.trim().toLowerCase();
    if (text.isEmpty) return widget.sections;
    bool matches(String value) => value.toLowerCase().contains(text);
    return [
      for (final section in widget.sections)
        if (matches(section.title))
          section
        else if ([
              for (final group in section.groups)
                if (group.items.any((item) => matches(item.keywords)))
                  SettingsGroup(
                    group.items
                        .where((item) => matches(item.keywords))
                        .toList(),
                    title: group.title,
                  ),
            ]
            case final groups when groups.isNotEmpty)
          SettingsSection(
            id: section.id,
            title: section.title,
            icon: section.icon,
            groups: groups,
          ),
    ];
  }

  /// Marks the last section whose heading has reached the top of the page.
  void follow() {
    if (_jump != null) return;
    final box = viewport.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final top = box.localToGlobal(Offset.zero).dy;
    final sections = visible;
    var found = sections.firstOrNull?.id;
    for (final section in sections) {
      final heading =
          keys[section.id]?.currentContext?.findRenderObject() as RenderBox?;
      if (heading == null || !heading.attached) continue;
      if (heading.localToGlobal(Offset.zero).dy - top <= 96) {
        found = section.id;
      }
    }
    if (scroll.hasClients &&
        scroll.position.pixels >= scroll.position.maxScrollExtent - 4) {
      found = sections.lastOrNull?.id ?? found;
    }
    if (found != _current.value) _current.value = found;
  }

  Future<void> jump(String id, {bool flash = false}) async {
    final target = keys[id]?.currentContext;
    if (target == null) return;
    _current.value = id;
    final jump = _jump = Object();
    await Scrollable.ensureVisible(
      target,
      duration: motionDuration(context, 240),
      curve: MotionCurves.standard,
    );
    // A newer click takes over the scroll, which ends this one's here.
    if (!mounted || !identical(jump, _jump)) return;
    _jump = null;
    if (flash) {
      setState(() {
        flashing = id;
        flashes++;
      });
    }
  }

  @override
  Widget build(BuildContext context) => ShownListenableBuilder(
    listenable: _sectionChanges,
    builder: (_) => _page(),
  );

  Widget _page() {
    final sections = visible;
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            // Gives way first when the page gets narrow.
            width: (constraints.maxWidth - 608).clamp(172.0, 212.0),
            child: ValueListenableBuilder<String?>(
              valueListenable: _current,
              builder: (context, current, _) => _Contents(
                sections: sections,
                selected: sections.any((s) => s.id == current)
                    ? current
                    : sections.firstOrNull?.id,
                query: query,
                onQuery: () => setState(() {
                  _current.value = null;
                  if (scroll.hasClients) scroll.jumpTo(0);
                }),
                onSelect: (id) => jump(id, flash: true),
              ),
            ),
          ),
          Expanded(
            child: BackToTop(
              child: NotificationListener<ScrollNotification>(
                onNotification: _onScroll,
                child: LayoutBuilder(
                  key: viewport,
                  builder: (context, viewportSize) => SingleChildScrollView(
                    key: const PageStorageKey('settings-scroll'),
                    controller: scroll,
                    padding: const EdgeInsets.fromLTRB(
                      pageGutter,
                      0,
                      pageGutter,
                      0,
                    ),
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 880),
                        child: SettingsSearchQuery(
                          text: query.text.trim(),
                          child: _sectionList(sections, viewportSize.maxHeight),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  bool _onScroll(ScrollNotification notification) {
    // Only the page's own scrolling, which can report during layout, when
    // positions cannot be read yet.
    if (notification.depth != 0) return false;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (!_followScheduled) {
        _followScheduled = true;
        SchedulerBinding.instance.addPostFrameCallback((_) {
          _followScheduled = false;
          if (mounted) follow();
        });
      }
    } else {
      follow();
    }
    return false;
  }

  Widget _sectionList(List<SettingsSection> sections, double viewportHeight) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (sections.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: Gap.xl),
              child: EmptyState(
                text: '没有与“${query.text.trim()}”相关的设置',
                detail: '换个说法试试，比如“代理”“字幕组”“缓存”',
                actionLabel: '清除搜索',
                action: () => setState(() {
                  query.clear();
                  _current.value = null;
                }),
              ),
            ),
          for (final (index, section) in sections.indexed)
            _SectionView(
              key: keys.putIfAbsent(section.id, GlobalKey.new),
              section: section,
              first: index == 0,
              flash: section.id == flashing ? flashes : null,
            ),
          // The last sections can still scroll to the top.
          SizedBox(height: math.max(Gap.xxl, viewportHeight * .6)),
        ],
      );
}

class _Contents extends StatefulWidget {
  const _Contents({
    required this.sections,
    required this.selected,
    required this.query,
    required this.onQuery,
    required this.onSelect,
  });
  final List<SettingsSection> sections;
  final String? selected;
  final TextEditingController query;
  final VoidCallback onQuery;
  final ValueChanged<String> onSelect;

  @override
  State<_Contents> createState() => _ContentsState();
}

class _ContentsState extends State<_Contents> {
  final _tiles = <String, GlobalKey>{};

  @override
  void didUpdateWidget(_Contents oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected == oldWidget.selected) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _keepSelectedInView());
  }

  void _keepSelectedInView() {
    final tile = _tiles[widget.selected]?.currentContext;
    if (tile == null) return;
    for (final policy in const [
      ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    ]) {
      Scrollable.ensureVisible(tile, alignmentPolicy: policy);
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(pageGutter, Gap.lg, 0, Gap.lg),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Gap.md, Gap.xs, 0, Gap.md),
          child: Text('设置', style: Theme.of(context).textTheme.titleLarge),
        ),
        CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): () {
              if (widget.query.text.isEmpty) {
                FocusScope.of(context).unfocus();
              } else {
                widget.query.clear();
                widget.onQuery();
              }
            },
          },
          child: TextField(
            controller: widget.query,
            onChanged: (_) => widget.onQuery(),
            decoration: InputDecoration(
              hintText: '搜索设置',
              prefixIcon: const Icon(Icons.search, size: IconSize.control),
              // The glyph lines up with the icons of the entries below.
              prefixIconConstraints: const BoxConstraints(minWidth: 44),
              suffixIcon: ListenableBuilder(
                listenable: widget.query,
                builder: (context, _) => widget.query.text.isEmpty
                    ? const SizedBox.shrink()
                    : IconButton(
                        tooltip: '清除',
                        iconSize: 16,
                        onPressed: () {
                          widget.query.clear();
                          widget.onQuery();
                        },
                        icon: const Icon(Icons.close),
                      ),
              ),
            ),
          ),
        ),
        const SizedBox(height: Gap.md),
        Expanded(
          child: ListView(
            children: [
              MotionSelection<String>(
                selected: widget.selected,
                highlight: sidebarHighlight(context),
                builder: (context, keyOf) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final section in widget.sections)
                      Padding(
                        key: _tiles.putIfAbsent(section.id, GlobalKey.new),
                        padding: const EdgeInsets.only(bottom: Gap.xs),
                        child: SidebarTile(
                          key: keyOf(section.id),
                          label: section.title,
                          icon: section.icon,
                          selected: section.id == widget.selected,
                          onTap: () => widget.onSelect(section.id),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _SectionView extends StatelessWidget {
  const _SectionView({
    super.key,
    required this.section,
    required this.first,
    this.flash,
  });
  final SettingsSection section;
  final bool first;

  /// Changes each time a contents click lands here.
  final int? flash;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.only(
            top: first ? Gap.lg : Gap.xxl,
            bottom: Gap.md,
          ),
          child: Row(
            children: [
              Icon(
                section.icon,
                size: IconSize.row,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: Gap.sm),
              Text(section.title, style: text.titleMedium),
            ],
          ),
        ),
        for (final (index, group) in section.groups.indexed) ...[
          if (group.title case final title?)
            Padding(
              padding: EdgeInsets.fromLTRB(
                panelInset,
                index == 0 ? 0 : Gap.lg,
                panelInset,
                Gap.sm,
              ),
              child: Text(
                title,
                style: text.bodySmall?.copyWith(fontWeight: FontWeight.w400),
              ),
            )
          else if (index > 0)
            const SizedBox(height: Gap.lg),
          _JumpFlash(
            flash: index == 0 ? flash : null,
            child: MelonPanel(
              padding: EdgeInsets.zero,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (row, item) in group.items.indexed) ...[
                    if (row > 0) const InsetDivider(),
                    item.child,
                  ],
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _JumpFlash extends StatefulWidget {
  const _JumpFlash({required this.flash, required this.child});
  final int? flash;
  final Widget child;

  @override
  State<_JumpFlash> createState() => _JumpFlashState();
}

class _JumpFlashState extends State<_JumpFlash>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, value: 1);

  @override
  void didUpdateWidget(_JumpFlash oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.flash == null || widget.flash == oldWidget.flash) return;
    _controller.duration = motionDuration(context, 700);
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) => DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          color: primary.withValues(
            alpha: .16 * (1 - MotionCurves.fade.transform(_controller.value)),
          ),
          borderRadius: panelBorderRadius,
        ),
        child: child,
      ),
    );
  }
}
