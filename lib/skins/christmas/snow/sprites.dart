import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../colors.dart';

/// What snow is drawn from. [radius] is how large it is on its cell.
enum SnowSprite {
  dot(5),

  /// Crystals are white, to be tinted.
  star(7),
  fern(7),

  /// Close to the eye, out of focus.
  blur(15),
  clump(6);

  const SnowSprite(this.radius);
  final double radius;
}

/// Every [SnowSprite] drawn once into one picture, so that a frame of snow
/// is a single call.
class SnowSprites {
  SnowSprites(ChristmasColors colors, this.ratio)
    : image = _draw(colors, ratio);
  final double ratio;
  final ui.Image image;

  static const _cell = 34.0;

  double get _side => _cell * ratio;

  static ui.Image _draw(ChristmasColors colors, double ratio) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(ratio);
    for (final sprite in SnowSprite.values) {
      canvas
        ..save()
        ..translate(_cell * (sprite.index + .5), _cell / 2);
      switch (sprite) {
        case SnowSprite.dot:
          _soft(canvas, sprite.radius, [
            (0, colors.flake),
            (.5, colors.flake),
            (.8, colors.snowShade.withValues(alpha: .3)),
            (1, colors.snowShade.withValues(alpha: 0)),
          ]);
        case SnowSprite.star:
          _crystal(canvas, sprite.radius, const [(.55, .3)]);
        case SnowSprite.fern:
          _crystal(canvas, sprite.radius, const [(.35, .22), (.62, .3)]);
        case SnowSprite.blur:
          _soft(canvas, sprite.radius, [
            (0, colors.snow),
            (.5, colors.snow.withValues(alpha: .7)),
            (1, colors.snow.withValues(alpha: 0)),
          ]);
        case SnowSprite.clump:
          _clump(canvas, sprite.radius, colors);
      }
      canvas.restore();
    }
    final picture = recorder.endRecording();
    final image = picture.toImageSync(
      (_cell * SnowSprite.values.length * ratio).ceil(),
      (_cell * ratio).ceil(),
    );
    picture.dispose();
    return image;
  }

  static void _soft(Canvas canvas, double radius, List<(double, Color)> ramp) {
    final rect = Rect.fromCircle(center: Offset.zero, radius: radius);
    canvas.drawOval(
      rect,
      Paint()
        ..shader = RadialGradient(
          colors: [for (final (_, color) in ramp) color],
          stops: [for (final (stop, _) in ramp) stop],
        ).createShader(rect),
    );
  }

  /// Six arms, each with a pair of twigs at every (place, length) of [twigs].
  static void _crystal(
    Canvas canvas,
    double radius,
    List<(double, double)> twigs,
  ) => paintCrystal(canvas, radius, const Color(0xffffffff), 1.3, twigs);

  /// Snow that broke off a pile: a few lumps stuck together.
  static void _clump(Canvas canvas, double radius, ChristmasColors colors) {
    const lumps = [(-.36, .12, .58), (.34, .2, .52), (.04, -.3, .6)];
    // Its rim shows it before a white panel.
    for (final (color, down, more) in [
      (colors.snowShade, .1, .1),
      (colors.flake, 0.0, 0.0),
    ]) {
      final paint = Paint()..color = color;
      for (final (x, y, r) in lumps) {
        canvas.drawCircle(
          Offset(x * radius, (y + down) * radius),
          (r + more) * radius,
          paint,
        );
      }
    }
  }

  void dispose() => image.dispose();
}

/// A snow crystal: six arms, each with a pair of twigs at every (place,
/// length) of [twigs], as shares of [radius].
void paintCrystal(
  Canvas canvas,
  double radius,
  Color color,
  double width,
  List<(double, double)> twigs,
) {
  final paint = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeCap = StrokeCap.round;
  final path = Path();
  for (var arm = 0; arm < 6; arm++) {
    final angle = arm * math.pi / 3 - math.pi / 2;
    final along = Offset(math.cos(angle), math.sin(angle)) * radius;
    path
      ..moveTo(0, 0)
      ..lineTo(along.dx, along.dy);
    for (final (place, length) in twigs) {
      final foot = along * place;
      for (final side in const [-1, 1]) {
        final lean = angle + side * math.pi / 3.4;
        path
          ..moveTo(foot.dx, foot.dy)
          ..relativeLineTo(
            math.cos(lean) * radius * length,
            math.sin(lean) * radius * length,
          );
      }
    }
  }
  canvas.drawPath(path, paint);
}

/// The sprites of one frame, drawn together. Its lists are kept from frame to
/// frame.
class SpriteBatch {
  var _places = Float32List(4 * 128);
  var _sources = Float32List(4 * 128);
  var _colors = Int32List(128);
  int _count = 0;
  late SnowSprites _sprites;

  static final _paint = Paint()..filterQuality = FilterQuality.low;

  /// Starts a frame drawn from [sprites].
  void begin(SnowSprites sprites) {
    _sprites = sprites;
    _count = 0;
  }

  void add(
    SnowSprite sprite, {
    required Offset at,
    required double radius,
    double turn = 0,
    Color color = const Color(0xffffffff),
    double alpha = 1,
  }) {
    if (alpha <= .01) return;
    if (_count == _colors.length) _grow();
    final side = _sprites._side;
    final scale = radius / (sprite.radius * _sprites.ratio);
    final cos = math.cos(turn) * scale;
    final sin = math.sin(turn) * scale;
    final slot = _count * 4;
    _places
      ..[slot] = cos
      ..[slot + 1] = sin
      ..[slot + 2] = at.dx - (cos - sin) * side / 2
      ..[slot + 3] = at.dy - (sin + cos) * side / 2;
    _sources
      ..[slot] = sprite.index * side
      ..[slot + 1] = 0
      ..[slot + 2] = (sprite.index + 1) * side
      ..[slot + 3] = side;
    _colors[_count++] = color
        .withValues(alpha: color.a * math.min(1, alpha))
        .toARGB32();
  }

  void _grow() {
    _places = Float32List(_places.length * 2)..setAll(0, _places);
    _sources = Float32List(_sources.length * 2)..setAll(0, _sources);
    _colors = Int32List(_colors.length * 2)..setAll(0, _colors);
  }

  /// Draws what was added since [begin].
  void draw(Canvas canvas) {
    if (_count == 0) return;
    canvas.drawRawAtlas(
      _sprites.image,
      Float32List.sublistView(_places, 0, _count * 4),
      Float32List.sublistView(_sources, 0, _count * 4),
      Int32List.sublistView(_colors, 0, _count),
      BlendMode.modulate,
      null,
      _paint,
    );
  }
}
