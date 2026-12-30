import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;

import '../../core/app_log.dart';
import '../../core/error_message.dart';
import '../../core/network.dart';
import '../../core/notices.dart';
import '../../core/settings.dart';
import '../../domain/catalog.dart';
import '../../domain/playback_session.dart';
import '../danmaku/danmaku_controller.dart';
import '../danmaku/danmaku_repository.dart';
import '../downloads/download_repository.dart';
import 'opening_ending.dart';
import 'playback_library.dart';
import 'playback_preferences.dart';
import 'super_resolution.dart';

class Playback extends ChangeNotifier {
  Playback(
    this.library,
    this.downloads,
    this.danmaku,
    this.preferences,
    this.client,
    this.notices,
  ) {
    settings = PlaybackPreferences(preferences);
    danmaku.addListener(_danmakuChanged);
    settings.addListener(_settingsChanged);
    _savedRate = preferences.get(rateSetting);
    _lastAudibleVolume = preferences.get(volumeSetting);
  }

  /// The player's last rate, volume and mute, and where a file without an
  /// episode stopped: kept on this device only.
  static const rateSetting = DoubleSetting(
    'player-rate',
    1,
    sync: SettingSync.local,
  );
  static const volumeSetting = DoubleSetting(
    'player-volume',
    80,
    sync: SettingSync.local,
  );
  static const mutedSetting = BoolSetting(
    'player-muted',
    false,
    sync: SettingSync.local,
  );
  static final progressFamily = SettingFamily<double>(
    'progress:',
    (key) => DoubleSetting(key, 0, sync: SettingSync.local),
    sync: SettingSync.local,
  );

  static bool _mediaKitInitialized = false;

  /// Loads libmpv lazily on the first player open so startup and tray-only
  /// sessions never map the native video library into memory.
  static void ensureMediaKitInitialized() {
    if (_mediaKitInitialized) return;
    MediaKit.ensureInitialized(
      libmpv: Platform.isLinux ? _linkedLibmpv() : null,
    );
    _mediaKitInitialized = true;
  }

  /// The libmpv the video plugin links, already loaded. media_kit would
  /// otherwise open `libmpv.so`, which can be the system's copy beside the
  /// AppImage's, and mpv aborts when handles cross the two.
  static String? _linkedLibmpv() {
    final library = RegExp(r'\s(/\S*/libmpv\.so[.\d]*)$');
    for (final line in File('/proc/self/maps').readAsLinesSync()) {
      if (library.firstMatch(line) case final match?) return match[1];
    }
    return null;
  }

  /// Opens mpv and its video output, which hold a decoder, buffers and GPU
  /// textures; [unload] closes them again.
  Player _create() {
    ensureMediaKitInitialized();
    final player = _player = Player(
      configuration: const PlayerConfiguration(
        title: 'MelonBanG',
        libass: true,
      ),
    );
    _shaders = 'off';
    _cacheWait = 0;
    _droppedFrames = 0;
    _dropSeconds.clear();
    _lastOutputSize = (null, null);
    unawaited(player.setRate(_savedRate));
    _hwdec = settings.hardwareDecoding;
    _video = VideoController(
      player,
      configuration: VideoControllerConfiguration(hwdec: _mpvHwdec(_hwdec)),
    );
    unawaited(_applyShaders());
    _listenToPlayback(player);
    if (preferences.get(mutedSetting)) {
      unawaited(player.setVolume(0));
    } else {
      unawaited(player.setVolume(_lastAudibleVolume));
    }
    _listenToChoices(player);
    _timer = Timer.periodic(const Duration(seconds: 10), (_) {
      unawaited(saveProgress());
    });
    _hookLoads(player);
    return player;
  }

  void _listenToPlayback(Player player) {
    _subscriptions.add(
      player.stream.videoParams.listen((_) => _scheduleOutputSize()),
    );
    _subscriptions.add(
      player.stream.position.listen((position) {
        _countPlayed(position);
        _skipSongs(position);
        _approachEnd(position);
        _positions.add(position);
      }),
    );
    _subscriptions.add(
      player.stream.buffering.listen((buffering) {
        if (buffering) unawaited(_stalled());
        _buffering.add(buffering);
      }),
    );
    _subscriptions.add(player.stream.error.listen(_playerError));
    _subscriptions.add(
      player.stream.completed.listen((done) {
        if (done) _ended();
      }),
    );
    _subscriptions.add(
      player.stream.playing.listen((playing) {
        playing ? _watched.start() : _watched.stop();
        unawaited(saveProgress());
        _playing.add(playing);
      }),
    );
  }

  /// Keeps the volume and rate the viewer sets, and their track choices.
  void _listenToChoices(Player player) {
    _subscriptions.add(
      player.stream.volume.listen((volume) {
        if (volume > 0) _lastAudibleVolume = volume;
        _muted = volume == 0;
        if (Platform.environment['MELONBANG_MUTE_AUDIO'] == '1') return;
        // Sliders emit continuously; persist once the value settles.
        _volumeWrite?.cancel();
        _volumeWrite = Timer(
          const Duration(milliseconds: 400),
          () => unawaited(_saveVolume()),
        );
      }),
    );
    _subscriptions.add(
      player.stream.rate.listen((rate) {
        // A held fast-forward is temporary and never becomes the saved rate.
        if (opening || _boosting) return;
        _savedRate = rate;
        _rateWrite?.cancel();
        _rateWrite = Timer(
          const Duration(milliseconds: 400),
          () => unawaited(preferences.set(rateSetting, rate)),
        );
      }),
    );
    _subscriptions.add(
      player.stream.tracks.listen((tracks) {
        if (!opening) unawaited(_preferTracks(tracks));
      }),
    );
  }

  Future<void> _saveVolume() async {
    _volumeWrite?.cancel();
    await preferences.set(volumeSetting, _lastAudibleVolume);
    await preferences.set(mutedSetting, _muted);
  }

  void _hookLoads(Player player) {
    // A forced demuxer must not outlive its file: setting the option back to
    // '' leaves lavf forcing a format named '', so every later file fails
    // with "Failed to recognize file format". File-local options set while
    // the file loads revert to unset when it ends.
    final platform = player.platform;
    if (platform is NativePlayer) {
      unawaited(platform.observeProperty('frame-drop-count', _framesDropped));
      platform.onLoadHooks.add(() async {
        if (_httpProxy case final proxy?) {
          await platform.setProperty('file-local-options/http-proxy', proxy);
        }
        final format = _lavfFormat;
        if (format == null) return;
        await platform.setProperty('file-local-options/demuxer', 'lavf');
        await platform.setProperty(
          'file-local-options/demuxer-lavf-format',
          format,
        );
      });
    }
  }

  final PlaybackLibrary library;
  final DownloadRepository downloads;
  final DanmakuController danmaku;
  final Settings preferences;

  /// Finds the way to online media's site; local streams need none.
  final RoutedClient client;

  /// Messages about the playback that are not answers to a key or a click,
  /// such as a part of the file that failed or the next episode caching.
  final Notices notices;
  Player? _player;
  VideoController? _video;

  /// The player, opened when first used and closed by [unload].
  Player get player => _player ?? _create();
  VideoController get video {
    if (_video == null) _create();
    return _video!;
  }

  bool get playing => _player?.state.playing ?? false;

  Future<void> pause() => _player?.pause() ?? Future<void>.value();

  /// The open player's position, buffering, playing state and errors,
  /// across players; listening opens none.
  Stream<Duration> get positions => _positions.stream;
  Stream<bool> get buffering => _buffering.stream;
  Stream<bool> get playingChanges => _playing.stream;
  Stream<String> get errors => _errors.stream;
  final _positions = StreamController<Duration>.broadcast();
  final _buffering = StreamController<bool>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _errors = StreamController<String>.broadcast();
  final _subscriptions = <StreamSubscription<dynamic>>[];
  Timer? _timer;
  Timer? _volumeWrite;
  Timer? _rateWrite;
  Timer? _autoplayTimer;
  late final PlaybackPreferences settings;
  double _savedRate = 1;
  bool frameStepping = false;
  bool _boosting = false;
  bool _manualSubtitle = false;
  bool _scoredSubtitle = false;
  bool _scoredAudio = false;
  int danmakuRevision = 0;
  int _autoplayTicket = 0;

  /// The session whose next episode was looked for.
  String? _lookupSession;

  /// Whether the open episode played to its end.
  bool _atEnd = false;

  /// What the lookup found, its target null when nothing plays next, until
  /// it is shown.
  ({AutoplayTarget? target})? _found;

  /// Whether [autoplayTarget] counts down the credits, to the video's end,
  /// rather than seconds after it.
  bool _followsEnd = false;

  /// Finds what plays after a session; the cancellation it gets ends the
  /// lookup once autoplay is cancelled.
  Future<AutoplayTarget?> Function(
    PlaybackSession session,
    RequestCancellation cancel,
  )?
  resolveNext;
  RequestCancellation? _autoplayLookup;
  AutoplayTarget? autoplayTarget;
  Episode? autoplayEndEpisode;
  String? autoplayMessage;
  NoticeTone autoplayTone = NoticeTone.info;
  final autoplayCountdown = ValueNotifier<int>(0);
  int get autoplaySeconds => autoplayCountdown.value;
  set autoplaySeconds(int value) => autoplayCountdown.value = value;

  /// The seconds [autoplayCountdown] started from.
  int autoplayLength = 5;
  PlaybackSession? session;
  String? uri;
  String? error;
  String? notice;
  Media? _manifest;

  /// The lavf format and mpv `http-proxy` the load hook in [_create] gives
  /// the file being opened.
  String? _lavfFormat;
  String? _httpProxy;
  late String _hwdec;

  /// media_kit draws Linux video in software, so decoded frames come back to
  /// memory anyway. `auto` would first try Vulkan decoding, whose failure
  /// mpv reports as an error before it falls back; `auto-safe` keeps to
  /// VA-API and NVDEC.
  static String _mpvHwdec(String setting) =>
      Platform.isLinux && setting == 'auto' ? 'auto-safe' : setting;

  /// The hardware decoding mpv is given, for other players on the same file.
  String get hwdec => _mpvHwdec(settings.hardwareDecoding);
  String _shaders = 'off';

  /// Where mpv's shaders and their compiled forms go; set by the app.
  late final String shaderFolder;

  /// The shown size in physical pixels.
  Size? _display;
  Timer? _outputTimer;

  /// Counts output resizes, so only the latest one updates [upscale].
  int _outputRevision = 0;

  /// The output size last sent, (null, null) for the video's own; null when
  /// unknown, after a resize failed.
  (int?, int?)? _lastOutputSize = (null, null);

  /// What super-resolution does at the current size: the video's own size
  /// and, when the shaders upscale it, the size they render. Null while it
  /// is off or no video is shown.
  ({Size source, Size? output})? upscale;

  /// Announces the switch once its first frame is shown, after the player
  /// turned super-resolution on or off or changed its chain.
  bool _announceSwitch = false;

  /// The super-resolution chain the GPU cannot keep up with, while the
  /// player suggests a lighter choice; suggested once per file and chain.
  String? overloaded;
  String? _overloadSuggested;
  int _droppedFrames = 0;

  /// Seconds of [_dropClock] in which mpv dropped frames, over the last ten.
  final _dropSeconds = <int>{};
  final _dropClock = Stopwatch()..start();

  /// The OP/ED already skipped automatically in this session, so seeking
  /// back into one plays it.
  bool _skippedOpening = false;
  bool _skippedEnding = false;
  double? _lastPosition;

  /// The OP or ED (`OP`, `ED`) about to be skipped, [skipCountdown]
  /// seconds from now; null when none is coming.
  String? upcomingSkip;
  final skipSeconds = ValueNotifier<int>(0);
  int get skipCountdown => skipSeconds.value;
  set skipCountdown(int value) => skipSeconds.value = value;

  /// The seconds [skipSeconds] started from, at the speed then.
  int skipLength = 0;

  /// Discrete manual OP/ED skip prompt state updated from [_skipSongs],
  /// sparing the UI a raw 60 Hz position stream subscription.
  final manualSkip =
      ValueNotifier<({String label, double target, bool alone})?>(null);
  ChapterSpan? _upcoming;
  double _skipAt = 0;

  /// How the picture fills the view: `auto`, a ratio such as `16:9`, or
  /// `fill` to stretch over it. Kept while the player is open.
  String aspect = 'auto';
  void setAspect(String value) {
    aspect = value;
    notifyListeners();
  }

  /// Counts notices, so the same text shown twice appears twice.
  int noticeRevision = 0;
  void showNotice(String value) {
    notice = value;
    noticeRevision++;
    notifyListeners();
  }

  bool opening = false;
  bool _closed = false;

  /// Seconds mpv buffers before it resumes from a stall. Each stall in
  /// steady playback moves one step up, so a connection slower than the
  /// video stops less often for longer instead of every second; a minute
  /// without one moves a step back. Transfer streams arrive a piece at a
  /// time and start one step up.
  static const _cacheWaits = [1, 2, 4, 8];
  int _cacheWait = 0;
  int _cacheWaitFloor = 0;
  Timer? _cacheWaitDecay;

  Future<void> _setCacheWait(int step) async {
    final platform = _player?.platform;
    if (platform is! NativePlayer) return;
    _cacheWait = step;
    await platform.setProperty('cache-pause-wait', '${_cacheWaits[step]}');
  }

  Future<void> _stalled() async {
    final platform = player.platform;
    if (opening || session == null || platform is! NativePlayer) return;
    // A seek waits for its own data; that says nothing about the connection.
    if (await platform.getProperty('seeking') == 'yes') return;
    if (_cacheWait < _cacheWaits.length - 1) {
      await _setCacheWait(_cacheWait + 1);
    }
    _cacheWaitDecay?.cancel();
    _cacheWaitDecay = Timer.periodic(const Duration(minutes: 1), (timer) {
      if (_cacheWait <= _cacheWaitFloor) return timer.cancel();
      unawaited(_setCacheWait(_cacheWait - 1));
    });
  }

  /// Saves the finished episode and plays the next one counting down over
  /// the credits, or offers what was found, or looks for it; an error still
  /// being judged decides first, as a broken stream also ends.
  void _ended() {
    if (opening || error != null || _errorCheck != null) return;
    _atEnd = true;
    unawaited(saveProgress(ended: true));
    if (autoplayTarget != null && _followsEnd) {
      unawaited(playAutoplay());
    } else if (_found != null) {
      _offerFound();
    } else {
      unawaited(_prepareAutoplay());
    }
  }

  /// The error line waiting for [_judgeError], which tells a failed video
  /// from one mpv logged an error for and kept playing.
  Timer? _errorCheck;

  void _playerError(String line) {
    // media_kit forwards FFmpeg's TCP EOF log as an error, including at the
    // end of an HTTP response. It does not mean playback failed.
    if (line == 'tcp: ffurl_read returned 0xdfb9b0bb') return;
    appLog.warn('播放器报告：$line');
    // A subtitle or audio file beside the video that cannot be read leaves
    // the video playing without it.
    if (line.startsWith('Can not open external file')) {
      notices.show(
        const Notice(
          '有外挂字幕或音轨没能加载',
          tone: NoticeTone.warning,
          key: 'playback-sidecar',
        ),
      );
      return;
    }
    if (error != null || _errorCheck != null || _player == null) return;
    final sessionId = session?.id;
    final paused = !opening && !player.state.playing;
    _errorCheck = Timer(
      const Duration(seconds: 2),
      () => unawaited(_judgeError(line, sessionId, paused)),
    );
  }

  /// Fails playback with [line] unless, two seconds on, the video still
  /// plays with frames shown, or still sits paused where the user left it.
  Future<void> _judgeError(String line, String? sessionId, bool paused) async {
    _errorCheck = null;
    final player = _player;
    if (_closed || player == null || session?.id != sessionId) return;
    final fatal = !await _survives(player, paused: paused);
    if (_closed || _player != player || session?.id != sessionId) return;
    if (error != null) return;
    if (!fatal) {
      if (player.state.playing) {
        notices.show(
          Notice(
            '有一小段没能正常播放，已继续',
            detail: playerFailure(line, host: _onlineAddress(session)?.host),
            tone: NoticeTone.warning,
            key: 'playback-glitch',
          ),
        );
      }
      if (player.state.completed) _ended();
      return;
    }
    final reason = error = playerFailure(
      line,
      host: _onlineAddress(session)?.host,
    );
    notifyListeners();
    _errors.add(reason);
  }

  /// Whether [player] still plays with frames shown, or sits [paused] as it
  /// was.
  Future<bool> _survives(Player player, {required bool paused}) async {
    final platform = player.platform;
    if (platform is! NativePlayer) return false;
    if (await platform.getProperty('idle-active') == 'yes') return false;
    final fps = double.tryParse(await platform.getProperty('estimated-vf-fps'));
    final state = player.state;
    return state.playing
        ? fps != null && fps.isFinite && fps > 0
        : paused && !opening && !state.buffering;
  }

  bool get danmakuEnabled => danmaku.preferences.enabled;

  /// The open file's OP and ED, found in its embedded chapters.
  OpeningEnding? openingEnding;

  Future<void> _openQueue = Future.value();
  Future<void> _frameQueue = Future.value();
  Future<void> _progressWrites = Future.value();
  Future<void>? _closing;
  double _lastAudibleVolume = 80;
  bool _muted = false;

  Future<void> resume() async {
    userActed();
    if (autoplayMessage != null) dismissAutoplayMessage();
    if (frameStepping) {
      frameStepping = false;
      danmakuRevision++;
      notifyListeners();
    }
    await player.play();
  }

  Future<void> playOrPause() =>
      player.state.playing ? player.pause() : resume();

  Future<void> toggleMute() async {
    userActed();
    final volume = player.state.volume;
    if (volume > 0) _lastAudibleVolume = volume;
    await player.setVolume(volume == 0 ? _lastAudibleVolume : 0);
  }

  /// Adjusts volume by [delta] percent and returns the new value.
  Future<double> adjustVolume(double delta) async {
    userActed();
    final next = (player.state.volume + delta).clamp(0.0, 100.0);
    await player.setVolume(next);
    return next;
  }

  void toggleDanmaku() {
    userActed();
    final preferences = danmaku.preferences;
    preferences.update(() => preferences.enabled = !preferences.enabled);
  }

  /// Plays at 3× while [on], as when → is held, then returns to the chosen
  /// rate.
  Future<void> boost(bool on) async {
    if (on == _boosting) return;
    _boosting = on;
    if (on) userActed();
    await _player?.setRate(on ? 3 : _savedRate);
  }

  /// Opens [next] after earlier opens; its failure reaches only the caller.
  Future<void> open(PlaybackSession next) {
    if (_closed) return Future.error(StateError('播放器已关闭'));
    final operation = _openQueue.then((_) => _open(next));
    _openQueue = operation.catchError((Object _) {
      // Failure reaches only the caller.
      return;
    });
    return operation;
  }

  Future<void> _open(PlaybackSession next) async {
    if (_closed) return;
    await saveProgress();
    _resetForOpen();
    try {
      session = next;
      final danmakuTarget = DanmakuTarget(
        matchKey: next.path ?? next.resumeKey,
        embedded: next.danmaku,
        subjectId: next.subjectId,
        episodeId: next.episodeId,
        path: next.path,
        fileSize: next.fileSize,
        remote: next.remote || next.streamId != null,
      );
      danmaku.begin(danmakuTarget);
      uri = next.url;
      final playlist = next.playlist;
      final platform = player.platform;
      final resuming = _resumeAt(next);
      final manifest = playlist != null
          ? Media.memory(utf8.encode(playlist))
          : Future<Media?>.value();
      // Independent steps; the first failure reaches the caller as itself.
      await Future.wait([
        library.activate(next),
        if (platform is NativePlayer) _configureNative(platform, next),
        resuming,
        manifest,
      ]);
      // The place resumes as the media's start: open() can return before a
      // native seek would take.
      final (:start, :reached) = await resuming;
      _resumedFrom = reached;
      _manifest = await manifest;
      if (Platform.environment['MELONBANG_MUTE_AUDIO'] == '1') {
        await player.setVolume(0);
      }
      await player.open(
        Media(
          _manifest?.uri ?? next.url,
          httpHeaders: next.headers,
          start: Duration(milliseconds: ((start ?? 0) * 1000).round()),
        ),
      );
      await _preferTracks(player.state.tracks);
      downloads.releaseStreamsExcept(next.streamId);
      unawaited(_readChapters(next.id));
      // A stream without an episode still loads the danmaku it carries,
      // and its other sources say why they match nothing.
      if (!_closed) {
        unawaited(
          danmaku.autoMatch(
            player.state.duration.inMilliseconds / 1000,
            target: danmakuTarget,
          ),
        );
      }
    } catch (e) {
      error = appLog.failed('打开视频', e);
      session = null;
      uri = null;
      await player.stop();
      downloads.releaseStreamsExcept(null);
      rethrow;
    } finally {
      opening = false;
      notifyListeners();
    }
  }

  void _resetForOpen() {
    _watched
      ..stop()
      ..reset();
    cancelAutoplay();
    _lookupSession = null;
    _atEnd = false;
    _played = _resumedFrom = 0;
    _playedAt = null;
    autoplayEndEpisode = null;
    autoplayMessage = null;
    frameStepping = false;
    _manualSubtitle = _scoredSubtitle = _scoredAudio = false;
    openingEnding = null;
    _skippedOpening = _skippedEnding = false;
    _upcoming = upcomingSkip = null;
    manualSkip.value = null;
    _lastPosition = null;
    _manifest = null;
    // The previous file's overload says nothing about this one.
    overloaded = null;
    _dropSeconds.clear();
    _errorCheck?.cancel();
    _errorCheck = null;
    opening = true;
    error = null;
    notifyListeners();
  }

  Future<void> _configureNative(
    NativePlayer platform,
    PlaybackSession next,
  ) async {
    _cacheWaitDecay?.cancel();
    _cacheWaitFloor = next.streamId != null ? 1 : 0;
    _lavfFormat = next.playlist != null ? 'hls' : null;
    // mpv tries only the way it is given.
    _httpProxy = switch (_onlineAddress(next)) {
      final address? => (await client.findWay(
        address,
        headers: next.headers,
      ))?.url,
      null => null,
    };
    // media_kit's 5 s timeout breaks a transfer stream mid-response while
    // the next piece arrives; its local server ends responses itself.
    // 0 leaves FFmpeg's unbounded read.
    await Future.wait([
      platform.setProperty(
        'network-timeout',
        next.streamId != null ? '0' : '5',
      ),
      _setCacheWait(_cacheWaitFloor),
      platform.command(['change-list', 'audio-files', 'clr', '']),
      platform.setProperty('sub-auto', 'fuzzy'),
      platform.setProperty('sub-ass-override', 'no'),
      platform.setProperty('slang', languageCodes(settings.subtitleLanguage)),
      platform.setProperty('alang', languageCodes(settings.audioLanguage)),
    ]);
    // A separate audio track opens as an external file so its requests
    // carry the stream headers; a local manifest's segments would not.
    if (next.audioUrl case final audio?) {
      await platform.command(['change-list', 'audio-files', 'append', audio]);
    }
  }

  /// Where [session]'s video comes from, null for one read from this device.
  static Uri? _onlineAddress(PlaybackSession? session) {
    if (session == null || session.streamId != null) return null;
    final address = Uri.tryParse(session.url);
    return address != null &&
            (address.isScheme('http') || address.isScheme('https'))
        ? address
        : null;
  }

  /// Where [next] starts: the place it was left, which earlier playing
  /// `reached`, unless it opens at a chosen time.
  Future<({double? start, double reached})> _resumeAt(
    PlaybackSession next,
  ) async {
    // An episode's place is read from the library, where [saveProgress]
    // keeps it; a progress key older builds left for it would be stale.
    double? resume;
    if ((next.subjectId, next.episodeId) case (
      final subjectId?,
      final episodeId?,
    )) {
      final saved = await library.progress(subjectId, episodeId);
      if (saved != null) resume = saved.completed ? 0 : saved.position;
    } else {
      final key = progressFamily.of(next.progressKey);
      resume = preferences.isSet(key) ? preferences.get(key) : null;
    }
    return (start: next.startSeconds ?? resume, reached: resume ?? 0);
  }

  /// Seconds of the open episode played through since it opened, at any
  /// speed; jumps do not count. Where it resumed from is [_resumedFrom].
  double _played = 0;
  double? _playedAt;
  double _resumedFrom = 0;

  void _countPlayed(Duration value) {
    final position = value.inMilliseconds / 1000;
    final previous = _playedAt;
    _playedAt = position;
    if (previous == null || opening) return;
    // Longer steps are jumps: the arrow keys move five seconds.
    final step = position - previous;
    if (step > 0 && step < 3) _played += step;
  }

  /// Whether the open episode was watched to [mark], a share of its length,
  /// rather than skipped there: of the way to it from where it resumed, at
  /// least half played through.
  bool watchedTo(double mark) {
    final state = player.state;
    final target = state.duration.inMilliseconds / 1000 * mark;
    return target > 0 &&
        state.position.inMilliseconds / 1000 >= target &&
        _played >= (target - _resumedFrom) / 2;
  }

  (Object, Object?, double, double, bool)? _lastProgress;

  /// How long the open episode has played. One opened only for a look leaves
  /// the saved place and the last played episode as they were.
  final _watched = Stopwatch();
  static const _recordAfter = Duration(seconds: 10);

  Future<void> saveProgress({bool ended = false}) {
    if (uri == null || session == null || opening) return _progressWrites;
    final savedUri = session!.progressKey;
    final savedSession = session!;
    final completed = error == null && (ended || player.state.completed);
    if (!completed && _watched.elapsed < _recordAfter) return _progressWrites;
    final position = player.state.position.inMilliseconds / 1000;
    final duration = player.state.duration.inMilliseconds / 1000;
    final signature = (
      savedUri,
      savedSession.id,
      position,
      duration,
      completed,
    );
    if (_lastProgress == signature) return _progressWrites;
    _lastProgress = signature;
    final write = _progressWrites.then((_) async {
      // An episode keeps its place in the library. Only a file without one
      // keeps it here: a standalone stream saves none, and its address,
      // which changes with each resolve, would pile up keys.
      if (savedSession.subjectId == null || savedSession.episodeId == null) {
        if (savedSession.standalone) return;
        await preferences.set(
          progressFamily.of(savedUri),
          completed ? 0.0 : position,
        );
        return;
      }
      await library.save(savedSession, position, duration, completed);
    });
    // A failed write reaches its caller; later writes still run and retry it.
    _progressWrites = write.catchError((Object _) {
      if (_lastProgress == signature) _lastProgress = null;
    });
    return write;
  }

  void _settingsChanged() {
    if (!settings.autoplay) cancelAutoplay();
    final platform = _player?.platform;
    if (platform is NativePlayer && settings.hardwareDecoding != _hwdec) {
      _hwdec = settings.hardwareDecoding;
      unawaited(platform.setProperty('hwdec', _mpvHwdec(_hwdec)));
    }
    if (settings.superResolution != _shaders) unawaited(_applyShaders());
    notifyListeners();
  }

  /// Turns super-resolution on with the last chosen chain, or off.
  Future<void> toggleSuperResolution() => setSuperResolution(
    settings.superResolution == 'off' ? settings.superResolutionChain : 'off',
  );

  /// Chooses the super-resolution chain from the player, which then says
  /// what it does to the video.
  Future<void> setSuperResolution(String mode) async {
    if (mode == settings.superResolution) return;
    _announceSwitch = true;
    overloaded = null;
    await settings.setSuperResolution(mode);
  }

  void dismissOverload() {
    overloaded = null;
    notifyListeners();
  }

  /// Suggests a lighter super-resolution chain when mpv drops frames in
  /// half of the last ten seconds of playback. A seek or the shaders
  /// compiling drop frames within a second or two, and an occasional
  /// dropped frame goes unnoticed.
  Future<void> _framesDropped(String value) async {
    final count = int.parse(value);
    final dropped = count > _droppedFrames;
    _droppedFrames = count;
    final mode = settings.superResolution;
    // A player being closed may still report; it must not open another.
    final state = _player?.state;
    if (state == null ||
        !dropped ||
        mode == 'off' ||
        opening ||
        frameStepping ||
        !state.playing ||
        state.buffering) {
      return;
    }
    final second = _dropClock.elapsed.inSeconds;
    _dropSeconds
      ..removeWhere((value) => second - value >= 10)
      ..add(second);
    final key = '$uri $mode';
    if (_dropSeconds.length < 5 || _overloadSuggested == key) return;
    _overloadSuggested = key;
    overloaded = mode;
    notifyListeners();
  }

  /// Anime4K runs as GLSL shaders in mpv's GPU renderer. media_kit falls
  /// back to software rendering on Linux with current Flutter, where the
  /// shaders do nothing (media-kit/media-kit#1404).
  static final bool superResolutionAvailable = !Platform.isLinux;

  /// Loads the chosen super-resolution shaders, which mpv applies to the
  /// current file at once.
  Future<void> _applyShaders() async {
    final mode = settings.superResolution;
    final platform = _player?.platform;
    if (!superResolutionAvailable ||
        platform is! NativePlayer ||
        mode == _shaders) {
      return;
    }
    _shaders = mode;
    try {
      final shaders = await superResolutionShaders(mode, shaderFolder);
      // A player closed meanwhile takes its shaders with it.
      if (_closed || _shaders != mode || _player?.platform != platform) return;
      // Compiling a chain takes seconds, as ANGLE translates each shader for
      // Direct3D on Windows; mpv keeps the results there for later switches.
      await platform.setProperty('gpu-shader-cache-dir', shaders.cache);
      // One write, so a quick toggle cannot interleave with a chain still
      // being appended.
      await platform.setProperty(
        'glsl-shaders',
        shaders.files.join(Platform.isWindows ? ';' : ':'),
      );
    } on Object catch (e) {
      if (_closed || _player?.platform != platform) return;
      if (_shaders != mode) {
        // Another chain was chosen meanwhile, whose own loading decides.
        appLog.ignored('启用超分辨率', e);
        return;
      }
      _shaders = 'off';
      _announceSwitch = false;
      notices.show(
        Notice(
          '超分辨率不可用',
          detail: appLog.failed('启用超分辨率', e),
          tone: NoticeTone.failed,
        ),
      );
    }
    // The output takes its new size at once, so the first frame drawn at it
    // already has the new shaders. Until then the player keeps showing the
    // last frame, and the frames dropped meanwhile do not count as overload.
    _outputTimer?.cancel();
    await _resizeOutput(force: true);
    _dropSeconds.clear();
  }

  /// Tells the player how large it is shown, in physical pixels.
  void showAt(Size display) {
    if (_display == display) return;
    _display = display;
    _scheduleOutputSize();
  }

  /// Renders at the shown size while super-resolution is on, so the shaders
  /// have room to upscale; otherwise at the video's own size, which is
  /// cheapest. Window resizes settle before the output is reallocated.
  void _scheduleOutputSize() {
    _outputTimer?.cancel();
    _outputTimer = Timer(const Duration(milliseconds: 250), () {
      if (!_closed) unawaited(_resizeOutput());
    });
  }

  /// Sends an unchanged size only when [force]d, as after new shaders: the
  /// player answers once it has drawn a frame with them.
  Future<void> _resizeOutput({bool force = false}) async {
    final player = _player;
    final video = _video;
    if (player == null || video == null) return;
    final revision = ++_outputRevision;
    final params = player.state.videoParams;
    final rotated = params.rotate == 90 || params.rotate == 270;
    final width = ((rotated ? params.dh : params.dw) ?? 0).toDouble();
    final height = ((rotated ? params.dw : params.dh) ?? 0).toDouble();
    final (:outputWidth, :outputHeight, :scale, :on) = _targetOutputSize(
      width,
      height,
    );
    final requestedSize = (outputWidth, outputHeight);
    if (force || requestedSize != _lastOutputSize) {
      // Recorded before the wait, so a later call compares against the size
      // the player is about to have.
      _lastOutputSize = requestedSize;
      try {
        // Completes once a frame is drawn at the size.
        await video.setSize(width: outputWidth, height: outputHeight);
      } on Object catch (error) {
        // The output keeps its previous size.
        appLog.ignored('调整画面大小', error);
        _lastOutputSize = null;
      }
    }
    if (_closed || revision != _outputRevision) return;
    // Anime4K's upscaling passes run only above 1.2×; below that only its
    // restoration does.
    final next = on
        ? (
            source: Size(width, height),
            output: scale > 1.2
                ? Size(outputWidth!.toDouble(), outputHeight!.toDouble())
                : null,
          )
        : null;
    final changed = next != upscale;
    upscale = next;
    if (_announceSwitch) {
      _announceSwitch = false;
      showNotice(_upscaleNotice(next));
    } else if (changed) {
      notifyListeners();
    }
  }

  ({int? outputWidth, int? outputHeight, double scale, bool on})
  _targetOutputSize(double width, double height) {
    final display = _display;
    final on =
        settings.superResolution != 'off' &&
        display != null &&
        width > 0 &&
        height > 0;
    if (!on) {
      return (outputWidth: null, outputHeight: null, scale: 1, on: false);
    }
    var scale = math.min(display.width / width, display.height / height);
    // At most 4K's area; larger outputs only cost GPU time.
    scale = math.min(scale, math.sqrt(3840 * 2160 / (width * height)));
    return scale > 1.05
        ? (
            outputWidth: (width * scale).round(),
            outputHeight: (height * scale).round(),
            scale: scale,
            on: true,
          )
        : (outputWidth: null, outputHeight: null, scale: scale, on: true);
  }

  String _upscaleNotice(({Size source, Size? output})? next) => switch (next) {
    _ when settings.superResolution == 'off' => '超分已关闭',
    null => '超分已开启',
    (:final source, output: final output?) =>
      '超分 ${resolutionLabel(source)} → ${resolutionLabel(output)}',
    _ => '超分已开启，只修复线条',
  };

  /// Counts down five seconds, then seeks past the file's OP or ED when
  /// playback runs into it, once per session; landing inside one by seeking
  /// or resuming plays it, and so does [cancelSkip].
  void _skipSongs(Duration value) {
    final position = value.inMilliseconds / 1000;
    final previous = _lastPosition;
    _lastPosition = position;
    final marks = openingEnding;
    if (marks == null) {
      if (manualSkip.value != null) manualSkip.value = null;
      return;
    }
    _updateManualSkip(marks, position);
    if (previous == null || opening || !player.state.playing || frameStepping) {
      return;
    }
    if (_upcoming case final span?) {
      _approach(span, marks, position);
      return;
    }
    final found = _nearingSkip(marks, position, previous);
    if (found == null) return;
    final (span, label) = found;
    _upcoming = span;
    upcomingSkip = label;
    // A song the file starts with still gets its five seconds.
    _skipAt = math.max(span.start, position + 5);
    skipCountdown = skipLength = ((_skipAt - position) / player.state.rate)
        .ceil();
    notifyListeners();
  }

  void _updateManualSkip(OpeningEnding marks, double position) {
    bool inside(ChapterSpan? span) =>
        span != null && position >= span.start && position < span.end - 3;
    final activeSpan = inside(marks.opening)
        ? marks.opening
        : inside(marks.ending)
        ? marks.ending
        : null;
    final nextManual = activeSpan == null
        ? null
        : (
            label: activeSpan == marks.opening ? '跳过 OP' : '跳过 ED',
            target: activeSpan.end,
            alone: position < activeSpan.start + 6,
          );
    if (manualSkip.value != nextManual) manualSkip.value = nextManual;
  }

  (ChapterSpan, String)? _nearingSkip(
    OpeningEnding marks,
    double position,
    double previous,
  ) {
    bool nearing(ChapterSpan? span) =>
        span != null &&
        position >= span.start - 5 &&
        position < span.end - 3 &&
        // Chapters are read a moment after the file opens.
        previous <= span.start + 5 &&
        previous <= position;
    if (settings.skipOpening && !_skippedOpening && nearing(marks.opening)) {
      return (marks.opening!, 'OP');
    }
    if (settings.skipEnding && !_skippedEnding && nearing(marks.ending)) {
      return (marks.ending!, 'ED');
    }
    return null;
  }

  /// Counts down to skipping the [span] coming up, or drops it.
  void _approach(ChapterSpan span, OpeningEnding marks, double position) {
    final enabled = span == marks.opening
        ? settings.skipOpening
        : settings.skipEnding;
    // Seeking out of the song or the lead-in to it drops the countdown.
    if (!enabled || position < span.start - 5 || position >= span.end - 3) {
      _upcoming = upcomingSkip = null;
      notifyListeners();
    } else if (position >= _skipAt) {
      _skipUpcoming('已自动跳过');
    } else {
      _count(position);
    }
  }

  /// Updates [skipCountdown] in real seconds without rebuilding the full page.
  void _count(double position) {
    final left = ((_skipAt - position) / player.state.rate).ceil();
    if (left == skipCountdown) return;
    skipCountdown = left;
  }

  void _passed(ChapterSpan span) {
    if (span == openingEnding?.opening) {
      _skippedOpening = true;
    } else {
      _skippedEnding = true;
    }
  }

  /// Where the coming skip lands, in seconds.
  double? get skipTarget => _upcoming?.end;

  /// Skips the OP or ED counting down at once.
  void skipNow() => _skipUpcoming('已跳过');

  void _skipUpcoming(String verb) {
    final span = _upcoming!;
    final label = upcomingSkip!;
    _passed(span);
    _upcoming = upcomingSkip = null;
    notifyListeners();
    unawaited(_skipTo(span.end, '$verb $label'));
  }

  /// Plays the OP or ED counting down instead of skipping it.
  void cancelSkip() {
    if (_upcoming case final span?) _passed(span);
    _upcoming = upcomingSkip = null;
    notifyListeners();
  }

  Future<void> _skipTo(double seconds, String message) async {
    await player.seek(Duration(milliseconds: (seconds * 1000).round()));
    showNotice(message);
  }

  // The layer lays comments out again by the controller's own revision,
  // which a sent comment leaves alone.
  void _danmakuChanged() => notifyListeners();

  Future<void> selectSubtitle(SubtitleTrack track) async {
    userActed();
    _manualSubtitle = true;
    await player.setSubtitleTrack(track);
  }

  Future<void> _preferTracks(Tracks tracks) async {
    final id = session?.id;
    if (id == null) return;
    bool real(String trackId) => trackId != 'auto' && trackId != 'no';
    if (!_manualSubtitle && !_scoredSubtitle) {
      final candidates = tracks.subtitle.where((track) => real(track.id));
      if (candidates.isNotEmpty) {
        _scoredSubtitle = true;
        final best = _preferred(
          candidates,
          player.state.track.subtitle,
          (track) => languageScore(
            settings.subtitleLanguage,
            track.language,
            track.title ?? track.id,
          ),
        );
        if (best != null && session?.id == id && !_manualSubtitle) {
          await player.setSubtitleTrack(best);
        }
      }
    }
    if (!_scoredAudio) {
      final candidates = tracks.audio.where((track) => real(track.id));
      if (candidates.isNotEmpty) {
        _scoredAudio = true;
        final best = _preferred(
          candidates,
          player.state.track.audio,
          (track) => languageScore(
            settings.audioLanguage,
            track.language,
            track.title,
          ),
        );
        if (best != null && session?.id == id) {
          await player.setAudioTrack(best);
        }
      }
    }
  }

  /// The best scoring of [tracks], when it scores above [selected].
  static T? _preferred<T extends Object>(
    Iterable<T> tracks,
    T selected,
    int Function(T) score,
  ) {
    final scores = {for (final track in tracks) track: score(track)};
    final best = scores.entries.reduce((a, b) => b.value > a.value ? b : a);
    return best.value > score(selected) ? best.key : null;
  }

  /// Reads the file's chapters once its duration is known; most BD and
  /// fansub MKVs carry them, online streams rarely do.
  Future<void> _readChapters(String sessionId) async {
    final platform = player.platform;
    if (platform is! NativePlayer) return;
    try {
      final duration = player.state.duration > Duration.zero
          ? player.state.duration
          : await player.stream.duration
                .firstWhere((value) => value > Duration.zero)
                .timeout(const Duration(seconds: 30));
      final count =
          int.tryParse(await platform.getProperty('chapter-list/count')) ?? 0;
      final chapters = <({String title, double start})>[];
      for (var i = 0; i < count; i++) {
        final start = double.tryParse(
          await platform.getProperty('chapter-list/$i/time'),
        );
        if (start == null) continue;
        chapters.add((
          title: await platform.getProperty('chapter-list/$i/title'),
          start: start,
        ));
      }
      if (_closed || session?.id != sessionId) return;
      openingEnding = OpeningEnding.find(
        chapters,
        duration.inMilliseconds / 1000,
      );
      if (openingEnding != null) notifyListeners();
    } on TimeoutException {
      // A stream whose duration stays unknown gets no OP/ED marks.
    } catch (_) {
      // A player closed meanwhile has no chapters left to read.
      if (_closed || _player?.platform != platform) return;
      rethrow;
    }
  }

  /// Saves the frame on screen with its subtitles, at the video's own size
  /// and without super-resolution, as a PNG named [name] in [folder]; a name
  /// already taken gets a number.
  Future<File> screenshot(String folder, String name) async {
    final platform = _player?.platform;
    if (uri == null || opening || platform is! NativePlayer) {
      throw StateError('现在没有可以截图的画面');
    }
    await Directory(folder).create(recursive: true);
    var file = File(p.join(folder, '$name.png'));
    for (var number = 2; file.existsSync(); number++) {
      file = File(p.join(folder, '$name ($number).png'));
    }
    // mpv logs a failure instead of returning it; the file tells.
    await platform.command(['screenshot-to-file', file.path, 'subtitles']);
    if (!file.existsSync()) throw StateError('截图没能保存到文件');
    return file;
  }

  /// What mpv reports about the file playing, for the player's 详细参数;
  /// null without one. A value mpv does not know is null.
  Future<PlaybackDetails?> details() async {
    final platform = _player?.platform;
    if (uri == null || platform is! NativePlayer) return null;
    Future<String?> text(String name) async {
      final value = await platform.getProperty(name);
      return value.isEmpty ? null : value;
    }

    Future<int?> whole(String name) async =>
        int.tryParse(await text(name) ?? '');
    Future<double?> real(String name) async =>
        double.tryParse(await text(name) ?? '');
    return PlaybackDetails(
      container: await text('file-format'),
      videoCodec: await text('video-format'),
      width: await whole('video-params/w'),
      height: await whole('video-params/h'),
      fps: await real('container-fps'),
      // Hardware frames name their surface here and what they hold in
      // hw-pixelformat.
      pixelFormat:
          await text('video-params/hw-pixelformat') ??
          await text('video-params/pixelformat'),
      primaries: await text('video-params/primaries'),
      gamma: await text('video-params/gamma'),
      videoBitrate: await whole('video-bitrate'),
      hwdec: await text('hwdec-current'),
      audioCodec: await text('audio-codec-name'),
      sampleRate: await whole('audio-params/samplerate'),
      channels: await whole('audio-params/channel-count'),
      audioBitrate: await whole('audio-bitrate'),
      avsync: await real('avsync'),
      droppedFrames: await whole('frame-drop-count'),
      decoderDroppedFrames: await whole('decoder-frame-drop-count'),
      cacheSeconds: await real('demuxer-cache-duration'),
      cacheSpeed: await whole('cache-speed'),
      mpv: await text('mpv-version'),
      ffmpeg: await text('ffmpeg-version'),
    );
  }

  /// Steps a frame [forward] or back after earlier steps, returning where it
  /// lands; its failure reaches only the caller.
  Future<Duration> stepFrame(bool forward) {
    final id = session?.id;
    final operation = _frameQueue.then(
      (_) => session?.id == id
          ? _stepFrame(forward)
          : Future.value(player.state.position),
    );
    _frameQueue = operation
        .then<void>((_) {
          // Queue waits for completion only.
          return;
        })
        .catchError((Object _) {
          // Failure reaches only the caller.
          return;
        });
    return operation;
  }

  Future<Duration> _stepFrame(bool forward) async {
    userActed();
    final platform = player.platform;
    if (platform is! NativePlayer) throw StateError('当前播放器不支持逐帧');
    final id = session?.id;
    frameStepping = true;
    await player.pause();
    notifyListeners();
    final before = double.tryParse(await platform.getProperty('time-pos'));
    if (!forward && before != null && before <= 0) return Duration.zero;
    await platform.command([if (forward) 'frame-step' else 'frame-back-step']);
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    double? position;
    while (true) {
      position = double.tryParse(await platform.getProperty('time-pos'));
      if (position != null &&
          position != before &&
          await platform.getProperty('seeking') != 'yes') {
        break;
      }
      // The last frame has none after it.
      if (forward && await platform.getProperty('eof-reached') == 'yes') break;
      if (!DateTime.now().isBefore(deadline) || _closed || session?.id != id) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return Duration(
      microseconds:
          ((position ?? player.state.position.inMicroseconds / 1000000) *
                  1000000)
              .round(),
    );
  }

  /// Seconds before the end at which autoplay looks for the next episode,
  /// and at which it counts down to it over the credits, whose last seconds
  /// usually hold a still picture. An episode shorter than [_endingFrom]
  /// waits for its end.
  static const _lookAhead = 60.0;
  static const _creditsLead = 10.0;
  static const _endingFrom = 180.0;

  /// Looks for the next episode in the last minute and counts down to it
  /// over the last seconds, so it plays as the episode ends. Going back
  /// before that minute calls autoplay off, to start again on the way back.
  void _approachEnd(Duration value) {
    final current = session;
    final duration = player.state.duration.inMilliseconds / 1000;
    if (current == null || opening || duration < _endingFrom) return;
    final left = duration - value.inMilliseconds / 1000;
    if (left > _lookAhead) {
      if (_lookupSession == current.id) _rearmAutoplay();
      return;
    }
    if (_atEnd) return;
    if (_autoplaysAfter(current)) {
      unawaited(_prepareAutoplay());
    } else if (_followsEnd && autoplayTarget != null) {
      _followCredits(left);
    } else {
      _offerFound();
    }
  }

  /// Keeps the countdown over the credits in real seconds; going back
  /// before them puts it away until they come again.
  void _followCredits(double left) {
    if (left > _creditsLead) {
      _found = (target: autoplayTarget);
      autoplayTarget = null;
      _followsEnd = false;
      notifyListeners();
      return;
    }
    autoplaySeconds = math.max(1, (left / player.state.rate).ceil());
  }

  /// Shows what the lookup found once the credits' last seconds or the end
  /// come; that nothing plays next is told only at the end.
  void _offerFound() {
    final found = _found;
    if (found == null) return;
    if (_atEnd) {
      _found = null;
      _offerNext(found.target);
      return;
    }
    final state = player.state;
    final left = (state.duration - state.position).inMilliseconds / 1000;
    final target = found.target;
    if (target == null || left > _creditsLead) return;
    _found = null;
    if (target.unavailable) {
      _offerNext(target);
      return;
    }
    autoplayTarget = target;
    _followsEnd = true;
    autoplayLength = autoplaySeconds = math.max(1, (left / state.rate).ceil());
    notifyListeners();
  }

  /// Calls autoplay off for the open episode, to start again when its end
  /// nears once more.
  void _rearmAutoplay() {
    cancelAutoplay();
    _lookupSession = null;
    _atEnd = false;
    if (autoplayMessage != null) dismissAutoplayMessage();
  }

  Future<void> _prepareAutoplay() async {
    final current = session;
    if (current == null || !_autoplaysAfter(current)) return;
    _lookupSession = current.id;
    final ticket = ++_autoplayTicket;
    final lookup = _autoplayLookup = RequestCancellation();
    try {
      final target = await resolveNext!(current, lookup);
      if (_closed || ticket != _autoplayTicket || session?.id != current.id) {
        return;
      }
      _found = (target: target);
      _offerFound();
    } on Object catch (e) {
      // Another episode opening cancels the lookup; that is no failure.
      if (_closed ||
          e is RequestCancelled ||
          ticket != _autoplayTicket ||
          session?.id != current.id) {
        return;
      }
      autoplayMessage = '自动连播已停止：${appLog.failed('准备下一话', e)}';
      autoplayTone = NoticeTone.warning;
      notifyListeners();
    } finally {
      if (_autoplayLookup == lookup) _autoplayLookup = null;
    }
  }

  bool _autoplaysAfter(PlaybackSession current) =>
      settings.autoplay &&
      current.subjectId != null &&
      current.episodeId != null &&
      !current.standalone &&
      _lookupSession != current.id &&
      resolveNext != null;

  /// Counts down five seconds to [target], or says why nothing plays next.
  void _offerNext(AutoplayTarget? target) {
    if (target == null) {
      autoplayMessage = '播放已结束';
      autoplayTone = NoticeTone.info;
      notifyListeners();
      return;
    }
    if (target.unavailable) {
      autoplayEndEpisode = target.episode;
      autoplayMessage = '${target.episode.label}暂无可直接播放的资源';
      autoplayTone = NoticeTone.warning;
      notifyListeners();
      return;
    }
    autoplayTarget = target;
    autoplayLength = autoplaySeconds = 5;
    notifyListeners();
    _autoplayTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      autoplaySeconds--;
      if (autoplaySeconds <= 0) {
        unawaited(playAutoplay());
      }
    });
  }

  /// The viewer did something with the player, which calls off a countdown
  /// or lookup begun after the episode ended. One over the credits keeps
  /// going: it follows the video.
  void userActed() {
    if (_atEnd) cancelAutoplay();
  }

  void cancelAutoplay({bool notify = true}) {
    final changed = autoplayTarget != null;
    _autoplayTicket++;
    _autoplayLookup?.cancel();
    _autoplayLookup = null;
    _autoplayTimer?.cancel();
    _autoplayTimer = null;
    autoplayTarget = null;
    autoplaySeconds = 0;
    _found = null;
    _followsEnd = false;
    if (changed && notify) notifyListeners();
  }

  void dismissAutoplayMessage() {
    autoplayMessage = null;
    autoplayEndEpisode = null;
    notifyListeners();
  }

  Future<void> playAutoplay() async {
    final target = autoplayTarget;
    if (target == null) return;
    cancelAutoplay();
    try {
      await target.play();
    } on Object catch (e) {
      autoplayMessage = '下一话打开失败：${appLog.failed('打开下一话', e)}';
      autoplayTone = NoticeTone.failed;
      notifyListeners();
    }
  }

  /// Saves the place and closes the player, freeing its decoder, buffers and
  /// textures; playing again opens a new one. The native output is disposed
  /// once [detached] says no video texture is drawn any more.
  Future<void> unload(Future<void> Function() detached) async {
    cancelAutoplay();
    await _openQueue;
    final player = _player;
    if (player == null) return;
    await player.pause();
    await saveProgress();
    session = null;
    uri = null;
    error = null;
    frameStepping = false;
    openingEnding = null;
    _upcoming = upcomingSkip = null;
    manualSkip.value = null;
    autoplayMessage = null;
    autoplayEndEpisode = null;
    overloaded = null;
    upscale = null;
    _manifest = null;
    _lastOutputSize = (null, null);
    danmaku.clear();
    // A resize still waiting on the old output does not report.
    _outputRevision++;
    _timer?.cancel();
    _outputTimer?.cancel();
    _cacheWaitDecay?.cancel();
    _errorCheck?.cancel();
    _errorCheck = null;
    // A frame step still waiting for its frame, as on a stalled stream,
    // stops now that the session is gone.
    await _frameQueue;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    downloads.releaseStreamsExcept(null);
    notifyListeners();
    await detached();
    _player = null;
    _video = null;
    await player.dispose();
  }

  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    _timer?.cancel();
    _rateWrite?.cancel();
    _cacheWaitDecay?.cancel();
    _outputTimer?.cancel();
    _errorCheck?.cancel();
    cancelAutoplay();
    if (_volumeWrite?.isActive ?? false) await _saveVolume();
    await preferences.set(rateSetting, _savedRate);
    danmaku.removeListener(_danmakuChanged);
    danmaku.clear();
    settings.removeListener(_settingsChanged);
    settings.dispose();
    await _openQueue;
    await _frameQueue;
    await saveProgress();
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    await _player?.dispose();
    downloads.releaseStreamsExcept(null);
    await _positions.close();
    await _buffering.close();
    await _playing.close();
    await _errors.close();
    autoplayCountdown.dispose();
    skipSeconds.dispose();
    manualSkip.dispose();
  }
}

class AutoplayTarget {
  const AutoplayTarget({
    required this.episode,
    required this.sourceLabel,
    required this.play,
    this.unavailable = false,
  });
  final Episode episode;
  final String sourceLabel;
  final Future<void> Function() play;
  final bool unavailable;
}

/// What mpv reports about the file playing; see [Playback.details]. Rates
/// are in bits per second, [cacheSpeed] in bytes per second.
class PlaybackDetails {
  const PlaybackDetails({
    this.container,
    this.videoCodec,
    this.width,
    this.height,
    this.fps,
    this.pixelFormat,
    this.primaries,
    this.gamma,
    this.videoBitrate,
    this.hwdec,
    this.audioCodec,
    this.sampleRate,
    this.channels,
    this.audioBitrate,
    this.avsync,
    this.droppedFrames,
    this.decoderDroppedFrames,
    this.cacheSeconds,
    this.cacheSpeed,
    this.mpv,
    this.ffmpeg,
  });
  final String? container;
  final String? videoCodec;
  final String? pixelFormat;
  final String? primaries;
  final String? gamma;
  final String? hwdec;
  final String? audioCodec;
  final String? mpv;
  final String? ffmpeg;
  final int? width;
  final int? height;
  final int? videoBitrate;
  final int? sampleRate;
  final int? channels;
  final int? audioBitrate;
  final int? droppedFrames;
  final int? decoderDroppedFrames;
  final int? cacheSpeed;
  final double? fps;
  final double? avsync;
  final double? cacheSeconds;
}
