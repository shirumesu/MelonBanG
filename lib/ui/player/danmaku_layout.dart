import 'dart:math' as math;
import 'dart:ui';

import '../../domain/danmaku.dart';

/// The index of the first comment at or after [after], or past it when not
/// [inclusive].
int firstVisibleComment(
  List<DanmakuComment> comments,
  double after, {
  bool inclusive = true,
}) {
  var low = 0;
  var high = comments.length;
  while (low < high) {
    final middle = (low + high) ~/ 2;
    final time = comments[middle].time;
    if (inclusive ? time < after : time <= after) {
      low = middle + 1;
    } else {
      high = middle;
    }
  }
  return low;
}

class PlacedDanmaku {
  PlacedDanmaku(
    this.item,
    this.extent,
    this.y,
    this.lifetime,
    this.start, {
    required this.bucket,
  });

  final DanmakuComment item;
  final Size extent;
  final double y;
  final double lifetime;

  /// The comment's own time, or when it was sent.
  final double start;

  final int bucket;

  /// The renderer's own sprite data, kept here to spare a lookup each frame.
  Object? renderData;

  double get end => start + lifetime;
  bool get scrolling => item.mode == DanmakuMode.scroll;

  double leftAt(double time, double viewportWidth) => scrolling
      ? viewportWidth -
            (viewportWidth + extent.width) * (time - start) / lifetime
      : (viewportWidth - extent.width) / 2;

  Rect boundsAt(double time, double viewportWidth) => Rect.fromLTWH(
    leftAt(time, viewportWidth),
    y,
    extent.width,
    extent.height,
  );
}

typedef DanmakuArrangement = ({
  Size viewport,
  double fontSize,
  double area,
  int density,
  double speed,
  bool overlap,
  bool shield,
});

typedef _CommentKey = (double, String, String, DanmakuMode, int, bool);

class DanmakuLayout {
  /// Scrolling comments move at one speed at every viewport width, so
  /// fullscreen reads like the window. The numbers are Bilibili's: 682 px of
  /// size-25 text in 3.8 s, and 3.8 s for fixed comments.
  static const double scrollSpeed = 682 / 3.8;
  static const fixedLifetime = 3.8;
  static const horizontalGap = 20.0;
  static const verticalGap = 10.0;

  /// Seconds the clock may step back to settle on the shown frame on pause;
  /// taken for a seek, it would move every comment to another lane.
  static const settle = .5;
  final _active = <PlacedDanmaku>[];
  final _buckets = <int, List<PlacedDanmaku>>{};

  /// The tallest comment placed since the lanes were last cleared: how far up
  /// one that reaches a candidate can start.
  double _tallest = 0;
  _Lanes? _lanes;
  int? _revision;
  List<DanmakuComment>? _comments;
  double? _time;
  double _width = 0;
  int _next = 0;

  /// Sent comments placed when they were sent, which the list holds too.
  final _injected = Set<DanmakuComment>.identity();

  void clear() {
    _active.clear();
    _buckets.clear();
    _tallest = 0;
    _injected.clear();
    _lanes = null;
    _revision = null;
    _comments = null;
    _time = null;
    _next = 0;
  }

  /// When the next comment enters, infinity when none is left. Null while one
  /// is shown, before the first layout, or when [time] went back.
  double? quietAfter(double time) {
    final comments = _comments;
    if (comments == null || _active.isNotEmpty || time < _time!) return null;
    return _next < comments.length ? comments[_next].time : double.infinity;
  }

  /// A new list under the same [revision] only gained [sent] comments, which
  /// enter now from the edge. Either way comments still shown keep their
  /// places, so hiding top comments leaves the scrolling ones where they are.
  List<PlacedDanmaku> update({
    required List<DanmakuComment> comments,
    required int revision,
    required double time,
    required DanmakuArrangement arrangement,
    required Size Function(DanmakuComment) measure,
    List<DanmakuComment> sent = const [],
  }) {
    final staying = _realign(comments, revision, time, arrangement);
    final lanes = _lanes!;
    _revision = revision;
    _comments = comments;
    _time = time;
    _width = arrangement.viewport.width;
    _purgeExpired(time);
    for (final item in sent) {
      if (_injected.add(item)) _place(item, time, lanes, measure);
    }
    while (_next < comments.length) {
      final item = comments[_next];
      if (item.time > time) break;
      _next++;
      if (!_injected.contains(item) && !staying.contains(item)) {
        _place(item, item.time, lanes, measure);
      }
    }
    _purgeExpired(time);
    return _active;
  }

  void _purgeExpired(double time) {
    if (_active.isEmpty) return;
    var write = 0;
    for (var i = 0; i < _active.length; i++) {
      final entry = _active[i];
      if (entry.end <= time) {
        final bucket = _buckets[entry.bucket];
        if (bucket != null) {
          bucket.remove(entry);
          if (bucket.isEmpty) _buckets.remove(entry.bucket);
        }
      } else {
        _active[write++] = entry;
      }
    }
    if (write < _active.length) _active.length = write;
  }

  static bool _onlyWidthChanged(DanmakuArrangement a, DanmakuArrangement b) =>
      a.viewport.height == b.viewport.height &&
      a.fontSize == b.fontSize &&
      a.area == b.area &&
      a.density == b.density &&
      a.speed == b.speed &&
      a.overlap == b.overlap &&
      a.shield == b.shield;

  /// Comments of the new list that keep their earlier places.
  Set<DanmakuComment> _realign(
    List<DanmakuComment> comments,
    int revision,
    double time,
    DanmakuArrangement arrangement,
  ) {
    final staying = Set<DanmakuComment>.identity();
    final lanes = _lanes;
    final previous = _time;
    final arrangementChanged =
        lanes == null || lanes.arrangement != arrangement;
    final widthOnly =
        lanes != null &&
        arrangementChanged &&
        _onlyWidthChanged(lanes.arrangement, arrangement);
    if ((arrangementChanged && !widthOnly) ||
        previous == null ||
        time < previous - settle ||
        time - previous > lanes.lifetime) {
      final fresh = _lanes = _Lanes(arrangement);
      _active.clear();
      _buckets.clear();
      _tallest = 0;
      _injected.clear();
      _next = firstVisibleComment(comments, time - fresh.lifetime);
      return staying;
    }
    if (widthOnly) {
      _keepPace(time, lanes.arrangement.viewport.width, arrangement);
    }
    if (_revision != revision) {
      _keepPlaces(comments, time, _lanes!.lifetime, staying);
    } else if (!identical(comments, _comments)) {
      _next = firstVisibleComment(comments, previous, inclusive: false);
    }
    return staying;
  }

  /// For a change of width alone: each scrolling comment keeps its place and
  /// speed, re-timed as if it had entered at the new width. At its old lifetime
  /// it would change speed and close on the one ahead.
  void _keepPace(double time, double from, DanmakuArrangement arrangement) {
    _lanes = _Lanes(arrangement);
    final to = arrangement.viewport.width;
    final entries = List.of(_active);
    _active.clear();
    _buckets.clear();
    _tallest = 0;
    for (final entry in entries) {
      if (!entry.scrolling) {
        _addActive(entry);
        continue;
      }
      final speed = (from + entry.extent.width) / entry.lifetime;
      final left = entry.leftAt(time, from);
      _addActive(
        PlacedDanmaku(
          entry.item,
          entry.extent,
          entry.y,
          (to + entry.extent.width) / speed,
          time - (to - left) / speed,
          bucket: entry.bucket,
        )..renderData = entry.renderData,
      );
    }
  }

  void _keepPlaces(
    List<DanmakuComment> comments,
    double time,
    double lifetime,
    Set<DanmakuComment> staying,
  ) {
    // Matched by content: merging rebuilds the `×N` comments each time. Two
    // can be alike where a source's times are coarse.
    final kept = <_CommentKey, List<PlacedDanmaku>>{};
    for (final entry in _active) {
      (kept[_key(entry.item)] ??= []).add(entry);
    }
    _active.clear();
    _buckets.clear();
    _tallest = 0;
    _next = firstVisibleComment(comments, time - lifetime);
    // A sent comment can be stamped a little past the clock.
    for (var i = _next; i < comments.length && kept.isNotEmpty; i++) {
      final item = comments[i];
      if (item.time > time + lifetime) break;
      final key = _key(item);
      final alike = kept[key];
      if (alike == null) continue;
      _addActive(alike.removeAt(0));
      if (alike.isEmpty) kept.remove(key);
      staying.add(item);
    }
  }

  void _addActive(PlacedDanmaku entry) {
    _active.add(entry);
    (_buckets[entry.bucket] ??= []).add(entry);
    _tallest = math.max(_tallest, entry.extent.height);
  }

  void _place(
    DanmakuComment item,
    double start,
    _Lanes lanes,
    Size Function(DanmakuComment) measure,
  ) {
    if (lanes.cap > 0 && _active.length >= lanes.cap && !item.own) return;
    final extent = measure(item);
    var placed = _freeLane(item, start, extent, lanes);
    // A sent comment always shows, over the first lane if all are taken.
    if (placed == null && item.own) {
      final y = lanes.yOf(item, extent, 0);
      placed = PlacedDanmaku(
        item,
        extent,
        y,
        lanes.lifetimeOf(item),
        start,
        bucket: lanes.bucketFor(y),
      );
    }
    if (placed != null) _addActive(placed);
  }

  PlacedDanmaku? _freeLane(
    DanmakuComment item,
    double start,
    Size extent,
    _Lanes lanes,
  ) {
    final step =
        math.max(lanes.arrangement.fontSize, extent.height) + verticalGap;
    final laneCount = math.max(
      1,
      ((lanes.band / step) * lanes.laneRatio).ceil(),
    );
    final lifetime = lanes.lifetimeOf(item);
    final allowOverlap = lanes.arrangement.overlap;
    // With overlap allowed, a crowded comment takes the least busy lane.
    PlacedDanmaku? placed;
    var fewest = 0;
    for (var lane = 0; lane < laneCount; lane++) {
      final offset = lane * step;
      if (offset + extent.height > lanes.band) break;
      final y = lanes.yOf(item, extent, offset);
      final candidate = PlacedDanmaku(
        item,
        extent,
        y,
        lifetime,
        start,
        bucket: lanes.bucketFor(y),
      );
      final collisions = _collisions(candidate, lanes);
      if (collisions == 0) return candidate;
      if (allowOverlap && (placed == null || collisions < fewest)) {
        placed = candidate;
        fewest = collisions;
      }
    }
    return placed;
  }

  /// With overlap allowed, how many shown comments [candidate] runs into;
  /// otherwise 1 when it runs into any. Only the rows near it are looked at.
  int _collisions(PlacedDanmaku candidate, _Lanes lanes) {
    final width = lanes.arrangement.viewport.width;
    final allowOverlap = lanes.arrangement.overlap;
    var count = 0;
    final first = lanes.bucketFor(candidate.y - _tallest - verticalGap);
    final last = lanes.bucketFor(
      candidate.y + candidate.extent.height + verticalGap,
    );
    for (var row = first; row <= last; row++) {
      final entries = _buckets[row];
      if (entries == null) continue;
      for (final previous in entries) {
        if (previous.end <= candidate.start) continue;
        if (_collides(previous, candidate, width)) {
          if (!allowOverlap) return 1;
          count++;
        }
      }
    }
    return count;
  }

  DanmakuComment? hit(
    Offset position,
    double time,
    bool Function(DanmakuComment) test,
  ) {
    for (var i = _active.length - 1; i >= 0; i--) {
      final entry = _active[i];
      if (entry.boundsAt(time, _width).inflate(4).contains(position) &&
          test(entry.item)) {
        return entry.item;
      }
    }
    return null;
  }

  static _CommentKey _key(DanmakuComment item) =>
      (item.time, item.text, item.source, item.mode, item.color, item.own);

  bool _collides(PlacedDanmaku a, PlacedDanmaku b, double width) {
    if (a.y + a.extent.height + verticalGap <= b.y ||
        b.y + b.extent.height + verticalGap <= a.y) {
      return false;
    }
    final start = b.start;
    final end = math.min(a.end, b.end);
    final aStartL = a.leftAt(start, width);
    final aStartR = aStartL + a.extent.width;
    final bStartL = b.leftAt(start, width);
    final bStartR = bStartL + b.extent.width;
    final aEndL = a.leftAt(end, width);
    final aEndR = aEndL + a.extent.width;
    final bEndL = b.leftAt(end, width);
    final bEndR = bEndL + b.extent.width;
    // Relative motion is linear: separation at both endpoints proves safety
    // throughout the interval, including scroll/fixed and faster followers.
    final aStaysLeft =
        aStartR + horizontalGap <= bStartL && aEndR + horizontalGap <= bEndL;
    final bStaysLeft =
        bStartR + horizontalGap <= aStartL && bEndR + horizontalGap <= aEndL;
    return !aStaysLeft && !bStaysLeft;
  }
}

class _Lanes {
  factory _Lanes(DanmakuArrangement arrangement) {
    final viewport = arrangement.viewport;
    // Keeps the bottom 15% clear for subtitles, as Bilibili's 防挡 does.
    final bottom = math.max(
      top,
      math.min(
        viewport.height - 75,
        arrangement.shield ? viewport.height * .85 : viewport.height,
      ),
    );
    final density = arrangement.density.clamp(0, 3);
    final bucketHeight = math.max(
      1.0,
      arrangement.fontSize + DanmakuLayout.verticalGap,
    );
    return _Lanes._(
      arrangement,
      scrollLifetime:
          viewport.width / (DanmakuLayout.scrollSpeed * arrangement.speed),
      bottom: bottom,
      band: math.min(viewport.height * arrangement.area, bottom - top),
      laneRatio: const [.35, .6, .85, 1.0][density],
      cap: const [30, 60, 100, 0][density],
      bucketHeight: bucketHeight,
    );
  }

  const _Lanes._(
    this.arrangement, {
    required this.scrollLifetime,
    required this.bottom,
    required this.band,
    required this.laneRatio,
    required this.cap,
    required this.bucketHeight,
  });

  static const top = 16.0;
  final DanmakuArrangement arrangement;
  final double scrollLifetime;
  final double bottom;
  final double band;
  final double laneRatio;
  final int cap;
  final double bucketHeight;

  int bucketFor(double y) => ((y - top) / bucketHeight).floor();

  double get lifetime => math.max(DanmakuLayout.fixedLifetime, scrollLifetime);

  double lifetimeOf(DanmakuComment item) => item.mode == DanmakuMode.scroll
      ? scrollLifetime
      : DanmakuLayout.fixedLifetime;

  double yOf(DanmakuComment item, Size extent, double offset) =>
      item.mode == DanmakuMode.bottom
      ? bottom - extent.height - offset
      : top + offset;
}
