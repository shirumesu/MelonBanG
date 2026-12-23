import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../ui/core/motion.dart';
import '../clock.dart';
import '../colors.dart';
import 'flake.dart';
import 'sprites.dart';

/// Snow in the distance, falling past without touching anything. One flake
/// to every [room] square pixels.
class Drift extends StatefulWidget {
  const Drift({
    super.key,
    required this.clock,
    required this.weather,
    this.room = 8500,
  });
  final SkinClock clock;
  final Weather weather;
  final double room;

  @override
  State<Drift> createState() => _DriftState();
}

class _DriftState extends State<Drift> implements Moving {
  final _random = math.Random();
  final _flakes = <Flake>[];
  final _batch = SpriteBatch();

  /// Counts the beats, for the painter.
  final ValueNotifier<int> _moved = ValueNotifier(0);
  SnowSprites? _sprites;
  ChristmasColors? _colors;
  Size _size = Size.zero;
  double _strength = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final colors = ChristmasColors.of(context);
    final ratio = MediaQuery.devicePixelRatioOf(context);
    if (motionReduced(context)) {
      widget.clock.remove(this);
      _strength = 0;
    } else {
      widget.clock.add(this);
    }
    if (_sprites?.ratio == ratio && _colors == colors) return;
    _colors = colors;
    _sprites?.dispose();
    _sprites = SnowSprites(colors, ratio);
  }

  @override
  void dispose() {
    widget.clock.remove(this);
    _moved.dispose();
    _sprites?.dispose();
    super.dispose();
  }

  @override
  bool move(double dt) {
    final wanted = widget.clock.inUse ? 1.0 : 0.0;
    _strength = wanted > _strength
        ? math.min(wanted, _strength + dt / 1.4)
        : math.max(wanted, _strength - dt / .8);
    final wind = windAt(widget.weather.snowed);
    for (final flake in _flakes) {
      flake.fall(dt, wind, _size.width, _size.height);
    }
    _moved.value++;
    return _strength > 0 || wanted > 0;
  }

  void _paint(Canvas canvas, Size size) {
    if (size != _size) {
      _size = size;
      final count = (size.width * size.height / widget.room).round();
      if (_flakes.length > count) _flakes.length = count;
      while (_flakes.length < count) {
        _flakes.add(Flake(Depth.far, _random, size.width, size.height));
      }
    }
    _batch.begin(_sprites!);
    for (final flake in _flakes) {
      if (flake.x < 0 || flake.x > size.width) continue;
      final ends = math.min(flake.y / 40, (size.height - flake.y) / 60);
      _batch.add(
        flake.sprite,
        at: Offset(flake.x, flake.y),
        radius: flake.radius,
        alpha: flake.alpha * _strength * ends.clamp(0.0, 1.0),
      );
    }
    _batch.draw(canvas);
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(size: Size.infinite, painter: _DriftPainter(this)),
    ),
  );
}

class _DriftPainter extends CustomPainter {
  _DriftPainter(this.drift) : super(repaint: drift._moved);
  final _DriftState drift;

  @override
  void paint(Canvas canvas, Size size) => drift._paint(canvas, size);

  // Only colours change without a beat, and the next one draws them.
  @override
  bool shouldRepaint(_DriftPainter old) => true;
}
