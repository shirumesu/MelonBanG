import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../../ui/core/motion.dart';
import '../../../ui/core/skin.dart';
import '../clock.dart';
import '../colors.dart';
import '../sitter.dart';
import 'flake.dart';
import 'snowfall.dart';
import 'sprites.dart';

/// The snow in front of a stage; see [Snowfall]. It hears the pointer over
/// what is under it and lets everything through.
class SnowLayer extends StatefulWidget {
  const SnowLayer({
    super.key,
    required this.clock,
    required this.weather,
    required this.options,
    required this.sitter,
    this.onPress,
  });
  final SkinClock clock;
  final Weather weather;
  final SnowOptions options;
  final Sitter sitter;

  /// A press at a place of the page nothing covers.
  final ValueChanged<Offset>? onPress;

  @override
  State<SnowLayer> createState() => _SnowLayerState();
}

class _SnowLayerState extends State<SnowLayer> {
  late final Snowfall _snow = Snowfall(
    clock: widget.clock,
    weather: widget.weather,
    stage: context.findAncestorRenderObjectOfType<RenderSkinStage>()!,
    options: widget.options,
  );
  SnowSprites? _sprites;
  late ChristmasColors _colors;
  ScrollNotificationObserverState? _scrolls;

  /// Whether this frame drew the snow.
  bool _drawn = false;

  @override
  void initState() {
    super.initState();
    _watchFrames();
  }

  /// A panel can grow or slide without this layer knowing. A look after each
  /// frame, whoever asked for it, keeps the snow on its edges; it asks for no
  /// frame itself.
  void _watchFrames() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _snow.follow(drawn: _drawn);
      _drawn = false;
      _watchFrames();
    });
  }

  /// A scroll is heard before the frame that shows it is laid out, so the
  /// snow moves in that same frame.
  void _onScroll(ScrollNotification notification) {
    if (notification is ScrollUpdateNotification) _snow.scrolled();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scrolls = ScrollNotificationObserver.of(context);
    if (scrolls != _scrolls) {
      _scrolls?.removeListener(_onScroll);
      _scrolls = scrolls..addListener(_onScroll);
    }
    final colors = ChristmasColors.of(context);
    final ratio = MediaQuery.devicePixelRatioOf(context);
    _snow.hold(still: motionReduced(context));
    if (_sprites?.ratio == ratio && _colors == colors) return;
    _colors = colors;
    _sprites?.dispose();
    _sprites = SnowSprites(colors, ratio);
    _snow.redraw();
  }

  @override
  void didUpdateWidget(SnowLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _snow.configure(widget.options);
  }

  @override
  void dispose() {
    _scrolls?.removeListener(_onScroll);
    _snow.dispose();
    _sprites?.dispose();
    super.dispose();
  }

  void _brush(PointerEvent event) {
    if (event.kind != PointerDeviceKind.mouse) return;
    _snow.brush(event.localPosition, event.localDelta);
  }

  void _press(PointerDownEvent event) {
    if (event.buttons & kPrimaryButton == 0) return;
    final at = event.localPosition;
    if (!_snow.covers(at)) widget.onPress?.call(at);
    _snow.press(at);
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: _press,
    onPointerHover: _brush,
    onPointerMove: _brush,
    child: IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: _SnowPainter(this, _sprites!, _colors),
        ),
      ),
    ),
  );
}

class _SnowPainter extends CustomPainter {
  _SnowPainter(this.layer, this.sprites, this.colors)
    : super(repaint: Listenable.merge([layer._snow, layer.widget.sitter]));
  final _SnowLayerState layer;
  final SnowSprites sprites;
  final ChristmasColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    layer._drawn = true;
    canvas
      ..save()
      // Nothing falls over the title bar or the sidebar.
      ..clipRect(Offset.zero & size);
    layer._snow.paint(
      canvas,
      size,
      sprites,
      colors,
      under: (seat) => layer.widget.sitter.paint(canvas, seat),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SnowPainter old) =>
      old.sprites != sprites ||
      old.colors != colors ||
      old.layer.widget.sitter != layer.widget.sitter;
}
