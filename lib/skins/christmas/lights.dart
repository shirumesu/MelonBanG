import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../ui/core/motion.dart';
import '../../ui/core/pointer_lamp.dart';
import 'clock.dart';
import 'colors.dart';

/// Paints one bulb hanging from [Offset.zero], [size] times the string's
/// own, lit by [glow] from 0 to 1.
void paintBulb(
  Canvas canvas,
  ChristmasColors colors,
  Color color, {
  required double glow,
  double size = 1,
}) {
  canvas
    ..save()
    ..scale(size);
  if (glow > 0) {
    const center = Offset(0, 6.5);
    const reach = 13.0;
    canvas.drawCircle(
      center,
      reach,
      Paint()
        ..shader = RadialGradient(
          colors: [
            color.withValues(alpha: colors.glow * glow),
            color.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: reach)),
    );
  }
  canvas.drawRRect(
    RRect.fromLTRBR(-1.6, 0, 1.6, 3.2, const Radius.circular(.8)),
    Paint()..color = colors.socket,
  );
  final glass = Path()
    ..moveTo(-1.7, 3)
    ..cubicTo(-4.3, 5.8, -3.3, 9.4, 0, 11.2)
    ..cubicTo(3.3, 9.4, 4.3, 5.8, 1.7, 3)
    ..close();
  canvas
    ..drawPath(glass, Paint()..color = colors.bulbOff)
    ..drawPath(glass, Paint()..color = color.withValues(alpha: glow))
    ..save()
    ..translate(-1.1, 5.6)
    ..rotate(.3)
    ..drawOval(
      Rect.fromCenter(center: Offset.zero, width: 1.2, height: 2.8),
      Paint()..color = const Color(0xbfffffff),
    )
    ..restore()
    ..restore();
}

class _Bulb {
  _Bulb(this.phase);
  final double phase;
  bool on = true;
  double glow = .9;
  double turn = 0;
  double speed = 0;
}

/// The string of lights along the top of the pages. It chases while the app
/// is busy, flashes when something is done, and otherwise only breathes.
class Lights extends ChangeNotifier implements Moving {
  Lights(this.clock);
  final SkinClock clock;

  /// How many places show it. As one page takes over from another, the new
  /// place comes before the old one goes.
  int _shown = 0;
  final _random = math.Random();

  /// Those on the string now, and all there have been: one turned off stays
  /// off when the string gets shorter, as beside a video, and long again.
  var _bulbs = <_Bulb>[];
  final _all = <_Bulb>[];
  double _width = 0;
  double _time = 0;
  double _cheer = 0;
  int _busy = 0;
  int _beat = 0;
  bool _still = false;
  bool _calm = false;

  /// How far apart it is pinned up, about.
  static const _span = 165.0;
  static const _sag = 4.0;
  static const _places = [.1, .3, .5, .7, .9];

  /// From its hook to a bulb's tip, and a little more to brush it by.
  static const _length = 15.0;

  /// Over the pages' top edge, on the title bar's lower one.
  static const _pin = -4.0;

  void show() {
    if (_shown++ == 0) clock.add(this);
  }

  void hide() {
    if (--_shown == 0) clock.remove(this);
  }

  /// While [still] the bulbs neither swing nor change by themselves; while
  /// [calm] they only swing when they are touched.
  void hold({required bool still, required bool calm}) {
    _calm = calm;
    if (still == _still) return;
    _still = still;
    for (final bulb in _all) {
      bulb
        ..turn = 0
        ..speed = 0
        ..glow = bulb.on ? .9 : 0;
    }
  }

  /// Something the app is busy with has begun, or [end]ed.
  void busy({required bool end}) {
    _busy += end ? -1 : 1;
    clock.wake();
  }

  /// Something is done.
  void cheer() {
    if (_still || _calm) return;
    _cheer = 1.2;
    clock.wake();
  }

  int get _spans => math.max(1, (_width / _span).round());

  Offset _hang(int index) {
    final span = _width / _spans;
    final t = _places[index % _places.length];
    return Offset(
      (index ~/ _places.length + t) * span,
      _pin + _sag * 4 * t * (1 - t),
    );
  }

  /// Turns the bulb at [at] on or off.
  void press(Offset at) {
    for (final (index, bulb) in _bulbs.indexed) {
      if ((_hang(index) + const Offset(0, 6) - at).distance > 10) continue;
      bulb.on = !bulb.on;
      if (_still) {
        bulb.glow = bulb.on ? .9 : 0;
      } else {
        bulb.speed += _random.nextBool() ? 5 : -5;
      }
      clock.wake();
      notifyListeners();
      return;
    }
  }

  /// The pointer went from [from] to [to], which sets the bulbs in its way
  /// swinging.
  void brush(Offset from, Offset to) {
    if (_still) return;
    final way = to.dx - from.dx;
    var any = false;
    for (final (index, bulb) in _bulbs.indexed) {
      final hook = _hang(index);
      if ((hook.dx < from.dx) == (hook.dx < to.dx)) continue;
      if (to.dy < hook.dy || to.dy > hook.dy + _length) continue;
      bulb.speed -= (way * .22).clamp(-3.2, 3.2);
      any = true;
    }
    if (any) clock.wake();
  }

  @override
  bool move(double dt) {
    if (_still) return false;
    _time += dt;
    _cheer = math.max(0, _cheer - dt);
    var busy = !_calm && (_busy > 0 || _cheer > 0);
    for (final (index, bulb) in _bulbs.indexed) {
      bulb
        ..speed = (bulb.speed - bulb.turn * 60 * dt) * math.exp(-2.4 * dt)
        ..turn += bulb.speed * dt
        ..glow += (_wanted(index, bulb) - bulb.glow) * math.min(1, 9 * dt);
      if (bulb.speed.abs() > .05 || bulb.turn.abs() > .01) busy = true;
    }
    // Breathing is slow enough for ten frames a second. It is no reason to
    // keep the clock running by itself.
    if (busy || !_calm && _beat++ % 3 == 0) notifyListeners();
    return busy;
  }

  double _wanted(int index, _Bulb bulb) {
    if (!bulb.on) return 0;
    if (_calm) return .9;
    if (_busy > 0) return (index - _time * 11) % 5 < 1.5 ? 1 : .18;
    if (_cheer > 0) return (_cheer / .15).floor().isEven ? 1 : .4;
    return .84 + .16 * math.sin(_time * 1.7 + bulb.phase);
  }

  void _layOut(double width) {
    if (width == _width) return;
    _width = width;
    final count = _spans * _places.length;
    while (_all.length < count) {
      _all.add(_Bulb(_random.nextDouble() * 6.3));
    }
    _bulbs = _all.sublist(0, count);
  }
}

class LightString extends StatefulWidget {
  const LightString({super.key, required this.lights, this.calm = false});
  final Lights lights;

  /// Beside something being watched: it does not change by itself.
  final bool calm;

  @override
  State<LightString> createState() => _LightStringState();
}

class _LightStringState extends State<LightString> {
  _BulbSprites? _sprites;
  ChristmasColors? _colors;

  /// Where the pointer last was.
  Offset? _last;

  @override
  void initState() {
    super.initState();
    widget.lights.show();
    LampPointer.instance.addListener(_follow);
  }

  void _follow() {
    final box = context.findRenderObject();
    final pointer = LampPointer.instance.position;
    final from = _last;
    final to = _last = pointer == null || box is! RenderBox || !box.hasSize
        ? null
        : box.globalToLocal(pointer);
    if (from != null && to != null) widget.lights.brush(from, to);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final colors = ChristmasColors.of(context);
    final ratio = MediaQuery.devicePixelRatioOf(context);
    widget.lights.hold(still: motionReduced(context), calm: widget.calm);
    if (_colors == colors && _sprites?.ratio == ratio) return;
    _colors = colors;
    _sprites?.dispose();
    _sprites = _BulbSprites(colors, ratio);
  }

  @override
  void dispose() {
    LampPointer.instance.removeListener(_follow);
    widget.lights.hide();
    _sprites?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(
        size: const Size(double.infinity, 24),
        painter: _StringPainter(widget.lights, _sprites!, _colors!),
      ),
    ),
  );
}

/// A bulb of each colour, dark and lit, drawn once.
class _BulbSprites {
  _BulbSprites(ChristmasColors colors, this.ratio)
    : image = _draw(colors, ratio);
  final double ratio;
  final ui.Image image;

  static const side = 30.0;

  /// Where a bulb hangs from in its cell.
  static const _hook = Offset(side / 2, side / 2 - 6.5);

  static ui.Image _draw(ChristmasColors colors, double ratio) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(ratio);
    for (final (column, color) in ChristmasColors.bulbs.indexed) {
      for (final lit in [0, 1]) {
        canvas
          ..save()
          ..translate(column * side + _hook.dx, lit * side + _hook.dy);
        paintBulb(canvas, colors, color, glow: lit.toDouble());
        canvas.restore();
      }
    }
    final picture = recorder.endRecording();
    final image = picture.toImageSync(
      (side * ChristmasColors.bulbs.length * ratio).ceil(),
      (side * 2 * ratio).ceil(),
    );
    picture.dispose();
    return image;
  }

  void dispose() => image.dispose();
}

class _StringPainter extends CustomPainter {
  _StringPainter(this.lights, this.sprites, this.colors)
    : super(repaint: lights);
  final Lights lights;
  final _BulbSprites sprites;
  final ChristmasColors colors;

  static final _paint = Paint()..filterQuality = FilterQuality.low;

  @override
  void paint(Canvas canvas, Size size) {
    lights._layOut(size.width);
    _paintWire(canvas, size.width);
    final bulbs = lights._bulbs;
    // Each bulb twice: dark, then lit as strongly as it glows.
    final places = Float32List(bulbs.length * 8);
    final sources = Float32List(bulbs.length * 8);
    final tints = Int32List(bulbs.length * 2);
    final cell = _BulbSprites.side * sprites.ratio;
    final hook = _BulbSprites._hook * sprites.ratio;
    for (var i = 0; i < bulbs.length * 2; i++) {
      final index = i % bulbs.length;
      final lit = i ~/ bulbs.length;
      final bulb = bulbs[index];
      final at = lights._hang(index);
      final cos = math.cos(bulb.turn) / sprites.ratio;
      final sin = math.sin(bulb.turn) / sprites.ratio;
      places
        ..[i * 4] = cos
        ..[i * 4 + 1] = sin
        ..[i * 4 + 2] = at.dx - cos * hook.dx + sin * hook.dy
        ..[i * 4 + 3] = at.dy - sin * hook.dx - cos * hook.dy;
      final column = index % ChristmasColors.bulbs.length;
      sources
        ..[i * 4] = column * cell
        ..[i * 4 + 1] = lit * cell
        ..[i * 4 + 2] = (column + 1) * cell
        ..[i * 4 + 3] = (lit + 1) * cell;
      final alpha = lit == 0 ? 1.0 : bulb.glow.clamp(0.0, 1.0);
      tints[i] = Color.fromRGBO(255, 255, 255, alpha).toARGB32();
    }
    canvas.drawRawAtlas(
      sprites.image,
      places,
      sources,
      tints,
      BlendMode.modulate,
      null,
      _paint,
    );
  }

  void _paintWire(Canvas canvas, double width) {
    final span = width / lights._spans;
    final wire = Path()..moveTo(0, Lights._pin);
    for (var i = 0; i < lights._spans; i++) {
      wire.quadraticBezierTo(
        (i + .5) * span,
        Lights._pin + Lights._sag * 2,
        (i + 1) * span,
        Lights._pin,
      );
    }
    canvas.drawPath(
      wire,
      Paint()
        ..color = colors.wire
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(_StringPainter old) =>
      old.sprites != sprites || old.colors != colors;
}
