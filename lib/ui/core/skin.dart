import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/settings.dart';
import 'palette.dart';

/// What a [SkinSurface] is. The interface says only this; whether anything
/// comes of it is up to the skin worn.
enum SkinRole {
  panel,

  /// A panel under a heading row, one of a page's main blocks.
  headedPanel,

  /// A button with a fill or an outline.
  button,
  poster,

  /// One of many small cells side by side, such as an episode.
  cell,

  /// Something that floats over the page, such as a bar along its foot: what
  /// lies on the page stays under it.
  floating,
}

/// A place where a skin may put something of its own; see [SkinSlot].
enum SkinSpot {
  /// The logotype at the sidebar's head.
  brand,

  /// The account's picture in the sidebar.
  avatar,

  /// The room between the sidebar's upper and lower entries.
  sidebarRest,

  /// The line across the window while the app is busy; active meanwhile.
  windowBusy,

  /// The mark of an empty page.
  emptyMark,

  /// The mark of a notice that something is done.
  doneMark,

  /// The line saying what became of a show's place in the collection; active
  /// once it says the show has joined.
  joined,

  /// The dot of a show on today's timeline; active once it has aired.
  timelineDot,

  /// Half of the line beside a row of today's timeline, the upper where
  /// [SkinSlot.seed] is even; active where that time has passed.
  timelineRail,

  /// The card counting down to the next episode.
  nextEpisode,

  /// The round button that goes back to a page's top.
  backToTop,
}

/// What kind of place a [SkinStage] is.
enum SkinPlace {
  page,

  /// The panel beside a video, where nothing may move by itself.
  besideVideo,
}

/// Paints on the round [knob] of a switch or slider, which is of [color] and
/// has rolled [turn] times round.
typedef KnobFace = void Function(
  Canvas canvas,
  RRect knob,
  Color color,
  double turn,
);

/// Paints the filled part of a progress line.
typedef ProgressFill = void Function(Canvas canvas, RRect filled);

/// Something a skin lets the user turn off, listed in settings while the
/// skin is worn.
@immutable
class SkinOption {
  const SkinOption(
    this.setting, {
    required this.title,
    this.detail,
    this.help,
    this.keywords = '',
    this.needs = const [],
  });
  final BoolSetting setting;
  final String title;

  /// What it does, under its title.
  final String? detail;

  /// How it is used, behind the question mark.
  final String? help;

  /// More words the settings search finds it by.
  final String keywords;

  /// Settings that must be on for this one to mean anything.
  final List<BoolSetting> needs;
}

/// What is known of a skin before it is worn: its name, its colours and the
/// painters of small parts. It changes how things look, never their size,
/// place or meaning. What the skin draws of its own, and the pictures that
/// takes, come with [wear] and go when it is taken off.
@immutable
class SkinLook {
  const SkinLook({
    required this.id,
    required this.name,
    required this.icon,
    required this.light,
    required this.dark,
    required this.options,
    required this.wear,
    this.knob,
    this.progress,
  });

  /// Saved as the theme colour, beside the ids of the plain colours.
  final String id;
  final String name;

  /// On its swatch in settings.
  final IconData icon;
  final MelonPalette light;
  final MelonPalette dark;
  final List<SkinOption> options;
  final Skin Function(Settings settings) wear;
  final KnobFace? knob;

  /// For a line of the given height; null where it is too thin to dress.
  final ProgressFill? Function(double height)? progress;
}

/// A skin being worn, from [SkinLook.wear] until [dispose].
abstract class Skin {
  /// Between the ground of [place] and what stands there, as large as it is.
  Widget behind(SkinPlace place);

  /// Over what stands in [place], under dialogs and menus. It must let clicks
  /// through.
  Widget front(SkinPlace place);

  /// Over all of the window, dialogs and menus included. It must let clicks
  /// through.
  Widget get over;

  /// The window was pressed at [at], anywhere but in a [SkinHush].
  void press(Offset at);

  /// What stands in [slot]; its child as it is unless the skin has
  /// something for the spot. Takes the child's size and leaves its clicks.
  Widget dress(BuildContext context, SkinSlot slot);

  /// A spinner in place of the ring; null for the ring.
  Widget? spinner(double size, Color color);

  void dispose();
}

/// Wears [look] for everything below, dialogs included: a new look replaces
/// the old one at once, null for none.
class SkinWearer extends StatefulWidget {
  const SkinWearer({
    super.key,
    required this.look,
    required this.settings,
    required this.child,
  });
  final SkinLook? look;
  final Settings settings;
  final Widget child;

  @override
  State<SkinWearer> createState() => _SkinWearerState();
}

class _SkinWearerState extends State<SkinWearer> {
  Skin? _skin;

  @override
  void initState() {
    super.initState();
    _change();
  }

  @override
  void didUpdateWidget(SkinWearer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.look != widget.look) _change();
  }

  void _change() {
    final old = _skin;
    _skin = widget.look?.wear(widget.settings);
    // Its widgets go in this frame's build.
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  @override
  void dispose() {
    _skin?.dispose();
    super.dispose();
  }

  /// The press that went to a [SkinHush]; it hears of it before this does.
  int? _hushed;

  void _press(PointerDownEvent event) {
    if (event.pointer != _hushed) _skin?.press(event.localPosition);
  }

  @override
  Widget build(BuildContext context) => SkinScope._(
    look: widget.look,
    skin: _skin,
    hush: (pointer) => _hushed = pointer,
    child: Listener(
      onPointerDown: _press,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Keyed, so the app keeps its state as a skin comes and goes.
          KeyedSubtree(key: const ValueKey('window'), child: widget.child),
          if (_skin case final skin?)
            KeyedSubtree(key: const ValueKey('over'), child: skin.over),
        ],
      ),
    ),
  );
}

/// Presses in [child] are none of the skin's business, such as on a video.
class SkinHush extends StatelessWidget {
  const SkinHush({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (event) => context
        .getInheritedWidgetOfExactType<SkinScope>()
        ?._hush(event.pointer),
    child: child,
  );
}

class SkinScope extends InheritedWidget {
  const SkinScope._({
    required this.look,
    required this.skin,
    required this._hush,
    required super.child,
  });
  final SkinLook? look;
  final Skin? skin;
  final ValueChanged<int> _hush;

  /// The look worn, null for none.
  static SkinLook? lookOf(BuildContext context) => _of(context)?.look;

  /// The skin worn, null for none.
  static Skin? of(BuildContext context) => _of(context)?.skin;

  static SkinScope? _of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SkinScope>();

  @override
  bool updateShouldNotify(SkinScope oldWidget) => oldWidget.skin != skin;
}

/// [child] between what a skin draws [Skin.behind] and in [Skin.front] of it.
/// [bare] while it wants neither, such as a page that is a video.
class SkinStage extends StatelessWidget {
  const SkinStage({
    super.key,
    required this.child,
    this.place = SkinPlace.page,
    this.bare = false,
  });
  final Widget child;
  final SkinPlace place;
  final bool bare;

  @override
  Widget build(BuildContext context) {
    final skin = bare ? null : SkinScope.of(context);
    return _StageBox(
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          if (skin != null)
            KeyedSubtree(
              key: const ValueKey('behind'),
              child: skin.behind(place),
            ),
          // Keyed, so the pages keep their state as a skin comes and goes.
          KeyedSubtree(key: const ValueKey('pages'), child: child),
          if (skin != null)
            KeyedSubtree(
              key: const ValueKey('front'),
              child: skin.front(place),
            ),
        ],
      ),
    );
  }
}

class _StageBox extends SingleChildRenderObjectWidget {
  const _StageBox({required Widget super.child});

  @override
  RenderSkinStage createRenderObject(BuildContext context) => RenderSkinStage();
}

/// Knows every [SkinSurface] on it, shown or not, but for those on a stage of
/// their own. Those of dialogs are on none.
class RenderSkinStage extends RenderProxyBox {
  final Set<RenderSkinSurface> surfaces = {};
}

/// [child] in a place a skin may dress. [active] is what the place says of
/// itself (see [SkinSpot]); [seed] tells places of one kind apart.
class SkinSlot extends StatelessWidget {
  const SkinSlot(
    this.spot, {
    super.key,
    this.active = true,
    this.seed = 0,
    this.child = const SizedBox.expand(),
  });
  final SkinSpot spot;
  final bool active;
  final int seed;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      SkinScope.of(context)?.dress(context, this) ?? child;
}

/// Marks [child] as something that stands on the page, for a skin that has
/// to know where the interface's edges are. It draws nothing itself.
class SkinSurface extends SingleChildRenderObjectWidget {
  const SkinSurface({
    super.key,
    required this.role,
    required this.radius,
    required Widget super.child,
  });
  final SkinRole role;
  final BorderRadius radius;

  @override
  RenderSkinSurface createRenderObject(BuildContext context) =>
      RenderSkinSurface(role, radius);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderSkinSurface renderObject,
  ) => renderObject
    ..role = role
    ..radius = radius;
}

class RenderSkinSurface extends RenderProxyBox {
  RenderSkinSurface(this.role, this.radius);

  /// Read afresh by a skin each time it looks; nothing here depends on them.
  SkinRole role;
  BorderRadius radius;

  RenderSkinStage? _stage;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    var above = parent;
    while (above != null && above is! RenderSkinStage) {
      above = above.parent;
    }
    _stage = above as RenderSkinStage?;
    _stage?.surfaces.add(this);
  }

  @override
  void detach() {
    _stage?.surfaces.remove(this);
    _stage = null;
    super.detach();
  }

  /// Where it stands on its stage, and what of the stage it can be seen
  /// through: the scrolling areas and other clips it is in. Null while it is
  /// not drawn, such as on a page kept hidden.
  ({Rect rect, Rect clip})? get place {
    final stage = _stage;
    if (stage == null || !hasSize) return null;
    final path = <RenderObject>[this];
    for (RenderObject node = this; node != stage;) {
      final above = node.parent!;
      if (!above.paintsChild(node)) return null;
      path.add(above);
      node = above;
    }
    final transform = Matrix4.identity();
    var clip = Offset.zero & stage.size;
    for (var i = path.length - 1; i > 0; i--) {
      final above = path[i];
      final child = path[i - 1];
      if (above.describeApproximatePaintClip(child) case final own?) {
        clip = clip.intersect(MatrixUtils.transformRect(transform, own));
        if (clip.isEmpty) return null;
      }
      above.applyPaintTransform(child, transform);
    }
    return (
      rect: MatrixUtils.transformRect(transform, Offset.zero & size),
      clip: clip,
    );
  }
}
