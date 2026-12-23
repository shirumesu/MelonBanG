import 'package:material_ui/material_ui.dart';

/// The base colours of one brightness, by role; the theme derives every
/// other colour from them. A skin brings its own pair.
@immutable
class MelonPalette {
  const MelonPalette({
    required this.accent,
    required this.primary,
    required this.onPrimary,
    required this.primaryContainer,
    required this.onPrimaryContainer,
    required this.secondaryContainer,
    required this.onSecondaryContainer,
    required this.tertiary,
    required this.tertiaryContainer,
    required this.onTertiaryContainer,
    required this.page,
    required this.panel,
    required this.inset,
    required this.surfaceLow,
    required this.surface,
    required this.surfaceHigh,
    required this.surfaceHighest,
    required this.ink,
    required this.inkMuted,
    required this.line,
  });

  /// The accent the primary roles below are tuned for by hand; any other
  /// accent takes Material's tones instead.
  final Color accent;
  final Color primary;
  final Color onPrimary;
  final Color primaryContainer;
  final Color onPrimaryContainer;
  final Color secondaryContainer;
  final Color onSecondaryContainer;
  final Color tertiary;
  final Color tertiaryContainer;
  final Color onTertiaryContainer;

  /// The window behind the panels.
  final Color page;
  final Color panel;

  /// A trough sunk into a panel.
  final Color inset;

  /// Fills on a panel, each a step further from it: dark ones lighten,
  /// light ones darken. [surfaceHigh] fills controls, [surfaceHighest]
  /// tracks.
  final Color surfaceLow;
  final Color surface;
  final Color surfaceHigh;
  final Color surfaceHighest;
  final Color ink;
  final Color inkMuted;
  final Color line;
}

const mint = Color(0xff22b388);
const mintOnDark = Color(0xff73d7b2);

const lightPalette = MelonPalette(
  accent: mint,
  // Small text such as links, counts and ratings needs 4.5:1 on the page as
  // well as on a panel; colours are adjusted in OKLCH lightness only,
  // keeping hue and chroma.
  primary: Color(0xff007a5c),
  onPrimary: Colors.white,
  primaryContainer: Color(0xffb8edd5),
  onPrimaryContainer: Color(0xff164d39),
  secondaryContainer: Color(0xfff8e5eb),
  onSecondaryContainer: Color(0xffb54763),
  tertiary: Color(0xff8f6103),
  // Gold, not the seed's blue, so attention containers read as one colour;
  // their text is about 7:1 on them.
  tertiaryContainer: Color(0xfffceed5),
  onTertiaryContainer: Color(0xff6b4900),
  page: Color(0xfff3f5f4),
  panel: Color(0xfffbfcfb),
  inset: Color(0xfff3f5f4),
  surfaceLow: Color(0xfff6f8f6),
  surface: Color(0xfff3f5f4),
  surfaceHigh: Color(0xffeaf0ec),
  surfaceHighest: Color(0xffdce3df),
  ink: Color(0xff263833),
  inkMuted: Color(0xff5c6864),
  line: Color(0xffe1e8e3),
);

const darkPalette = MelonPalette(
  accent: mint,
  primary: mintOnDark,
  onPrimary: Color(0xff123a2a),
  primaryContainer: Color(0xff304f42),
  onPrimaryContainer: Color(0xffcbefdc),
  secondaryContainer: Color(0xff483139),
  onSecondaryContainer: Color(0xffff8fa5),
  tertiary: Color(0xffe0bd70),
  tertiaryContainer: Color(0xff45391f),
  onTertiaryContainer: Color(0xffffd27a),
  page: Color(0xff151922),
  panel: Color(0xff1e2430),
  inset: Color(0xff191e28),
  surfaceLow: Color(0xff222834),
  surface: Color(0xff262d3a),
  surfaceHigh: Color(0xff2b3442),
  surfaceHighest: Color(0xff354052),
  ink: Color(0xffe7eef1),
  inkMuted: Color(0xffa0afb9),
  line: Color(0xff354052),
);
