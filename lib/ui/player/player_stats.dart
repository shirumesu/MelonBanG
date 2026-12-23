import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/error_message.dart';
import '../../domain/play_candidate.dart';
import '../../domain/transfer.dart';
import '../../features/appearance/appearance.dart';
import '../../features/playback/playback.dart';
import '../../features/update/app_update.dart';
import '../core/byte_units.dart';
import '../core/motion.dart';
import '../core/overlay_glass.dart';
import '../core/theme.dart';

/// 详细参数 over the video's top left: what plays and how, read from mpv
/// once a second, to see why a video stutters or looks wrong and to paste
/// into a report.
class PlayerStatsPanel extends StatefulWidget {
  const PlayerStatsPanel({
    super.key,
    required this.playback,
    required this.source,
    required this.downloads,
    required this.onClose,
  });
  final Playback playback;

  /// The source the session plays, when one was chosen.
  final PlayCandidate? source;
  final ValueListenable<TransferSnapshot> downloads;
  final VoidCallback onClose;

  @override
  State<PlayerStatsPanel> createState() => _PlayerStatsPanelState();
}

class _PlayerStatsPanelState extends State<PlayerStatsPanel> {
  Timer? timer;
  Timer? copiedTimer;
  PlaybackDetails? details;
  bool copied = false;
  bool _reading = false;

  /// Errors reading the properties are shown in place of them.
  String? error;

  @override
  void initState() {
    super.initState();
    unawaited(read());
    timer = Timer.periodic(const Duration(seconds: 1), (_) => read());
  }

  @override
  void dispose() {
    timer?.cancel();
    copiedTimer?.cancel();
    super.dispose();
  }

  Future<void> read() async {
    if (_reading) return;
    _reading = true;
    try {
      final value = await widget.playback.details();
      if (mounted) {
        setState(() {
          details = value;
          error = null;
        });
      }
    } on Object catch (e) {
      if (mounted) setState(() => error = errorMessage(e));
    } finally {
      _reading = false;
    }
  }

  List<(String, String)> rows(ByteUnits units) {
    final playback = widget.playback;
    final session = playback.session;
    final details = this.details;
    final source = widget.source;
    final task = switch (session?.downloadId) {
      final id? => widget.downloads.value.task(id),
      null => null,
    };
    final row = <(String, String?)>[
      (
        '来源',
        source != null
            ? '${source.kind.label}  ${source.sourceLabel}'
            : task != null
            ? '缓存  ${task.title}'
            : session?.title,
      ),
      (
        '文件',
        switch (session?.path) {
          final path? => p.basename(path),
          null => null,
        },
      ),
      ..._videoRows(details),
      ('超分', _superResolution(playback)),
      ..._audioRows(details),
      ..._streamRows(details, units),
      if (task != null && !task.complete)
        (
          '下载',
          _join([
            '${(task.progress * 100).toStringAsFixed(1)}%',
            units.rate(task.downloadSpeed),
            if (task.method == CacheMethod.bt) '${task.swarm.peers} 个节点',
          ]),
        ),
      ('弹幕', _danmakuSummary(playback)),
      ('内核', _join([details?.mpv, ?_ffmpeg(details?.ffmpeg)])),
    ];
    return [
      for (final (label, value) in row)
        if (value != null) (label, value),
    ];
  }

  /// The rows as text for a report, with the app and system first.
  String report(List<(String, String)> rows) {
    final version = AppUpdate.version.isEmpty ? '开发版本' : AppUpdate.version;
    final os = '${Platform.operatingSystem} ${Platform.operatingSystemVersion}';
    return [
      'MelonBanG $version  $os',
      for (final (label, value) in rows) '$label：$value',
    ].join('\n');
  }

  Future<void> copy(List<(String, String)> rows) async {
    await Clipboard.setData(ClipboardData(text: report(rows)));
    if (!mounted) return;
    setState(() => copied = true);
    copiedTimer?.cancel();
    copiedTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final rows = this.rows(ByteUnitsScope.of(context));
    return OverlayGlass(
      borderRadius: panelBorderRadius,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Gap.lg, Gap.sm, Gap.xs, Gap.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _StatsHeader(
                copied: copied,
                onCopy: () => unawaited(copy(rows)),
                onClose: widget.onClose,
              ),
              const SizedBox(height: Gap.xs),
              if (error case final error?)
                Text('读取失败：$error', style: _labelStyle)
              else
                Padding(
                  padding: const EdgeInsets.only(right: Gap.md),
                  child: _StatsTable(rows),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

const _labelStyle = TextStyle(fontSize: FontSize.small, color: overlayMuted);
const _valueStyle = TextStyle(
  fontSize: FontSize.small,
  color: Colors.white,
  fontFeatures: [FontFeature.tabularFigures()],
);

class _StatsHeader extends StatelessWidget {
  const _StatsHeader({
    required this.copied,
    required this.onCopy,
    required this.onClose,
  });
  final bool copied;
  final VoidCallback onCopy;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const Expanded(
        child: Text(
          '详细参数',
          style: TextStyle(
            fontSize: FontSize.body,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
      ),
      TextButton(
        style: TextButton.styleFrom(
          foregroundColor: Colors.white,
          overlayColor: Colors.white,
          textStyle: appFont.copyWith(fontSize: FontSize.small),
        ).merge(compactTextButtonStyle),
        onPressed: onCopy,
        child: MotionSwap(value: copied, child: Text(copied ? '已复制' : '复制')),
      ),
      IconButton(
        tooltip: '关闭',
        onPressed: onClose,
        iconSize: 16,
        visualDensity: VisualDensity.compact,
        color: overlayMuted,
        icon: const Icon(Icons.close_rounded),
      ),
    ],
  );
}

class _StatsTable extends StatelessWidget {
  const _StatsTable(this.rows);
  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) => Table(
    columnWidths: const {0: IntrinsicColumnWidth(), 1: FlexColumnWidth()},
    children: [
      for (final (name, text) in rows)
        TableRow(
          children: [
            Padding(
              padding: const EdgeInsets.only(right: Gap.md, bottom: 3),
              child: Text(name, style: _labelStyle),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(text, style: _valueStyle),
            ),
          ],
        ),
    ],
  );
}

/// The non-empty [parts], spaced apart; null when none is left.
String? _join(List<String?> parts) {
  final shown = parts.whereType<String>().where((e) => e.isNotEmpty);
  return shown.isEmpty ? null : shown.join('  ');
}

List<(String, String?)> _videoRows(PlaybackDetails? details) => [
  ('封装', details?.container),
  (
    '视频',
    _join([
      details?.videoCodec?.toUpperCase(),
      if (details?.width case final width?) '$width×${details!.height}',
      if (details?.fps case final fps?) '${_trim(fps, 3)} fps',
      _depth(details?.pixelFormat),
    ]),
  ),
  ('色彩', _join([details?.primaries, details?.gamma])),
  ('视频码率', _bits(details?.videoBitrate)),
  (
    '解码',
    details == null
        ? null
        : details.hwdec == null || details.hwdec == 'no'
        ? '软件解码'
        : '硬件解码  ${details.hwdec}',
  ),
];

String? _superResolution(Playback playback) {
  final upscale = playback.upscale;
  final chain = playback.settings.superResolution;
  return chain == 'off'
      ? '关闭'
      : _join([
          if (chain == 'quality') '质量' else '效率',
          if (upscale case (:final source, :final output?))
            '${_size(source)} → ${_size(output)}'
          else if (upscale != null)
            '只修复线条',
        ]);
}

List<(String, String?)> _audioRows(PlaybackDetails? details) => [
  (
    '音频',
    _join([
      details?.audioCodec?.toUpperCase(),
      if (details?.sampleRate case final rate?) '${_trim(rate / 1000, 1)} kHz',
      if (details?.channels case final channels?) '$channels 声道',
      _bits(details?.audioBitrate),
    ]),
  ),
  (
    '音画差',
    switch (details?.avsync) {
      final avsync? => '${(avsync * 1000).round()} ms',
      null => null,
    },
  ),
];

List<(String, String?)> _streamRows(
  PlaybackDetails? details,
  ByteUnits units,
) => [
  (
    '丢帧',
    details?.droppedFrames == null
        ? null
        : '画面 ${details!.droppedFrames}  解码 ${details.decoderDroppedFrames ?? 0}',
  ),
  (
    '缓冲',
    _join([
      if (details?.cacheSeconds case final seconds?)
        '已缓冲 ${seconds.toStringAsFixed(1)} 秒',
      if (details?.cacheSpeed case final speed? when speed > 0)
        '读取 ${units.rate(speed)}',
    ]),
  ),
];

String? _danmakuSummary(Playback playback) {
  final danmaku = playback.danmaku;
  return danmaku.comments.isEmpty
      ? '没有弹幕'
      : _join([
          '显示 ${danmaku.visible.length} / ${danmaku.comments.length} 条',
          for (final source in danmaku.sources)
            if (source.enabled && source.count > 0)
              '${source.label} ${source.count}',
        ]);
}

final _trailingZeros = RegExp(r'0+$');
final _trailingDot = RegExp(r'\.$');
final _depthP0 = RegExp(r'^p0(\d{2})');
final _depthSuffix = RegExp(r'p(\d{2})(le|be)?$');

/// [value] with at most [digits] decimals and no trailing zeros.
String _trim(double value, int digits) {
  final text = value.toStringAsFixed(digits);
  return text.contains('.')
      ? text.replaceFirst(_trailingZeros, '').replaceFirst(_trailingDot, '')
      : text;
}

String _size(Size size) => '${size.width.round()}×${size.height.round()}';

/// Bits per second as kbps or Mbps.
String? _bits(int? bits) => switch (bits) {
  null || <= 0 => null,
  >= 1000000 => '${_trim(bits / 1000000, 1)} Mbps',
  _ => '${(bits / 1000).round()} kbps',
};

/// The colour depth a pixel format names: `yuv420p10` and `p010` are 10
/// bit; one that names none is 8 bit.
String? _depth(String? format) {
  if (format == null) return null;
  final bits =
      _depthP0.firstMatch(format)?.group(1) ??
      _depthSuffix.firstMatch(format)?.group(1);
  return '${bits ?? 8} bit';
}

/// FFmpeg's version without its build suffix.
String? _ffmpeg(String? version) =>
    version == null ? null : 'FFmpeg ${version.split('-').first}';
