import 'dart:convert';

import 'package:flutter/painting.dart';
import 'package:path/path.dart' as p;

import '../core/app_log.dart';
import '../core/files.dart';
import '../domain/transfer.dart';
import '../features/cleanup/cleanup.dart';
import '../features/danmaku/danmaku_repository.dart';
import '../features/playback/play_selection.dart';
import '../features/playback/playback.dart';
import '../features/playback/playback_library.dart';
import '../features/sync/library_sync.dart';
import '../features/sync/settings_sync.dart';
import 'app_services.dart';
import 'settings_catalog.dart';

/// Everything the user can clean: the caches, then their own data. The
/// logins come after what is removed from the account's other devices too,
/// and the settings last, as the app then starts again.
Cleanup cleanupOf(AppServices service) => Cleanup([
  ..._caches(service),
  _videos(service),
  ..._records(service),
  _searches(service),
  _log(),
  _logins(service),
  _settings(service),
], compact: service.store.compact);

/// Ends a risk that reaches the account's other devices.
String _synced(AppServices service) =>
    service.sync.enabled && service.account.profile != null
    ? '，同步的其他设备也一样'
    : '';

CleanupUsage _counted(({int count, int bytes}) usage, String unit) => (
  bytes: usage.bytes,
  note: usage.count == 0 ? null : '${usage.count} $unit',
);

List<CleanupItem> _caches(AppServices service) {
  final shaders = p.join(service.dataDirectory!, 'shaders');
  return [
    CleanupItem(
      label: '图片',
      usage: (before) async =>
          (bytes: await service.cache.imageUsage(before: before), note: null),
      clean: (before) async {
        await service.cache.clearImages(before: before);
        PaintingBinding.instance.imageCache
          ..clear()
          ..clearLiveImages();
      },
    ),
    CleanupItem(
      label: '番剧资料',
      usage: (before) async => (
        bytes: (await service.store.usage(const [
          'catalog',
        ], before: before)).bytes,
        note: null,
      ),
      clean: (before) => service.store.clear(const ['catalog'], before: before),
    ),
    CleanupItem(
      label: '超分辨率着色器',
      dated: false,
      usage: (_) async => (bytes: await folderSize(shaders), note: null),
      clean: (_) => deleteFolder(shaders),
    ),
  ];
}

CleanupItem _videos(AppServices service) {
  List<DownloadTask> tasks(DateTime? before) => [
    for (final task in service.downloads.snapshot().tasks)
      if (task.complete && (before == null || task.createdAt.isBefore(before)))
        task,
  ];
  return CleanupItem(
    label: '已缓存的视频',
    risk: () => '视频文件会从磁盘删除，想看要重新下载',
    usage: (before) async {
      final due = tasks(before);
      return (
        bytes: due.fold(0, (sum, task) => sum + task.totalBytes),
        note: due.isEmpty ? null : '${due.length} 个',
      );
    },
    clean: (before) async {
      for (final task in tasks(before)) {
        await service.downloads.remove(task.id);
      }
    },
  );
}

/// What the user watched, picked and follows.
List<CleanupItem> _records(AppServices service) => [
  CleanupItem(
    label: '观看进度',
    risk: () => '「继续观看」和每一话看到的位置会清空，标记过的看过不受影响${_synced(service)}',
    usage: (before) async {
      final (:count, :bytes) = await service.store.usage(const [
        PlaybackLibrary.progressScope,
      ], before: before);
      // A file that is no known episode keeps its place without a time.
      final places = before == null
          ? service.settings.savedWhere(_isFilePlace)
          : const <String>[];
      return _counted((
        count: count + places.length,
        bytes: bytes + _savedBytes(service, places),
      ), '条');
    },
    clean: (before) async {
      await service.library.clearProgress(before: before);
      if (before == null) {
        await service.settings.removeWhere(_isFilePlace);
      }
      await service.resume.refresh(service.subjects.id);
    },
  ),
  CleanupItem(
    label: '记住的资源和弹幕',
    risk: () => '下次播放时重新挑选资源、重新匹配弹幕${_synced(service)}',
    usage: (before) async => _counted(
      await service.store.usage(const [
        PlaySelectionRepository.rememberedScope,
        ...DanmakuRepository.pickScopes,
      ], before: before),
      '条',
    ),
    clean: (before) async {
      await service.selection.forgetAll(before: before);
      await service.danmaku.repository.forgetPicks(before: before);
    },
  ),
  CleanupItem(
    label: '订阅',
    dated: false,
    risk: () =>
        '全部取消订阅，不再自动缓存新一话，已缓存的视频会留下'
        '${service.librarySync.subscriptionSync == SubscriptionSync.off ? '' : _synced(service)}',
    usage: (_) async => _counted(await service.subscriptions.usage(), '部'),
    clean: (_) => service.subscriptions.unsubscribeAll(),
  ),
  CleanupItem(
    label: '追番记录',
    dated: false,
    risk: () => service.account.profile == null
        ? '收藏、评分和看过的记录会全部清空，找不回来'
        : '本机的收藏和看过的记录会清空，再从 Bangumi 重新读取；还没上传的修改和未登录时的记录会丢失',
    usage: (_) async => _counted(await service.tracking.usage(), '条'),
    clean: (_) async {
      await service.tracking.clear();
      await service.personal.refresh();
      await service.personal.pull(force: true);
    },
  ),
];

CleanupItem _searches(AppServices service) => CleanupItem(
  label: '搜索记录',
  dated: false,
  risk: () => '搜索框里最近搜过的词会清空',
  usage: (_) async {
    final searches = service.settings.get(recentSearchesSetting);
    return searches.isEmpty
        ? (bytes: 0, note: null)
        : (
            bytes: utf8.encode(jsonEncode(searches)).length,
            note: '${searches.length} 条',
          );
  },
  clean: (_) => service.settings.remove(recentSearchesSetting),
);

CleanupItem _log() => CleanupItem(
  label: '软件日志',
  risk: () => '以前出过的问题不再有记录，反馈时可能找不到原因',
  usage: (before) async => (bytes: appLog.usage(before: before), note: null),
  clean: (before) async => appLog.clear(before: before),
);

CleanupItem _logins(AppServices service) {
  Map<String, Future<void> Function()> logins() => {
    if (service.account.profile != null || service.account.needsAuthorization)
      'Bangumi': service.account.signOut,
    if (service.pikpakTransfer.accountName != null ||
        service.pikpakTransfer.needsAuthorization)
      'PikPak': service.pikpakTransfer.signOut,
    if (service.bilibili.signedIn) 'B 站': service.bilibili.signOut,
  };
  return CleanupItem(
    label: '登录信息',
    dated: false,
    risk: () => '会退出 ${logins().keys.join('、')}，需要重新登录',
    usage: (_) async =>
        (bytes: 0, note: logins().isEmpty ? null : logins().keys.join('、')),
    clean: (_) async {
      for (final signOut in logins().values.toList()) {
        await signOut();
      }
      await service.personal.refresh();
    },
  );
}

CleanupItem _settings(AppServices service) => CleanupItem(
  label: '设置',
  dated: false,
  restarts: true,
  risk: () => '除了同步开关，所有设置恢复默认${_synced(service)}；完成后会重新启动应用',
  usage: (_) async => (
    bytes: _savedBytes(service, service.settings.savedWhere(_isPreference)),
    note: null,
  ),
  clean: (_) => service.settings.removeWhere(_isPreference),
);

/// What the settings saved under [keys] take.
int _savedBytes(AppServices service, List<String> keys) => keys.isEmpty
    ? 0
    : utf8
          .encode(
            jsonEncode({
              for (final key in keys) key: service.settings.storage.get(key),
            }),
          )
          .length;

bool _isFilePlace(String key) => Playback.progressFamily.idOf(key) != null;

/// What the other items do not hold. What sync remembers stays: without it
/// the next sync would bring the settings back from the account.
bool _isPreference(String key) =>
    !_isFilePlace(key) &&
    !{
      recentSearchesSetting.key,
      SettingsSync.enabledSetting.key,
      SettingsSync.baseSetting.key,
      LibrarySync.joinedSetting.key,
      LibrarySync.subscriptionsSetting.key,
    }.contains(key);
