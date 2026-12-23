import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/launch_at_login.dart';
import '../../core/window_placement.dart';
import '../../features/subscriptions/subscription_preferences.dart';
import '../core/selection_controls.dart';
import 'setting_rows.dart';

/// 通用: what happens at sign-in, how the window opens and what closing it
/// does, first on the page so starting with the system is found without
/// searching.
SettingsSection generalSection({
  required LaunchAtLogin launchAtLogin,
  required Future<void> Function(bool value) onLaunchAtLogin,
  required WindowPlacement placement,
  required SubscriptionPreferences subscriptions,
}) => SettingsSection(
  id: 'general',
  title: '通用',
  icon: Icons.tune_rounded,
  groups: [
    SettingsGroup([
      if (LaunchAtLogin.supported)
        SettingsItem(
          '开机自启 开机启动 自动启动 登录 后台 托盘 订阅',
          watch(
            launchAtLogin,
            (context) => SettingSwitch(
              title: '开机自启',
              subtitle: '有订阅时在后台启动，只显示托盘图标',
              help:
                  '在后台时照常检查并缓存订阅的新一话，从托盘打开窗口\n'
                  '没有订阅时开机直接打开窗口\n'
                  '也可以在任务管理器的「启动应用」里关闭',
              value: launchAtLogin.enabled,
              onChanged: (value) => unawaited(onLaunchAtLogin(value)),
            ),
          ),
        ),
      SettingsItem(
        '记住窗口大小和位置 窗口 尺寸 最大化 启动 打开',
        watch(
          placement,
          (context) => SettingSwitch(
            title: '记住窗口大小和位置',
            value: placement.remember,
            onChanged: (value) => unawaited(placement.setRemember(value)),
          ),
        ),
      ),
      _closeActionItem(subscriptions),
    ], title: '启动与关闭'),
  ],
);

SettingsItem _closeActionItem(SubscriptionPreferences prefs) => SettingsItem(
  '关闭窗口时 后台运行 留在后台 退出 托盘 菜单栏 订阅 自动缓存',
  watch(
    prefs,
    (context) => SettingRow(
      title: '关闭窗口时',
      subtitle: prefs.closeAction == null
          ? '有订阅时，第一次关闭窗口会问一次'
          : '留在后台时继续检查并缓存订阅的新一话',
      help:
          '从托盘（Mac 的菜单栏或程序坞）回到窗口或退出\n'
          '没有订阅时关闭窗口就退出',
      trailing: SizedBox(
        width: 200,
        child: MelonSegmentedControl<CloseAction>(
          options: {
            for (final action in CloseAction.values) action: action.label,
          },
          value: prefs.closeAction,
          onChanged: (action) => unawaited(prefs.setCloseAction(action)),
        ),
      ),
    ),
  ),
);
