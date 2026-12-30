import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../../ui/core/skin.dart';
import '../clock.dart';
import '../colors.dart';
import 'flake.dart';
import 'ledge.dart';
import 'sprites.dart';

/// What of the snow is on.
typedef SnowOptions = ({bool snow, bool piles, bool physics});

/// The snow among and before the panels: flakes that land on the
/// interface's edges, the snow lying there, and what falls off it. Notifies
/// when it has to be drawn again.
class Snowfall extends ChangeNotifier implements Moving {
  Snowfall({
    required this.clock,
    required this.weather,
    required this.stage,
    required this._options,
  }) {
    clock.add(this);
  }
  final SkinClock clock;
  final Weather weather;
  final RenderSkinStage stage;
  final _random = math.Random();
  final _ledges = <RenderSkinSurface, Ledge>{};
  final _flakes = <Flake>[];
  final _clumps = <_Clump>[];

  /// What floats over the page, and so over its snow, where it was last seen.
  List<RRect> _floating = const [];
  Size _size = Size.zero;

  /// 1 while it snows in full; it stops for a window not in use.
  double _strength = 0;

  /// An edge moved since the last frame, so the snow has to follow.
  bool _following = false;

  SnowOptions _options;
  void configure(SnowOptions value) {
    if (value == _options) return;
    _options = value;
    if (!value.piles) _clearLedges();
    clock.wake();
    notifyListeners();
  }

  bool _still = false;

  /// While [still] nothing moves: the edges keep a thin layer, and nothing
  /// falls.
  void hold({required bool still}) {
    if (still == _still) return;
    _still = still;
    _clumps.clear();
    if (still) {
      clock.remove(this);
    } else {
      clock.add(this);
    }
    notifyListeners();
  }

  bool get _snowing => _options.snow && !_still;
  bool get _physics => _snowing && _options.piles && _options.physics;

  /// What a bare edge holds when it first comes into view.
  double get _fill =>
      _snowing ? .2 + .5 * (1 - math.exp(-weather.snowed / 240)) : .55;

  // --- where the edges are

  /// Reads where every edge is now. Called as the snow is drawn, when all
  /// of the page is laid out.
  void _look() {
    if (!_options.piles) return;
    _following = false;
    final surfaces = stage.surfaces;
    final floating = _floatingNow;
    if (!listEquals(floating, _floating)) {
      _floating = floating;
      _following = true;
    }
    _ledges.removeWhere((surface, ledge) {
      if (surfaces.contains(surface)) return false;
      ledge.dispose();
      return true;
    });
    for (final surface in surfaces) {
      final place = surface.place;
      final known = _ledges[surface];
      if (place == null || !Ledge.holds(surface, place.rect)) {
        known?.hide();
        continue;
      }
      final (:rect, :clip) = place;
      if (known == null) {
        _ledges[surface] = Ledge(surface, rect, clip, _fill, _random);
        _following = true;
        continue;
      }
      if (known.hidden || known.rect != rect || known.clip != clip) {
        known.place(rect, clip);
        _following = true;
      }
    }
  }

  List<RRect> get _floatingNow => [
    for (final surface in stage.surfaces)
      if (surface.role == SkinRole.floating)
        if (surface.place case (:final rect, clip: _))
          surface.radius.toRRect(rect),
  ];

  /// The page is about to be drawn elsewhere.
  void scrolled() {
    if (_options.piles) notifyListeners();
  }

  /// After a frame that drew no snow, or one where an edge moved: whether
  /// the snow has to be drawn again to stay on its edges.
  void follow({required bool drawn}) {
    if (!_options.piles) return;
    if (drawn ? _following : _strayed) {
      clock.wake();
      notifyListeners();
    }
  }

  bool get _strayed {
    if (!listEquals(_floatingNow, _floating)) return true;
    var count = 0;
    for (final surface in stage.surfaces) {
      final place = surface.place;
      final ledge = _ledges[surface];
      if (place == null || !Ledge.holds(surface, place.rect)) {
        if (ledge != null && !ledge.hidden) return true;
        continue;
      }
      if (ledge == null ||
          ledge.hidden ||
          ledge.rect != place.rect ||
          ledge.clip != place.clip) {
        return true;
      }
      count++;
    }
    return count != _ledges.values.where((ledge) => !ledge.hidden).length;
  }

  void _clearLedges() {
    for (final ledge in _ledges.values) {
      ledge.dispose();
    }
    _ledges.clear();
    _floating = const [];
  }

  // --- movement

  @override
  bool move(double dt) {
    final wanted = _snowing && clock.inUse ? 1.0 : 0.0;
    _strength = wanted > _strength
        ? math.min(wanted, _strength + dt / 1.4)
        : math.max(wanted, _strength - dt / .8);
    if (_strength > 0) {
      weather.snowed += dt;
      _fall(dt);
    }
    var busy = _strength > 0 || wanted > 0;
    if (_options.piles) {
      for (final ledge in _ledges.values) {
        final moving = ledge.move(
          dt,
          snowing: _strength > 0,
          physics: _physics,
          spill: (mass, {required left}) => _spill(ledge, mass, left: left),
        );
        if (moving) busy = true;
      }
    }
    _tumble(dt);
    notifyListeners();
    return busy || _clumps.isNotEmpty;
  }

  void _fall(double dt) {
    final Size(:width, :height) = _size;
    if (width == 0) return;
    final wind = windAt(weather.snowed);
    for (final flake in _flakes) {
      final from = flake.y;
      flake.fall(dt, wind, width, height);
      if (flake.gone || flake.y < from || !_options.piles) continue;
      final among = flake.depth == Depth.middle;
      if (!among && flake.depth != Depth.front) continue;
      _meet(flake, from, dt, among: among);
    }
  }

  /// What a flake runs into: an edge it lands on, or a panel it is behind.
  void _meet(Flake flake, double from, double dt, {required bool among}) {
    final x = flake.x;
    var behind = false;
    for (final ledge in _ledges.values) {
      if (ledge.outer && !among) continue;
      if (_physics && ledge.catches(x, from, flake.y)) {
        ledge.pile.land(x - ledge.rect.left, flake.radius * flake.radius * 2.2);
        flake.gone = true;
        return;
      }
      if (among && ledge.outer && !ledge.hidden) {
        if (ledge.rect.contains(Offset(x, flake.y - 3)) &&
            ledge.clip.contains(Offset(x, flake.y))) {
          behind = true;
        }
      }
    }
    if (!behind) return;
    flake.shown -= dt / .25;
    if (flake.shown <= 0) flake.gone = true;
  }

  double _between(double low, double high) =>
      low + (high - low) * _random.nextDouble();

  /// Snow going over an end of [ledge] breaks into clumps.
  void _spill(Ledge ledge, double mass, {required bool left}) {
    if (!ledge.inSight) return;
    final rect = ledge.rect;
    ledge.loose += mass;
    for (;;) {
      final part = _between(.5, 1.6) * ledge.pile.cap;
      if (ledge.loose < part) return;
      ledge.loose -= part;
      final out = _between(.5, 3);
      _clumps.add(
        _Clump(
          from: ledge,
          mass: part,
          x: left ? rect.left - out : rect.right + out,
          y: rect.top + _between(-ledge.pile.cap * .6, 2),
          across: (left ? -1 : 1) * _between(4, 22),
          down: _between(0, 20),
          turn: _between(0, 6),
        ),
      );
    }
  }

  void _tumble(double dt) {
    final height = _size.height;
    _clumps.removeWhere((clump) {
      final from = clump.y;
      if (!clump.move(dt) || clump.y > height + 8) return true;
      if (!_options.piles || clump.age < .1) return false;
      for (final ledge in _ledges.values) {
        if (ledge == clump.from || !ledge.catches(clump.x, from, clump.y)) {
          continue;
        }
        ledge.pile.land(clump.x - ledge.rect.left, clump.mass * .9);
        return true;
      }
      return false;
    });
  }

  // --- what the pointer does

  /// A press at [at] shakes the snow off what was pressed.
  void press(Offset at) {
    if (_still) return;
    Ledge? pressed;
    for (final ledge in _ledges.values) {
      if (ledge.outer || ledge.hidden) continue;
      if (!ledge.rect.contains(at) || !ledge.clip.contains(at)) continue;
      final area = ledge.rect.width * ledge.rect.height;
      final best = pressed?.rect;
      if (best == null || area < best.width * best.height) pressed = ledge;
    }
    if (pressed == null) return;
    _shake(pressed);
    clock.wake();
  }

  void _shake(Ledge ledge) {
    final rect = ledge.rect;
    ledge.pile.shake((x, height, mass) {
      if (!ledge.inSight) return;
      _clumps.add(
        _Clump(
          from: ledge,
          mass: math.min(mass, 14),
          x: rect.left + x,
          y: rect.top - height / 2,
          across: (x / rect.width - .5) * 70 + _between(-18, 18),
          down: _between(-95, -20),
          turn: _between(0, 6),
        ),
      );
    });
  }

  /// The pointer went by [way] to [to], sweeping off the snow it went
  /// through.
  void brush(Offset to, Offset way) {
    if (_still || !_options.piles || !_options.physics) return;
    if (way.distanceSquared < 1) return;
    final across = way.dx.clamp(-16.0, 16.0) * 8;
    final up = way.dy.clamp(-10.0, 0.0) * 6;
    var any = false;
    for (final ledge in _ledges.values) {
      final rect = ledge.rect;
      final swept = ledge.sweep(to - way, to, (x, height, mass) {
        // One lump, and powder that hangs in the air a little longer.
        for (final share in const [.62, .24, .14]) {
          _clumps.add(
            _Clump(
              from: ledge,
              mass: math.min(mass * share, 12),
              x: rect.left + x + _between(-3, 3),
              y: rect.top - height * _between(.2, 1),
              across: across * _between(.5, 1.2) + _between(-22, 22),
              down: up + _between(-70, -8),
              turn: _between(0, 6),
              weight: share > .5 ? 1 : .4,
            ),
          );
        }
      });
      if (swept) any = true;
    }
    if (any) clock.wake();
  }

  /// Whether something of the page covers [at].
  bool covers(Offset at) => _ledges.values.any(
    (ledge) =>
        !ledge.hidden && ledge.rect.contains(at) && ledge.clip.contains(at),
  );

  /// The first of the page's main blocks under another, for something to sit
  /// on; null when none is wide enough.
  Rect? get _seat {
    Rect? best;
    for (final ledge in _ledges.values) {
      if (ledge.surface.role != SkinRole.headedPanel || !ledge.inSight) {
        continue;
      }
      final rect = ledge.rect;
      if (rect.width < 480 || rect.top < 80) continue;
      if (best == null || rect.top < best.top) best = rect;
    }
    return best;
  }

  // --- drawing

  final _batch = SpriteBatch();

  void _populate(Size size) {
    if (size == _size) return;
    _size = size;
    final area = size.width * size.height;
    void keep(Depth depth, int count) {
      final now = _flakes.where((flake) => flake.depth == depth).length;
      for (var i = now; i < count; i++) {
        _flakes.add(Flake(depth, _random, size.width, size.height));
      }
      var extra = now - count;
      _flakes.removeWhere((flake) => flake.depth == depth && extra-- > 0);
    }

    keep(Depth.middle, (area / 24000).round().clamp(12, 60));
    keep(Depth.front, (area / 48000).round().clamp(6, 28));
    keep(Depth.near, (area / 180000).round().clamp(2, 8));
  }

  void paint(
    Canvas canvas,
    Size size,
    SnowSprites sprites,
    ChristmasColors colors, {
    required void Function(Rect seat) under,
  }) {
    _populate(size);
    _look();
    if (_floating.isNotEmpty) {
      final around = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size);
      _floating.forEach(around.addRRect);
      canvas.clipPath(around);
    }
    if (_seat case final seat?) under(seat);
    for (final ledge in _ledges.values) {
      ledge.paint(canvas, colors, sprites.ratio, still: _still);
    }
    _batch.begin(sprites);
    if (_strength > 0) {
      for (final flake in _flakes) {
        if (flake.gone) continue;
        // Out of nothing at the top and into nothing at the bottom.
        final ends = math.min(flake.y / 26, (size.height - flake.y) / 60);
        _batch.add(
          flake.sprite,
          at: Offset(flake.x, flake.y),
          radius: flake.radius,
          turn: flake.turn,
          color:
              flake.sprite == SnowSprite.star || flake.sprite == SnowSprite.fern
              ? colors.falling
              : const Color(0xffffffff),
          alpha: flake.alpha * flake.shown * _strength * ends.clamp(0.0, 1.0),
        );
      }
    }
    for (final clump in _clumps) {
      _batch.add(
        SnowSprite.clump,
        at: Offset(clump.x, clump.y),
        radius: clump.radius,
        turn: clump.turn,
        alpha: clump.alpha,
      );
    }
    _batch.draw(canvas);
  }

  /// Has every pile drawn again, for other colours or another screen.
  void redraw() {
    for (final ledge in _ledges.values) {
      ledge.redraw();
    }
  }

  @override
  void dispose() {
    clock.remove(this);
    _clearLedges();
    super.dispose();
  }
}

/// Snow falling off an edge, until it lands or falls apart.
class _Clump {
  _Clump({
    required this.from,
    required this.mass,
    required this.x,
    required this.y,
    required this._across,
    required this._down,
    required this.turn,
    this.weight = 1,
  });
  final Ledge from;
  final double mass;

  /// How hard it falls; powder floats.
  final double weight;
  double x;
  double y;
  double turn;
  double _across;
  double _down;
  double age = 0;

  static const _life = 1.3;

  double get radius => math.sqrt(mass / math.pi) * (1.25 - .35 * age / _life);
  double get alpha => math.min(1, (_life - age) / .5);

  bool move(double dt) {
    age += dt;
    _down = (_down + 330 * weight * dt) * math.exp((weight - 1) * 3 * dt);
    _across *= math.exp(-1.6 * dt);
    x += _across * dt;
    y += _down * dt;
    turn += _across * .04 * dt;
    return age < _life;
  }
}
