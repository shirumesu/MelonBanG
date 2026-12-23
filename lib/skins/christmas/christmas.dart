import 'package:material_ui/material_ui.dart';

import '../../ui/core/palette.dart';
import '../../ui/core/skin.dart';
import 'christmas_skin.dart';
import 'options.dart';
import 'small_parts.dart';

/// Christmas: evergreen on a wintry blue, with snow that lies on the
/// interface, lights along the top and mist on the glass. Red is kept for
/// small ornaments, where it says nothing about failures.
final christmas = SkinLook(
  id: 'christmas',
  name: '圣诞主题',
  icon: Icons.ac_unit_rounded,
  light: _light,
  dark: _dark,
  options: ChristmasOptions.all,
  wear: ChristmasSkin.new,
  knob: paintEngraving,
  progress: (height) => height < 3 ? null : paintCane,
);

const _evergreen = Color(0xff1c8a68);

const _light = MelonPalette(
  accent: _evergreen,
  primary: Color(0xff0b6b4f),
  onPrimary: Colors.white,
  primaryContainer: Color(0xffbfe6d3),
  onPrimaryContainer: Color(0xff124a37),
  secondaryContainer: Color(0xfffae4e5),
  onSecondaryContainer: Color(0xffa82f45),
  tertiary: Color(0xff85590a),
  tertiaryContainer: Color(0xfffaedd3),
  onTertiaryContainer: Color(0xff674600),
  page: Color(0xffdbe7e8),
  panel: Color(0xfffcfdfc),
  inset: Color(0xffeef4f1),
  surfaceLow: Color(0xfff6faf8),
  surface: Color(0xffeef4f2),
  surfaceHigh: Color(0xffe4eee9),
  surfaceHighest: Color(0xffd3e0da),
  ink: Color(0xff1f3630),
  inkMuted: Color(0xff4d5d58),
  line: Color(0xffdbe6e1),
);

const _dark = MelonPalette(
  accent: _evergreen,
  primary: Color(0xff7adbb6),
  onPrimary: Color(0xff0c3224),
  primaryContainer: Color(0xff23503f),
  onPrimaryContainer: Color(0xffcff2e1),
  secondaryContainer: Color(0xff482b33),
  onSecondaryContainer: Color(0xffff8c9c),
  tertiary: Color(0xffebc675),
  tertiaryContainer: Color(0xff43381f),
  onTertiaryContainer: Color(0xffffd98c),
  page: Color(0xff0f1a1e),
  panel: Color(0xff18262b),
  inset: Color(0xff121e22),
  surfaceLow: Color(0xff1c2c32),
  surface: Color(0xff203137),
  surfaceHigh: Color(0xff25373c),
  surfaceHighest: Color(0xff30444a),
  ink: Color(0xffe8f0ee),
  inkMuted: Color(0xffa5b6b5),
  line: Color(0xff2a3c41),
);
