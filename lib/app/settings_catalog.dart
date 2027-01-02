import '../core/proxy.dart';
import '../core/settings.dart';
import '../core/settings_file.dart';
import '../core/window_placement.dart';
import '../features/acquisition/source_registry.dart';
import '../features/appearance/appearance.dart';
import '../features/danmaku/danmaku_preferences.dart';
import '../features/discovery/continue_range.dart';
import '../features/discovery/schedule_filter.dart';
import '../features/playback/playback.dart';
import '../features/playback/playback_preferences.dart';
import '../features/subscriptions/subscription_preferences.dart';
import '../features/sync/library_sync.dart';
import '../features/sync/settings_sync.dart';
import '../features/update/app_update.dart';
import '../integrations/transfer/libtorrent.dart';
import '../skins/skins.dart';

/// Every setting the app saves; [Settings] refuses a key missing here. Kept
/// elsewhere: credentials (the keychain), where files live (`storage.json`)
/// and per-show data (the database).
final List<Setting<Object?>> _settings = [
  ...Appearance.all,
  ContinuePreference.setting,
  SchedulePreference.setting,
  for (final skin in skins)
    for (final option in skin.options) option.setting,
  ...PlaybackPreferences.all,
  Playback.rateSetting,
  Playback.volumeSetting,
  Playback.mutedSetting,
  DanmakuPreferences.displaySetting,
  DanmakuPreferences.filtersSetting,
  ...SubscriptionPreferences.all,
  LibtorrentTransfer.settingsSetting,
  SourceRegistry.rulesSetting,
  SourceRegistry.rulesEtagSetting,
  WindowPlacement.rememberSetting,
  WindowPlacement.placeSetting,
  NetworkProxy.modeSetting,
  NetworkProxy.addressSetting,
  NetworkRoutes.setting,
  AppUpdate.autoCheckSetting,
  AppUpdate.autoDownloadSetting,
  AppUpdate.betaSetting,
  sidebarVisibleSetting,
  recentSearchesSetting,
  trackingPosterZoomSetting,
  SettingsSync.enabledSetting,
  SettingsSync.baseSetting,
  LibrarySync.joinedSetting,
  LibrarySync.subscriptionsSetting,
];

final List<SettingFamily<Object?>> _families = [
  SourceRegistry.enabledFamily,
  Playback.progressFamily,
];

/// Stays on this device: another screen has other room beside the pages.
const sidebarVisibleSetting = BoolSetting(
  'sidebar-visible',
  true,
  sync: SettingSync.local,
);

/// Newest first.
const recentSearchesSetting = StringListSetting(
  'recentSearches',
  [],
  sync: SettingSync.local,
);

/// How many more posters a row holds than standard. Stays on this device, as
/// the same level is another size on another screen.
const trackingPosterZoomSetting = IntSetting(
  'tracking-poster-zoom',
  0,
  sync: SettingSync.local,
);

Settings openSettings(SettingsFile file) =>
    Settings(file, settings: _settings, families: _families);
