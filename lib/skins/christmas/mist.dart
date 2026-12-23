import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../ui/core/motion.dart';
import '../../ui/core/pointer_lamp.dart';
import 'clock.dart';

/// Where moisture gathers on a pane.
enum MistShape {
  /// Round the edges of a small window, thickest at its foot.
  window,

  /// Up from the foot of the page.
  foot,

  /// Round the edges of a picture, leaving its middle clear.
  picture,
}

/// Moisture on the glass. The mouse wipes it as it passes, a drop or two
/// runs down from there, and it slowly gathers again. It is one picture,
/// drawn again only while it changes.
class MistPane extends StatefulWidget {
  const MistPane({
    super.key,
    required this.clock,
    required this.shape,
    required this.color,
  });
  final SkinClock clock;
  final MistShape shape;

  /// At its thickest.
  final Color color;

  @override
  State<MistPane> createState() => _MistPaneState();
}

class _MistPaneState extends State<MistPane> implements Moving {
  final _random = math.Random();
  final ValueNotifier<int> _changed = ValueNotifier(0);
  final _wipes = <_Wipe>[];
  final _drops = <_Drop>[];

  /// The glass before anything was wiped, and as it is now.
  ui.Image? _full;
  ui.Image? _now;
  static ui.Image? _finger;
  Size _size = Size.zero;
  bool _stale = true;

  /// The last place wiped, null while the mouse is off the pane.
  Offset? _last;

  /// How far it has wiped since a drop last formed.
  double _wiped = 0;
  Timer? _gathering;
  bool _still = false;

  static const _reach = 24.0;
  static const _spacing = 7.0;
  static const _most = 900;

  @override
  void initState() {
    super.initState();
    LampPointer.instance.addListener(_follow);
    widget.clock.add(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = motionReduced(context);
  }

  @override
  void didUpdateWidget(MistPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.color != widget.color) _forget();
  }

  @override
  void dispose() {
    LampPointer.instance.removeListener(_follow);
    widget.clock.remove(this);
    _gathering?.cancel();
    _full?.dispose();
    _now?.dispose();
    _changed.dispose();
    super.dispose();
  }

  void _forget() {
    _full?.dispose();
    _full = null;
    _stale = true;
  }

  // --- wiping

  void _follow() {
    final pointer = LampPointer.instance.position;
    final box = context.findRenderObject() as RenderBox?;
    if (pointer == null || box == null || !box.hasSize) {
      _last = null;
      return;
    }
    final at = box.globalToLocal(pointer);
    if (!(Offset.zero & box.size).inflate(_reach).contains(at)) {
      _last = null;
      return;
    }
    final from = _last;
    if (from == null) {
      _last = at;
      return;
    }
    final way = at - from;
    final count = way.distance ~/ _spacing;
    if (count == 0) return;
    final step = way / way.distance * _spacing;
    for (var i = 1; i <= count; i++) {
      _wipe(from + step * i.toDouble());
    }
    _last = from + step * count.toDouble();
    _refresh();
  }

  void _wipe(Offset at) {
    if (_wipes.length >= _most) _wipes.removeAt(0);
    _wipes.add(
      _Wipe(
        at,
        radius: _reach * (.88 + _random.nextDouble() * .24),
        strength: .36,
        // Not all at once, or it would come back as one shape.
        lasts: 45 + _random.nextDouble() * 25,
      ),
    );
    _wiped += _spacing;
    if (_still || _drops.length >= 5 || _wiped < 150) return;
    if (_random.nextDouble() > .12) return;
    _wiped = 0;
    _drops.add(
      _Drop(
        at + Offset((_random.nextDouble() - .5) * 16, _reach * .7),
        radius: 1.5 + _random.nextDouble() * 1.1,
      ),
    );
  }

  void _refresh() {
    _stale = true;
    _changed.value++;
    if (_drops.isNotEmpty) widget.clock.wake();
    // It comes back too slowly to need every frame.
    _gathering ??= Timer.periodic(const Duration(milliseconds: 400), (timer) {
      for (final wipe in _wipes) {
        wipe.age += .4;
      }
      _wipes.removeWhere((wipe) => wipe.age >= wipe.lasts);
      _stale = true;
      _changed.value++;
      if (_wipes.isEmpty) {
        timer.cancel();
        _gathering = null;
      }
    });
  }

  @override
  bool move(double dt) {
    if (_drops.isEmpty) return false;
    _drops.removeWhere((drop) {
      if (!drop.move(dt, _random)) return true;
      if (drop.leavesTrail) {
        _wipes.add(
          _Wipe(
            drop.at,
            radius: drop.radius * 1.9,
            strength: .5,
            lasts: 18 + _random.nextDouble() * 14,
          ),
        );
      }
      return drop.at.dy > _size.height + 4;
    });
    _refresh();
    return _drops.isNotEmpty;
  }

  // --- drawing

  void _paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    if (size != _size) {
      _size = size;
      _forget();
    }
    if (_stale) {
      _stale = false;
      _now?.dispose();
      _now = _render(size);
    }
    final image = _now!;
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.low,
    );
    for (final drop in _drops) {
      drop.paint(canvas);
    }
  }

  /// The mist less what was wiped, a pixel to a point: there is nothing
  /// sharp in it.
  ui.Image _render(Size size) {
    final full = _full ??= _condense(size);
    final bounds = Offset.zero & size;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..drawImage(full, Offset.zero, Paint());
    if (_wipes.isNotEmpty) {
      final finger = _finger ??= _drawFinger();
      final places = Float32List(_wipes.length * 4);
      final sources = Float32List(_wipes.length * 4);
      final tints = Int32List(_wipes.length);
      for (final (i, wipe) in _wipes.indexed) {
        final scale = wipe.radius * 2 / finger.width;
        places
          ..[i * 4] = scale
          ..[i * 4 + 2] = wipe.at.dx - wipe.radius
          ..[i * 4 + 3] = wipe.at.dy - wipe.radius;
        sources
          ..[i * 4 + 2] = finger.width.toDouble()
          ..[i * 4 + 3] = finger.height.toDouble();
        tints[i] = Color.fromRGBO(255, 255, 255, wipe.now).toARGB32();
      }
      canvas.drawRawAtlas(
        finger,
        places,
        sources,
        tints,
        BlendMode.modulate,
        bounds.inflate(_reach),
        Paint()
          ..blendMode = BlendMode.dstOut
          ..filterQuality = FilterQuality.low,
      );
    }
    return _finish(recorder, size);
  }

  static ui.Image _finish(ui.PictureRecorder recorder, Size size) {
    final picture = recorder.endRecording();
    final image = picture.toImageSync(size.width.ceil(), size.height.ceil());
    picture.dispose();
    return image;
  }

  /// A soft round spot, for one place the glass was touched.
  static ui.Image _drawFinger() {
    const radius = 32.0;
    final recorder = ui.PictureRecorder();
    final rect = Rect.fromCircle(
      center: const Offset(radius, radius),
      radius: radius,
    );
    Canvas(recorder).drawOval(
      rect,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0xffffffff), Color(0xe6ffffff), Color(0x00ffffff)],
          stops: [0, .5, 1],
        ).createShader(rect),
    );
    return _finish(recorder, const Size.square(radius * 2));
  }

  /// The untouched glass: the shape, thinned out here and there, with fine
  /// drops in it.
  ui.Image _condense(Size size) {
    // The same glass every time it is drawn.
    final random = math.Random(7);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final bounds = Offset.zero & size;
    canvas.saveLayer(bounds, Paint());
    canvas.drawRect(bounds, Paint()..color = widget.color);
    final patches = (size.width * size.height / 5200).round().clamp(8, 90);
    for (var i = 0; i < patches; i++) {
      final center = Offset(
        random.nextDouble() * size.width,
        random.nextDouble() * size.height,
      );
      final rect = Rect.fromCircle(
        center: center,
        radius: 34 + random.nextDouble() * 60,
      );
      canvas.drawOval(
        rect,
        Paint()
          ..blendMode = BlendMode.dstOut
          ..shader = RadialGradient(
            colors: [
              Color.fromRGBO(0, 0, 0, .12 + random.nextDouble() * .2),
              const Color(0x00000000),
            ],
          ).createShader(rect),
      );
    }
    final beads = [
      for (var i = 0; i < (size.width * size.height / 90).round(); i++)
        Offset(
          random.nextDouble() * size.width,
          random.nextDouble() * size.height,
        ),
    ];
    canvas.drawPoints(
      ui.PointMode.points,
      beads,
      Paint()
        ..color = widget.color.withValues(alpha: widget.color.a * .5)
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 1.3,
    );
    for (final shader in _fades(bounds)) {
      canvas.drawRect(
        bounds,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = shader,
      );
    }
    canvas.restore();
    return _finish(recorder, size);
  }

  /// What is left of the mist from place to place; one after another.
  List<ui.Shader> _fades(Rect bounds) {
    Shader up(List<double> alphas, List<double> stops) => LinearGradient(
      begin: Alignment.bottomCenter,
      end: Alignment.topCenter,
      colors: [for (final a in alphas) Color.fromRGBO(0, 0, 0, a)],
      stops: stops,
    ).createShader(bounds);
    Shader across(List<double> alphas, List<double> stops) => LinearGradient(
      colors: [for (final a in alphas) Color.fromRGBO(0, 0, 0, a)],
      stops: stops,
    ).createShader(bounds);
    return switch (widget.shape) {
      MistShape.window => [
        up(const [0, .8, .5, .3, 0], const [0, .2, .44, .72, 1]),
        across(const [1, .62, .55, .7, 0], const [0, .3, .6, .78, .96]),
      ],
      MistShape.foot => [
        up(const [1, .55, .16, 0], const [0, .3, .68, 1]),
        // The sidebar runs into the page there without an edge.
        across(const [0, 1], [0, 48 / math.max(48, bounds.width)]),
      ],
      MistShape.picture => [
        RadialGradient(
          radius: .9,
          colors: const [
            Color(0x00000000),
            Color(0x1a000000),
            Color(0xb3000000),
            Color(0xff000000),
          ],
          stops: const [.3, .55, .86, 1],
          transform: _Stretch(bounds),
        ).createShader(bounds),
      ],
    };
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(size: Size.infinite, painter: _MistPainter(this)),
    ),
  );
}

/// Makes a round gradient as wide as its box.
class _Stretch extends GradientTransform {
  const _Stretch(this.box);
  final Rect box;

  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) {
    final center = box.center;
    final short = box.shortestSide;
    return Matrix4.identity()
      ..translateByDouble(center.dx, center.dy, 0, 1)
      ..scaleByDouble(box.width / short, box.height / short, 1, 1)
      ..translateByDouble(-center.dx, -center.dy, 0, 1);
  }
}

class _MistPainter extends CustomPainter {
  _MistPainter(this.pane) : super(repaint: pane._changed);
  final _MistPaneState pane;

  @override
  void paint(Canvas canvas, Size size) => pane._paint(canvas, size);

  @override
  bool shouldRepaint(_MistPainter old) => pane._stale;
}

/// One place the glass was touched, until it has misted over again.
class _Wipe {
  _Wipe(
    this.at, {
    required this.radius,
    required this.strength,
    required this.lasts,
  });
  final Offset at;
  final double radius;
  final double strength;
  final double lasts;
  double age = 0;

  double get now {
    final left = 1 - age / lasts;
    return strength * left * left * (3 - 2 * left);
  }
}

/// A drop running down: it hesitates, runs on, and wears itself out.
class _Drop {
  _Drop(this.at, {required this.radius});
  Offset at;
  double radius;
  double _speed = 0;
  double _wanted = 14;
  double _until = 0;
  double _trail = 0;

  /// Has come far enough to leave another bit of its track.
  bool leavesTrail = false;

  bool move(double dt, math.Random random) {
    _until -= dt;
    if (_until <= 0) {
      _until = .25 + random.nextDouble() * .9;
      _wanted = random.nextDouble() < .3 ? 2 : 14 + random.nextDouble() * 38;
    }
    _speed += (_wanted - _speed) * math.min(1, 5 * dt);
    final way = _speed * dt;
    at += Offset(math.sin(at.dy * .09 + radius * 9) * way * .12, way);
    radius -= way * .0052;
    _trail += way;
    leavesTrail = _trail > 3;
    if (leavesTrail) _trail = 0;
    return radius > .7;
  }

  void paint(Canvas canvas) {
    final body = Rect.fromCenter(
      center: at,
      width: radius * 2,
      height: radius * 2.5,
    );
    canvas
      ..drawOval(body, Paint()..color = const Color(0x2e35606e))
      ..drawOval(
        body.deflate(radius * .22).shift(Offset(0, -radius * .12)),
        Paint()..color = const Color(0x66ffffff),
      )
      ..drawCircle(
        at + Offset(-radius * .3, -radius * .5),
        radius * .28,
        Paint()..color = const Color(0xd9ffffff),
      );
  }
}
