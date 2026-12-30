import 'dart:io';

import 'package:path/path.dart' as p;

import 'install.dart';
import 'uninstall.dart';

/// The exit code when MelonBanG is open; `kAppRunning` in the runner's
/// main.cpp and the winget manifest name the same one.
const appRunning = 10;

/// Installs or uninstalls as [arguments] say, without a window, for package
/// managers. A failure leaves its reason in `%TEMP%\MelonBanG-setup.log`,
/// besides the exit code: nobody sees the one of an uninstall, whose caller
/// started the program that handed over to this copy.
Future<void> runSilently(List<String> arguments) async {
  var code = 0;
  try {
    if (arguments.contains('--uninstall')) {
      await _uninstall(Uninstaller.fromArguments(arguments));
    } else {
      await _install(Installer.fromArguments(arguments));
    }
  } on Object catch (error, stackTrace) {
    code = error is AppRunningError ? appRunning : 1;
    await File(p.join(Directory.systemTemp.path, 'MelonBanG-setup.log'))
        .writeAsString('${DateTime.now()}\n$error\n$stackTrace');
  } finally {
    await channel.invokeMethod('finish', {'code': code});
  }
}

/// Installs where the window would suggest. The media folder stays unset, so
/// the app asks for it on its first launch.
Future<void> _install(Installer installer) async {
  final location = await installer.target(await installer.defaultLocation());
  final updating = installer.isInstalled(location);
  final (:desktop, :startMenu) = await shortcuts();
  await installer.install(
    location,
    // An update does not bring back a shortcut that was deleted.
    desktop: !updating || desktop.existsSync(),
    startMenu: !updating || startMenu.existsSync(),
  );
}

/// Removes the program and keeps all data.
Future<void> _uninstall(Uninstaller uninstaller) async {
  if (await isRunning(uninstaller.location)) throw const AppRunningError();
  final left = await uninstaller.uninstall(wipe: false);
  if (left.isNotEmpty) throw InstallError('没能删除：${left.join('、')}');
}
