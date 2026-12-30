import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/catalog.dart';
import '../../domain/play_candidate.dart';
import '../../features/playback/playback.dart';
import '../../features/playback/resource_search.dart';
import '../acquisition/resource_search_view.dart';
import '../core/floating_surface.dart';

class PlayerResourceSheet extends StatefulWidget {
  const PlayerResourceSheet({
    super.key,
    required this.newSearch,
    required this.playback,
    required this.subject,
    required this.episodeId,
    required this.visible,
    required this.onClose,
    required this.onPlay,
    required this.onOpenPage,
    required this.onOpenSources,
    required this.onOpenDownloads,
  });
  final ResourceSearchController Function() newSearch;
  final Playback playback;
  final Subject subject;
  final int? episodeId;
  final bool visible;
  final VoidCallback onClose;
  final Future<void> Function(PlayCandidate candidate, Episode episode) onPlay;

  /// Continues this search on the resources page.
  final void Function(ResourceSearchController search) onOpenPage;
  final VoidCallback onOpenSources;
  final VoidCallback onOpenDownloads;
  @override
  State<PlayerResourceSheet> createState() => _PlayerResourceSheetState();
}

class _PlayerResourceSheetState extends State<PlayerResourceSheet> {
  final focus = FocusScopeNode();
  bool initialized = false;
  ResourceSearchController? search;
  int _plays = 0;
  Episode? get episode =>
      switch (widget.episodeId ?? widget.playback.session?.episodeId) {
        final id? => widget.subject.episode(id),
        null => null,
      };

  /// The search for the shown episode; another episode starts a new one, so
  /// the previous view never sees the change.
  ResourceSearchController searchFor(Episode? episode) {
    final current = search;
    if (current != null &&
        current.state.subject?.id == widget.subject.id &&
        current.state.episode?.id == episode?.id) {
      return current;
    }
    if (current != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => current.dispose());
    }
    return search = widget.newSearch()..open(widget.subject, episode: episode);
  }

  @override
  void initState() {
    super.initState();
    initialized = widget.visible;
  }

  @override
  void didUpdateWidget(PlayerResourceSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible) initialized = true;
    if (widget.visible && !oldWidget.visible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.visible) focus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    focus.dispose();
    search?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FocusScope(
    node: focus,
    onKeyEvent: (_, event) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.escape) {
        widget.onClose();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
    child: FloatingSurface(
      color: Theme.of(context).colorScheme.surface,
      child: !initialized ? const SizedBox.shrink() : view(episode),
    ),
  );

  Widget view(Episode? episode) {
    final search = searchFor(episode);
    return KeyedSubtree(
      key: const PageStorageKey('player-resources'),
      child: ResourceSearchView(
        key: ValueKey('resources:${widget.subject.id}:${episode?.id}'),
        search: search,
        active: widget.visible,
        onPlay: (candidate, target) async {
          final play = ++_plays;
          await widget.onPlay(candidate, target);
          // One replaced by another pick ends normally too.
          if (mounted && play == _plays) widget.onClose();
        },
        onOpenSources: widget.onOpenSources,
        onOpenDownloads: widget.onOpenDownloads,
        actions: [
          TextButton(
            onPressed: () => widget.onOpenPage(search),
            child: const Text('在页面中打开'),
          ),
          IconButton(
            tooltip: '关闭资源窗口',
            onPressed: widget.onClose,
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }
}
