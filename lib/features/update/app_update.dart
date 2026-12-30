import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/app_log.dart';
import '../../core/error_message.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../core/resumed_download.dart';
import '../../core/retry.dart';
import '../../core/settings.dart';
import '../../domain/app_version.dart';
import '../../integrations/github/app_releases.dart';
import 'uninstall.dart';

enum UpdatePhase { idle, checking, available, downloading, ready, failed }

/// Keeps the installed copy current: finds a newer release, downloads and
/// unpacks it beside the program while the app runs, and swaps it in once the
/// app has exited: `updater.exe` on Windows, a shell script on macOS and for
/// the Linux AppImage.
class AppUpdate extends ChangeNotifier {
  AppUpdate(this.api, this.settings) : releases = AppReleases(api);
  static const version = String.fromEnvironment('MELONBANG_VERSION');

  /// This copy and the system it runs on, for the log and for reports.
  static String get description =>
      'MelonBanG ${version.isEmpty ? '开发版本' : version}（'
      '${Platform.operatingSystem} ${Platform.operatingSystemVersion}）';
  static final _platform = Platform.isMacOS
      ? 'macos-arm64'
      : Platform.isLinux
      ? 'linux-x64'
      : 'windows-x64';
  final ApiClient api;
  final Settings settings;
  final AppReleases releases;

  UpdatePhase phase = UpdatePhase.idle;
  AppRelease? release;

  /// The version unpacked and waiting for the next exit.
  String? readyVersion;

  /// How much of the package is here: what a failed download got stays for
  /// the next one, also after a restart.
  double progress = 0;
  String? error;
  DateTime? checkedAt;

  /// Why this copy cannot update itself; null when it can.
  String? unavailable;

  /// Updates are per installation: never synced.
  static const autoCheckSetting = BoolSetting(
    'update-auto-check',
    true,
    sync: SettingSync.local,
  );
  static const autoDownloadSetting = BoolSetting(
    'update-auto-download',
    true,
    sync: SettingSync.local,
  );
  static const betaSetting = BoolSetting(
    'update-beta',
    false,
    sync: SettingSync.local,
  );

  bool get autoCheck => settings.get(autoCheckSetting);
  bool get autoDownload => settings.get(autoDownloadSetting);

  /// Whether alpha and beta versions are offered.
  bool get beta => settings.get(betaSetting);

  /// Whether [version] belongs to the channel chosen now. A prerelease found,
  /// downloaded or waiting from before leaving the beta channel never
  /// installs.
  bool _onChannel(String version) =>
      beta || !SemanticVersion.parse(version).prerelease;

  Future<void> setAutoCheck(bool value) async {
    await settings.set(autoCheckSetting, value);
    notifyListeners();
  }

  Future<void> setAutoDownload(bool value) async {
    await settings.set(autoDownloadSetting, value);
    notifyListeners();
    // A version found earlier starts downloading now.
    if (value && phase == UpdatePhase.available) await download();
  }

  Future<void> setBeta(bool value) async {
    await settings.set(betaSetting, value);
    // A downloaded prerelease would still install on exit; one still being
    // checked for or downloaded is dropped when that finishes.
    if (phase == UpdatePhase.ready && !_onChannel(readyVersion!)) {
      try {
        if (_pending.existsSync()) await _pending.delete(recursive: true);
      } on FileSystemException catch (error) {
        // Left for the next start, which clears it.
        appLog.ignored('删除已下载的测试版', error);
      }
      readyVersion = null;
      phase = UpdatePhase.idle;
    }
    // One found but not downloaded is not offered again either, should the
    // check below fail.
    if (!const [
          UpdatePhase.checking,
          UpdatePhase.downloading,
        ].contains(phase) &&
        release != null &&
        !_onChannel(release!.version)) {
      release = null;
      phase = UpdatePhase.idle;
    }
    notifyListeners();
    await check();
  }

  /// On the program's volume, so the swap is a rename. A bundle cannot hold
  /// it without breaking its signature, so macOS keeps it beside the bundle,
  /// and Linux beside the AppImage.
  Directory get _pending => Directory(
    !Platform.isWindows
        ? p.join(
            p.dirname(AppUninstall.installation),
            '.${p.basenameWithoutExtension(AppUninstall.installation)}-update',
          )
        : p.join(AppUninstall.installation, '.pending'),
  );
  File get _readyMarker => File(p.join(_pending.path, 'ready.json'));

  Future<void> initialize() async {
    if (version.isEmpty) {
      unavailable = '开发版本不自动更新';
      return;
    }
    if (Platform.isLinux && AppUninstall.appImage == null) {
      unavailable = '只有 AppImage 版本能自动更新';
      return;
    }
    if (Platform.isWindows &&
        !File(p.join(AppUninstall.installation, 'updater.exe')).existsSync()) {
      unavailable = '当前安装缺少更新程序，请到 GitHub 下载新版本';
      return;
    }
    // Gatekeeper runs a quarantined app from a read-only random location.
    if (Platform.isMacOS &&
        AppUninstall.installation.contains('/AppTranslocation/')) {
      unavailable = '请先把 MelonBanG 拖到“应用程序”文件夹再打开，才能自动更新';
      return;
    }
    // Nothing here may keep the app from starting: an unreadable marker
    // counts as no update, and what cannot be removed now is removed later.
    try {
      if (_readyMarker.existsSync()) {
        final pending = SemanticVersion.tryParse(
          '${object(jsonDecode(await _readyMarker.readAsString()))['version']}',
        );
        // A prerelease still here from before leaving the beta channel is
        // cleared below too.
        if (pending != null &&
            pending.compareTo(SemanticVersion.parse(version)) > 0 &&
            _onChannel('$pending')) {
          readyVersion = '$pending';
          phase = UpdatePhase.ready;
          return;
        }
      }
    } on Exception catch (error) {
      // Cleared below.
      appLog.ignored('读取已下载的更新', error);
    }
    // Left by a finished swap or an older update; cleared before a check can
    // start downloading into it again. Which release a package cut short is
    // of shows only once that check is done.
    await _tidy(keeps: (name) => name.endsWith(_partial));
    // Listing %TEMP% can take long; startup does not wait for it.
    unawaited(_sweepUpdaterCopies());
  }

  /// Clears [_pending] of what is not worth keeping any more.
  Future<void> _tidy({bool Function(String name)? keeps}) async {
    try {
      await _clear(keeps: keeps);
    } on FileSystemException catch (error) {
      // A file held open, such as by an antivirus scan; the next start
      // tries again, and so does a new download.
      appLog.ignored('清理更新文件夹', error);
    }
  }

  Future<void> _clear({bool Function(String name)? keeps}) async {
    if (!_pending.existsSync()) return;
    var kept = false;
    for (final entry in await _pending.list().toList()) {
      if (keeps != null && keeps(p.basename(entry.path))) {
        kept = true;
      } else {
        await entry.delete(recursive: true);
      }
    }
    if (!kept) await _pending.delete();
  }

  Future<void> _sweepUpdaterCopies() async {
    try {
      await for (final entry in Directory.systemTemp.list()) {
        if (entry is Directory &&
            p.basename(entry.path).startsWith('melonbang-updater-')) {
          try {
            await entry.delete(recursive: true);
          } on FileSystemException {
            // The updater that relaunched this app may not have exited yet.
          }
        }
      }
    } on FileSystemException catch (error) {
      // %TEMP% could not be listed this time; the next start sweeps again.
      appLog.ignored('清理更新程序的临时文件', error);
    }
  }

  Future<void> check() async {
    if (unavailable != null ||
        const [
          UpdatePhase.checking,
          UpdatePhase.downloading,
          UpdatePhase.ready,
        ].contains(phase)) {
      return;
    }
    phase = UpdatePhase.checking;
    error = null;
    notifyListeners();
    final prereleases = beta;
    try {
      release = await releases.newerThan(
        version,
        _platform,
        prereleases: prereleases,
      );
      phase = release == null ? UpdatePhase.idle : UpdatePhase.available;
      checkedAt = DateTime.now();
      if (release == null) await _tidy();
    } on Object catch (e) {
      phase = UpdatePhase.failed;
      error = '检查更新失败：${appLog.failed('检查更新', e)}';
    }
    if (beta != prereleases) {
      // The channel changed while checking, and its own check returned
      // early, so this result belongs to the other channel.
      release = null;
      phase = UpdatePhase.idle;
      await check();
      return;
    }
    notifyListeners();
    if (phase == UpdatePhase.available && autoDownload) await download();
  }

  /// Whether a download that failed goes on from what it got.
  bool get resumes => phase == UpdatePhase.failed && progress > 0;

  /// Does what failed again: the download, or else the check.
  Future<void> retry() => release == null ? check() : download();

  Future<void> download() async {
    // A second click, or turning automatic downloads on meanwhile, must not
    // write the same files twice.
    final release = this.release;
    if (release == null ||
        phase == UpdatePhase.downloading ||
        phase == UpdatePhase.ready) {
      return;
    }
    final part = _partOf(release.package);
    phase = UpdatePhase.downloading;
    progress = _share(bytesKept(part), release.package);
    error = null;
    notifyListeners();
    var switched = false;
    try {
      await _clear(keeps: (name) => name == p.basename(part.path));
      await _pending.create();
      final staging = Directory(p.join(_pending.path, release.version));
      await staging.create();
      if (Platform.isLinux) {
        // The AppImage is the package itself.
        await _fetch(release.package, part);
        final image = await part.rename(p.join(staging.path, _appImageName));
        final executable = await Process.run('chmod', ['755', image.path]);
        if (executable.exitCode != 0) {
          throw StateError('无法让更新包运行，请到 GitHub 手动下载新版本');
        }
      } else {
        await _fetch(release.package, part);
        await _unpack(part, staging);
      }
      // Renamed into place so an interrupted write never leaves a marker
      // that the next start cannot read.
      final marker = File('${_readyMarker.path}.tmp');
      await marker.writeAsString(
        jsonEncode({'version': release.version}),
        flush: true,
      );
      await marker.rename(_readyMarker.path);
      if (_onChannel(release.version)) {
        readyVersion = release.version;
        phase = UpdatePhase.ready;
      } else {
        // Left the beta channel while this prerelease downloaded, and that
        // switch's check returned early; the next start clears its files.
        switched = true;
        this.release = null;
        phase = UpdatePhase.idle;
      }
    } on FileSystemException catch (e) {
      phase = UpdatePhase.failed;
      final location = Platform.isWindows ? '安装目录' : ' MelonBanG 所在的文件夹';
      error = '无法写入$location（${appLog.failed('写入更新', e)}），请到 GitHub 手动下载新版本';
    } on Object catch (e) {
      phase = UpdatePhase.failed;
      error = '下载更新失败：${appLog.failed('下载更新', e)}';
    }
    notifyListeners();
    if (switched) await check();
  }

  /// Unpacks [archive] into [staging], after which it is not needed.
  Future<void> _unpack(File archive, Directory staging) async {
    // ditto keeps the bundle's symbolic links, which its signature covers.
    final unpacked = Platform.isMacOS
        ? await Process.run('/usr/bin/ditto', [
            '-x',
            '-k',
            archive.path,
            staging.path,
          ])
        : await Process.run(
            p.join(Platform.environment['SystemRoot']!, 'System32', 'tar.exe'),
            ['-xf', archive.path, '-C', staging.path],
          );
    if (unpacked.exitCode != 0) {
      throw StateError('更新包解压失败，请重试');
    }
    if (Platform.isMacOS &&
        !Directory(p.join(staging.path, _bundleName)).existsSync()) {
      throw StateError('更新包不完整，请重试');
    }
    await archive.delete();
  }

  /// Where [package] arrives. Its digest names it, so that whatever is here
  /// is of that very file.
  File _partOf(ReleaseFile package) =>
      File(p.join(_pending.path, '${package.sha256}$_partial'));

  static double _share(int bytes, ReleaseFile package) =>
      package.size == 0 ? 0 : bytes / package.size;

  /// Downloads [package] into [part], from each of its addresses in turn and
  /// going on where the last try stopped, for as long as more of it arrives.
  Future<void> _fetch(ReleaseFile package, File part) async {
    var furthest = bytesKept(part);
    while (true) {
      (Object, StackTrace)? failure;
      for (final url in package.urls) {
        try {
          await retryOnce(
            url,
            api.client,
            (client) => _download(client, package, url, part),
            repeat: Repeat.freely,
          );
          await _verify(package, part);
          return;
        } on FileSystemException {
          rethrow;
        } on Object catch (e, stackTrace) {
          failure = (e, stackTrace);
        }
      }
      final reached = bytesKept(part);
      if (reached <= furthest) {
        final (error, stackTrace) = failure!;
        Error.throwWithStackTrace(error, stackTrace);
      }
      furthest = reached;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
  }

  Future<void> _download(
    RoutedClient client,
    ReleaseFile package,
    Uri url,
    File part,
  ) =>
      resumeDownload(
        part,
        request: (headers) => _request(client, url, headers),
        size: package.size,
        idle: _idle,
        source: beforeChinese(serviceName(url.host)),
      ).forEach((step) {
        final share = _share(step.received, package);
        if ((share * 100).round() == (progress * 100).round()) return;
        progress = share;
        notifyListeners();
      });

  Future<http.StreamedResponse> _request(
    RoutedClient client,
    Uri url,
    Map<String, String> headers,
  ) async {
    // A stalled connection fails, so the next address gets its turn.
    final response = await client.sendAbortable(
      'GET',
      url,
      abort: Completer<void>(),
      timeout: _idle,
      message: '下载更新超时',
      headers: headers,
    );
    if (const {200, 206}.contains(response.statusCode) ||
        pastEnd(response, headers)) {
      return response;
    }
    await response.stream.listen(null).cancel();
    throw ApiException(response.statusCode, url.host);
  }

  /// Checks the whole [part] against what the signed manifest says of
  /// [package]; one that differs is dropped, to be downloaded anew.
  Future<void> _verify(ReleaseFile package, File part) async {
    if (await part.length() == package.size &&
        await _digestOf(part.path) == package.sha256) {
      return;
    }
    await part.delete();
    progress = 0;
    throw StateError('下载到的更新包与发布的不一致，请重试');
  }

  static Future<String> _digestOf(String path) => Isolate.run(
    () async => '${await sha256.bind(File(path).openRead()).single}',
  );

  /// Starts the updater for an unpacked update; the caller exits right after.
  Future<void> applyOnExit({required bool restart}) async {
    if (phase != UpdatePhase.ready) return;
    final staging = p.join(_pending.path, readyVersion);
    if (Platform.isLinux) {
      await Process.start('/bin/sh', [
        '-c',
        _linuxSwap,
        'melonbang-update',
        '$pid',
        AppUninstall.installation,
        p.join(staging, _appImageName),
        _pending.path,
        if (restart) 'restart',
      ], mode: ProcessStartMode.detached);
      return;
    }
    if (Platform.isMacOS) {
      await Process.start('/bin/sh', [
        '-c',
        _macOSSwap,
        'melonbang-update',
        '$pid',
        AppUninstall.installation,
        p.join(staging, _bundleName),
        _pending.path,
        if (restart) 'restart',
      ], mode: ProcessStartMode.detached);
      return;
    }
    // The new updater handles the swap, and a temporary copy lets it replace
    // the one inside the install directory.
    final temporary = await Directory.systemTemp.createTemp(
      'melonbang-updater-',
    );
    final updater = await File(p.join(staging, 'updater.exe'))
        .copy(p.join(temporary.path, 'updater.exe'));
    await Process.start(
      updater.path,
      [
        '--pid',
        '$pid',
        '--app-dir',
        AppUninstall.installation,
        '--staging',
        staging,
        '--version',
        readyVersion!,
        if (restart) '--restart',
      ],
      workingDirectory: temporary.path,
      mode: ProcessStartMode.detached,
    );
  }
}

/// Opens the app again once this process has exited, so every service starts
/// afresh; the caller exits right after.
Future<void> relaunchAfterExit() async {
  final executable = Platform.resolvedExecutable;
  if (Platform.isMacOS) {
    await Process.start('/bin/sh', [
      '-c',
      r'while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; open "$2"',
      'melonbang-relaunch',
      '$pid',
      AppUninstall.installation,
    ], mode: ProcessStartMode.detached);
    return;
  }
  if (Platform.isLinux) {
    // An AppImage's own mount disappears with the app, so start the image.
    await Process.start('/bin/sh', [
      '-c',
      r'while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; "$2" >/dev/null 2>&1 &',
      'melonbang-relaunch',
      '$pid',
      AppUninstall.appImage ?? executable,
    ], mode: ProcessStartMode.detached);
    return;
  }
  final script =
      'Wait-Process -Id $pid -ErrorAction SilentlyContinue; '
      "Start-Process -FilePath '${executable.replaceAll("'", "''")}'";
  await Process.start('powershell', [
    '-NoProfile',
    '-WindowStyle',
    'Hidden',
    '-Command',
    script,
  ], mode: ProcessStartMode.detached);
}

/// The bundle inside the macOS update package.
const _bundleName = 'MelonBanG.app';

/// The staged Linux package.
const _appImageName = 'MelonBanG.AppImage';

/// Ends the name of a package not whole yet.
const _partial = '.part';

/// How long a download may wait for its next bytes.
const _idle = Duration(seconds: 30);

/// Arguments: app process, installed bundle, staged bundle, pending
/// directory, and `restart` to open the app again. Waits for the app to
/// exit, then renames the staged bundle over the installed one and puts the
/// old one back if that fails; a failed swap keeps the update for the next
/// exit. The installed bundle keeps whatever name the person gave it.
const _macOSSwap = r'''
while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
previous="$4/previous.app"
rm -rf "$previous"
if mv "$2" "$previous"; then
  if mv "$3" "$2"; then
    rm -rf "$4"
  else
    mv "$previous" "$2"
  fi
fi
if [ -n "$5" ]; then open "$2"; fi
''';

/// Arguments: app process, installed AppImage, staged AppImage, pending
/// directory, and `restart`. A rename replaces the file in one step; the
/// AppImage keeps whatever name the person gave it.
const _linuxSwap = r'''
while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
if mv -f "$3" "$2"; then rm -rf "$4"; fi
if [ -n "$5" ]; then "$2" >/dev/null 2>&1 & fi
''';
