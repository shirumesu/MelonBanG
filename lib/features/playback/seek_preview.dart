import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/app_log.dart';
import '../../domain/playback_session.dart';
import 'playback.dart';

/// What the seek bar's preview shows: nothing until the first frame is
/// drawn, then that picture, or why there is none.
typedef SeekPreviewState = ({VideoController? picture, String? failure});

/// Frames for the seek bar from a second, silent player on the same file.
/// It only reads a complete local file, which answers a seek at once, and
/// lands on keyframes, which is quick enough to follow the pointer. The
/// player opens on the first [show].
class SeekPreview {
  SeekPreview(this.url, {required this.hwdec});

  /// A preview of [session], when it is a complete local file.
  static SeekPreview? of(PlaybackSession? session, {required String hwdec}) =>
      session != null && !session.remote
      ? SeekPreview(session.url, hwdec: hwdec)
      : null;

  final String url;
  final String hwdec;

  final ValueNotifier<SeekPreviewState> state = ValueNotifier((
    picture: null,
    failure: null,
  ));

  /// The output's size: a little over what the bubble shows.
  static const width = 384;
  static const height = 216;

  Player? _player;
  VideoController? _video;
  Future<void>? _opened;
  double? _wanted;
  double? _lastRequested;
  Completer<void>? _running;
  final _disposedSignal = Completer<void>();
  bool _disposed = false;

  /// Moves the picture to the keyframe at or before [seconds]; requests made
  /// while one is on its way only keep the latest. Small pointer jitters
  /// under 0.5 s are ignored to avoid spamming seeks.
  void show(double seconds) {
    if (_disposed || state.value.failure != null) return;
    final quantized = (seconds * 2).round() / 2;
    if (_lastRequested != null && (quantized - _lastRequested!).abs() < 0.5) {
      return;
    }
    _lastRequested = quantized;
    _wanted = quantized;
    if (_running == null) unawaited(_run());
  }

  Future<void> _run() async {
    final running = _running = Completer<void>();
    try {
      await (_opened ??= _open());
      while (!_disposed && _wanted != null) {
        final target = _wanted!;
        _wanted = null;
        await _player!.seek(Duration(milliseconds: (target * 1000).round()));
      }
      // The bubble shows the time alone until the first seek has a picture.
      // Race with disposal so closing the player never deadlocks waiting for
      // a frame on a broken or slow file.
      if (!_disposed && state.value.picture == null) {
        await Future.any([
          _video!.waitUntilFirstFrameRendered,
          _disposedSignal.future,
        ]);
        if (!_disposed) state.value = (picture: _video, failure: null);
      }
    } on Object catch (e) {
      // Shown in the bubble in place of the picture; no request retries.
      if (_disposed) return;
      state.value = (picture: null, failure: appLog.failed('生成预览画面', e));
    } finally {
      _running = null;
      running.complete();
    }
  }

  Future<void> _open() async {
    Playback.ensureMediaKitInitialized();
    final player = _player = Player(
      configuration: const PlayerConfiguration(
        title: 'MelonBanG preview',
        muted: true,
        bufferSize: 4 * 1024 * 1024,
      ),
    );
    _video = VideoController(
      player,
      configuration: VideoControllerConfiguration(
        width: width,
        height: height,
        hwdec: hwdec,
      ),
    );
    final platform = player.platform;
    if (platform is NativePlayer) {
      // No sound or subtitles to decode, keyframes only, and the end of the
      // file is a place like any other.
      await Future.wait([
        platform.setProperty('aid', 'no'),
        platform.setProperty('sid', 'no'),
        platform.setProperty('hr-seek', 'no'),
        platform.setProperty('keep-open', 'always'),
      ]);
    }
    await player.open(Media(url), play: false);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _disposedSignal.complete();
    await _running?.future;
    await _player?.dispose();
    state.dispose();
  }
}
