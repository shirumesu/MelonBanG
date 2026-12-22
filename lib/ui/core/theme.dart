import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:material_color_utilities/material_color_utilities.dart';

import 'field_border.dart';
import 'floating_surface.dart';
import 'press.dart';
import 'slider_knob.dart';

// Layout, spacing, radius and type tokens; the design spec's
// foundations.md explains their use.
const pageGutter = 24.0;
const titleBarHeight = 44.0;
const sidebarWidth = 208.0;
const homeSideColumnWidth = 336.0;

/// What a page's content needs for its side column to stand beside the rest.
const twoColumnWidth = 860.0;

/// The width of a page whose content is [twoColumnWidth] wide.
const double twoColumnPageWidth = twoColumnWidth + 2 * pageGutter;

/// The narrowest window that shows the sidebar unasked: it leaves a page both
/// its columns, and 44 more so that a window being dragged narrower does not
/// fold them before the sidebar is out of the way.
const double sidebarWindowWidth = sidebarWidth + twoColumnPageWidth + 44;

abstract final class Gap {
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
}

const mint = Color(0xff22b388);
const mintOnDark = Color(0xff73d7b2);
const coral = Color(0xffff6b81);
const gold = Color(0xffffb83d);
const sky = Color(0xff8bbcf6);
const grape = Color(0xffb6a4f0);

const posterBorderRadius = BorderRadius.all(Radius.circular(8));
const panelBorderRadius = BorderRadius.all(Radius.circular(12));
const controlBorderRadius = BorderRadius.all(Radius.circular(8));
const badgeBorderRadius = BorderRadius.all(Radius.circular(6));

/// Dialogs and drawers: a step rounder than the panels they float over.
const dialogBorderRadius = BorderRadius.all(Radius.circular(16));

/// The smallest corner: a check box, a key cap, a highlight inset in a badge.
const tightBorderRadius = BorderRadius.all(Radius.circular(4));

/// Fully rounded ends, for progress tracks and stadium-shaped fields.
const pillBorderRadius = BorderRadius.all(Radius.circular(999));

/// [outer] shrunk by [padding]: the corner of something inset in a rounded
/// box, such as a menu item's highlight, so both corners share one centre.
/// Write nested corners with this rather than reusing the outer radius.
BorderRadius insetRadius(BorderRadius outer, double padding) =>
    BorderRadius.all(Radius.circular(math.max(0, outer.topLeft.x - padding)));

/// The type scale. Sizes outside it are not used; bold (700) is for titles
/// and headings only, never for text at [small] or below.
abstract final class FontSize {
  /// Numbers, key caps and badges of a word or two only: rounded Chinese
  /// strokes crowd at this size, so sentences and labels take [small].
  static const caption = 11.0;
  static const small = 12.0;
  static const body = 13.0;
  static const emphasis = 15.0;
  static const title = 17.0;
  static const page = 22.0;
  static const headline = 24.0;
}

/// The interface typeface. A style that replaces a widget's whole text style,
/// as button and chip label styles do, starts from it; a bare [TextStyle]
/// there renders in the system font.
const appFont = TextStyle(
  fontFamily: 'Resource Han Rounded',
  fontFamilyFallback: ['Microsoft YaHei UI', 'PingFang SC'],
);

/// Accent-dependent colours the colour scheme has no role for.
@immutable
class MelonAccent extends ThemeExtension<MelonAccent> {
  const MelonAccent({
    required this.accent,
    required this.navigation,
    required this.onNavigation,
    required this.lampColor,
    required this.lampStrength,
  });

  /// Progress, highlighted badges and section icons; [mint] by default.
  final Color accent;

  /// The selected sidebar entry and the text on it: the colour of other
  /// selections, fading a little toward the surface, so the sidebar does
  /// not outshine the page.
  final LinearGradient navigation;
  final Color onNavigation;

  /// Precomputed pointer lamp tint and strength for [panelLamp].
  final Color lampColor;
  final double lampStrength;

  @override
  MelonAccent copyWith({
    Color? accent,
    LinearGradient? navigation,
    Color? onNavigation,
    Color? lampColor,
    double? lampStrength,
  }) => MelonAccent(
    accent: accent ?? this.accent,
    navigation: navigation ?? this.navigation,
    onNavigation: onNavigation ?? this.onNavigation,
    lampColor: lampColor ?? this.lampColor,
    lampStrength: lampStrength ?? this.lampStrength,
  );

  @override
  MelonAccent lerp(MelonAccent? other, double t) => other == null
      ? this
      : MelonAccent(
          accent: Color.lerp(accent, other.accent, t)!,
          navigation: LinearGradient.lerp(navigation, other.navigation, t)!,
          onNavigation: Color.lerp(onNavigation, other.onNavigation, t)!,
          lampColor: Color.lerp(lampColor, other.lampColor, t)!,
          lampStrength: lampStrength + (other.lampStrength - lampStrength) * t,
        );
}

MelonAccent accentOf(BuildContext context) =>
    Theme.of(context).extension<MelonAccent>()!;

final _badgeInkCache = <(int, bool), Color>{};

/// [tint] at one perceived lightness, so badges of every hue read alike:
/// yellow and blue otherwise come out paler than red and green.
Color badgeInk(Color tint, bool dark) {
  final argb = tint.toARGB32();
  final key = (argb, dark);
  if (_badgeInkCache[key] case final cached?) return cached;
  if (_badgeInkCache.length >= 256) _badgeInkCache.clear();
  final computed = Color((Hct.fromInt(argb)..tone = dark ? 76 : 43).toInt());
  _badgeInkCache[key] = computed;
  return computed;
}

/// Coral as text, such as 现在 on the schedule: deepened in light mode to
/// 4.5:1 on a panel.
Color coralInk(bool dark) => dark ? coral : const Color(0xffce3d59);

/// [a] mixed into [b] by [t] in OKLab, as CSS `color-mix(in oklab, …)`:
/// the mix keeps a hue between the two instead of greying as sRGB does.
Color mixOklab(Color a, Color b, double t) {
  List<double> lab(Color c) {
    double lin(double v) =>
        v <= .04045 ? v / 12.92 : math.pow((v + .055) / 1.055, 2.4).toDouble();
    final r = lin(c.r);
    final g = lin(c.g);
    final bl = lin(c.b);
    double cbrt(double v) => math.pow(v, 1 / 3).toDouble();
    final l = cbrt(.4122214708 * r + .5363325363 * g + .0514459929 * bl);
    final m = cbrt(.2119034982 * r + .6806995451 * g + .1073969566 * bl);
    final s = cbrt(.0883024619 * r + .2817188376 * g + .6299787005 * bl);
    return [
      .2104542553 * l + .7936177850 * m - .0040720468 * s,
      1.9779984951 * l - 2.4285922050 * m + .4505937099 * s,
      .0259040371 * l + .7827717662 * m - .8086757660 * s,
    ];
  }

  final x = lab(a);
  final y = lab(b);
  final ll = x[0] * t + y[0] * (1 - t);
  final aa = x[1] * t + y[1] * (1 - t);
  final bb = x[2] * t + y[2] * (1 - t);
  final l = math.pow(ll + .3963377774 * aa + .2158037573 * bb, 3).toDouble();
  final m = math.pow(ll - .1055613458 * aa - .0638541728 * bb, 3).toDouble();
  final s = math.pow(ll - .0894841775 * aa - 1.2914855480 * bb, 3).toDouble();
  double enc(double v) {
    final clamped = v.clamp(0, 1).toDouble();
    return clamped <= .0031308
        ? clamped * 12.92
        : 1.055 * math.pow(clamped, 1 / 2.4) - .055;
  }

  return Color.from(
    alpha: a.a * t + b.a * (1 - t),
    red: enc(4.0767416621 * l - 3.3077115913 * m + .2309699292 * s),
    green: enc(-1.2684380046 * l + 2.6097574011 * m - .3413193965 * s),
    blue: enc(-.0041960863 * l - .7034186147 * m + 1.7076147010 * s),
  );
}

/// The light a panel's edge catches from the pointer, precomputed once per
/// theme in [MelonAccent].
({Color color, double strength}) panelLamp(BuildContext context) {
  final accent = accentOf(context);
  return (color: accent.lampColor, strength: accent.lampStrength);
}

final _darkPanelShadows = <BoxShadow>[
  BoxShadow(color: Colors.white.withValues(alpha: .13), spreadRadius: .5),
  BoxShadow(
    color: Colors.black.withValues(alpha: .25),
    blurRadius: 2,
    offset: const Offset(0, 1),
  ),
  BoxShadow(
    color: Colors.black.withValues(alpha: .2),
    blurRadius: 12,
    offset: const Offset(0, 4),
  ),
];

final _lightPanelShadows = <BoxShadow>[
  BoxShadow(
    color: const Color(0xff264034).withValues(alpha: .2),
    spreadRadius: .5,
  ),
  BoxShadow(
    color: const Color(0xff1e322a).withValues(alpha: .05),
    blurRadius: 2,
    offset: const Offset(0, 1),
  ),
  BoxShadow(
    color: const Color(0xff1e322a).withValues(alpha: .05),
    blurRadius: 12,
    offset: const Offset(0, 4),
  ),
];

/// A raised panel's outline and lift: a half-pixel hairline, then a tight
/// and a soft shadow, both faint.
List<BoxShadow> panelShadows(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? _darkPanelShadows
    : _lightPanelShadows;

final _lightLiftShadows = [
  BoxShadow(
    color: const Color(0xff1e322a).withValues(alpha: .09),
    blurRadius: 20,
    offset: const Offset(0, 8),
  ),
];

final _darkLiftShadows = [
  BoxShadow(
    color: Colors.black.withValues(alpha: .32),
    blurRadius: 20,
    offset: const Offset(0, 8),
  ),
];

/// The deeper shade under a panel lifted toward the pointer, on top of its
/// [panelShadows].
List<BoxShadow> liftShadows(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? _darkLiftShadows
    : _lightLiftShadows;

/// A tight contact shadow under a wide ambient one, both cast downward;
/// [raised] lifts the poster under the pointer by deepening the ambient one.
List<BoxShadow> posterShadows(BuildContext context, {bool raised = false}) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  const tint = Color(0xff203b30);
  final base = dark ? Colors.black : tint;
  return [
    BoxShadow(
      color: base.withValues(alpha: dark ? .35 : .1),
      blurRadius: raised ? 4 : 2,
      offset: Offset(0, raised ? 2 : 1),
    ),
    BoxShadow(
      color: base.withValues(
        alpha: switch ((dark, raised)) {
          (true, true) => .42,
          (true, false) => .28,
          (false, true) => .16,
          (false, false) => .08,
        },
      ),
      blurRadius: raised ? 28 : 16,
      offset: Offset(0, raised ? 12 : 6),
    ),
  ];
}

/// The hairline inside a cover's edge, so a pale cover keeps its outline on
/// a pale page.
Color coverEdgeColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? Colors.white.withValues(alpha: .08)
    : Colors.black.withValues(alpha: .07);

/// The home page's spotlight: a dark ground under its blurred cover, then
/// a shade over it, in either theme.
const spotlightGround = Color(0xff1d2a30);
const spotlightShade = LinearGradient(
  colors: [Color(0xb3101a1e), Color(0x80101a1e)],
);

final _lightContainerInks = <int, Color>{};

/// Text on [accent]'s container in the light theme, for something that
/// stays light in either theme, such as a white button on the spotlight.
Color lightContainerInk(Color accent) {
  final argb = accent.toARGB32();
  if (_lightContainerInks[argb] case final cached?) return cached;
  // A cover's colour fading in passes through a new accent every frame.
  if (_lightContainerInks.length >= 64) _lightContainerInks.clear();
  return _lightContainerInks[argb] = _primaryRoles(
    false,
    accent,
  ).onPrimaryContainer;
}

/// The surfaces between a panel and the window's floating layers, one step
/// each way: a trough sunk into the panel, a thumb raised out of it, and the
/// fill of menus and bars that float over the page. The player's overlay
/// theme has its own.
@immutable
class MelonSurfaces extends ThemeExtension<MelonSurfaces> {
  const MelonSurfaces({
    required this.inset,
    required this.raised,
    required this.onRaised,
    required this.floating,
    required this.edge,
    required this.edgeLight,
  });

  /// Below the panel in either theme: the hero of 继续观看, a resource
  /// group's episodes.
  final Color inset;

  /// Above a control's fill in either theme: a segmented control's thumb.
  final Color raised;

  /// The selected label on [raised].
  final Color onRaised;

  /// Menus, suggestion lists, floating bars and drawers.
  final Color floating;

  /// The hairline round something floating; clear in the light theme.
  final Color edge;

  /// The light along its top edge; clear where shadows show the depth.
  final Color edgeLight;

  @override
  MelonSurfaces copyWith({
    Color? inset,
    Color? raised,
    Color? onRaised,
    Color? floating,
    Color? edge,
    Color? edgeLight,
  }) => MelonSurfaces(
    inset: inset ?? this.inset,
    raised: raised ?? this.raised,
    onRaised: onRaised ?? this.onRaised,
    floating: floating ?? this.floating,
    edge: edge ?? this.edge,
    edgeLight: edgeLight ?? this.edgeLight,
  );

  @override
  MelonSurfaces lerp(MelonSurfaces? other, double t) => other == null
      ? this
      : MelonSurfaces(
          inset: Color.lerp(inset, other.inset, t)!,
          raised: Color.lerp(raised, other.raised, t)!,
          onRaised: Color.lerp(onRaised, other.onRaised, t)!,
          floating: Color.lerp(floating, other.floating, t)!,
          edge: Color.lerp(edge, other.edge, t)!,
          edgeLight: Color.lerp(edgeLight, other.edgeLight, t)!,
        );
}

MelonSurfaces surfacesOf(BuildContext context) =>
    Theme.of(context).extension<MelonSurfaces>()!;

/// A block sunk into a panel: [MelonSurfaces.inset].
Color insetSurface(BuildContext context) => surfacesOf(context).inset;

/// The fill of menus and other floating layers: [MelonSurfaces.floating].
Color menuSurface(BuildContext context) => surfacesOf(context).floating;

final _lightControlShadows = <BoxShadow>[
  BoxShadow(
    color: const Color(0xff1e322a).withValues(alpha: .16),
    blurRadius: 1.5,
    offset: const Offset(0, 1),
  ),
  BoxShadow(
    color: const Color(0xff1e322a).withValues(alpha: .08),
    blurRadius: 4,
    offset: const Offset(0, 1.5),
  ),
];

final _darkControlShadows = <BoxShadow>[
  BoxShadow(
    color: Colors.black.withValues(alpha: .32),
    blurRadius: 1.5,
    offset: const Offset(0, 1),
  ),
  BoxShadow(
    color: Colors.black.withValues(alpha: .2),
    blurRadius: 4,
    offset: const Offset(0, 1.5),
  ),
];

/// Under a thumb or knob resting on its track: a contact shadow and a
/// slightly wider one, both close.
List<BoxShadow> controlShadows(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? _darkControlShadows
    : _lightControlShadows;

final _edgePaint = Paint()
  ..style = PaintingStyle.stroke
  ..strokeWidth = 1;

/// Strokes [rect]'s rounded outline inside its bounds: [hairline] all round,
/// then [light] along the top, fading out [depth] pixels down the sides.
void paintEdge(
  Canvas canvas,
  Rect rect,
  BorderRadius radius, {
  Color hairline = Colors.transparent,
  Color light = Colors.transparent,
  double depth = 12,
}) {
  final outline = radius.toRRect(rect.deflate(.5));
  if (hairline.a > 0) {
    canvas.drawRRect(
      outline,
      _edgePaint
        ..shader = null
        ..color = hairline,
    );
  }
  if (light.a > 0) {
    _edgePaint.shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [light, light.withValues(alpha: 0)],
      stops: [0, math.min(1, depth / rect.height)],
    ).createShader(rect);
    canvas.drawRRect(outline, _edgePaint);
    _edgePaint.shader = null;
  }
}

/// The light falling on a raised edge from above: a panel's top in dark
/// mode, a prominent button's top.
class EdgeLight extends CustomPainter {
  const EdgeLight({required this.color, required this.radius, this.depth = 12});
  final Color color;
  final BorderRadius radius;

  /// How far down the sides the light runs before it fades out.
  final double depth;

  @override
  void paint(Canvas canvas, Size size) =>
      paintEdge(canvas, Offset.zero & size, radius, light: color, depth: depth);

  @override
  bool shouldRepaint(EdgeLight old) =>
      old.color != color || old.radius != radius || old.depth != depth;
}

LinearGradient sidebarSurface(BuildContext context) => LinearGradient(
  colors: [
    Theme.of(context).colorScheme.surface,
    Theme.of(context).scaffoldBackgroundColor,
  ],
  stops: const [.82, 1],
);

/// Laid over the top of [sidebarSurface], from the title bar's colour to clear.
LinearGradient sidebarTopFade(BuildContext context) => LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: [
    Theme.of(context).scaffoldBackgroundColor,
    Theme.of(context).scaffoldBackgroundColor.withValues(alpha: 0),
  ],
);

/// The ring on whatever the keyboard reached, drawn just inside its edge so
/// it fits inside a button's clip as well as round a cover; the pointer
/// shows none. `FocusRing` draws it round anything that is not a button.
BorderSide focusRingSide(ColorScheme scheme) =>
    BorderSide(color: scheme.primary, width: 2);

/// [focusRingSide] on a button reached from the keyboard, fading in with
/// the button's own animation. [rest] is the button's own outline.
WidgetStateBorderSide focusRing(ColorScheme scheme, [BorderSide? rest]) =>
    WidgetStateBorderSide.resolveWith(
      (states) =>
          states.contains(WidgetState.focused) &&
              FocusManager.instance.highlightMode ==
                  FocusHighlightMode.traditional
          ? focusRingSide(scheme)
          : rest ?? focusRingSide(scheme).copyWith(color: Colors.transparent),
    );

/// A text button that fits inside a line of text or a card's last line,
/// such as 重试 beside a failure: 28 high, tight sides.
final ButtonStyle compactTextButtonStyle = TextButton.styleFrom(
  minimumSize: const Size(0, 28),
  padding: const EdgeInsets.symmetric(horizontal: Gap.sm),
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  visualDensity: VisualDensity.compact,
);

/// The confirming [FilledButton] of something that cannot be undone, such as
/// deleting files.
ButtonStyle destructiveButtonStyle(ColorScheme scheme) =>
    FilledButton.styleFrom(
      backgroundColor: scheme.error,
      foregroundColor: scheme.onError,
    );

/// The theme last built for each brightness: the window rebuilds on every
/// service change and must not build an identical theme each time.
final _themes = <bool, ({Color accent, ThemeData theme})>{};

/// The application theme. [accent] seeds the primary roles; the default
/// mint keeps its hand-tuned values, other colours take Material's tones
/// while surfaces stay neutral.
ThemeData appTheme(bool dark, {Color accent = mint}) {
  final saved = _themes[dark];
  if (saved != null && saved.accent == accent) return saved.theme;
  final theme = _appTheme(dark, accent);
  _themes[dark] = (accent: accent, theme: theme);
  return theme;
}

ThemeData _appTheme(bool dark, Color accent) {
  final scheme = _colorScheme(dark, accent);
  final surfaces = _surfaces(scheme);
  final menu = (
    color: surfaces.floating,
    shadow: Colors.black.withValues(alpha: dark ? .3 : .16),
    shape: FloatingBorder(edge: surfaces.edge, light: surfaces.edgeLight),
  );
  final theme = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: dark
        ? scheme.surfaceContainerLowest
        : scheme.surfaceContainer,
    fontFamily: appFont.fontFamily,
    fontFamilyFallback: appFont.fontFamilyFallback,
    // A green cast lifts the light theme's shadows off its grey-green page;
    // on the dark blue-grey one only black reads as shade.
    shadowColor: dark
        ? Colors.black.withValues(alpha: .3)
        : const Color(0xff203b30).withValues(alpha: .06),
    // Desktop feedback without Material's ripple: neutral washes for hover
    // and press.
    splashFactory: NoSplash.splashFactory,
    hoverColor: scheme.onSurface.withValues(alpha: .04),
    highlightColor: scheme.onSurface.withValues(alpha: .08),
    focusColor: scheme.primary.withValues(alpha: .12),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      shape: FloatingBorder(
        borderRadius: dialogBorderRadius,
        edge: surfaces.edge,
        light: surfaces.edgeLight,
      ),
    ),
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant,
      thickness: 1,
      space: 24,
    ),
    cardTheme: CardThemeData(
      margin: EdgeInsets.zero,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      color: scheme.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(borderRadius: panelBorderRadius),
    ),
    popupMenuTheme: _popupMenuTheme(menu),
    menuTheme: _menuTheme(menu),
    menuButtonTheme: _menuButtonTheme,
    listTileTheme: ListTileThemeData(
      shape: const RoundedRectangleBorder(borderRadius: controlBorderRadius),
      selectedColor: scheme.onPrimaryContainer,
      selectedTileColor: scheme.primaryContainer,
      iconColor: scheme.onSurfaceVariant,
    ),
    switchTheme: _switchTheme(scheme, accent),
    sliderTheme: _sliderTheme(scheme, accent),
    // Material's track is secondaryContainer, here coral's.
    progressIndicatorTheme: ProgressIndicatorThemeData(
      linearTrackColor: scheme.surfaceContainerHighest,
    ),
    inputDecorationTheme: _inputDecorationTheme(scheme),
    filledButtonTheme: _filledButtonTheme(scheme),
    outlinedButtonTheme: _outlinedButtonTheme(scheme),
    textButtonTheme: _textButtonTheme(scheme),
    iconButtonTheme: _iconButtonTheme(scheme),
    scrollbarTheme: _scrollbarTheme(scheme),
    chipTheme: _chipTheme(scheme),
    tabBarTheme: TabBarThemeData(
      labelColor: scheme.primary,
      unselectedLabelColor: scheme.onSurface,
      dividerColor: Colors.transparent,
    ),
    tooltipTheme: _tooltipTheme(scheme, menu.shadow),
  );
  return _withTypeScale(theme, scheme, accent, surfaces);
}

MelonSurfaces _surfaces(ColorScheme scheme) =>
    scheme.brightness == Brightness.dark
    ? MelonSurfaces(
        inset: const Color(0xff191e28),
        // Above the controls' surfaceContainerHigh fill.
        raised: scheme.surfaceContainerHighest,
        onRaised: scheme.primary,
        floating: scheme.surfaceContainerHigh,
        edge: Colors.white.withValues(alpha: .06),
        edgeLight: Colors.white.withValues(alpha: .1),
      )
    : MelonSurfaces(
        inset: const Color(0xfff3f5f4),
        raised: Colors.white,
        onRaised: scheme.primary,
        floating: scheme.surface,
        // Shadows carry the edge here: a hairline inside a dialog's rim
        // reads as a pale frame against the dimmed page.
        edge: Colors.transparent,
        edgeLight: Colors.transparent,
      );

ColorScheme _colorScheme(bool dark, Color accent) {
  final primaries = _primaryRoles(dark, accent);
  return ColorScheme.fromSeed(
    seedColor: mint,
    brightness: _brightness(dark),
  ).copyWith(
    primary: primaries.primary,
    onPrimary: primaries.onPrimary,
    primaryContainer: primaries.primaryContainer,
    onPrimaryContainer: primaries.onPrimaryContainer,
    secondary: coral,
    secondaryContainer: dark
        ? const Color(0xff483139)
        : const Color(0xfff8e5eb),
    onSecondaryContainer: dark
        ? const Color(0xffff8fa5)
        : const Color(0xffb54763),
    tertiary: dark ? const Color(0xffe0bd70) : const Color(0xff8f6103),
    // Gold, not the seed's blue, so attention containers read as one
    // colour; their text is about 7:1 on them.
    tertiaryContainer: dark ? const Color(0xff45391f) : const Color(0xfffceed5),
    onTertiaryContainer: dark
        ? const Color(0xffffd27a)
        : const Color(0xff6b4900),
    surface: dark ? const Color(0xff1e2430) : const Color(0xfffbfcfb),
    surfaceContainerLowest: dark
        ? const Color(0xff151922)
        : const Color(0xfffbfcfb),
    // Dark surfaces lighten one step per role, light ones darken.
    surfaceContainerLow: dark
        ? const Color(0xff222834)
        : const Color(0xfff6f8f6),
    surfaceContainer: dark ? const Color(0xff262d3a) : const Color(0xfff3f5f4),
    surfaceContainerHigh: dark
        ? const Color(0xff2b3442)
        : const Color(0xffeaf0ec),
    surfaceContainerHighest: dark
        ? const Color(0xff354052)
        : const Color(0xffdce3df),
    onSurface: dark ? const Color(0xffe7eef1) : const Color(0xff263833),
    onSurfaceVariant: dark ? const Color(0xffa0afb9) : const Color(0xff5c6864),
    outlineVariant: dark ? const Color(0xff354052) : const Color(0xffe1e8e3),
  );
}

Brightness _brightness(bool dark) => dark ? Brightness.dark : Brightness.light;

typedef _PrimaryRoles = ({
  Color primary,
  Color onPrimary,
  Color primaryContainer,
  Color onPrimaryContainer,
});

_PrimaryRoles _primaryRoles(bool dark, Color accent) {
  if (accent != mint) {
    final seeded = ColorScheme.fromSeed(
      seedColor: accent,
      brightness: _brightness(dark),
    );
    return (
      primary: seeded.primary,
      onPrimary: seeded.onPrimary,
      primaryContainer: seeded.primaryContainer,
      onPrimaryContainer: seeded.onPrimaryContainer,
    );
  }
  return dark
      ? (
          primary: mintOnDark,
          onPrimary: const Color(0xff123a2a),
          primaryContainer: const Color(0xff304f42),
          onPrimaryContainer: const Color(0xffcbefdc),
        )
      : (
          // Small text such as links, counts and ratings needs 4.5:1
          // on the page as well as on a panel; colours are adjusted in
          // OKLCH lightness only, keeping hue and chroma.
          primary: const Color(0xff007a5c),
          onPrimary: Colors.white,
          primaryContainer: const Color(0xffb8edd5),
          onPrimaryContainer: const Color(0xff164d39),
        );
}

typedef _MenuSurface = ({Color color, Color shadow, FloatingBorder shape});

PopupMenuThemeData _popupMenuTheme(_MenuSurface menu) => PopupMenuThemeData(
  color: menu.color,
  surfaceTintColor: Colors.transparent,
  elevation: 3,
  shadowColor: menu.shadow,
  shape: menu.shape,
);

// Menus are panels: items inset by Gap.xs keep controlBorderRadius,
// which is panelBorderRadius minus that inset.
MenuThemeData _menuTheme(_MenuSurface menu) => MenuThemeData(
  style: MenuStyle(
    backgroundColor: WidgetStatePropertyAll(menu.color),
    surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
    elevation: const WidgetStatePropertyAll(3),
    shadowColor: WidgetStatePropertyAll(menu.shadow),
    padding: const WidgetStatePropertyAll(EdgeInsets.all(Gap.xs)),
    shape: WidgetStatePropertyAll(menu.shape),
  ),
);

const _menuButtonTheme = MenuButtonThemeData(
  style: ButtonStyle(
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: controlBorderRadius),
    ),
  ),
);

// Fields are filled like the other controls on a panel, with no outline
// at rest; focused, a ring with a soft halo, in the error colour when the
// text is refused. The ring keeps its width while clear, so the text does
// not move when it shows.
InputDecorationTheme _inputDecorationTheme(ColorScheme scheme) =>
    InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: scheme.surfaceContainerHigh,
      // Ten, not twelve, keeps a field 36 high, level with the buttons.
      contentPadding: const EdgeInsets.symmetric(
        horizontal: Gap.md,
        vertical: 10,
      ),
      hintStyle: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
      border: WidgetStateInputBorder.resolveWith((states) {
        final focused = states.contains(WidgetState.focused);
        final tint = states.contains(WidgetState.error)
            ? scheme.error
            : focused
            ? scheme.primary
            : Colors.transparent;
        return FieldBorder(
          borderSide: BorderSide(color: tint),
          halo: focused ? tint.withValues(alpha: .18) : Colors.transparent,
        );
      }),
    );

FilledButtonThemeData _filledButtonTheme(
  ColorScheme scheme,
) => FilledButtonThemeData(
  style:
      FilledButton.styleFrom(
        backgroundColor: scheme.primaryContainer,
        foregroundColor: scheme.onPrimaryContainer,
        minimumSize: const Size(64, 36),
        padding: const EdgeInsets.symmetric(
          horizontal: Gap.lg,
          vertical: Gap.sm,
        ),
        textStyle: appFont.copyWith(fontSize: 13, fontWeight: FontWeight.w700),
        shape: const RoundedRectangleBorder(borderRadius: controlBorderRadius),
      ).copyWith(
        side: focusRing(scheme),
        backgroundBuilder: pressedLabel(PressDepth.control),
      ),
);

OutlinedButtonThemeData _outlinedButtonTheme(
  ColorScheme scheme,
) => OutlinedButtonThemeData(
  style:
      OutlinedButton.styleFrom(
        foregroundColor: scheme.onSurface,
        backgroundColor: scheme.surface,
        shape: const RoundedRectangleBorder(borderRadius: controlBorderRadius),
        minimumSize: const Size(64, 36),
        padding: const EdgeInsets.symmetric(
          horizontal: Gap.lg,
          vertical: Gap.sm,
        ),
        textStyle: appFont.copyWith(fontSize: 13, fontWeight: FontWeight.w700),
      ).copyWith(
        side: focusRing(scheme, BorderSide(color: scheme.outlineVariant)),
        backgroundBuilder: pressedLabel(PressDepth.control),
      ),
);

TextButtonThemeData _textButtonTheme(ColorScheme scheme) => TextButtonThemeData(
  style:
      TextButton.styleFrom(
        shape: const RoundedRectangleBorder(borderRadius: controlBorderRadius),
        // Bold CJK at 12 px fills in dense strokes; links stay Regular.
        textStyle: appFont.copyWith(fontSize: 13, fontWeight: FontWeight.w400),
      ).copyWith(
        side: focusRing(scheme),
        backgroundBuilder: pressedLabel(PressDepth.control),
      ),
);

// Icon buttons take the rounded square of the other controls, so their
// hover and keyboard focus fit the title bar and toolbars.
IconButtonThemeData _iconButtonTheme(ColorScheme scheme) => IconButtonThemeData(
  style: ButtonStyle(
    side: focusRing(scheme),
    shape: const WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: controlBorderRadius),
    ),
    backgroundBuilder: pressedLabel(PressDepth.icon),
  ),
);

// A switch is on in the accent, as progress is; its knob stays white.
SwitchThemeData _switchTheme(ColorScheme scheme, Color accent) =>
    SwitchThemeData(
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? accent
            : scheme.surfaceContainerHighest,
      ),
      thumbColor: const WidgetStatePropertyAll(Colors.white),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    );

// A thin track filled in the accent, as progress is, under a raised knob.
SliderThemeData _sliderTheme(ColorScheme scheme, Color accent) =>
    SliderThemeData(
      trackHeight: 4,
      activeTrackColor: accent,
      inactiveTrackColor: scheme.surfaceContainerHighest,
      disabledActiveTrackColor: scheme.onSurface.withValues(alpha: .3),
      disabledInactiveTrackColor: scheme.onSurface.withValues(alpha: .1),
      thumbColor: Colors.white,
      disabledThumbColor: scheme.surfaceContainerHighest,
      overlayColor: accent.withValues(alpha: .14),
      activeTickMarkColor: Colors.white.withValues(alpha: .7),
      inactiveTickMarkColor: scheme.onSurfaceVariant.withValues(alpha: .45),
      thumbShape: const SliderKnob(),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
      tickMarkShape: const RoundSliderTickMarkShape(tickMarkRadius: 1.5),
    );

ScrollbarThemeData _scrollbarTheme(ColorScheme scheme) => ScrollbarThemeData(
  thickness: const WidgetStatePropertyAll(6),
  radius: const Radius.circular(3),
  thumbColor: WidgetStateProperty.resolveWith(
    (states) => scheme.onSurface.withValues(
      alpha: states.contains(WidgetState.dragged)
          ? .4
          : states.contains(WidgetState.hovered)
          ? .3
          : .18,
    ),
  ),
);

ChipThemeData _chipTheme(ColorScheme scheme) => ChipThemeData(
  backgroundColor: scheme.surface,
  selectedColor: scheme.primaryContainer,
  side: BorderSide.none,
  shape: const RoundedRectangleBorder(borderRadius: badgeBorderRadius),
  labelStyle: appFont.copyWith(
    fontSize: 12,
    color: scheme.onSurface,
    fontWeight: FontWeight.w400,
  ),
  padding: const EdgeInsets.symmetric(horizontal: Gap.sm, vertical: Gap.xs),
  showCheckmark: false,
);

// Hints wait for the pointer to rest instead of flashing up while it
// passes over toolbars; once one shows, its neighbours show at once.
TooltipThemeData _tooltipTheme(ColorScheme scheme, Color shadow) =>
    TooltipThemeData(
      waitDuration: const Duration(milliseconds: 500),
      padding: const EdgeInsets.symmetric(horizontal: Gap.sm, vertical: Gap.xs),
      decoration: BoxDecoration(
        color: scheme.inverseSurface,
        borderRadius: badgeBorderRadius,
        boxShadow: [
          BoxShadow(color: shadow, blurRadius: 8, offset: const Offset(0, 2)),
        ],
      ),
      textStyle: appFont.copyWith(
        fontSize: 12,
        height: 1.4,
        color: scheme.onInverseSurface,
      ),
    );

ThemeData _withTypeScale(
  ThemeData theme,
  ColorScheme scheme,
  Color accent,
  MelonSurfaces surfaces,
) {
  final dark = scheme.brightness == Brightness.dark;
  final textTheme = theme.textTheme.apply(
    bodyColor: scheme.onSurface,
    displayColor: scheme.onSurface,
  );
  return theme.copyWith(
    extensions: [
      surfaces,
      MelonAccent(
        accent: accent,
        navigation: LinearGradient(
          colors: [
            Color.lerp(scheme.primaryContainer, scheme.surface, .4)!,
            Color.lerp(scheme.primaryContainer, scheme.surface, .6)!,
          ],
        ),
        onNavigation: scheme.onPrimaryContainer,
        lampColor: dark
            ? mixOklab(accent, const Color(0xffd6d0c7), .22)
            : mixOklab(accent, const Color(0xffbab5ad), .26),
        lampStrength: dark ? .6 : 1,
      ),
    ],
    badgeTheme: BadgeThemeData(
      largeSize: 24,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      textStyle: textTheme.bodyMedium!.copyWith(
        fontSize: 11,
        fontWeight: FontWeight.w700,
      ),
    ),
    textTheme: textTheme.copyWith(
      headlineSmall: textTheme.headlineSmall!.copyWith(
        fontSize: 24,
        fontWeight: FontWeight.w700,
        height: 1.25,
      ),
      titleLarge: textTheme.titleLarge!.copyWith(
        fontSize: 22,
        fontWeight: FontWeight.w700,
      ),
      titleMedium: textTheme.bodyMedium!.copyWith(
        fontSize: 17,
        fontWeight: FontWeight.w700,
      ),
      titleSmall: textTheme.bodyMedium!.copyWith(
        fontSize: 13,
        fontWeight: FontWeight.w700,
      ),
      bodySmall: textTheme.bodyMedium!.copyWith(
        fontSize: 12,
        color: scheme.onSurfaceVariant,
      ),
    ),
  );
}
