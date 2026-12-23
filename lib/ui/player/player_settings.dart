import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../features/danmaku/danmaku_preferences.dart';
import '../../features/playback/playback.dart';
import '../core/melon_switch.dart';
import '../core/motion.dart';
import '../core/overlay_glass.dart';
import '../core/selection_controls.dart';
import '../core/theme.dart';
import 'player_glyphs.dart';
import 'player_popovers.dart';

/// The playback options worth changing mid-episode, behind the gear left of
/// super-resolution; the rest stay in settings.
class PlaybackMenu extends StatelessWidget {
  const PlaybackMenu({
    super.key,
    required this.playback,
    required this.onPopupChanged,
  });
  final Playback playback;
  final ValueChanged<bool> onPopupChanged;

  static const aspects = {
    'auto': '默认',
    '16:9': '16:9',
    '4:3': '4:3',
    '21:9': '21:9',
    'fill': '铺满',
  };

  @override
  Widget build(BuildContext context) {
    final settings = playback.settings;
    Widget toggle(String label, bool value, Future<void> Function(bool) set) =>
        _SwitchRow(
          label: label,
          value: value,
          onChanged: (v) => unawaited(set(v)),
        );
    return HoverPopover(
      onPopupChanged: onPopupChanged,
      borderRadius: panelBorderRadius,
      anchor: (popover) => IconHover(
        child: IconButton(
          isSelected: popover.open,
          onPressed: popover.toggle,
          icon: Semantics(
            label: '播放设置',
            child: const GestureIcon(
              IconGesture.turn,
              child: PlayerGlyph(PlayerGlyphKind.settings),
            ),
          ),
        ),
      ),
      popover: (popover) => SizedBox(
        width: 264,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Gap.lg, Gap.sm, Gap.md, Gap.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              toggle('自动跳过 OP', settings.skipOpening, settings.setSkipOpening),
              toggle('自动跳过 ED', settings.skipEnding, settings.setSkipEnding),
              toggle('自动连播', settings.autoplay, settings.setAutoplay),
              _Row(
                label: '画面比例',
                child: MelonSegmentedControl(
                  dense: true,
                  options: aspects,
                  value: playback.aspect,
                  onChanged: playback.setAspect,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The danmaku options changed while watching, over the video. Sources,
/// matching and blocking live in the side panel's 弹幕 tab.
class DanmakuQuickSettings extends StatelessWidget {
  const DanmakuQuickSettings({
    super.key,
    required this.preferences,
    required this.onClose,
    this.onOpenSources,
    this.closeFocusNode,
    this.visibility = 1,
  });
  final DanmakuPreferences preferences;

  /// How far it has faded in.
  final double visibility;
  final VoidCallback onClose;

  /// Shows the panel's danmaku tab; null while the panel cannot show.
  final VoidCallback? onOpenSources;
  final FocusNode? closeFocusNode;

  @override
  Widget build(BuildContext context) => Theme(
    data: overlayThemeOf(context),
    child: OverlayGlass(
      borderRadius: panelBorderRadius,
      visibility: visibility,
      child: ListenableBuilder(
        listenable: preferences,
        builder: (context, _) => _content(context),
      ),
    ),
  );

  Widget _content(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(Gap.lg, Gap.xs, Gap.sm, Gap.md),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '弹幕设置',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            IconButton(
              focusNode: closeFocusNode,
              tooltip: '关闭',
              onPressed: onClose,
              icon: const Icon(
                Icons.close,
                size: IconSize.control,
                color: overlayMuted,
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(right: Gap.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ..._lookRows(),
              const SizedBox(height: Gap.sm),
              ..._kindRows(),
              if (onOpenSources != null) ...[
                const SizedBox(height: Gap.sm),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: overlayText,
                      padding: const EdgeInsets.symmetric(horizontal: Gap.xs),
                    ),
                    onPressed: onOpenSources,
                    child: const Text('来源与屏蔽 ›'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    ),
  );

  /// How comments look and how many show.
  List<Widget> _lookRows() {
    final prefs = preferences;
    return [
      _SliderRow(
        preferences: prefs,
        label: '不透明度',
        value: prefs.opacity,
        min: .1,
        max: 1,
        shown: '${(prefs.opacity * 100).round()}%',
        change: (value) => prefs.opacity = value,
      ),
      _SliderRow(
        preferences: prefs,
        label: '字号',
        value: prefs.size,
        min: 14,
        max: 36,
        shown: '${prefs.size.round()}',
        change: (value) => prefs.size = value,
        divisions: 22,
      ),
      _SliderRow(
        preferences: prefs,
        label: '显示区域',
        value: prefs.area,
        min: .2,
        max: 1,
        shown: '${(prefs.area * 100).round()}%',
        change: (value) => prefs.area = value,
        divisions: 16,
      ),
      _Row(
        label: '速度',
        child: MelonSegmentedControl<int>(
          dense: true,
          options: const {0: '极慢', 1: '较慢', 2: '适中', 3: '较快', 4: '极快'},
          value: prefs.speed,
          onChanged: (value) => prefs.update(() => prefs.speed = value),
        ),
      ),
      _Row(
        label: '密度',
        child: MelonSegmentedControl<int>(
          dense: true,
          options: const {0: '稀疏', 1: '正常', 2: '密集', 3: '全部'},
          value: prefs.density,
          onChanged: (value) => prefs.update(() => prefs.density = value),
        ),
      ),
      _SliderRow(
        preferences: prefs,
        label: '上限',
        value: DanmakuPreferences.limits.indexOf(prefs.limit).toDouble(),
        min: 0,
        max: DanmakuPreferences.limits.length - 1.0,
        shown: danmakuLimitLabel(prefs.limit),
        change: (value) =>
            prefs.limit = DanmakuPreferences.limits[value.round()],
        divisions: DanmakuPreferences.limits.length - 1,
      ),
    ];
  }

  /// Which comments show, and how they are drawn.
  List<Widget> _kindRows() {
    final prefs = preferences;
    Widget filter(String label, bool value, void Function(bool) change) =>
        _Toggle(
          label: label,
          selected: value,
          onPressed: () => prefs.update(() => change(!value)),
        );
    Widget toggle(String label, bool value, void Function(bool) change) =>
        _SwitchRow(
          label: label,
          value: value,
          onChanged: (value) => prefs.update(() => change(value)),
        );
    return [
      Wrap(
        spacing: Gap.sm,
        runSpacing: Gap.sm,
        children: [
          filter('滚动', prefs.scroll, (v) => prefs.scroll = v),
          filter('顶部', prefs.top, (v) => prefs.top = v),
          filter('底部', prefs.bottom, (v) => prefs.bottom = v),
        ],
      ),
      const SizedBox(height: Gap.xs),
      toggle('彩色', prefs.colorful, (v) => prefs.colorful = v),
      toggle('描边', prefs.stroke, (v) => prefs.stroke = v),
      toggle('允许重叠', prefs.overlap, (v) => prefs.overlap = v),
      toggle('防挡字幕', prefs.shield, (v) => prefs.shield = v),
      toggle('合并重复', prefs.merge, (v) => prefs.merge = v),
    ];
  }
}

/// A slider that previews [change] while dragged and saves on release,
/// with the value [shown] beside it.
class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.preferences,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.shown,
    required this.change,
    this.divisions,
  });
  final DanmakuPreferences preferences;
  final String label;
  final double value;
  final double min;
  final double max;
  final String shown;
  final void Function(double) change;
  final int? divisions;

  @override
  Widget build(BuildContext context) => _Row(
    label: label,
    child: Row(
      children: [
        Expanded(
          child: Slider(
            padding: const EdgeInsets.symmetric(horizontal: Gap.sm),
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            onChanged: (value) => preferences.preview(() => change(value)),
            onChangeEnd: (_) => preferences.flush(),
          ),
        ),
        SizedBox(
          width: 36,
          child: Text(
            shown,
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: FontSize.small,
              color: overlayMuted,
              fontFeatures: tabularFigures,
            ),
          ),
        ),
      ],
    ),
  );
}

class _Row extends StatelessWidget {
  const _Row({required this.label, required this.child, this.labelWidth = 56});
  final String label;
  final Widget child;
  final double labelWidth;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: ControlHeight.regular,
    child: Row(
      children: [
        SizedBox(
          width: labelWidth,
          child: Text(
            label,
            style: const TextStyle(
              fontSize: FontSize.small,
              color: overlayMuted,
            ),
          ),
        ),
        Expanded(child: child),
      ],
    ),
  );
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.label,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => _Row(
    label: label,
    labelWidth: 120,
    child: Align(
      alignment: Alignment.centerRight,
      child: MelonSwitch(value: value, onChanged: onChanged),
    ),
  );
}

/// An on/off chip, dimmed when off.
class _Toggle extends StatelessWidget {
  const _Toggle({
    required this.label,
    required this.selected,
    required this.onPressed,
  });
  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    toggled: selected,
    child: Material(
      color: selected ? overlayFillActive : overlayFill,
      borderRadius: badgeBorderRadius,
      child: InkWell(
        borderRadius: badgeBorderRadius,
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Gap.md,
            vertical: Gap.xs,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: FontSize.small,
              color: selected ? overlayText : overlayDisabled,
            ),
          ),
        ),
      ),
    ),
  );
}
