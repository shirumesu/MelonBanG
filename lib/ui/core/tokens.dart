import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

// Measures by purpose; docs/design/foundations.md says how to use them.

const titleBarHeight = 44.0;
const sidebarWidth = 208.0;
const homeSideColumnWidth = 336.0;

const pageGutter = 24.0;

const double pageFoot = Gap.xxl;

/// What a page's content needs for its side column to stand beside the rest.
const twoColumnWidth = 860.0;

const double twoColumnPageWidth = twoColumnWidth + 2 * pageGutter;

abstract final class Gap {
  static const xxs = 2.0;
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
}

const double panelInset = Gap.lg;

const double heroInset = Gap.xl;

const double dialogInset = Gap.xl;

abstract final class FontSize {
  /// Rounded Chinese strokes crowd at this size, so sentences take [small].
  static const caption = 11.0;
  static const small = 12.0;
  static const body = 13.0;
  static const prose = 14.0;
  static const emphasis = 15.0;
  static const title = 17.0;
  static const page = 22.0;
  static const headline = 24.0;
}

/// Without a colour, so they take that of what holds them; the theme's text
/// styles are the same sizes in the page's colours.
abstract final class TextRole {
  static const body = TextStyle(fontSize: FontSize.body);

  /// The heading of a panel, or the name of a row among smaller text.
  static const bodyStrong = TextStyle(
    fontSize: FontSize.body,
    fontWeight: FontWeight.w700,
  );

  /// The one name a card or a dialog is about.
  static const emphasis = TextStyle(
    fontSize: FontSize.emphasis,
    fontWeight: FontWeight.w700,
  );

  static const caption = TextStyle(
    fontSize: FontSize.caption,
    fontWeight: FontWeight.w700,
  );
}

const tabularFigures = [FontFeature.tabularFigures()];

/// A style that replaces a widget's whole text style, as button label styles
/// do, starts from this: a bare [TextStyle] there renders in the system font.
const appFont = TextStyle(
  fontFamily: 'Resource Han Rounded',
  fontFamilyFallback: ['Microsoft YaHei UI', 'PingFang SC'],
);

abstract final class IconSize {
  /// In a line of text, or a badge.
  static const inline = 14.0;

  /// In a compact control or beside small text.
  static const small = 16.0;

  /// In a button or a field.
  static const control = 18.0;

  /// At either end of a row.
  static const row = 20.0;

  /// Alone in a full-size icon button.
  static const large = 24.0;
}

/// As a button's least height, it comes out 8 less in the desktop's compact
/// density.
abstract final class ControlHeight {
  static const regular = 36.0;
  static const small = 32.0;
  static const compact = 28.0;
}

/// Covers in lists; posters size themselves by their grid.
abstract final class CoverSize {
  static const row = Size(40, 56);
  static const compact = Size(34, 46);
  static const mini = Size(30, 42);
}

abstract final class Stroke {
  static const hairline = 1.0;

  /// The outline of a small mark, such as a check box or an episode cell.
  static const mark = 1.5;

  /// Around what has the focus or is being played.
  static const ring = 2.0;
}

abstract final class Dim {
  static const disabled = .38;

  /// Results that newer ones are about to replace.
  static const stale = .45;
}

/// Heat and what is new: today, the present moment, the month it began.
const coral = Color(0xffff6b81);

/// Ratings and ranks.
const gold = Color(0xffffb83d);

/// What kind of thing it is: the platform, special episodes, counts.
const sky = Color(0xff8bbcf6);

/// Topics, and what is done with.
const grape = Color(0xffb6a4f0);

const posterBorderRadius = BorderRadius.all(Radius.circular(8));
const panelBorderRadius = BorderRadius.all(Radius.circular(12));
const controlBorderRadius = BorderRadius.all(Radius.circular(8));
const badgeBorderRadius = BorderRadius.all(Radius.circular(6));

const dialogBorderRadius = BorderRadius.all(Radius.circular(16));

const tightBorderRadius = BorderRadius.all(Radius.circular(4));

const pillBorderRadius = BorderRadius.all(Radius.circular(999));

/// The corner of something [padding] inside [outer], so both share a centre.
BorderRadius insetRadius(BorderRadius outer, double padding) =>
    BorderRadius.all(Radius.circular(math.max(4, outer.topLeft.x - padding)));
