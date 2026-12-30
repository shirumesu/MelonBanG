import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

const appVersion = String.fromEnvironment('MELONBANG_VERSION');

const channel = MethodChannel('melonbang/setup');

final String tar = p.join(
  Platform.environment['SystemRoot']!,
  'System32',
  'tar.exe',
);

Future<void> openLink(String target) =>
    channel.invokeMethod('open', {'target': target});
Future<void> startDrag() => channel.invokeMethod('startDrag');
Future<void> minimize() => channel.invokeMethod('minimize');
Future<void> closeWindow() => channel.invokeMethod('close');

Future<Map<String, String>> folders() async =>
    (await channel.invokeMapMethod<String, String>('folders'))!;

/// The shortcuts an installation has, whether or not they exist.
Future<({File desktop, File startMenu})> shortcuts() async {
  final places = await folders();
  File link(String folder) => File(p.join(places[folder]!, 'MelonBanG.lnk'));
  return (desktop: link('desktop'), startMenu: link('programs'));
}

Future<bool> isRunning(String directory) async =>
    (await channel.invokeMethod<bool>('isRunning', {'directory': directory}))!;

/// Application support holds the storage.json bootstrap and, unless it was
/// moved, the data folder.
final String support = p.join(
  Platform.environment['APPDATA']!,
  'app.melonbang',
  'melonbang',
);

/// The app's storage.json bootstrap, empty before its first launch.
Future<Map<String, Object?>> storage() async {
  final bootstrap = File(p.join(support, 'storage.json'));
  if (!bootstrap.existsSync()) return <String, Object?>{};
  return jsonDecode(await bootstrap.readAsString()) as Map<String, Object?>;
}

/// Where downloaded media goes.
String mediaIn(Map<String, Object?> storage) =>
    storage['media'] as String? ?? p.join(support, 'native', 'downloads');

/// The app has stored nothing yet, so its media location can still be chosen,
/// as its first launch would otherwise ask.
bool fresh() =>
    !File(p.join(support, 'storage.json')).existsSync() &&
    !File(p.join(support, 'native', 'melonbang.sqlite')).existsSync();

/// Registers the program's rounded font from its [directory] of font files.
Future<void> loadFonts(String directory) async {
  final loader = FontLoader('Resource Han Rounded');
  for (final weight in ['Regular', 'Bold']) {
    loader.addFont(
      File(p.join(directory, 'ResourceHanRoundedCN-$weight.ttf'))
          .readAsBytes()
          .then(ByteData.sublistView),
    );
  }
  await loader.load();
}

/// A problem shown to the person installing.
class InstallError implements Exception {
  const InstallError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// MelonBanG runs from the folder an install or uninstall would change.
class AppRunningError extends InstallError {
  const AppRunningError() : super('MelonBanG 正在运行，请先关闭它再继续');
}

/// Installs the program archive the bootstrapper extracted next to this UI.
class Installer {
  Installer(this.payload, {this.requested});

  /// Started by the bootstrapper as `melonbang_setup.exe --payload <zip>`,
  /// with `--location <dir>` when it was given one.
  factory Installer.fromArguments(List<String> arguments) {
    final location = arguments.indexOf('--location');
    return Installer(
      arguments[arguments.indexOf('--payload') + 1],
      requested: location < 0 ? null : p.normalize(arguments[location + 1]),
    );
  }

  final String payload;

  /// The install location asked for on the command line.
  final String? requested;

  /// Unpacks the program's fonts beside the archive, in the bootstrapper's
  /// temporary directory, and returns their folder.
  Future<String> fonts() async {
    final directory = p.dirname(payload);
    final unpacked = await Process.run(tar, [
      '-xf',
      payload,
      '-C',
      directory,
      'data/flutter_assets/assets/fonts',
    ]);
    if (unpacked.exitCode != 0) throw StateError('${unpacked.stderr}');
    return p.join(directory, 'data', 'flutter_assets', 'assets', 'fonts');
  }

  /// The archive's entries and the bytes they take once unpacked.
  late final Future<({int entries, int bytes})> contents = () async {
    // bsdtar lists "mode links owner group size date name".
    final listing = await Process.run(tar, ['-tvf', payload]);
    if (listing.exitCode != 0) throw _unpackFailed;
    final lines = const LineSplitter().convert('${listing.stdout}');
    return (
      entries: lines.length,
      bytes: lines.fold(
        0,
        (sum, line) => sum + int.parse(line.trim().split(RegExp(r'\s+'))[4]),
      ),
    );
  }();

  /// The [requested] location, the current installation, or the per-user
  /// programs folder.
  Future<String> defaultLocation() async =>
      requested ??
      await channel.invokeMethod<String>('installedLocation') ??
      p.join((await folders())['localAppData']!, 'Programs', 'MelonBanG');

  Future<String?> pick(String current) async {
    final picked = await _pickFolder(current);
    return picked == null ? null : await target(picked);
  }

  Future<String?> pickMedia(String current, String location) async {
    final picked = await _pickFolder(current);
    return picked == null ? null : await mediaTarget(picked, location);
  }

  Future<String?> _pickFolder(String current) {
    var initial = current;
    while (!Directory(initial).existsSync() && p.dirname(initial) != initial) {
      initial = p.dirname(initial);
    }
    return channel.invokeMethod<String>('pickFolder', {'initial': initial});
  }

  /// The folder to install into for [chosen], whether picked or typed. One
  /// that already holds other files gets a MelonBanG subfolder, since
  /// uninstalling removes the install folder as a whole; when that subfolder
  /// holds other files too, the location is refused.
  Future<String> target(String chosen) async {
    // Anything less than a full path would be taken from the bootstrapper's
    // temporary directory, which goes when it closes, or from its drive.
    if (!p.isAbsolute(chosen) || p.isRootRelative(chosen)) {
      throw const InstallError(r'请填写完整的安装位置，例如 D:\MelonBanG');
    }
    final location = p.normalize(chosen);
    final media = mediaIn(await storage());
    try {
      if (await _ownable(location, media)) return location;
      final folder = p.join(location, 'MelonBanG');
      if (await _ownable(folder, media)) return folder;
    } on FileSystemException catch (_, stackTrace) {
      Error.throwWithStackTrace(
        const InstallError('无法读取这个位置，请选择其他文件夹'),
        stackTrace,
      );
    }
    throw const InstallError('MelonBanG 文件夹里已有其他文件，请选择其他位置');
  }

  /// Whether [location] may become the install folder: a new or empty one,
  /// an installation, or one holding only the [media] an uninstall kept
  /// there, but never the media folder itself or a drive's root, which an
  /// uninstall cannot remove.
  Future<bool> _ownable(String location, String media) async {
    final folder = Directory(location);
    return p.dirname(location) != location &&
        !p.equals(location, media) &&
        (!folder.existsSync() ||
            isInstalled(location) ||
            await folder.list().every((entry) => p.equals(entry.path, media)));
  }

  bool isInstalled(String location) =>
      File(p.join(location, 'melonbang.exe')).existsSync();

  /// The media folder for [chosen] next to an install at [location], by the
  /// app's own rules (`storageTarget`): a drive's root or a folder that
  /// already holds other files gets a MelonBanG Media subfolder, and the
  /// install folder its downloads one, which updates leave in place.
  Future<String> mediaTarget(String chosen, String location) async {
    var media = p.normalize(chosen);
    if (p.dirname(media) == media) {
      media = p.join(media, 'MelonBanG Media');
    }
    final downloads = p.join(location, 'downloads');
    if (!p.equals(location, media) && !p.isWithin(location, media) ||
        p.equals(downloads, media) ||
        p.isWithin(downloads, media)) {
      return media;
    }
    return downloads;
  }

  /// Whether [path] exists and holds files other than Explorer metadata.
  Future<bool> hasOtherFiles(String path) async =>
      Directory(path).existsSync() && !await _empty(path);

  /// Whether [path] holds nothing but files Explorer leaves in folders it
  /// shows, as the app's `isEmptyFolder` counts it.
  Future<bool> _empty(String path) => Directory(path).list().every(
    (entry) => const {
      '.DS_Store',
      '.localized',
      'desktop.ini',
      'Thumbs.db',
    }.contains(p.basename(entry.path)),
  );

  Future<void> install(
    String location, {
    required bool desktop,
    required bool startMenu,
    String? media,
    void Function(double progress, String file)? onProgress,
  }) async {
    final executable = p.join(location, 'melonbang.exe');
    if (await isRunning(location)) {
      throw const AppRunningError();
    }
    await _prepare(location, '无法写入这个位置，请选择其他文件夹');
    if (media != null) await _prepare(media, '无法写入下载位置，请选择其他文件夹');
    // An update the previous version had prepared would replace this one.
    final pending = Directory(p.join(location, '.pending'));
    if (pending.existsSync()) await pending.delete(recursive: true);

    final (:entries, :bytes) = await contents;
    final extracting = await Process.start(tar, [
      '-xvf',
      payload,
      '-C',
      location,
    ]);
    var done = 0;
    final output = extracting.stdout.drain<void>();
    await for (final line
        in extracting.stderr
            .transform(systemEncoding.decoder)
            .transform(const LineSplitter())) {
      // bsdtar reports each extracted entry as "x <path>".
      if (!line.startsWith('x ')) continue;
      onProgress?.call(++done / entries, line.substring(2));
    }
    await output;
    if (await extracting.exitCode != 0) throw _unpackFailed;

    // Once recorded, a later run no longer asks for the media folder.
    if (media != null) await _recordMedia(media);
    // Before the shortcuts, so that an install left without one can still be
    // uninstalled.
    await channel.invokeMethod('register', {
      'location': location,
      'version': appVersion,
      'sizeKb': bytes ~/ 1024,
    });
    final links = await shortcuts();
    for (final (wanted, link) in [
      (desktop, links.desktop),
      (startMenu, links.startMenu),
    ]) {
      if (wanted) {
        await channel.invokeMethod('createShortcut', {
          'link': link.path,
          'target': executable,
          'directory': location,
        });
      } else if (link.existsSync()) {
        await link.delete();
      }
    }
  }

  static const _unpackFailed = InstallError('解压程序文件失败，请重新运行安装程序');

  /// Creates [folder] and makes sure it can be written to, or says [refusal].
  Future<void> _prepare(String folder, String refusal) async {
    try {
      await Directory(folder).create(recursive: true);
      final probe = File(p.join(folder, '.melonbang-write-test'));
      await probe.writeAsString('');
      await probe.delete();
    } on FileSystemException catch (_, stackTrace) {
      Error.throwWithStackTrace(InstallError(refusal), stackTrace);
    }
  }

  /// Writes the app's storage.json as its first launch would
  /// (`StorageLocations.choose`), so it starts with this media folder.
  Future<void> _recordMedia(String media) async {
    final bootstrap = File(p.join(support, 'storage.json'));
    await bootstrap.parent.create(recursive: true);
    final temporary = File('${bootstrap.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({'media': p.normalize(p.absolute(media))}),
      flush: true,
    );
    await temporary.rename(bootstrap.path);
  }

  Future<void> launch(String location) => Process.start(
    p.join(location, 'melonbang.exe'),
    const [],
    workingDirectory: location,
    mode: ProcessStartMode.detached,
  );
}
