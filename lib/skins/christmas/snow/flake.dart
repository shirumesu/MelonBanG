import 'dart:math' as math;

import 'sprites.dart';

/// How far off a flake falls. Nearer ones are larger, faster, blurrier and
/// fewer; that difference is what gives falling snow its depth.
enum Depth {
  /// Behind the pages.
  far(radius: (.8, 1.9), speed: (15, 30), alpha: (.45, .85), sway: (3, 8)),

  /// Among the panels, landing on them.
  middle(radius: (1.4, 3.1), speed: (28, 58), alpha: (.75, 1), sway: (6, 14)),

  /// In front of the panels, landing on what is on them. Small and thin, so
  /// text stays readable under it.
  front(radius: (1.1, 2.1), speed: (24, 44), alpha: (.4, .6), sway: (5, 12)),

  /// Close to the eye.
  near(radius: (7, 13), speed: (85, 130), alpha: (.1, .17), sway: (4, 10));

  const Depth({
    required this.radius,
    required this.speed,
    required this.alpha,
    required this.sway,
  });
  final (double, double) radius;
  final (double, double) speed;
  final (double, double) alpha;
  final (double, double) sway;
}

/// One flake, falling over and over in a box.
class Flake {
  Flake(this.depth, this._random, double width, double height) {
    _restart(width);
    y = _random.nextDouble() * height;
  }
  final Depth depth;
  final math.Random _random;

  late SnowSprite sprite;
  late double radius;
  late double alpha;
  late double _speed;
  late double _sway;
  late double _swayRate;
  late double _phase;
  late double _path;
  late double _spin;
  double turn = 0;
  double y = 0;

  /// It landed, or went behind a panel; it falls on unseen to the bottom, so
  /// as many flakes start over every width of the window.
  bool gone = false;

  /// Fades it where it would otherwise vanish at once.
  double shown = 1;

  double get x => _path + _sway * math.sin(_phase);

  double _between((double, double) range, double at) =>
      range.$1 + (range.$2 - range.$1) * at;

  void _restart(double width) {
    // Size, speed and strength go together: one flake is nearer than another
    // within its depth too. Squared, as small flakes are the more common.
    final size = math.pow(_random.nextDouble(), 2).toDouble();
    radius = _between(depth.radius, size);
    alpha = _between(depth.alpha, size);
    _speed = _between(depth.speed, (size + _random.nextDouble()) / 2);
    _sway = _between(depth.sway, _random.nextDouble());
    _swayRate = .5 + _random.nextDouble() * 1.1;
    _phase = _random.nextDouble() * math.pi * 2;
    _path = _random.nextDouble() * (width + 60) - 30;
    // Only the largest are close enough to show their arms.
    final crystal = depth == Depth.middle && size > .62;
    sprite = depth == Depth.near
        ? SnowSprite.blur
        : crystal
        ? (_random.nextBool() ? SnowSprite.star : SnowSprite.fern)
        : SnowSprite.dot;
    if (crystal) radius *= 1.5;
    _spin = crystal ? (_random.nextDouble() - .5) * 1.4 : 0;
    y = -radius - 2;
    gone = false;
    shown = 1;
  }

  void fall(double dt, double wind, double width, double height) {
    y += _speed * dt;
    _phase += _swayRate * dt;
    _path += wind * (_speed / 45) * dt;
    turn += _spin * dt;
    if (y - radius > height || _path < -60 || _path > width + 60) {
      _restart(width);
    }
  }
}

/// What the snow is like for as long as the skin is worn, whatever page
/// shows it.
class Weather {
  /// Seconds it has snowed, for how much lies on a page opened later.
  double snowed = 0;
}

/// The air's slow drift [time] seconds in, in pixels a second: breaths of
/// several lengths that never line up, so it does not read as a cycle.
double windAt(double time) =>
    6 * math.sin(time * math.pi * 2 / 31) +
    3.5 * math.sin(time * math.pi * 2 / 13 + 1) +
    2;
