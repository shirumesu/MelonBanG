import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import 'skin.dart';
import 'slider_knob.dart';
import 'theme.dart';

/// Popovers and menus over the video. Neutral: a blue-grey reads as a foreign
/// card.
const overlaySurface = Color(0xe6121315);

/// Text and icons, and the fill of what is selected.
const overlayText = Color(0xffffffff);

/// On the white of a selected control.
const overlayInk = Color(0xff15181d);

const overlayMuted = Color(0xb3ffffff);

const overlayHint = Color(0x8affffff);

const overlayDisabled = Color(0x61ffffff);

/// The unfilled part of a track, and the edge of a colour swatch.
const overlayTrack = Color(0x3dffffff);

/// Under the pointer, and lines between things.
const overlayWash = Color(0x1fffffff);

const overlayTextShadow = Shadow(color: Color(0x8a000000), blurRadius: 6);

/// A control at rest.
const overlayFill = Color(0x14ffffff);

/// An open, selected or focused control.
const overlayFillActive = Color(0x24ffffff);

const overlayOutline = Color(0x4dffffff);

/// The dark wash under text laid straight on the picture.
const overlayScrim = Color(0x99000000);

/// Behind a round button standing alone on the picture.
const overlayDisc = Color(0x73000000);

/// Where a gradient of [overlayScrim] ends under text, as at a poster's foot.
const overlayScrimDeep = Color(0xcc000000);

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

/// Lighter than [overlaySurface]: the blur already mutes the picture.
const _glassTint = Color(0x9e121315);

/// The surface of popovers over the video: blurred dark glass, or a solid
/// panel under the system's high contrast. [visibility] fades it from inside,
/// as an [Opacity] around a backdrop blur blurs nothing on some renderers.
/// Glass under one [BackdropGroup] shares a single read of the picture.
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

/// The edge of [OverlayGlass] and of other dark things over the video, such as
/// the seek preview, so all of them catch the light alike.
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

/// In no skin; [overlayThemeOf] adds the small parts of the one worn.
final ThemeData overlayTheme = _overlayTheme(null);

final _skinned = <SkinLook, ThemeData>{};

ThemeData overlayThemeOf(BuildContext context) =>
    switch (SkinScope.lookOf(context)) {
      null => overlayTheme,
      final look => _skinned[look] ??= _overlayTheme(look.knob),
    };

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
