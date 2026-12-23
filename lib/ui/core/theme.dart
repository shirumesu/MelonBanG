import 'dart:math' as math;

import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';

import 'field_border.dart';
import 'floating_surface.dart';
import 'palette.dart';
import 'press.dart';
import 'skin.dart';
import 'slider_knob.dart';
import 'tokens.dart';

export 'palette.dart' show mint;
export 'tokens.dart';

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

/// Shade in the light theme: a green cast lifts it off the grey-green page.
const shadowTint = Color(0xff1e322a);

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
  BoxShadow(color: shadowTint.withValues(alpha: .2), spreadRadius: .5),
  BoxShadow(
    color: shadowTint.withValues(alpha: .05),
    blurRadius: 2,
    offset: const Offset(0, 1),
  ),
  BoxShadow(
    color: shadowTint.withValues(alpha: .05),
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
    color: shadowTint.withValues(alpha: .09),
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
  final base = dark ? Colors.black : shadowTint;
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
    lightPalette,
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
    color: shadowTint.withValues(alpha: .16),
    blurRadius: 1.5,
    offset: const Offset(0, 1),
  ),
  BoxShadow(
    color: shadowTint.withValues(alpha: .08),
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
/// such as 重试 beside a failure: as high as its words, tight sides.
final ButtonStyle compactTextButtonStyle = TextButton.styleFrom(
  minimumSize: const Size(0, ControlHeight.compact),
  padding: const EdgeInsets.symmetric(horizontal: Gap.sm),
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  visualDensity: VisualDensity.compact,
);

/// A text button [Gap.xs] inside a filled box of [controlBorderRadius], such
/// as 重试 in an issue banner; its highlight follows the box's corner and its
/// words end [Gap.md] from the box's edge.
final ButtonStyle insetTextButtonStyle = TextButton.styleFrom(
  padding: const EdgeInsets.symmetric(horizontal: Gap.sm),
  shape: RoundedRectangleBorder(
    borderRadius: insetRadius(controlBorderRadius, Gap.xs),
  ),
);

/// The confirming [FilledButton] of something that cannot be undone, such as
/// deleting files.
ButtonStyle destructiveButtonStyle(ColorScheme scheme) =>
    FilledButton.styleFrom(
      backgroundColor: scheme.error,
      foregroundColor: scheme.onError,
    );

/// The [TextButton] that starts something undone only with effort, such as
/// deleting a comment, beside the buttons that do not.
ButtonStyle destructiveTextButtonStyle(ColorScheme scheme) =>
    TextButton.styleFrom(foregroundColor: scheme.error);

/// The theme last built for each brightness: the window rebuilds on every
/// service change and must not build an identical theme each time.
final _themes = <bool, ({Color accent, SkinLook? skin, ThemeData theme})>{};

/// The application theme. [accent] seeds the primary roles; the one its
/// palette is tuned for keeps the hand-tuned values, other colours take
/// Material's tones while surfaces stay as they are. [skin] brings a palette
/// of its own.
ThemeData appTheme(bool dark, {Color accent = mint, SkinLook? skin}) {
  final saved = _themes[dark];
  if (saved != null && saved.accent == accent && saved.skin == skin) {
    return saved.theme;
  }
  final theme = _appTheme(dark, accent, skin);
  _themes[dark] = (accent: accent, skin: skin, theme: theme);
  return theme;
}

ThemeData _appTheme(bool dark, Color accent, SkinLook? skin) {
  final palette = dark
      ? skin?.dark ?? darkPalette
      : skin?.light ?? lightPalette;
  final scheme = _colorScheme(dark, accent, palette);
  final surfaces = _surfaces(scheme, palette);
  final menu = (
    color: surfaces.floating,
    shadow: Colors.black.withValues(alpha: dark ? .3 : .16),
    shape: FloatingBorder(edge: surfaces.edge, light: surfaces.edgeLight),
  );
  final theme = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: palette.page,
    fontFamily: appFont.fontFamily,
    fontFamilyFallback: appFont.fontFamilyFallback,
    // A green cast lifts the light theme's shadows off its grey-green page;
    // on the dark blue-grey one only black reads as shade.
    shadowColor: dark
        ? Colors.black.withValues(alpha: .3)
        : shadowTint.withValues(alpha: .06),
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
      thickness: Stroke.hairline,
      space: Stroke.hairline,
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
      contentPadding: const EdgeInsets.symmetric(horizontal: Gap.md),
      horizontalTitleGap: Gap.sm,
      shape: const RoundedRectangleBorder(borderRadius: controlBorderRadius),
      selectedColor: scheme.onPrimaryContainer,
      selectedTileColor: scheme.primaryContainer,
      iconColor: scheme.onSurfaceVariant,
    ),
    switchTheme: _switchTheme(scheme, accent),
    sliderTheme: _sliderTheme(scheme, accent, skin?.knob),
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

MelonSurfaces _surfaces(ColorScheme scheme, MelonPalette palette) =>
    scheme.brightness == Brightness.dark
    ? MelonSurfaces(
        inset: palette.inset,
        // Above the controls' surfaceContainerHigh fill.
        raised: scheme.surfaceContainerHighest,
        onRaised: scheme.primary,
        floating: scheme.surfaceContainerHigh,
        edge: Colors.white.withValues(alpha: .06),
        edgeLight: Colors.white.withValues(alpha: .1),
      )
    : MelonSurfaces(
        inset: palette.inset,
        raised: Colors.white,
        onRaised: scheme.primary,
        floating: scheme.surface,
        // Shadows carry the edge here: a hairline inside a dialog's rim
        // reads as a pale frame against the dimmed page.
        edge: Colors.transparent,
        edgeLight: Colors.transparent,
      );

ColorScheme _colorScheme(bool dark, Color accent, MelonPalette palette) {
  final primaries = _primaryRoles(dark, accent, palette);
  return ColorScheme.fromSeed(
    seedColor: mint,
    brightness: _brightness(dark),
  ).copyWith(
    primary: primaries.primary,
    onPrimary: primaries.onPrimary,
    primaryContainer: primaries.primaryContainer,
    onPrimaryContainer: primaries.onPrimaryContainer,
    secondary: coral,
    secondaryContainer: palette.secondaryContainer,
    onSecondaryContainer: palette.onSecondaryContainer,
    tertiary: palette.tertiary,
    tertiaryContainer: palette.tertiaryContainer,
    onTertiaryContainer: palette.onTertiaryContainer,
    surface: palette.panel,
    surfaceContainerLowest: dark ? palette.page : palette.panel,
    surfaceContainerLow: palette.surfaceLow,
    surfaceContainer: palette.surface,
    surfaceContainerHigh: palette.surfaceHigh,
    surfaceContainerHighest: palette.surfaceHighest,
    onSurface: palette.ink,
    onSurfaceVariant: palette.inkMuted,
    outlineVariant: palette.line,
  );
}

Brightness _brightness(bool dark) => dark ? Brightness.dark : Brightness.light;

typedef _PrimaryRoles = ({
  Color primary,
  Color onPrimary,
  Color primaryContainer,
  Color onPrimaryContainer,
});

_PrimaryRoles _primaryRoles(bool dark, Color accent, MelonPalette palette) {
  if (accent == palette.accent) {
    return (
      primary: palette.primary,
      onPrimary: palette.onPrimary,
      primaryContainer: palette.primaryContainer,
      onPrimaryContainer: palette.onPrimaryContainer,
    );
  }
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

final _menuButtonTheme = MenuButtonThemeData(
  style: ButtonStyle(
    textStyle: WidgetStatePropertyAll(appFont.merge(TextRole.body)),
    shape: const WidgetStatePropertyAll(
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
      contentPadding: const EdgeInsets.all(Gap.md),
      hintStyle: TextRole.body.copyWith(color: scheme.onSurfaceVariant),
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

FilledButtonThemeData _filledButtonTheme(ColorScheme scheme) =>
    FilledButtonThemeData(
      style:
          FilledButton.styleFrom(
            backgroundColor: scheme.primaryContainer,
            foregroundColor: scheme.onPrimaryContainer,
            minimumSize: const Size(64, ControlHeight.regular),
            padding: const EdgeInsets.symmetric(
              horizontal: Gap.lg,
              vertical: Gap.sm,
            ),
            textStyle: appFont.merge(TextRole.bodyStrong),
            shape: const RoundedRectangleBorder(
              borderRadius: controlBorderRadius,
            ),
          ).copyWith(
            side: focusRing(scheme),
            backgroundBuilder: pressedLabel(PressDepth.control, solid: true),
          ),
    );

OutlinedButtonThemeData _outlinedButtonTheme(ColorScheme scheme) =>
    OutlinedButtonThemeData(
      style:
          OutlinedButton.styleFrom(
            foregroundColor: scheme.onSurface,
            backgroundColor: scheme.surface,
            shape: const RoundedRectangleBorder(
              borderRadius: controlBorderRadius,
            ),
            minimumSize: const Size(64, ControlHeight.regular),
            padding: const EdgeInsets.symmetric(
              horizontal: Gap.lg,
              vertical: Gap.sm,
            ),
            textStyle: appFont.merge(TextRole.bodyStrong),
          ).copyWith(
            side: focusRing(scheme, BorderSide(color: scheme.outlineVariant)),
            backgroundBuilder: pressedLabel(PressDepth.control, solid: true),
          ),
    );

TextButtonThemeData _textButtonTheme(ColorScheme scheme) => TextButtonThemeData(
  style:
      TextButton.styleFrom(
        // As wide as its words: a least width would leave a short label such
        // as 清除 away from the edge that longer ones end on.
        minimumSize: const Size(0, ControlHeight.regular),
        shape: const RoundedRectangleBorder(borderRadius: controlBorderRadius),
        // Bold CJK at 12 px fills in dense strokes; links stay Regular.
        textStyle: appFont.merge(TextRole.body),
        // The same at both ends with an icon too, so its words end where
        // those of the button without one do.
        padding: const EdgeInsets.symmetric(
          horizontal: Gap.md,
          vertical: Gap.sm,
        ),
      ).copyWith(
        side: focusRing(scheme),
        backgroundBuilder: pressedLabel(PressDepth.control),
      ),
);

// Icon buttons take the rounded square of the other controls, so their
// hover and keyboard focus fit the title bar and toolbars.
IconButtonThemeData _iconButtonTheme(ColorScheme scheme) => IconButtonThemeData(
  style: ButtonStyle(
    iconSize: const WidgetStatePropertyAll(IconSize.large),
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
SliderThemeData _sliderTheme(
  ColorScheme scheme,
  Color accent,
  KnobFace? knob,
) => SliderThemeData(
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
  thumbShape: SliderKnob(face: knob),
  overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
  tickMarkShape: const RoundSliderTickMarkShape(tickMarkRadius: 1.5),
);

ScrollbarThemeData _scrollbarTheme(ColorScheme scheme) => ScrollbarThemeData(
  // Thicker under the pointer, where it is there to be grabbed.
  thickness: WidgetStateProperty.resolveWith(
    (states) =>
        states.contains(WidgetState.dragged) ||
            states.contains(WidgetState.hovered)
        ? 9
        : 6,
  ),
  radius: const Radius.circular(5),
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
    fontSize: FontSize.small,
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
        fontSize: FontSize.small,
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
      padding: const EdgeInsets.symmetric(horizontal: Gap.sm, vertical: Gap.xs),
      textStyle: textTheme.bodyMedium!.merge(TextRole.caption),
    ),
    textTheme: textTheme.copyWith(
      headlineSmall: textTheme.headlineSmall!.copyWith(
        fontSize: FontSize.headline,
        fontWeight: FontWeight.w700,
        height: 1.25,
      ),
      titleLarge: textTheme.titleLarge!.copyWith(
        fontSize: FontSize.page,
        fontWeight: FontWeight.w700,
      ),
      titleMedium: textTheme.bodyMedium!.copyWith(
        fontSize: FontSize.title,
        fontWeight: FontWeight.w700,
      ),
      titleSmall: textTheme.bodyMedium!.merge(TextRole.bodyStrong),
      // Material types fields and list tiles in this one.
      bodyLarge: textTheme.bodyMedium!.copyWith(
        fontSize: FontSize.body,
        height: 20 / FontSize.body,
        letterSpacing: .25,
      ),
      bodyMedium: textTheme.bodyMedium!.copyWith(fontSize: FontSize.prose),
      bodySmall: textTheme.bodyMedium!.copyWith(
        fontSize: FontSize.small,
        color: scheme.onSurfaceVariant,
      ),
    ),
  );
}
