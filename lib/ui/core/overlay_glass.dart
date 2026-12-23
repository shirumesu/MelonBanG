import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import 'skin.dart';
import 'slider_knob.dart';
import 'theme.dart';

/// Popovers and menus that float over the video: dark and neutral in either
/// theme, with white for the selection instead of the mint accent. Pure black
/// like the control bar's gradient; a blue-grey reads as a foreign card.
const overlaySurface = Color(0xe6121315);

/// Text and icons over the video or a picture, and the fill of what is
/// selected there.
const overlayText = Color(0xffffffff);

/// Text and icons on the white of a selected overlay control.
const overlayInk = Color(0xff15181d);

/// Secondary text and icons over the video.
const overlayMuted = Color(0xb3ffffff);

/// The hint of an empty field over the video.
const overlayHint = Color(0x8affffff);

/// Text and icons of what cannot be used now.
const overlayDisabled = Color(0x61ffffff);

/// The unfilled part of a track, and the edge of a colour swatch.
const overlayTrack = Color(0x3dffffff);

/// Under the pointer, and lines between things over the video.
const overlayWash = Color(0x1fffffff);

/// Under text laid straight on the picture, with no surface of its own.
const overlayTextShadow = Shadow(color: Color(0x8a000000), blurRadius: 6);

/// The resting fill of a control over the video.
const overlayFill = Color(0x14ffffff);

/// The fill of an open, selected or focused control over the video.
const overlayFillActive = Color(0x24ffffff);

/// The edge of an outlined control over the video.
const overlayOutline = Color(0x4dffffff);

/// The dark wash under text laid straight on the picture.
const overlayScrim = Color(0x99000000);

/// Behind a round button standing alone on the picture.
const overlayDisc = Color(0x73000000);

/// [overlayScrim] at its deepest, where a gradient of it ends under text,
/// as at the foot of the controls or of a poster.
const overlayScrimDeep = Color(0xcc000000);

/// Text buttons on [OverlayGlass]: white and filled when [primary], quiet
/// otherwise.
ButtonStyle overlayTextButtonStyle({bool primary = false}) =>
    TextButton.styleFrom(
      minimumSize: const Size(0, 30),
      padding: const EdgeInsets.symmetric(horizontal: Gap.md),
      shape: const RoundedRectangleBorder(borderRadius: controlBorderRadius),
      textStyle: appFont.copyWith(
        fontSize: FontSize.body,
        fontWeight: FontWeight.w700,
      ),
      foregroundColor: primary ? overlayInk : overlayMuted,
      backgroundColor: primary ? overlayText : null,
      overlayColor: primary ? overlayInk : overlayText,
    );

/// The tint of [OverlayGlass], lighter because the blur already mutes the
/// picture behind it.
const _glassTint = Color(0x9e121315);

/// The surface of popovers over the video: a blurred, dark glass through
/// which the picture still shows, with a hairline edge instead of a shadow,
/// lit at the top and faint below the middle. [visibility] fades it in; an
/// [Opacity] around a backdrop blur would blur nothing on some renderers, so
/// the fade happens inside. Glass under one [BackdropGroup] shares a single
/// read of the picture. Under the system's high contrast it is a solid dark
/// panel with a plain white edge, which no picture behind can wash out.
class OverlayGlass extends StatelessWidget {
  const OverlayGlass({
    super.key,
    required this.child,
    this.borderRadius = controlBorderRadius,
    this.visibility = 1,
  });
  final Widget child;
  final BorderRadius borderRadius;
  final double visibility;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.highContrastOf(context)) {
      return Opacity(
        opacity: visibility,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black,
            borderRadius: borderRadius,
            border: Border.all(color: overlayText),
          ),
          child: ClipRRect(
            borderRadius: borderRadius,
            child: Material(type: MaterialType.transparency, child: child),
          ),
        ),
      );
    }
    return _glass();
  }

  Widget _glass() => ClipRRect(
    borderRadius: borderRadius,
    child: BackdropFilter.grouped(
      filter: ImageFilter.blur(
        sigmaX: 20 * visibility,
        sigmaY: 20 * visibility,
      ),
      child: Opacity(
        opacity: visibility,
        child: CustomPaint(
          foregroundPainter: GlassEdge(borderRadius),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: _glassTint,
              borderRadius: borderRadius,
            ),
            child: Material(type: MaterialType.transparency, child: child),
          ),
        ),
      ),
    ),
  );
}

/// The glass's hairline: white at the top, fading to a trace by a little
/// below the middle. Also the edge of other dark things over the video, such
/// as the seek preview, so all of them catch the light alike.
class GlassEdge extends CustomPainter {
  const GlassEdge(this.radius);
  final BorderRadius radius;

  static final _paint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1;
  static final _gradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [
      Colors.white.withValues(alpha: .26),
      Colors.white.withValues(alpha: .05),
    ],
    stops: const [0, .6],
  );

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    _paint.shader = _gradient.createShader(rect);
    canvas.drawRRect(radius.toRRect(rect.deflate(.5)), _paint);
  }

  @override
  bool shouldRepaint(GlassEdge old) => old.radius != radius;
}

/// The theme of menus and panels over the video, in no skin.
final ThemeData overlayTheme = _overlayTheme(null);

final _skinned = <SkinLook, ThemeData>{};

/// [overlayTheme] with the small parts of the skin worn.
ThemeData overlayThemeOf(BuildContext context) =>
    switch (SkinScope.lookOf(context)) {
      null => overlayTheme,
      final look => _skinned[look] ??= _overlayTheme(look.knob),
    };

/// A quality or speed button among the player's controls: filled while its
/// menu is [open], quiet unless [on].
ButtonStyle overlayMenuButtonStyle({required bool open, bool on = true}) =>
    TextButton.styleFrom(
      foregroundColor: on ? overlayText : overlayMuted,
      backgroundColor: open ? overlayFillActive : null,
      overlayColor: overlayText,
      minimumSize: const Size(44, ControlHeight.regular),
      padding: const EdgeInsets.symmetric(horizontal: Gap.sm),
      textStyle: appFont.copyWith(
        fontSize: FontSize.body,
        fontWeight: FontWeight.w700,
      ),
    );

ThemeData _overlayTheme(KnobFace? knob) {
  final base = appTheme(true);
  final scheme = base.colorScheme.copyWith(
    primary: overlayText,
    onPrimary: overlayInk,
    surface: overlaySurface,
    onSurface: overlayText,
    onSurfaceVariant: overlayMuted,
    surfaceContainerLow: overlayFill,
    surfaceContainerHigh: overlayWash,
    outlineVariant: overlayTrack,
  );
  return base.copyWith(
    colorScheme: scheme,
    dividerTheme: base.dividerTheme.copyWith(color: overlayWash),
    extensions: [
      ...base.extensions.values.where((e) => e is! MelonSurfaces),
      MelonSurfaces(
        inset: overlayFill,
        raised: overlayText,
        onRaised: overlayInk,
        floating: overlaySurface,
        edge: Colors.white.withValues(alpha: .1),
        edgeLight: Colors.white.withValues(alpha: .2),
      ),
    ],
    sliderTheme: base.sliderTheme.copyWith(
      trackHeight: 3,
      activeTrackColor: overlayText,
      inactiveTrackColor: overlayTrack,
      thumbColor: overlayText,
      overlayColor: overlayWash,
      thumbShape: SliderKnob(radius: 6, face: knob),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
      showValueIndicator: ShowValueIndicator.never,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.selected) ? overlayInk : overlayMuted,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.selected) ? overlayText : overlayWash,
      ),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
  );
}
