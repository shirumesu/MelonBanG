import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../ui/core/motion.dart';
import '../clock.dart';
import '../colors.dart';
import 'sprites.dart';

/// The ice crystals a press throws up, anywhere in the window.
class Crystals extends ChangeNotifier implements Moving {
  Crystals(this.clock);
  final SkinClock clock;
  final _random = math.Random();
  final _crystals = <_Crystal>[];

  static const _count = 6;

  double _between(double low, double high) =>
      low + (high - low) * _random.nextDouble();

  void throwUp(Offset at) {
    for (var i = 0; i < _count; i++) {
      final angle = (i + _between(-.3, .3)) * math.pi * 2 / _count;
      final speed = _between(45, 105);
      _crystals.add(
        _Crystal(
          at: at,
          way:
              Offset(math.cos(angle), math.sin(angle)) * speed -
              const Offset(0, 18),
          radius: _between(2.6, 4.6),
          turn: _between(0, 6),
          spin: _between(-3, 3),
          sprite: i.isEven ? SnowSprite.star : SnowSprite.fern,
        ),
      );
    }
    clock.add(this);
  }

  @override
  bool move(double dt) {
    _crystals.removeWhere((crystal) => !crystal.move(dt));
    notifyListeners();
    if (_crystals.isNotEmpty) return true;
    clock.remove(this);
    return false;
  }

  @override
  void dispose() {
    clock.remove(this);
    super.dispose();
  }
}

class _Crystal {
  _Crystal({
    required this.at,
    required this._way,
    required this.radius,
    required this.turn,
    required this._spin,
    required this.sprite,
  });
  final double radius;
  final SnowSprite sprite;
  final double _spin;
  Offset at;
  Offset _way;
  double turn;
  double life = 1;

  bool move(double dt) {
    life -= dt / .75;
    _way = _way * math.exp(-3.4 * dt) + Offset(0, 60 * dt);
    at += _way * dt;
    turn += _spin * dt;
    return life > 0;
  }
}

/// Where [crystals] are seen, over everything else.
class CrystalLayer extends StatefulWidget {
  const CrystalLayer({super.key, required this.crystals});
  final Crystals crystals;

  @override
  State<CrystalLayer> createState() => _CrystalLayerState();
}

class _CrystalLayerState extends State<CrystalLayer> {
  final _batch = SpriteBatch();
  SnowSprites? _sprites;
  ChristmasColors? _colors;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final colors = ChristmasColors.of(context);
    final ratio = MediaQuery.devicePixelRatioOf(context);
    if (_sprites?.ratio == ratio && _colors == colors) return;
    _colors = colors;
    _sprites?.dispose();
    _sprites = SnowSprites(colors, ratio);
  }

  @override
  void dispose() {
    _sprites?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: motionReduced(context)
          ? const SizedBox.expand()
          : CustomPaint(size: Size.infinite, painter: _CrystalsPainter(this)),
    ),
  );
}

class _CrystalsPainter extends CustomPainter {
  _CrystalsPainter(this.layer) : super(repaint: layer.widget.crystals);
  final _CrystalLayerState layer;

  @override
  void paint(Canvas canvas, Size size) {
    final batch = layer._batch..begin(layer._sprites!);
    for (final crystal in layer.widget.crystals._crystals) {
      batch.add(
        crystal.sprite,
        at: crystal.at,
        radius: crystal.radius,
        turn: crystal.turn,
        color: layer._colors!.crystal,
        alpha: crystal.life * 1.6,
      );
    }
    batch.draw(canvas);
  }

  @override
  bool shouldRepaint(_CrystalsPainter old) => true;
}
