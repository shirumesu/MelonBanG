import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../colors.dart';

/// Told where along an edge snow came loose, how high it lay there and how
/// much it is, in square pixels.
typedef Loosened = void Function(double x, double height, double mass);

/// The snow lying on one edge: how high it is over every [_step] of the
/// edge. Fine snow builds it up slowly, flakes and clumps add to it where
/// they land, and once an end has been full for a while its snow slides off.
class Pile {
  Pile({
    required this.cap,
    required this.corner,
    required double width,
    required double fill,
    required this._random,
  }) : _phase = [for (var i = 0; i < 3; i++) _random.nextDouble() * 9] {
    resize(width);
    for (var i = 0; i < _height.length; i++) {
      _height[i] = _limit[i] * fill;
    }
  }

  static const _step = 2.0;

  /// Snow steeper than [_steepest] gives way until it lies at [_resting],
  /// in pixels of height from one step to the next.
  static const _steepest = 1.7;
  static const _resting = 1.15;

  /// Fine snow fills a bare edge in a little over a minute.
  static const double _filling = 1 / 32;

  /// How high the snow gets.
  final double cap;

  /// The radius of the edge's corners.
  final double corner;
  final math.Random _random;
  final List<double> _phase;

  var _height = Float32List(0);

  /// How high it lies when full: uneven, and rounded off at the ends.
  var _limit = Float32List(0);

  /// How far it hangs over the edge when full.
  var _hang = Float32List(0);
  double width = 0;

  _Slide? _slide;

  /// Seconds an end stays full before it slides.
  late double _patience = _wait();
  double _settling = 0;

  /// Changed since it was last drawn, by more than the eye would miss.
  bool stale = true;
  double _drift = 0;

  double _wait() => 4 + _random.nextDouble() * 22;

  /// Still moving, so it needs [move] on every beat.
  bool get moving => _slide != null || _settling > 0;

  /// Some of it was knocked off and has not come back yet.
  bool get swept => _swept;
  bool _swept = false;

  /// Stretches the snow with its edge, as full as it was all along.
  void resize(double value) {
    if (value == width) return;
    width = value;
    final count = (value / _step).floor() + 1;
    stale = true;
    if (count == _height.length) return;
    // Nothing lies on the first columns of a rounded end, so they cannot say
    // how full it is.
    final bare = (corner * .3 / _step).ceil() + 1;
    final full = [
      for (var i = bare; i < _height.length - bare; i++)
        math.min(1.0, _height[i] / _limit[i]),
    ];
    _slide = null;
    _height = Float32List(count);
    _limit = Float32List(count);
    _hang = Float32List(count);
    for (var i = 0; i < count; i++) {
      final x = i * _step;
      final wave =
          .66 +
          .18 * math.sin(x * .04 + _phase[0]) +
          .1 * math.sin(x * .11 + _phase[1]) +
          .06 * math.sin(x * .27 + _phase[2]);
      final end = math.min(x, width - x) - corner * .3;
      _limit[i] = cap * wave * math.sqrt((end / (cap * 1.4)).clamp(0.0, 1.0));
      final drip = math.max(0, math.sin(x * .075 + _phase[1]));
      _hang[i] = (.6 + 1.7 * drip * wave) * (end / 8).clamp(0.0, 1.0);
      if (full.isNotEmpty) {
        final along = i * _step / math.max(_step, width);
        final from = (along * (full.length - 1)).round();
        _height[i] = full[math.min(from, full.length - 1)] * _limit[i];
      }
    }
  }

  int _column(double x) => (x / _step).round().clamp(0, _height.length - 1);

  double heightAt(double x) => _height[_column(x)];

  void _changed(double by) {
    _drift += by;
    if (_drift < .15) return;
    _drift = 0;
    stale = true;
  }

  /// Lets fine snow fall for [seconds]. With [slides], ends that stay full
  /// give way.
  void settle(double seconds, {required bool slides}) {
    final share = 1 - math.exp(-_filling * seconds);
    var most = 0.0;
    for (var i = 0; i < _height.length; i++) {
      final by = math.max(0, _limit[i] * 1.12 - _height[i]) * share;
      final next = math.min(_height[i] + by, math.max(_height[i], _limit[i]));
      most = math.max(most, next - _height[i]);
      _height[i] = next;
    }
    _changed(most);
    if (_swept && !_bare) _swept = false;
    if (!slides || moving) return;
    final reach = _reach;
    final left = _fullness(left: true, reach: reach);
    final right = _fullness(left: false, reach: reach);
    if (math.max(left, right) < .93) return;
    _patience -= seconds;
    if (_patience > 0) return;
    _patience = _wait();
    _slide = _Slide(left: left >= right, reach: reach);
  }

  /// Whether it lies thin anywhere, which its fullness as a whole would not
  /// tell of a narrow gap.
  bool get _bare {
    for (var i = 0; i < _height.length; i++) {
      if (_height[i] < _limit[i] * .6) return true;
    }
    return false;
  }

  /// How far in an end slides, in columns.
  int get _reach => math.min((_height.length * .56).floor(), 95);

  double _fullness({required bool left, required int reach}) {
    var snow = 0.0;
    var full = 0.0;
    for (var j = 0; j < reach; j++) {
      final i = left ? j : _height.length - 1 - j;
      snow += _height[i];
      full += _limit[i];
    }
    return full == 0 ? 0 : snow / full;
  }

  /// Something of [mass] square pixels lands at [x]. What an edge already
  /// full cannot hold is blown away.
  void land(double x, double mass) {
    const spread = 8;
    final middle = _column(x);
    final over = _height[middle] / math.max(.5, _limit[middle]) - 1;
    final held = mass * (1 - over / .3).clamp(0.0, 1.0);
    var share = 0.0;
    for (var j = -spread; j <= spread; j++) {
      share += 1 + math.cos(math.pi * j / (spread + 1));
    }
    for (var j = -spread; j <= spread; j++) {
      final i = middle + j;
      if (i <= 0 || i >= _height.length - 1) continue;
      _height[i] +=
          held / _step * (1 + math.cos(math.pi * j / (spread + 1))) / share;
    }
    stale = true;
    _settling = math.max(_settling, .2);
  }

  /// Knocks most of it loose, telling [loose] where and how much.
  void shake(Loosened loose) => _clear(0, _height.length - 1, (_) => .1, loose);

  /// How far to each side of the pointer it is pushed away, in columns.
  static const _hand = 7;

  /// Something went through it from [from] to [to]: a part is pushed along
  /// and banks up ahead, the rest comes [loose].
  void sweep(double from, double to, Loosened loose) {
    final low = math.min(from, to) / _step;
    final high = math.max(from, to) / _step;
    var taken = 0.0;
    _clear(
      math.max(0, (low - _hand).floor()),
      math.min(_height.length - 1, (high + _hand).ceil()),
      // Bare where it went, and a soft edge to either side.
      (i) {
        final off = math.max(0, math.max(low - i, i - high)) / _hand;
        return .06 + .94 * off * off;
      },
      (x, height, mass) {
        final pushed = from == to ? 0.0 : mass * .4;
        taken += pushed;
        loose(x, height, mass - pushed);
      },
    );
    if (taken == 0) return;
    final ahead = to > from ? high + _hand : low - _hand;
    const bank = 6;
    for (var j = -bank; j <= bank; j++) {
      final i = (ahead + j).round();
      // Past the end it is gone.
      if (i < 0 || i >= _height.length) continue;
      _height[i] = math.min(
        _limit[i] * 1.7,
        _height[i] +
            taken / _step * (1 + math.cos(math.pi * j / (bank + 1))) / bank / 2,
      );
    }
    _settling = math.max(_settling, .5);
  }

  /// Leaves [left] of what is full in the columns from [first] to [last],
  /// telling [loose] of the rest.
  void _clear(
    int first,
    int last,
    double Function(int column) left,
    Loosened loose,
  ) {
    const lump = 3;
    var any = false;
    for (var i = first; i <= last; i += lump) {
      var mass = 0.0;
      final height = _height[i];
      for (var k = i; k < math.min(i + lump, last + 1); k++) {
        final kept = math.min(_height[k], _limit[k] * left(k));
        mass += (_height[k] - kept) * _step;
        _height[k] = kept;
      }
      if (mass < 1.5) continue;
      any = true;
      loose((i + 1) * _step, height, mass);
    }
    if (!any) return;
    _slide = null;
    _swept = true;
    stale = true;
  }

  /// Moves loose snow for [dt], telling [spill] what goes over an end.
  void move(double dt, void Function(double mass, {required bool left}) spill) {
    final slide = _slide;
    if (slide != null) {
      _slideOn(slide, dt, spill);
      if (slide.time > 1.5 ||
          _fullness(left: slide.left, reach: slide.reach) < .4) {
        _slide = null;
        _settling = .6;
      }
    } else {
      _settling = math.max(0, _settling - dt);
    }
    _giveWay();
    stale = true;
  }

  void _slideOn(
    _Slide slide,
    double dt,
    void Function(double mass, {required bool left}) spill,
  ) {
    slide.time += dt;
    // Starts slowly, as snow does before it lets go.
    final eased = math.min(1.0, slide.time / .35);
    final speed = slide.reach * _step * 1.35 * eased * eased;
    const passes = 5;
    final last = _height.length - 1;
    int at(int j) => slide.left ? j : last - j;
    double share(int j) => math.min(
      .9,
      speed * math.pow(1 - j / slide.reach, 1.1) * dt / passes / _step,
    );
    var spilled = 0.0;
    for (var pass = 0; pass < passes; pass++) {
      var out = _height[at(0)] * share(0);
      spilled += out * _step;
      for (var j = 0; j < slide.reach; j++) {
        final into = _height[at(j + 1)] * share(j + 1);
        _height[at(j)] += into - out;
        out = into;
      }
    }
    if (spilled > 0) spill(spilled, left: slide.left);
  }

  /// Steep places run down into their lower neighbour.
  void _giveWay() {
    for (var i = 1; i < _height.length; i++) {
      final fall = _height[i] - _height[i - 1];
      if (fall.abs() <= _steepest) continue;
      final moved = (fall.abs() - _resting) / 2 * fall.sign;
      _height[i] -= moved;
      _height[i - 1] += moved;
    }
  }

  /// Room around it in its picture.
  static const _side = 3.0;
  static const _below = 5.0;
  double get _above => cap * 1.7 + 2;

  /// Where its picture goes, for an edge that starts at [corner].
  Rect frame(Offset corner) => Rect.fromLTWH(
    corner.dx - _side,
    corner.dy - _above,
    width + 2 * _side,
    _above + this.corner + _below,
  );

  ui.Image draw(ChristmasColors colors, double ratio) {
    stale = false;
    final size = frame(Offset.zero).size;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..scale(ratio)
      ..translate(_side, _above);
    canvas
      ..drawPath(
        _shape(lift: .35, drop: .9),
        Paint()..color = colors.snowShade.withValues(alpha: .85),
      )
      ..drawPath(_shape(lift: 0, drop: 0), Paint()..color = colors.snow);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(
      (size.width * ratio).ceil(),
      (size.height * ratio).ceil(),
    );
    picture.dispose();
    return image;
  }

  /// How far the edge drops at [x] as its corner rounds off.
  double _drop(double x) {
    final end = math.min(x, width - x);
    if (end >= corner) return 0;
    final in_ = corner - math.max(0, end);
    return corner - math.sqrt(math.max(0, corner * corner - in_ * in_));
  }

  /// The outline of the snow, grown by [lift] on top and [drop] below.
  Path _shape({required double lift, required double drop}) {
    final last = _height.length - 1;
    double top(int i) {
      final height =
          (_height[math.max(0, i - 1)] +
              2 * _height[i] +
              _height[math.min(last, i + 1)]) /
          4;
      return _drop(i * _step) - height - lift * math.min(1, height);
    }

    double under(int i) =>
        _drop(i * _step) + (_hang[i] + drop) * math.min(1, _height[i] / 2.2);

    // Curves through the middles of every other column.
    final path = Path()..moveTo(0, under(0));
    for (var i = 0; i <= last; i += 2) {
      final next = math.min(i + 2, last);
      path.quadraticBezierTo(
        i * _step,
        top(i),
        (i + next) / 2 * _step,
        (top(i) + top(next)) / 2,
      );
    }
    path.lineTo(last * _step, under(last));
    for (var i = last; i >= 0; i -= 3) {
      final next = math.max(i - 3, 0);
      path.quadraticBezierTo(
        i * _step,
        under(i),
        (i + next) / 2 * _step,
        (under(i) + under(next)) / 2,
      );
    }
    return path..close();
  }
}

class _Slide {
  _Slide({required this.left, required this.reach});
  final bool left;
  final int reach;
  double time = 0;
}
