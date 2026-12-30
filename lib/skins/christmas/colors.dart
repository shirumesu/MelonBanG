import 'package:material_ui/material_ui.dart';

/// The skin's own colours in each brightness, beside its two palettes.
enum ChristmasColors {
  light(
    snow: Color(0xffffffff),
    snowShade: Color(0xffa9c6cf),
    flake: Color(0xffedf5f8),
    falling: Color(0xff9cc4d0),
    crystal: Color(0xff4f9db3),
    frost: Color(0x857fb4c6),
    wire: Color(0xff2c5a49),
    socket: Color(0xff1f4a3b),
    bulbOff: Color(0xff9db1ab),
    glow: .28,
    sky: Color(0xffcfe2ea),
    farHill: Color(0xffdfecf1),
    nearHill: Color(0xfff0f7f9),
    farFir: Color(0xffa9c9d1),
    nearFir: Color(0xff93bbb6),
    moon: Color(0xffffffff),
    lamplight: Color(0x4dffd48a),
    mist: Color(0xccf6fafb),
  ),
  dark(
    snow: Color(0xfff1f7f9),
    snowShade: Color(0xff8fb0bf),
    flake: Color(0xfff1f7f9),
    falling: Color(0xffe9f4f8),
    crystal: Color(0xffe9f7fb),
    frost: Color(0x4da9d3e0),
    wire: Color(0xff3f6a5a),
    socket: Color(0xff2b5145),
    bulbOff: Color(0xff33454a),
    glow: .4,
    sky: Color(0xff102129),
    farHill: Color(0xff22353d),
    nearHill: Color(0xff2b464f),
    farFir: Color(0xff2f4b53),
    nearFir: Color(0xff34605a),
    moon: Color(0x40bfe0ea),
    lamplight: Color(0x38ffc879),
    mist: Color(0x33bfd5dd),
  );

  const ChristmasColors({
    required this.snow,
    required this.snowShade,
    required this.flake,
    required this.falling,
    required this.crystal,
    required this.frost,
    required this.wire,
    required this.socket,
    required this.bulbOff,
    required this.glow,
    required this.sky,
    required this.farHill,
    required this.nearHill,
    required this.farFir,
    required this.nearFir,
    required this.moon,
    required this.lamplight,
    required this.mist,
  });

  final Color snow;

  /// Under the snow and round a flake, so both show on a white panel.
  final Color snowShade;

  /// A falling flake: tinted enough to be seen before a white panel.
  final Color flake;

  /// Crystals among the falling flakes.
  final Color falling;

  /// What a click throws up.
  final Color crystal;

  /// Crystals on the glass at their strongest.
  final Color frost;
  final Color wire;
  final Color socket;
  final Color bulbOff;

  /// How strongly a bulb lights what is round it.
  final double glow;

  /// Outside the sidebar's window; darker than the mist on its glass.
  final Color sky;
  final Color farHill;
  final Color nearHill;
  final Color farFir;
  final Color nearFir;

  /// The glow in the sky, and that of the fir's lights on the snow.
  final Color moon;
  final Color lamplight;

  /// Moisture on the glass at its thickest.
  final Color mist;

  static ChristmasColors of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;

  static const bulbs = [
    Color(0xffe0364d),
    Color(0xffffc044),
    Color(0xff35b98d),
    Color(0xfffff1d0),
    Color(0xff58a6d8),
  ];
  static const cane = Color(0xffc7283f);

  /// Of a bauble, and the cap it hangs by.
  static const glass = Color(0xff1f8f68);
  static const gold = Color(0xffe0ae4a);

  /// The crystal on a white knob, whatever the theme.
  static const engraving = Color(0xff4a9db5);
}
