import 'package:material_ui/material_ui.dart';

import '../../core/settings.dart';
import '../../ui/core/skin.dart';
import 'art.dart';
import 'clock.dart';
import 'colors.dart';
import 'gift.dart';
import 'lights.dart';
import 'mist.dart';
import 'options.dart';
import 'ornaments.dart';
import 'paused_frost.dart';
import 'sidebar_scene.dart';
import 'sitter.dart';
import 'snow/drift.dart';
import 'snow/flake.dart';
import 'snow/snow_layer.dart';

/// The Christmas skin while it is worn: what stands where, and what of it
/// is on.
class ChristmasSkin implements Skin {
  ChristmasSkin(this._settings) {
    _unwatch = _settings.watch([
      for (final option in ChristmasOptions.all) option.setting.key,
    ], () => _options.value++);
  }
  final Settings _settings;
  late final VoidCallback _unwatch;

  /// Counts the changes of its options.
  final ValueNotifier<int> _options = ValueNotifier(0);
  final _clock = SkinClock();
  final _weather = Weather();
  late final Lights _lights = Lights(_clock);
  final _sitter = Sitter();

  bool _on(BoolSetting option) => _settings.get(option);

  /// [builder] again whenever an option changes.
  Widget _optional(WidgetBuilder builder) => ListenableBuilder(
    listenable: _options,
    builder: (context, _) => builder(context),
  );

  @override
  Widget get behind => _optional(
    (context) => Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: [
        if (_on(ChristmasOptions.snow)) Drift(clock: _clock, weather: _weather),
        if (_on(ChristmasOptions.mist))
          Align(
            alignment: Alignment.bottomCenter,
            child: FractionallySizedBox(
              heightFactor: .3,
              child: MistPane(
                clock: _clock,
                shape: MistShape.foot,
                color: ChristmasColors.of(context).mist,
              ),
            ),
          ),
        if (_on(ChristmasOptions.lights))
          Align(
            alignment: Alignment.topCenter,
            child: LightString(lights: _lights),
          ),
      ],
    ),
  );

  @override
  Widget get front => _optional(
    (_) => SnowLayer(
      clock: _clock,
      weather: _weather,
      options: (
        snow: _on(ChristmasOptions.snow),
        piles: _on(ChristmasOptions.piles),
        physics: _on(ChristmasOptions.physics),
        crystals: _on(ChristmasOptions.crystals),
      ),
      sitter: _sitter,
      onPress: _on(ChristmasOptions.lights) ? _lights.press : null,
    ),
  );

  @override
  Widget dress(BuildContext context, SkinSlot slot) {
    final child = slot.child;
    return switch (slot.spot) {
      SkinSpot.brand => Adorned(
        art: 'hat',
        width: 25,
        left: 0,
        top: -5,
        turn: -.3,
        child: child,
      ),
      SkinSpot.avatar => Wreathed(art: 'avatar-frame', size: 50, child: child),
      SkinSpot.sidebarRest => _optional(
        (_) => SidebarScene(
          clock: _clock,
          weather: _weather,
          snow: _on(ChristmasOptions.snow),
          mist: _on(ChristmasOptions.mist),
        ),
      ),
      SkinSpot.windowBusy => BusyLights(lights: _lights, child: child),
      SkinSpot.emptyMark => const SizedBox.square(
        dimension: 56,
        child: OverflowBox(
          maxWidth: 80,
          maxHeight: 80,
          child: SkinArt('wreath', width: 80),
        ),
      ),
      SkinSpot.doneMark => DoneBell(onRing: _lights.cheer),
      SkinSpot.joined =>
        slot.active ? Gifted(onOpen: _lights.cheer, child: child) : child,
      SkinSpot.timelineDot => TimelineBulb(lit: slot.active, seed: slot.seed),
      SkinSpot.pausedPicture => _optional(
        (_) => PausedFrost(
          clock: _clock,
          paused: slot.active,
          mist: _on(ChristmasOptions.mist),
        ),
      ),
      SkinSpot.pausedButton => Wreathed(
        art: 'wreath-open',
        size: 116,
        child: child,
      ),
      SkinSpot.nextEpisode => Adorned(
        art: 'hat',
        width: 30,
        left: -9,
        top: -13,
        turn: -.38,
        child: child,
      ),
    };
  }

  @override
  Widget? spinner(double size, Color color) =>
      // Too small to be read as a crystal.
      size < 14 ? null : CrystalSpinner(color: color);

  @override
  void dispose() {
    _unwatch();
    _lights.dispose();
    _sitter.dispose();
    _options.dispose();
    _clock.dispose();
    forgetArt();
  }
}
