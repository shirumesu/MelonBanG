import '../../core/settings.dart';
import '../../ui/core/skin.dart';

/// What the Christmas skin lets the user turn off.
abstract final class ChristmasOptions {
  static const snow = BoolSetting(
    'skin-christmas-snow',
    true,
    sync: SettingSync.synced,
    label: '圣诞主题 › 飘雪',
  );
  static const piles = BoolSetting(
    'skin-christmas-piles',
    true,
    sync: SettingSync.synced,
    label: '圣诞主题 › 积雪',
  );
  static const physics = BoolSetting(
    'skin-christmas-physics',
    true,
    sync: SettingSync.synced,
    label: '圣诞主题 › 真实物理',
  );
  static const mist = BoolSetting(
    'skin-christmas-mist',
    true,
    sync: SettingSync.synced,
    label: '圣诞主题 › 窗户水汽',
  );
  static const lights = BoolSetting(
    'skin-christmas-lights',
    true,
    sync: SettingSync.synced,
    label: '圣诞主题 › 顶部灯串',
  );
  static const crystals = BoolSetting(
    'skin-christmas-crystals',
    true,
    sync: SettingSync.synced,
    label: '圣诞主题 › 点击雪花',
  );

  static const all = <SkinOption>[
    SkinOption(
      snow,
      title: '飘雪',
      detail: '占用显卡最多的一项；窗口不在最前面时自动停下',
      keywords: '下雪 雪花 性能',
    ),
    SkinOption(piles, title: '积雪', detail: '面板、按钮和海报的上沿留一层薄雪', keywords: '堆雪'),
    SkinOption(
      physics,
      title: '真实物理',
      detail: '雪花落到边缘上慢慢堆积，太厚时从两侧滑落，鼠标划过会扫掉',
      keywords: '堆雪 物理模拟 扫雪 性能',
      needs: [snow, piles],
    ),
    SkinOption(
      mist,
      title: '窗户水汽',
      help: '鼠标划过会擦掉，过一会儿重新凝结',
      keywords: '雾气 玻璃 擦',
    ),
    SkinOption(lights, title: '顶部灯串', help: '点灯泡可以单独开关', keywords: '彩灯 灯泡'),
    SkinOption(
      crystals,
      title: '点击雪花',
      detail: '点击窗口任何地方都溅起几片雪花，视频画面除外',
      keywords: '特效 反馈',
    ),
  ];
}
