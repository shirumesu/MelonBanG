import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/danmaku.dart';
import '../../features/playback/playback.dart';
import 'danmaku_clock.dart';
import 'danmaku_layout.dart';

/// Clock times such as `12:34`, `1:02:03` and `02 ： 13`, `2.19`, or
/// `1分30(秒)`. A dotted time is not followed by a unit, which marks a
/// number such as a score or a price.
final _jumpTime = RegExp(
  r'(?<![\d:：.])(?:'
  r'(?:(\d{1,2})\s*[:：]\s*)?(\d{1,2})\s*[:：]\s*(\d{2})(?![\d:：])'
  r'|(\d{1,2})\.(\d{2})(?![\d.%％倍元块万亿分])'
  r'|(\d{1,3})\s*分\s*(\d{1,2})(?!\d))',
);

bool _mightContainJumpTime(String text) {
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (c == 0x3A || c == 0xFF1A || c == 0x2E || c == 0x5206) return true;
  }
  return false;
}

/// The first time [text] names inside the episode's [duration], in seconds.
/// Viewers post these for where an OP or ED ends.
double? danmakuJumpTarget(String text, Duration duration) {
  if (!_mightContainJumpTime(text)) return null;
  for (final match in _jumpTime.allMatches(text)) {
    final hours = int.parse(match[1] ?? '0');
    final minutes = int.parse(match[2] ?? match[4] ?? match[6]!);
    final seconds = int.parse(match[3] ?? match[5] ?? match[7]!);
    if (seconds >= 60 || (match[1] != null && minutes >= 60)) continue;
    final target = hours * 3600 + minutes * 60 + seconds;
    if (target > 0 && Duration(seconds: target) < duration) {
      return target.toDouble();
    }
  }
  return null;
}

class DanmakuLayer extends StatefulWidget {
  const DanmakuLayer({super.key, required this.playback, required this.onJump});
  final Playback playback;

  /// Seeks to the seconds a clicked comment names.
  final ValueChanged<double> onJump;
  @override
  State<DanmakuLayer> createState() => _DanmakuLayerState();
}

class _DanmakuLayerState extends State<DanmakuLayer>
    with SingleTickerProviderStateMixin {
  late final Ticker ticker;
  final clock = ValueNotifier<double>(0);
  late final Listenable repaintListenable;
  final motion = DanmakuClock();
  final sprites = DanmakuSpriteCache();
  final layout = DanmakuLayout();
  Object? identity;
  bool frozen = false;

  /// While the ticker rests, a position outside this range wakes it: a seek,
  /// or playback nearing the next comment.
  ({double from, double until}) quiet = _anyMove;
  static const ({double from, double until}) _anyMove = (
    from: double.infinity,
    until: double.negativeInfinity,
  );

  /// Comments sent since the last frame.
  final sent = <DanmakuComment>[];
  late final StreamSubscription<DanmakuComment> sending;
  late final List<StreamSubscription<Object>> playerEvents;
  @override
  void initState() {
    super.initState();
    // Loads, filters and sent comments change what is drawn while paused,
    // when the clock stands still.
    repaintListenable = Listenable.merge([
      clock,
      widget.playback.danmaku,
      widget.playback.danmaku.preferences,
    ]);
    sending = widget.playback.danmaku.sent.listen((item) {
      sent.add(item);
      _wake();
    });
    final stream = widget.playback.player.stream;
    playerEvents = [
      stream.playing.listen((_) => _wake()),
      stream.buffering.listen((_) => _wake()),
      stream.completed.listen((_) => _wake()),
      stream.position.listen(_moved),
    ];
    widget.playback.addListener(_wake);
    clock.value =
        widget.playback.player.state.position.inMicroseconds /
        Duration.microsecondsPerSecond;
    ticker = createTicker((elapsed) {
      final playback = widget.playback;
      final state = playback.player.state;
      final nextIdentity = (
        playback,
        playback.session?.id,
        playback.uri,
        playback.opening,
        playback.danmakuRevision,
      );
      if (playback.frameStepping) {
        frozen = true;
        _rest(_anyMove);
        return;
      }
      if (identity != nextIdentity) {
        layout.clear();
        targets.clear();
      }
      final running =
          state.playing &&
          !state.buffering &&
          !state.completed &&
          !playback.opening;
      clock.value = motion.sample(
        elapsed: elapsed,
        position: state.position,
        running: running,
        rate: state.rate,
        reset: identity != nextIdentity || frozen,
      );
      identity = nextIdentity;
      frozen = false;
      // Each frame recomposites the whole window over the video, so frames
      // are requested only while comments move or are about to enter.
      final next = layout.quietAfter(clock.value);
      if (!running) {
        _rest(_anyMove);
      } else if (next != null && sent.isEmpty && clock.value < next - .25) {
        _rest((from: clock.value - .5, until: next - .25));
      }
    });
    widget.playback.danmaku.preferences.addListener(_toggle);
    _toggle();
  }

  void _rest(({double from, double until}) range) {
    quiet = range;
    ticker.stop();
  }

  /// Resumes frames; the clock rebases, having stood still while resting.
  void _wake() {
    if (ticker.isActive || !widget.playback.danmaku.preferences.enabled) {
      return;
    }
    frozen = true;
    ticker.start();
  }

  void _wakeIfRunning() {
    final playback = widget.playback;
    final state = playback.player.state;
    if (state.playing &&
        !state.buffering &&
        !state.completed &&
        !playback.opening &&
        !playback.frameStepping) {
      _wake();
    }
  }

  void _moved(Duration position) {
    final seconds = position.inMicroseconds / Duration.microsecondsPerSecond;
    if (seconds < quiet.from || seconds >= quiet.until) _wake();
  }

  void _toggle() {
    if (widget.playback.danmaku.preferences.enabled) {
      _wake();
    } else {
      ticker.stop();
    }
  }

  @override
  void dispose() {
    widget.playback.danmaku.preferences.removeListener(_toggle);
    widget.playback.removeListener(_wake);
    unawaited(sending.cancel());
    for (final subscription in playerEvents) {
      unawaited(subscription.cancel());
    }
    ticker.dispose();
    sprites.clear();
    clock.dispose();
    super.dispose();
  }

  /// Where the comment pressed jumps to, until the tap completes.
  double? pressed;

  /// Where each comment text jumps to, for the episode's current length.
  final targets = <String, double?>{};
  static const _maxTargets = 512;
  Duration targetsDuration = Duration.zero;

  double? jumpTarget(String text) {
    final duration = widget.playback.player.state.duration;
    if (duration != targetsDuration) {
      targets.clear();
      targetsDuration = duration;
    }
    if (targets.containsKey(text)) {
      final cached = targets.remove(text);
      targets[text] = cached;
      return cached;
    }
    final found = danmakuJumpTarget(text, duration);
    targets[text] = found;
    while (targets.length > _maxTargets) {
      targets.remove(targets.keys.first);
    }
    return found;
  }

  double? targetAt(Offset position) {
    final item = layout.hit(
      position,
      clock.value,
      (item) => jumpTarget(item.text) != null,
    );
    return item == null ? null : jumpTarget(item.text);
  }

  // Only comments naming a time take pointers; elsewhere taps reach the
  // video beneath.
  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.click,
    hitTestBehavior: HitTestBehavior.deferToChild,
    child: GestureDetector(
      onTapDown: (details) => pressed = targetAt(details.localPosition),
      onTap: () {
        if (pressed case final seconds?) widget.onJump(seconds);
        pressed = null;
      },
      onTapCancel: () => pressed = null,
      child: RepaintBoundary(
        child: ClipRect(
          child: CustomPaint(
            painter: DanmakuPainter(
              widget.playback,
              clock,
              repaintListenable,
              sprites,
              layout,
              sent,
              MediaQuery.devicePixelRatioOf(context),
              targetAt,
              jumpTarget,
              _wakeIfRunning,
            ),
            size: Size.infinite,
          ),
        ),
      ),
    ),
  );
}

class DanmakuPainter extends CustomPainter {
  DanmakuPainter(
    this.playback,
    this.clock,
    this.repaintListenable,
    this.sprites,
    this.layout,
    this.sent,
    this.ratio,
    this.targetAt,
    this.jumpTarget,
    this.onShown,
  ) : super(repaint: repaintListenable);
  final Playback playback;
  final ValueNotifier<double> clock;
  final Listenable repaintListenable;
  final DanmakuSpriteCache sprites;
  final DanmakuLayout layout;

  /// Sent comments waiting to enter; taken by the next frame.
  final List<DanmakuComment> sent;

  /// Physical pixels per logical pixel, the resolution sprites render at.
  final double ratio;
  final double? Function(Offset) targetAt;
  final double? Function(String) jumpTarget;

  /// Comments were drawn. A paint while frames rest, such as on a resize,
  /// laid them out at a clock that stood still.
  final VoidCallback onShown;

  static final _imagePaint = Paint()..filterQuality = FilterQuality.low;
  static final _ownBorderPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5;

  @override
  bool hitTest(Offset position) => targetAt(position) != null;

  @override
  void paint(Canvas canvas, Size size) {
    final preferences = playback.danmaku.preferences;
    if (!preferences.enabled || size.isEmpty) {
      layout.clear();
      sprites.clear();
      sent.clear();
      return;
    }
    sprites.beginFrame(
      fontSize: preferences.size,
      stroke: preferences.stroke,
      ratio: ratio,
    );
    final styleVersion = sprites.styleVersion;
    final visible = layout.update(
      comments: playback.danmaku.visible,
      revision: playback.danmaku.revision,
      sent: sent,
      time: clock.value,
      arrangement: (
        viewport: size,
        fontSize: preferences.size,
        area: preferences.area,
        density: preferences.density,
        speed: preferences.speedFactor,
        overlap: preferences.overlap,
        shield: preferences.shield,
      ),
      measure: (item) => _sprite(item).size,
    );
    sent.clear();
    final tint = Colors.white.withValues(alpha: preferences.opacity);
    _imagePaint.color = tint;
    _ownBorderPaint.color = tint;
    double snap(double value) => (value * ratio).roundToDouble() / ratio;
    for (final entry in visible) {
      final bounds = entry.boundsAt(clock.value, size.width);
      if (entry.item.own) {
        // The viewer's own comment is framed, as players mark one just sent.
        canvas.drawRRect(
          RRect.fromRectAndRadius(bounds.inflate(3), const Radius.circular(4)),
          _ownBorderPaint,
        );
      }
      final attached = entry.renderData;
      final DanmakuSprite sprite;
      if (attached is _AttachedSprite && attached.version == styleVersion) {
        sprite = attached.sprite;
        sprites._touch(attached.key);
      } else {
        final key = _spriteKey(entry.item);
        sprite = sprites._obtainByKey(key);
        entry.renderData = _AttachedSprite(styleVersion, key, sprite);
      }
      final image = sprite.image;
      // Resting edges sit on whole device pixels to stay sharp; a scrolling
      // comment keeps its fraction, which sampling turns into even motion.
      final left = bounds.left - DanmakuSpriteCache.padding;
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        Rect.fromLTWH(
          entry.scrolling ? left : snap(left),
          snap(bounds.top - DanmakuSpriteCache.padding),
          image.width / ratio,
          image.height / ratio,
        ),
        _imagePaint,
      );
    }
    sprites.endFrame();
    if (visible.isNotEmpty) onShown();
  }

  _SpriteKey _spriteKey(DanmakuComment item) {
    final preferences = playback.danmaku.preferences;
    return (
      item.text,
      item.color,
      preferences.size,
      preferences.stroke,
      jumpTarget(item.text) != null,
      ratio,
    );
  }

  DanmakuSprite _sprite(DanmakuComment item) =>
      sprites._obtainByKey(_spriteKey(item));

  @override
  bool shouldRepaint(covariant DanmakuPainter oldDelegate) =>
      !identical(oldDelegate.playback, playback) ||
      !identical(oldDelegate.repaintListenable, repaintListenable) ||
      oldDelegate.ratio != ratio;
}

typedef _SpriteKey = (String, int, double, bool, bool, double);

class _AttachedSprite {
  const _AttachedSprite(this.version, this.key, this.sprite);
  final int version;
  final _SpriteKey key;
  final DanmakuSprite sprite;
}

/// A comment measured when it is considered and rendered once when it is
/// first drawn; frames then only draw its image.
class DanmakuSprite {
  DanmakuSprite(
    this.text,
    this.color,
    this.fontSize, {
    required this.stroke,
    required this.underline,
    required this.ratio,
  }) {
    final fill = _layout(TextStyle(color: Color(0xff000000 | color)));
    _fill = fill;
    size = fill.size;
  }
  final String text;
  final int color;
  final double fontSize;
  final bool stroke;

  /// Marks a comment that jumps to the time it names when clicked.
  final bool underline;
  final double ratio;
  TextPainter? _fill;
  ui.Image? _image;

  /// The text's own extent in logical pixels, without [DanmakuSpriteCache.padding].
  late final Size size;

  ui.Image get image => _image ??= _render();

  TextPainter _layout(TextStyle style) => TextPainter(
    text: TextSpan(
      text: text,
      style: style.copyWith(fontSize: fontSize, fontWeight: FontWeight.w700),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();

  ui.Image _render() {
    final fill = _fill!;
    final outline = stroke
        ? _layout(
            TextStyle(
              foreground: Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 2
                ..color = Colors.black,
            ),
          )
        : null;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(ratio);
    const origin = Offset(
      DanmakuSpriteCache.padding,
      DanmakuSpriteCache.padding,
    );
    outline?.paint(canvas, origin);
    fill.paint(canvas, origin);
    if (underline) {
      // Drawn as one line: Latin and CJK text come from different fallback
      // fonts, whose own underlines sit at different heights.
      final thickness = fontSize / 16;
      final line = Rect.fromLTWH(
        0,
        fill.computeDistanceToActualBaseline(TextBaseline.alphabetic) +
            fontSize * .12,
        size.width,
        thickness,
      ).shift(origin);
      if (stroke) {
        canvas.drawRect(line.inflate(1), Paint()..color = Colors.black);
      }
      canvas.drawRect(line, Paint()..color = Color(0xff000000 | color));
    }
    final picture = recorder.endRecording();
    final image = picture.toImageSync(
      ((size.width + DanmakuSpriteCache.padding * 2) * ratio).ceil(),
      ((size.height + DanmakuSpriteCache.padding * 2) * ratio).ceil(),
    );
    picture.dispose();
    outline?.dispose();
    fill.dispose();
    _fill = null;
    return image;
  }

  void dispose() {
    _fill?.dispose();
    _image?.dispose();
  }
}

/// Renders each comment to an image and keeps only the active window, as
/// Animeko and DanmakuFlameMaster do: drawing text with an outline every frame
/// costs raster time per glyph and snaps glyphs to the pixel grid, both of
/// which show as uneven scrolling.
class DanmakuSpriteCache {
  /// Room for the outline, which strokes 1 px outside the glyphs.
  static const padding = 1.0;

  /// Keeps a small LRU of recently used sprites across frames so repeated
  /// comments (e.g. `2333`, `草`, `OP`) avoid re-rasterization.
  static const _lruExtra = 64;
  final _sprites = <_SpriteKey, DanmakuSprite>{};
  final _used = <_SpriteKey>{};
  (double, bool, double)? _style;
  int styleVersion = 0;

  void beginFrame({
    required double fontSize,
    required bool stroke,
    required double ratio,
  }) {
    final next = (fontSize, stroke, ratio);
    if (_style != next) {
      clear();
      _style = next;
      styleVersion++;
    }
    _used.clear();
  }

  void _touch(_SpriteKey key) {
    _used.add(key);
    if (_sprites.remove(key) case final sprite?) {
      _sprites[key] = sprite;
    }
  }

  DanmakuSprite _obtainByKey(_SpriteKey key) {
    _used.add(key);
    final existing = _sprites.remove(key);
    if (existing != null) {
      _sprites[key] = existing;
      return existing;
    }
    final created = DanmakuSprite(
      key.$1,
      key.$2,
      key.$3,
      stroke: key.$4,
      underline: key.$5,
      ratio: key.$6,
    );
    _sprites[key] = created;
    return created;
  }

  void endFrame() {
    final cap = _used.length + _lruExtra;
    if (_sprites.length <= cap) return;
    final evict = <_SpriteKey>[];
    for (final key in _sprites.keys) {
      if (_sprites.length - evict.length <= cap) break;
      if (!_used.contains(key)) evict.add(key);
    }
    for (final key in evict) {
      _sprites.remove(key)?.dispose();
    }
  }

  void clear() {
    for (final sprite in _sprites.values) {
      sprite.dispose();
    }
    _sprites.clear();
    _used.clear();
  }
}
