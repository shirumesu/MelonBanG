import 'dart:io';

import 'package:tray_manager/tray_manager.dart' as tray;

class AppTray {
  AppTray({required this.onOpen, required this.onCheck, required this.onQuit});
  final void Function() onOpen;
  final void Function() onCheck;
  final void Function() onQuit;
  tray.TrayIcon? _icon;
  String? _signature;

  /// Kept for their click listeners until a new menu replaces them.
  tray.Menu? _menu;
  List<tray.MenuItem> _items = const [];

  void show({
    required int subscribed,
    required int caching,
    bool checking = false,
  }) {
    // A Linux desktop may have no tray.
    final icon = _icon ??= _create();
    if (icon == null) return;
    final signature = '$subscribed:$caching:$checking';
    if (signature == _signature) return;
    final menu = tray.Menu.create();
    if (menu == null) return;
    _signature = signature;
    final items = <tray.MenuItem>[];
    void add(String label, [void Function()? onClick]) {
      final item = tray.MenuItem.createWithLabelAndType(
        label,
        tray.MenuItemType.normal,
      );
      if (item == null) return;
      if (onClick == null) {
        item.isEnabled = false;
      } else {
        item.addListener((event) {
          if (event is tray.MenuItemClickedEvent) onClick();
        });
      }
      menu.addItem(item);
      items.add(item);
    }

    add('打开 MelonBanG', onOpen);
    menu.addSeparator();
    add('订阅了 $subscribed 部番');
    if (checking) {
      add('正在检查更新…');
    } else {
      add('立即检查更新', onCheck);
    }
    if (caching > 0) add('缓存中 $caching 个');
    menu.addSeparator();
    add('退出', onQuit);
    icon.setContextMenu(menu);
    _release();
    _menu = menu;
    _items = items;
  }

  void hide() {
    final icon = _icon;
    if (icon == null) return;
    _icon = null;
    _signature = null;
    icon
      ..setVisible(false)
      ..dispose();
    _release();
  }

  void _release() {
    for (final item in _items) {
      item.dispose();
    }
    _menu?.dispose();
    _menu = null;
    _items = const [];
  }

  tray.TrayIcon? _create() {
    final icon = tray.TrayIcon.create();
    if (icon == null) return null;
    icon
      // The menu bar tints a template image to suit its appearance.
      ..isIconTemplate = Platform.isMacOS
      ..icon = tray.ImageAsset.fromAsset(switch (Platform.operatingSystem) {
        'windows' => 'assets/images/tray.ico',
        'macos' => 'assets/images/tray-template.png',
        _ => 'assets/images/mark.png',
      })
      ..setTooltip('MelonBanG\n正在后台检查订阅')
      // The Windows convention. The menu bar opens the menu either way, and
      // Linux panels open it themselves and report no clicks.
      ..setContextMenuTrigger(
        Platform.isWindows
            ? tray.ContextMenuTrigger.rightClicked
            : tray.ContextMenuTrigger.clicked,
      )
      ..addListener((event) {
        if (event is tray.TrayIconClickedEvent && Platform.isWindows) {
          onOpen();
        } else if (event is tray.TrayIconRightClickedEvent &&
            Platform.isMacOS) {
          icon.openContextMenu();
        }
      })
      ..setVisible(true);
    return icon;
  }
}
