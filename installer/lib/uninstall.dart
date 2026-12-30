import 'dart:io';

import 'package:path/path.dart' as p;

import 'install.dart';

/// Removes an installed MelonBanG. uninstall.exe in the install directory
/// starts a temporary copy of this UI as `uninstall.exe --uninstall <dir>`,
/// so the install directory can be deleted while it runs.
class Uninstaller {
  Uninstaller(this.location);

  factory Uninstaller.fromArguments(List<String> arguments) =>
      Uninstaller(arguments[arguments.indexOf('--uninstall') + 1]);

  final String location;

  /// The installed program's own fonts.
  String get fonts =>
      p.join(location, 'data', 'flutter_assets', 'assets', 'fonts');

  late final Future<Map<String, Object?>> _storage = storage();

  /// Every existing folder of the program's data, none inside another unless
  /// it is a link, such as media moved to another drive by a junction: no
  /// listing here follows links, which may lead to anything outside.
  late final Future<List<String>> data = () async {
    final storage = await _storage;
    final kept = <String>[];
    for (final folder in [
      support,
      storage['data'] as String? ?? p.join(support, 'native'),
      mediaIn(storage),
    ]) {
      if (!Directory(folder).existsSync() ||
          kept.any((other) => p.equals(other, folder)) ||
          (kept.any((other) => p.isWithin(other, folder)) &&
              !FileSystemEntity.isLinkSync(folder))) {
        continue;
      }
      kept.add(folder);
    }
    return kept;
  }();

  /// Bytes the program's data takes.
  late final Future<int> dataSize = () async {
    var total = 0;
    for (final folder in await data) {
      await for (final entry in Directory(
        folder,
      ).list(recursive: true, followLinks: false)) {
        if (entry is File) total += await entry.length();
      }
    }
    return total;
  }();

  /// Removes shortcuts, program files and, with [wipe], all data. Returns
  /// the folders and shortcuts that could not be removed; the installed apps
  /// entry is only removed with the program files.
  Future<List<String>> uninstall({
    required bool wipe,
    void Function(double progress, String task)? onProgress,
  }) async {
    final media = mediaIn(await _storage);
    // Media is kept beside the program by default; keeping data keeps it.
    final kept = !wipe && p.isWithin(location, media) ? media : null;
    final roots = await _roots(wipe: wipe);

    onProgress?.call(0, '移除快捷方式');
    final strays = await _removeShortcuts();
    final left = await _deleteFiles(
      roots,
      kept: kept,
      media: media,
      onProgress: onProgress,
    );
    await _removeRoots(roots, kept: kept, left: left);
    if (wipe && !await _removeCompanyFolder()) {
      strays.add(p.dirname(support));
    }
    if (!left.contains(location)) {
      onProgress?.call(1, '清理安装记录');
      await channel.invokeMethod('unregister');
    }
    return [
      for (final root in roots)
        if (left.contains(root)) root,
      ...strays,
    ];
  }

  /// The shortcuts that could not be removed.
  Future<List<String>> _removeShortcuts() async {
    final (:desktop, :startMenu) = await shortcuts();
    final left = <String>[];
    for (final link in [desktop, startMenu]) {
      try {
        if (link.existsSync()) await link.delete();
      } on FileSystemException {
        left.add(link.path);
      }
    }
    return left;
  }

  /// The install folder and, with [wipe], each data folder outside it or
  /// linked from it.
  Future<List<String>> _roots({required bool wipe}) async => [
    location,
    if (wipe)
      for (final folder in await data)
        if (!p.isWithin(location, folder) ||
            FileSystemEntity.isLinkSync(folder))
          folder,
  ];

  /// Deletes every file under [roots] except those in [kept], and returns
  /// the roots where a file could not be deleted or a folder not be read.
  Future<Set<String>> _deleteFiles(
    List<String> roots, {
    required String? kept,
    required String media,
    required void Function(double progress, String task)? onProgress,
  }) async {
    final files = <(String, File)>[];
    final left = <String>{};
    for (final root in roots) {
      try {
        // Links are removed with the folder holding them, never followed.
        await for (final entry in Directory(
          root,
        ).list(recursive: true, followLinks: false)) {
          if (entry is File &&
              (kept == null || !p.isWithin(kept, entry.path))) {
            files.add((root, entry));
          }
        }
      } on FileSystemException {
        left.add(root);
      }
    }
    for (final (index, (root, file)) in files.indexed) {
      onProgress?.call(
        (index + 1) / (files.length + 1),
        p.isWithin(media, file.path)
            ? '删除已下载的番剧'
            : root == location
            ? '删除程序文件'
            : '删除追番记录和设置',
      );
      try {
        await file.delete();
      } on FileSystemException {
        // Held open by another program, such as an antivirus scan.
        left.add(root);
      }
    }
    return left;
  }

  /// Removes each root not in [left], adding to [left] the ones that could
  /// not be removed; the install folder keeps [kept].
  Future<void> _removeRoots(
    List<String> roots, {
    required String? kept,
    required Set<String> left,
  }) async {
    // A linked root inside another goes first, before removing that one
    // takes the link with it.
    for (final root in roots.reversed) {
      if (left.contains(root)) continue;
      try {
        if (root == location && kept != null) {
          await _removeAllBut(root, kept);
        } else {
          await Directory(root).delete(recursive: true);
        }
      } on FileSystemException {
        // A file created meanwhile, or a folder held open by Explorer.
        left.add(root);
      }
    }
  }

  Future<void> _removeAllBut(String root, String kept) async {
    await for (final entry in Directory(root).list()) {
      if (!p.equals(entry.path, kept) && !p.isWithin(entry.path, kept)) {
        await entry.delete(recursive: true);
      }
    }
  }

  /// Application support sits in a folder named after the company.
  /// False when the folder is empty but could not be removed.
  Future<bool> _removeCompanyFolder() async {
    final company = Directory(p.dirname(support));
    try {
      if (company.existsSync() && await company.list().isEmpty) {
        await company.delete();
      }
      return true;
    } on FileSystemException {
      return false;
    }
  }
}
