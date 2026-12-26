import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../core/settings.dart';
import '../../domain/transfer.dart';
import '../../features/appearance/appearance.dart';
import '../../features/danmaku/danmaku_preferences.dart';
import '../../features/discovery/continue_range.dart';
import '../../features/playback/playback_preferences.dart';
import '../../features/subscriptions/subscription_preferences.dart';
import '../core/motion.dart';
import '../core/selection_controls.dart';
import '../core/skin.dart';
import '../core/theme.dart';
import '../player/danmaku_filter_editor.dart';
import 'preferred_groups.dart';
import 'setting_rows.dart';

Widget _menu<T>(Map<T, String> options, T value, ValueChanged<T> onSelected) =>
    MelonChoiceMenu<T>(options: options, value: value, onSelected: onSelected);

Widget _segmented<T>(
  double width,
  Map<T, String> options,
  T? value,
  ValueChanged<T> onChanged,
) => SizedBox(
  width: width,
  child: MelonSegmentedControl<T>(
    options: options,
    value: value,
    onChanged: onChanged,
  ),
);

SettingsSection appearanceSection(
  Appearance appearance,
  ContinuePreference range,
  List<SkinLook> skins,
) => SettingsSection.watching(
  id: 'appearance',
  title: '外观',
  icon: Icons.palette_outlined,
  // The options of a skin show while it is worn.
  listenable: appearance,
  groups: () => [
    _themeGroup(appearance, skins),
    for (final skin in skins)
      if (skin.id == appearance.accent) _skinGroup(skin, appearance.settings),
    _displayGroup(appearance, range),
  ],
);

SettingsGroup _skinGroup(SkinLook skin, Settings settings) => SettingsGroup([
  for (final option in skin.options)
    SettingsItem(
      '${option.title} ${skin.name} ${option.keywords}',
      watch(settings, (context) {
        final ready = option.needs.every(settings.get);
        return SettingSwitch(
          title: option.title,
          subtitle: option.detail,
          help: option.help,
          value: ready && settings.get(option.setting),
          onChanged: ready
              ? (value) => unawaited(settings.set(option.setting, value))
              : null,
        );
      }),
    ),
], title: skin.name);

SettingsGroup _themeGroup(Appearance appearance, List<SkinLook> skins) =>
    SettingsGroup([
      SettingsItem(
        '主题模式 深色 浅色 跟随系统 暗色 夜间',
        watch(
          appearance,
          (context) => SettingRow(
            title: '主题模式',
            trailing: _segmented<ThemeChoice>(
              252,
              {for (final choice in ThemeChoice.values) choice: choice.label},
              appearance.mode,
              (mode) => unawaited(appearance.setMode(mode)),
            ),
          ),
        ),
      ),
      SettingsItem(
        ['主题色 颜色 强调色 系统强调色 配色', for (final skin in skins) skin.name].join(' '),
        watch(
          appearance,
          (context) => SettingRow(
            title: '主题色',
            subtitle:
                appearance.accent == 'system' && appearance.systemAccent == null
                ? '系统没有提供强调色，暂用薄荷'
                : null,
            trailing: _AccentPicker(appearance: appearance, skins: skins),
          ),
        ),
      ),
      SettingsItem(
        '封面取色 动态 动态配色 番剧封面',
        watch(
          appearance,
          (context) => SettingSwitch(
            title: '封面取色',
            subtitle: '番剧详情和播放器使用这部番封面的颜色',
            value: appearance.coverColor,
            onChanged: (value) => unawaited(appearance.setCoverColor(value)),
          ),
        ),
      ),
    ], title: '主题');

SettingsGroup _displayGroup(Appearance appearance, ContinuePreference range) =>
    SettingsGroup([
      SettingsItem(
        '继续观看 首页 显示范围 当季 近两季 全部 在看',
        watch(
          range,
          (context) => SettingRow(
            title: '首页继续观看',
            subtitle: '按播出时间筛选首页的在追番剧',
            trailing: _segmented<ContinueRange>(
              252,
              {for (final value in ContinueRange.values) value: value.label},
              range.value,
              (value) => unawaited(range.set(value)),
            ),
          ),
        ),
      ),
      SettingsItem(
        '容量单位 大小 速度 字节 KiB MiB KB MB',
        watch(
          appearance,
          (context) => SettingRow(
            title: '容量单位',
            subtitle: '文件大小和下载速度的单位',
            help: 'KiB 按 1024 进位，KB 按 1000 进位',
            trailing: _segmented<ByteUnits>(
              200,
              {for (final units in ByteUnits.values) units: units.label},
              appearance.byteUnits,
              (units) => unawaited(appearance.setByteUnits(units)),
            ),
          ),
        ),
      ),
      SettingsItem(
        '减弱动效 动画 动态效果 过渡 弹跳 缩放 晕眩',
        watch(appearance, (context) {
          final system = appearance.systemReducesMotion(
            WidgetsBinding
                .instance
                .platformDispatcher
                .accessibilityFeatures
                .disableAnimations,
          );
          return SettingSwitch(
            title: '减弱动效',
            subtitle: system ? '系统已关闭动画效果，应用随之减弱' : '页面、菜单和弹窗只淡入淡出，不再滑动、弹跳和缩放',
            value: system || appearance.reduceMotion,
            onChanged: system
                ? null
                : (value) => unawaited(appearance.setReduceMotion(value)),
          );
        }),
      ),
    ], title: '显示');

class _AccentPicker extends StatelessWidget {
  const _AccentPicker({required this.appearance, required this.skins});
  final Appearance appearance;
  final List<SkinLook> skins;

  @override
  Widget build(BuildContext context) {
    Widget mark(IconData icon, {required bool shown}) => AnimatedScale(
      scale: shown ? 1 : 0,
      duration: motionDuration(context, 220),
      curve: shown ? MotionCurves.gentleBounce : MotionCurves.exitForward,
      child: Icon(icon, size: IconSize.small, color: Colors.white),
    );

    Widget swatch(String id, String name, Color? color, {IconData? icon}) {
      final selected = appearance.accent == id;
      final scheme = Theme.of(context).colorScheme;
      return Tooltip(
        message: name,
        child: Semantics(
          button: true,
          selected: selected,
          inMutuallyExclusiveGroup: true,
          child: InkResponse(
            onTap: () => appearance.setAccent(id),
            radius: 20,
            child: AnimatedContainer(
              duration: motionDuration(context, 200),
              curve: MotionCurves.standard,
              width: 30,
              height: 30,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? scheme.onSurface : Colors.transparent,
                  width: 2,
                ),
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: color,
                  // The system's colour, unknown here: a wheel of the
                  // brand's colours and the presets'.
                  gradient: color == null
                      ? SweepGradient(
                          colors: [
                            coral,
                            gold,
                            mint,
                            for (final preset in accentPresets.skip(1).take(2))
                              preset.color,
                            coral,
                          ],
                        )
                      : null,
                ),
                // A skin has its mark there until it is chosen.
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (icon != null) mark(icon, shown: !selected),
                    mark(Icons.check, shown: selected),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Wrap(
      spacing: Gap.xs,
      runSpacing: Gap.xs,
      children: [
        for (final preset in accentPresets)
          swatch(preset.id, preset.name, preset.color),
        swatch('system', '跟随系统强调色', appearance.systemAccent),
        for (final skin in skins)
          swatch(skin.id, skin.name, skin.light.accent, icon: skin.icon),
      ],
    );
  }
}

SettingsSection playbackSection(PlaybackPreferences prefs) {
  final rows = _PlaybackRows(prefs);
  return SettingsSection(
    id: 'playback',
    title: '播放',
    icon: Icons.play_circle_outline,
    groups: [
      SettingsGroup([
        rows.toggle(
          '连续播放 下一集 特别篇 sp ova 番外',
          '自动连播',
          () => prefs.autoplay,
          prefs.setAutoplay,
          subtitle: '片尾最后 10 秒开始倒数，播完接着放下一话；SP、OVA、番外按放送顺序一起连播',
        ),
        rows.toggle(
          '总集篇 特番 访谈 跳过 特别篇 下一集',
          '跳过总集篇和特番',
          () => prefs.skipExtras,
          prefs.setSkipExtras,
          subtitle: '连播和缓存下一话时跳过总集篇、特番和访谈',
          help: '正片只在标题写明总集篇时跳过',
        ),
        rows.toggle(
          '看过 进度 标记',
          '自动标记为看过',
          () => prefs.autoMarkWatched,
          prefs.setAutoMarkWatched,
          subtitle: '播到 80% 时将本话标为已看，直接拖到后面的不算',
          help: '从开始播放的位置到 80% 之间，至少有一半是播过来的，倍速播放也算',
        ),
        rows.toggle(
          'op 片头 跳过',
          '自动跳过 OP',
          () => prefs.skipOpening,
          prefs.setSkipOpening,
          subtitle: '视频标有 OP 章节时自动跳过，跳过前提示',
        ),
        rows.toggle(
          'ed 片尾 跳过',
          '自动跳过 ED',
          () => prefs.skipEnding,
          prefs.setSkipEnding,
          subtitle: '视频标有 ED 章节时自动跳过，跳过前提示',
        ),
      ], title: '播放'),
      SettingsGroup([
        rows.choice(
          '硬解 硬件加速 解码器 hwdec gpu',
          '硬件解码',
          const {'auto': '自动', 'auto-copy': '兼容模式', 'no': '关闭'},
          () => prefs.hardwareDecoding,
          prefs.setHardwareDecoding,
          help:
              '自动：显卡解码，最省电\n'
              '兼容模式：可避开个别驱动的花屏、黑屏\n'
              '关闭：只用 CPU 解码',
        ),
      ], title: '画面'),
      SettingsGroup([
        rows.choice(
          '字幕 语言 简体 繁体',
          '字幕语言',
          const {'chs': '简体中文', 'cht': '繁体中文', 'ja': '日语', 'auto': '自动'},
          () => prefs.subtitleLanguage,
          prefs.setSubtitleLanguage,
        ),
        rows.choice(
          '音轨 语言 配音',
          '音轨语言',
          const {'ja': '日语', 'zh': '中文', 'auto': '自动'},
          () => prefs.audioLanguage,
          prefs.setAudioLanguage,
        ),
      ], title: '字幕与音轨'),
    ],
  );
}

class _PlaybackRows {
  const _PlaybackRows(this.prefs);
  final PlaybackPreferences prefs;

  SettingsItem toggle(
    String keywords,
    String title,
    bool Function() value,
    Future<void> Function(bool) change, {
    String? subtitle,
    String? help,
  }) => SettingsItem(
    '$title $keywords ${subtitle ?? ''}',
    watch(
      prefs,
      (context) => SettingSwitch(
        title: title,
        subtitle: subtitle,
        help: help,
        value: value(),
        onChanged: (v) => unawaited(change(v)),
      ),
    ),
  );

  SettingsItem choice(
    String keywords,
    String title,
    Map<String, String> options,
    String Function() value,
    Future<void> Function(String) change, {
    String? help,
  }) => SettingsItem(
    '$title $keywords ${options.values.join(' ')}',
    watch(
      prefs,
      (context) => SettingRow(
        title: title,
        help: help,
        trailing: _menu(options, value(), (v) => unawaited(change(v))),
      ),
    ),
  );
}

SettingsSection sourcesSection(
  PlaybackPreferences prefs, {
  required Iterable<String> Function() cachedGroups,
}) {
  return SettingsSection(
    id: 'sources',
    title: '资源选择',
    icon: Icons.travel_explore,
    groups: [
      SettingsGroup([
        for (final (airing, title) in [(true, '放送中的番'), (false, '已完结的番')])
          SettingsItem(
            '$title 来源 优先级 在线 bt 优先',
            watch(
              prefs,
              (context) => SettingRow(
                title: title,
                trailing: _segmented<String>(
                  200,
                  const {'bt': 'BT 优先', 'online': '在线优先'},
                  airing ? prefs.airingPriority : prefs.completedPriority,
                  (value) => unawaited(
                    airing
                        ? prefs.setAiringPriority(value)
                        : prefs.setCompletedPriority(value),
                  ),
                ),
              ),
            ),
          ),
        SettingsItem(
          '记住 记忆 上次 来源 线路 字幕组 偏好',
          watch(
            prefs,
            (context) => SettingSwitch(
              title: '记住每部番的来源',
              subtitle: '再看这部番时优先使用上次的线路或字幕组',
              value: prefs.rememberSource,
              onChanged: (value) => unawaited(prefs.setRememberSource(value)),
            ),
          ),
        ),
      ], title: '来源优先级'),
      SettingsGroup([
        SettingsItem(
          '字幕组 偏好 优先 喜欢 bt 发布组 订阅',
          PreferredGroupsSetting(prefs: prefs, cachedGroups: cachedGroups),
        ),
        SettingsItem(
          '只显示 偏好 字幕组 隐藏 其他 默认 勾选',
          watch(
            prefs,
            (context) => SettingSwitch(
              title: '查找资源时只显示偏好字幕组',
              subtitle: '打开查找资源时先勾选偏好字幕组，可以在字幕组菜单里取消',
              value: prefs.onlyPreferredGroups,
              onChanged: (value) =>
                  unawaited(prefs.setOnlyPreferredGroups(value)),
            ),
          ),
        ),
      ], title: '字幕组'),
    ],
  );
}

SettingsSection subscriptionSection(
  SubscriptionPreferences prefs,
  PlaybackPreferences playback,
) => SettingsSection(
  id: 'subscriptions',
  title: '订阅与缓存',
  icon: Icons.notifications_none_rounded,
  groups: [
    SettingsGroup([
      _cacheMethodItem(prefs),
      _revisionsItem(prefs),
      _autoUnsubscribeItem(prefs),
    ], title: '订阅'),
    SettingsGroup([
      SettingsItem(
        '提醒 通知 在看 更新 播出 新一话',
        watch(
          prefs,
          (context) => SettingSwitch(
            title: '在看的番剧更新时提醒',
            subtitle: '订阅的番剧在缓存好后提醒',
            value: prefs.airingReminder,
            onChanged: (value) => unawaited(prefs.setAiringReminder(value)),
          ),
        ),
      ),
    ], title: '提醒'),
    SettingsGroup([
      SettingsItem(
        '自动 缓存 下一集 下一话 预下载 播放时',
        watch(
          playback,
          (context) => SettingSwitch(
            title: '播放时缓存下一话',
            subtitle: '一话看了两分钟后，用同一字幕组或线路缓存已播出的下一话',
            value: playback.cacheNext,
            onChanged: (value) => unawaited(playback.setCacheNext(value)),
          ),
        ),
      ),
    ], title: '看番时'),
  ],
);

SettingsItem _cacheMethodItem(SubscriptionPreferences prefs) => SettingsItem(
  '缓存到 订阅 BT PikPak 自动缓存',
  watch(
    prefs,
    (context) => SettingRow(
      title: '缓存到',
      subtitle: '订阅的番剧新一话播出后缓存到哪里',
      trailing: _segmented<CacheMethod>(
        180,
        {
          for (final method in const [CacheMethod.bt, CacheMethod.pikpak])
            method: method.label,
        },
        prefs.method,
        (method) => unawaited(prefs.setMethod(method)),
      ),
    ),
  ),
);

SettingsItem _revisionsItem(SubscriptionPreferences prefs) => SettingsItem(
  '修正版 v2 订阅 替换',
  watch(
    prefs,
    (context) => SettingRow(
      title: '修正版',
      subtitle: '已缓存的集又出了 v2 时',
      trailing: _segmented<RevisionPolicy>(
        200,
        {for (final policy in RevisionPolicy.values) policy: policy.label},
        prefs.revisions,
        (policy) => unawaited(prefs.setRevisions(policy)),
      ),
    ),
  ),
);

SettingsItem _autoUnsubscribeItem(SubscriptionPreferences prefs) =>
    SettingsItem(
      '自动取消订阅 订阅自动删除 完结 没看',
      watch(
        prefs,
        (context) => SettingRow(
          title: '自动取消订阅',
          subtitle: '取消订阅不会删除已缓存的文件',
          trailing: _segmented<AutoUnsubscribe>(
            300,
            {for (final value in AutoUnsubscribe.values) value: value.label},
            prefs.autoUnsubscribe,
            (value) => unawaited(prefs.setAutoUnsubscribe(value)),
          ),
        ),
      ),
    );

SettingsSection danmakuSection(DanmakuPreferences prefs) {
  final rows = _DanmakuRows(prefs);
  return SettingsSection(
    id: 'danmaku',
    title: '弹幕',
    icon: Icons.subtitles_outlined,
    groups: [
      SettingsGroup([
        rows.enabled,
        rows.slider(
          '字号',
          () => prefs.size,
          14,
          36,
          () => '${prefs.size.round()}',
          (value) => prefs.size = value,
        ),
        rows.slider(
          '不透明度',
          () => prefs.opacity,
          .1,
          1,
          () => '${(prefs.opacity * 100).round()}%',
          (value) => prefs.opacity = value,
        ),
        rows.slider(
          '显示区域',
          () => prefs.area,
          .2,
          1,
          () => '${(prefs.area * 100).round()}%',
          (value) => prefs.area = value,
        ),
        rows.speed,
        rows.density,
        rows.limit,
        rows.merge,
        rows.styles,
      ], title: '显示'),
      SettingsGroup([
        SettingsItem(
          '弹幕 屏蔽 关键词 正则 过滤',
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: panelInset,
              vertical: Gap.md,
            ),
            child: DanmakuFilterEditor(preferences: prefs, heading: false),
          ),
        ),
      ], title: '屏蔽'),
    ],
  );
}

class _DanmakuRows {
  const _DanmakuRows(this.prefs);
  final DanmakuPreferences prefs;

  SettingsItem slider(
    String title,
    double Function() value,
    double min,
    double max,
    String Function() label,
    void Function(double) change,
  ) => SettingsItem(
    '弹幕 $title',
    watch(
      prefs,
      (context) => SettingSlider(
        title: title,
        value: value(),
        min: min,
        max: max,
        label: label(),
        onChanged: (value) => prefs.preview(() => change(value)),
        onChangeEnd: (_) => prefs.flush(),
      ),
    ),
  );

  Widget chip(String label, bool value, void Function(bool) change) =>
      MelonChip(
        tinted: true,
        label: label,
        selected: value,
        onPressed: () => prefs.update(() => change(!value)),
      );

  SettingsItem get enabled => SettingsItem(
    '显示弹幕 开关',
    watch(
      prefs,
      (context) => SettingSwitch(
        title: '显示弹幕',
        value: prefs.enabled,
        onChanged: (value) => prefs.update(() => prefs.enabled = value),
      ),
    ),
  );

  SettingsItem get speed => SettingsItem(
    '弹幕 速度 极慢 较慢 适中 较快 极快',
    watch(
      prefs,
      (context) => SettingRow(
        title: '速度',
        trailing: _segmented<int>(
          300,
          const {0: '极慢', 1: '较慢', 2: '适中', 3: '较快', 4: '极快'},
          prefs.speed,
          (value) => prefs.update(() => prefs.speed = value),
        ),
      ),
    ),
  );

  SettingsItem get density => SettingsItem(
    '弹幕 密度 稀疏 正常 密集 全部',
    watch(
      prefs,
      (context) => SettingRow(
        title: '密度',
        trailing: _segmented<int>(
          252,
          const {0: '稀疏', 1: '正常', 2: '密集', 3: '全部'},
          prefs.density,
          (value) => prefs.update(() => prefs.density = value),
        ),
      ),
    ),
  );

  SettingsItem get limit => SettingsItem(
    '弹幕 数量 上限 每集 性能 太多',
    watch(prefs, (context) {
      const limits = DanmakuPreferences.limits;
      return SettingSlider(
        title: '每集最多显示',
        value: limits.indexOf(prefs.limit).toDouble(),
        min: 0,
        max: limits.length - 1,
        divisions: limits.length - 1,
        label: danmakuLimitLabel(prefs.limit),
        onChanged: (value) =>
            prefs.preview(() => prefs.limit = limits[value.round()]),
        onChangeEnd: (_) => prefs.flush(),
      );
    }),
  );

  SettingsItem get merge => SettingsItem(
    '弹幕 去重 合并 重复',
    watch(
      prefs,
      (context) => SettingSwitch(
        title: '合并重复弹幕',
        subtitle: '10 秒内内容相同的弹幕只显示一条，并标出次数',
        value: prefs.merge,
        onChanged: (value) => prefs.update(() => prefs.merge = value),
      ),
    ),
  );

  SettingsItem get styles => SettingsItem(
    '弹幕 类型 样式 滚动 顶部 底部 彩色 描边 重叠 防挡字幕',
    watch(
      prefs,
      (context) => SettingRow(
        title: '类型与样式',
        trailing: Wrap(
          spacing: Gap.xs,
          runSpacing: Gap.xs,
          children: [
            chip('滚动', prefs.scroll, (v) => prefs.scroll = v),
            chip('顶部', prefs.top, (v) => prefs.top = v),
            chip('底部', prefs.bottom, (v) => prefs.bottom = v),
            chip('彩色', prefs.colorful, (v) => prefs.colorful = v),
            chip('描边', prefs.stroke, (v) => prefs.stroke = v),
            chip('允许重叠', prefs.overlap, (v) => prefs.overlap = v),
            chip('防挡字幕', prefs.shield, (v) => prefs.shield = v),
          ],
        ),
      ),
    ),
  );
}

SettingsSection shortcutsSection() => SettingsSection(
  id: 'shortcuts',
  title: '快捷键',
  icon: Icons.keyboard_outlined,
  groups: [
    SettingsGroup([
      for (final (action, keys) in [
        ('播放 / 暂停', 'Space'),
        ('后退 / 前进 5 秒', '← / →'),
        ('3 倍速快进', '按住 →'),
        ('音量', '↑ / ↓'),
        ('静音', 'M'),
        ('弹幕开关', 'D'),
        ('发弹幕', 'Enter'),
        ('全屏', 'F / F11'),
        ('退出全屏 / 小窗', 'Esc'),
        ('搜索番剧', Platform.isMacOS ? '⌘ + F' : 'Ctrl + F'),
        ('返回', Platform.isMacOS ? '⌘ + [' : 'Alt + ←'),
        if (Platform.isMacOS) ('打开设置', '⌘ + ,'),
      ])
        SettingsItem(
          '快捷键 按键 $action $keys',
          Builder(
            builder: (context) => SettingRow(
              title: action,
              trailing: Text(
                keys,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w400,
                ),
              ),
            ),
          ),
        ),
    ]),
  ],
);
