import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../../../ui/core/skin.dart';
import '../colors.dart';
import 'pile.dart';

/// How deep snow gets on each kind of surface.
double _capOf(SkinRole role) => switch (role) {
  SkinRole.panel || SkinRole.headedPanel => 7,
  SkinRole.poster => 6,
  SkinRole.button => 5,
  SkinRole.cell => 3,
  SkinRole.floating => 0,
};

/// The upper edge of one surface of the interface, with the snow on it.
class Ledge {
  Ledge(this.surface, this.rect, this.clip, double fill, math.Random random)
    : pile = Pile(
        cap: _capOf(surface.role),
        corner: surface.radius.topLeft.x,
        width: rect.width,
        fill: fill,
        random: random,
      ),
      _wait = random.nextDouble() * _rest;

  /// Whether [surface] is one snow can lie on at the size of [rect].
  static bool holds(RenderSkinSurface surface, Rect rect) =>
      surface.role != SkinRole.floating &&
      rect.height >= 14 &&
      rect.width >= (surface.role == SkinRole.poster ? 90 : 26);

  /// Seconds between two looks at snow that only builds up.
  static const _rest = 1.5;

  final RenderSkinSurface surface;
  final Pile pile;
  Rect rect;
  Rect clip;
  ui.Image? _picture;

  /// Off the page now, such as on one kept hidden.
  bool hidden = false;

  /// Since it was last shown; a page's snow comes in once the page has.
  double _shownFor = 0;
  double _unsettled = 0;

  /// Snow that went over an end, short of making a clump yet.
  double loose = 0;
  double _wait;

  static const _delay = .25;
  static const _fade = .4;

  bool get arriving => !hidden && _shownFor < _delay + _fade;

  /// Stands on the page itself, rather than on a panel.
  bool get outer =>
      surface.role == SkinRole.panel || surface.role == SkinRole.headedPanel;

  /// Whether the edge is in sight, not scrolled away.
  bool get inSight =>
      !hidden && rect.top >= clip.top - .5 && rect.top < clip.bottom;

  void place(Rect rect, Rect clip) {
    if (hidden) {
      hidden = false;
      _shownFor = 0;
    }
    this.rect = rect;
    this.clip = clip;
    pile.resize(rect.width);
  }

  void hide() {
    if (hidden) return;
    hidden = true;
    _picture?.dispose();
    _picture = null;
    pile.stale = true;
  }

  /// Whether something at [x] falling from [from] to [to] lands on it.
  bool catches(double x, double from, double to) {
    if (!inSight || x < rect.left + 2 || x > rect.right - 2) return false;
    if (x < clip.left || x > clip.right) return false;
    final top = rect.top - pile.heightAt(x - rect.left);
    return from <= top && to > top;
  }

  /// How far under the edge, and over the snow, the pointer still touches it.
  static const _reach = 4.0;

  /// The pointer went from [from] to [to]: sweeps the snow in its way, telling
  /// [loose]. True when there was any.
  bool sweep(Offset from, Offset to, Loosened loose) {
    if (!inSight || !clip.contains(to)) return false;
    final high = math.min(from.dy, to.dy);
    final low = math.max(from.dy, to.dy);
    if (high > rect.top + _reach || low < rect.top - pile.cap - _reach) {
      return false;
    }
    if (to.dx < rect.left - _reach || to.dx > rect.right + _reach) return false;
    pile.sweep(from.dx - rect.left, to.dx - rect.left, loose);
    return true;
  }

  /// Builds up the snow and moves what is loose. True while it needs every
  /// beat.
  bool move(
    double dt, {
    required bool snowing,
    required bool physics,
    required void Function(double mass, {required bool left}) spill,
  }) {
    if (hidden) {
      // Caught up with when it is shown again.
      if (snowing) _unsettled += dt;
      return false;
    }
    final arriving = this.arriving;
    if (arriving) _shownFor += dt;
    // Where none is seen to fall, what was knocked off comes back all the
    // same.
    final mending = !snowing && pile.swept;
    if (snowing || mending) {
      _unsettled += dt;
      _wait -= dt;
      if (_wait <= 0) {
        _wait = _rest;
        pile.settle(_unsettled, slides: physics);
        _unsettled = 0;
      }
    }
    if (pile.moving) {
      pile.move(dt, spill);
      return true;
    }
    return arriving || mending;
  }

  static final _paint = Paint()..filterQuality = FilterQuality.low;

  void paint(
    Canvas canvas,
    ChristmasColors colors,
    double ratio, {
    required bool still,
  }) {
    if (!inSight) return;
    final shown = still ? 1.0 : ((_shownFor - _delay) / _fade).clamp(0.0, 1.0);
    if (shown == 0) return;
    if (_picture == null || pile.stale) {
      _picture?.dispose();
      _picture = pile.draw(colors, ratio);
    }
    final picture = _picture!;
    // A list clips its posters where they start; their snow stands above it.
    final view = Rect.fromLTRB(
      clip.left,
      math.max(0, clip.top - pile.cap * 2),
      clip.right,
      clip.bottom,
    );
    final frame = pile.frame(rect.topLeft);
    final cut =
        rect.left < view.left - .5 ||
        rect.right > view.right + .5 ||
        frame.bottom > view.bottom ||
        frame.top < view.top;
    if (cut) {
      canvas
        ..save()
        ..clipRect(view);
    }
    canvas.drawImageRect(
      picture,
      Rect.fromLTWH(0, 0, picture.width.toDouble(), picture.height.toDouble()),
      Rect.fromLTWH(
        frame.left,
        frame.top,
        picture.width / ratio,
        picture.height / ratio,
      ),
      _paint..color = Color.fromRGBO(0, 0, 0, shown),
    );
    if (cut) canvas.restore();
  }

  /// Draws the snow afresh, as in other colours.
  void redraw() => pile.stale = true;

  void dispose() => _picture?.dispose();
}
