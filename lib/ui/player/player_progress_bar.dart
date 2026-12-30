import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../features/playback/seek_preview.dart';
import '../core/motion.dart';
import '../core/overlay_glass.dart';
import '../core/skin.dart';
import '../core/theme.dart';

/// Thin seek bar that thickens on hover and shows the time under the pointer,
/// with the picture there when [preview] can show it. [available] lightens
/// what plays without waiting, as `[start, end)` seconds. [marks] are small
/// dots, such as where the OP ends; hovering one names it. [returnTo] is a
/// ring where the viewer was before a jump; a tap on it calls [onReturn].
class PlayerProgressBar extends StatefulWidget {
  const PlayerProgressBar({
    super.key,
    required this.position,
    required this.duration,
    required this.available,
    required this.onDragStart,
    required this.onDragChanged,
    required this.onDragEnd,
    this.marks = const [],
    this.returnTo,
    this.onReturn,
    this.preview,
  });
  final double position;
  final double duration;
  final List<(double, double)> available;
  final List<({double at, String label})> marks;
  final double? returnTo;
  final VoidCallback? onReturn;
  final SeekPreview? preview;
  final ValueChanged<double> onDragStart;
  final ValueChanged<double> onDragChanged;
  final ValueChanged<double> onDragEnd;

  @override
  State<PlayerProgressBar> createState() => _PlayerProgressBarState();
}

class _PlayerProgressBarState extends State<PlayerProgressBar> {
  double? hoverX;
  bool dragging = false;

  @override
  void didUpdateWidget(PlayerProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Another video opening takes the gestures away under a drag, which then
    // never ends.
    if (!enabled) dragging = false;
  }

  double valueAt(double x, double width) =>
      (x / width).clamp(0.0, 1.0) * widget.duration;

  bool get enabled => widget.duration > 0;

  bool get active => enabled && (hoverX != null || dragging);

  List<_Mark> get shownMarks => enabled
      ? [
          for (final mark in widget.marks)
            if (mark.at > 0 && mark.at < widget.duration)
              _Mark(mark.at, mark.label),
          if (widget.returnTo case final at? when at < widget.duration)
            _Mark(at, '跳转前', back: true),
        ]
      : const [];

  /// Hovering near a mark names it and shows its exact time.
  _Mark? hoveredMark(List<_Mark> marks, double width) {
    final x = hoverX;
    if (x == null || dragging) return null;
    return marks
        .where((mark) => (mark.at / widget.duration * width - x).abs() <= 6)
        .firstOrNull;
  }

  /// Points the pointer at [x], turning the preview's picture there too.
  void hover(double x, double width) {
    setState(() => hoverX = x);
    widget.preview?.show(valueAt(x, width));
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final marks = shownMarks;
      final hovered = hoveredMark(marks, width);
      return Semantics(
        slider: true,
        label: '播放进度',
        value: formatTime(widget.position),
        child: MouseRegion(
          cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
          onHover: enabled
              ? (event) => hover(event.localPosition.dx, width)
              : null,
          onExit: (_) => setState(() => hoverX = null),
          child: seekGestures(
            width,
            hovered,
            child: SizedBox(
              height: 22,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(child: track(width, marks)),
                  if (active) bubble(width, hovered),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  /// A tap seeks to the mark under the pointer, else to where it lands.
  Widget seekGestures(double width, _Mark? hovered, {required Widget child}) =>
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: enabled
            ? (details) {
                if (hovered != null && hovered.back) {
                  widget.onReturn?.call();
                  return;
                }
                final value =
                    hovered?.at ?? valueAt(details.localPosition.dx, width);
                widget.onDragStart(value);
                widget.onDragEnd(value);
              }
            : null,
        onHorizontalDragStart: enabled
            ? (details) {
                setState(() => dragging = true);
                widget.onDragStart(valueAt(details.localPosition.dx, width));
              }
            : null,
        onHorizontalDragUpdate: enabled
            ? (details) {
                hover(details.localPosition.dx, width);
                widget.onDragChanged(valueAt(details.localPosition.dx, width));
              }
            : null,
        onHorizontalDragEnd: enabled
            ? (_) {
                setState(() => dragging = false);
                widget.onDragEnd(widget.position);
              }
            : null,
        child: child,
      );

  Widget track(double width, List<_Mark> marks) {
    final available = enabled
        ? _mergeNormalized(widget.available, widget.duration)
        : const <(double, double)>[];
    return TweenAnimationBuilder<double>(
      tween: Tween(end: active ? 1 : 0),
      duration: motionDuration(context, 120),
      builder: (_, emphasis, _) => CustomPaint(
        painter: _ProgressPainter(
          played: enabled ? widget.position / widget.duration : 0,
          available: available,
          hover: hoverX == null ? null : hoverX! / width,
          marks: [
            for (final mark in marks)
              if (!mark.back) mark.at / widget.duration,
          ],
          back: switch (marks.where((mark) => mark.back).firstOrNull) {
            final mark? => mark.at / widget.duration,
            null => null,
          },
          emphasis: emphasis,
          look: SkinScope.lookOf(context),
        ),
      ),
    );
  }

  /// The time under the pointer, or the hovered mark's time and name, over
  /// the picture there once the preview has one.
  Widget bubble(double width, _Mark? hovered) {
    final x = hovered != null
        ? hovered.at / widget.duration * width
        : hoverX ?? (widget.position / widget.duration) * width;
    final time = _TimeBubble(
      time: hovered?.at ?? valueAt(x, width),
      label: hovered?.label,
    );
    final preview = widget.preview;
    if (preview == null) {
      final bubbleWidth = hovered == null ? 56.0 : 112.0;
      return Positioned(
        left: (x - bubbleWidth / 2).clamp(0, math.max(0, width - bubbleWidth)),
        bottom: 24,
        width: bubbleWidth,
        child: time,
      );
    }
    return Positioned(
      left: (x - _previewWidth / 2).clamp(
        0,
        math.max(0, width - _previewWidth),
      ),
      bottom: 24,
      width: _previewWidth,
      child: ValueListenableBuilder<SeekPreviewState>(
        valueListenable: preview.state,
        builder: (_, state, _) => _PreviewFrame(state: state, time: time),
      ),
    );
  }
}

const _previewWidth = 176.0;

/// The picture at the pointer with its time over the bottom edge; the time
/// alone until there is a picture, and why there is none when it failed.
class _PreviewFrame extends StatelessWidget {
  const _PreviewFrame({required this.state, required this.time});
  final SeekPreviewState state;
  final Widget time;

  @override
  Widget build(BuildContext context) {
    final picture = state.picture;
    if (picture == null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (state.failure case final failure?)
            Container(
              margin: const EdgeInsets.only(bottom: Gap.xs),
              padding: const EdgeInsets.all(Gap.sm),
              decoration: const BoxDecoration(
                color: overlaySurface,
                borderRadius: badgeBorderRadius,
              ),
              child: Text(
                '无法预览画面：$failure',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: FontSize.small,
                  color: overlayMuted,
                ),
              ),
            ),
          Center(child: IntrinsicWidth(child: time)),
        ],
      );
    }
    return CustomPaint(
      foregroundPainter: const GlassEdge(badgeBorderRadius),
      child: ClipRRect(
        borderRadius: badgeBorderRadius,
        child: AspectRatio(
          aspectRatio: SeekPreview.width / SeekPreview.height,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Video(
                controller: picture,
                controls: null,
                wakelock: false,
                pauseUponEnteringBackgroundMode: false,
                filterQuality: FilterQuality.medium,
                subtitleViewConfiguration: const SubtitleViewConfiguration(
                  visible: false,
                ),
              ),
              Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: Gap.xs),
                  child: IntrinsicWidth(child: time),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A time, and the name of what is there, on a small dark badge.
class _TimeBubble extends StatelessWidget {
  const _TimeBubble({required this.time, this.label});
  final double time;
  final String? label;

  @override
  Widget build(BuildContext context) => CustomPaint(
    foregroundPainter: const GlassEdge(badgeBorderRadius),
    child: Container(
      padding: const EdgeInsets.symmetric(vertical: 3, horizontal: Gap.xs),
      decoration: const BoxDecoration(
        color: overlaySurface,
        borderRadius: badgeBorderRadius,
      ),
      child: Text.rich(
        TextSpan(
          text: formatTime(time),
          children: [if (label case final label?) TextSpan(text: '  $label')],
        ),
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: FontSize.caption,
          color: overlayText,
          fontFeatures: tabularFigures,
        ),
      ),
    ),
  );
}

class _Mark {
  const _Mark(this.at, this.label, {this.back = false});
  final double at;
  final String label;

  /// Where the viewer was before a jump.
  final bool back;
}

class _ProgressPainter extends CustomPainter {
  _ProgressPainter({
    required this.played,
    required this.available,
    required this.hover,
    required this.marks,
    required this.back,
    required this.emphasis,
    required this.look,
  });
  final double played;
  final double emphasis;
  final List<(double, double)> available;
  final double? hover;
  final List<double> marks;
  final double? back;
  final SkinLook? look;

  static final _trackPaint = Paint()..color = overlayTrack;
  static final _availablePaint = Paint()..color = overlayDisabled;
  static final _hoverPaint = Paint()..color = overlayOutline;
  static final _whitePaint = Paint()..color = overlayText;
  static final _shadowPaint = Paint()..color = overlayTextShadow.color;
  static final _ringPaint = Paint()
    ..color = overlayText
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2;

  @override
  void paint(Canvas canvas, Size size) {
    final height = 3 + 2 * emphasis;
    final top = (size.height - height) / 2;
    final radius = Radius.circular(height / 2);
    RRect span(double start, double end) => RRect.fromLTRBR(
      size.width * start.clamp(0.0, 1.0),
      top,
      size.width * end.clamp(0.0, 1.0),
      top + height,
      radius,
    );
    RRect bar(double fraction) => span(0, fraction);
    canvas.drawRRect(bar(1), _trackPaint);
    for (final (start, end) in available) {
      canvas.drawRRect(span(start, end), _availablePaint);
    }
    if (hover case final hover? when hover > played) {
      canvas.drawRRect(bar(hover), _hoverPaint);
    }
    canvas.drawRRect(bar(played), _whitePaint);
    look?.progress?.call(height)?.call(canvas, bar(played));
    final dot = 3 + emphasis;
    for (final mark in marks) {
      final center = Offset(size.width * mark, size.height / 2);
      canvas
        ..drawCircle(center, dot + 1.5, _shadowPaint)
        ..drawCircle(center, dot, _whitePaint);
    }
    // A ring, unlike the marks' dots: a place to go back to.
    if (back case final back?) {
      final center = Offset(size.width * back, size.height / 2);
      canvas
        ..drawCircle(center, dot + 2.5, _shadowPaint)
        ..drawCircle(center, dot + 1, _ringPaint);
    }
    if (emphasis > 0) {
      final head = Rect.fromCircle(
        center: Offset(size.width * played.clamp(0.0, 1.0), size.height / 2),
        radius: 6.5 * emphasis,
      );
      canvas.drawOval(head, _whitePaint);
      // Rolls along the bar, a turn for every length of its rim.
      look?.knob?.call(
        canvas,
        RRect.fromRectAndRadius(head, Radius.circular(head.width / 2)),
        _whitePaint.color,
        head.center.dx / (13 * math.pi),
      );
    }
  }

  @override
  bool shouldRepaint(_ProgressPainter old) =>
      old.played != played ||
      !_same(old.available, available) ||
      old.hover != hover ||
      old.emphasis != emphasis ||
      old.look != look ||
      old.back != back ||
      !_same(old.marks, marks);

  static bool _same<T>(List<T> a, List<T> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Normalizes and merges overlapping `[start, end)` ranges once before painting.
List<(double, double)> _mergeNormalized(
  List<(double, double)> available,
  double duration,
) {
  final ranges = <(double, double)>[
    for (final (start, end) in available)
      if (end > start) (start / duration, end / duration),
  ];
  if (ranges.length <= 1) return ranges;
  ranges.sort((a, b) => a.$1.compareTo(b.$1));
  final merged = <(double, double)>[];
  var (curStart, curEnd) = ranges.first;
  for (var i = 1; i < ranges.length; i++) {
    final (start, end) = ranges[i];
    if (start <= curEnd) {
      if (end > curEnd) curEnd = end;
    } else {
      merged.add((curStart, curEnd));
      curStart = start;
      curEnd = end;
    }
  }
  merged.add((curStart, curEnd));
  return merged;
}

String formatTime(double seconds) {
  final total = seconds.isFinite ? seconds.floor().clamp(0, 1 << 40) : 0;
  final hours = total ~/ 3600;
  final minutes = (total % 3600 ~/ 60).toString().padLeft(2, '0');
  final rest = (total % 60).toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$minutes:$rest' : '$minutes:$rest';
}

/// Seconds for a time typed as `h:mm:ss`, `mm:ss` or seconds alone. A dot
/// separates as a colon does, so `5.30` is 5:30; the full-width forms an
/// input method types count too. Null when [text] is not such a time.
double? parseTime(String text) {
  final parts = text.trim().split(_timeSeparator);
  if (parts.length > 3) return null;
  var seconds = 0;
  for (final part in parts) {
    final value = int.tryParse(part.trim());
    if (value == null || value < 0) return null;
    seconds = seconds * 60 + value;
  }
  return seconds.toDouble();
}

/// What may separate a typed time's hours, minutes and seconds.
final _timeSeparator = RegExp('[:：.。．]');
