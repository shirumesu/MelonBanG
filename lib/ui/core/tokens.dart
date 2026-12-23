import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

// Every measure of the interface, named by what it is for. Pages take their
// values from here; one that is missing gets a role here first, or joins one
// that exists. Colours that follow the theme are in theme.dart, those over
// the video in overlay_glass.dart, durations and curves in motion.dart. The
// design spec's foundations.md explains their use.

const titleBarHeight = 44.0;
const sidebarWidth = 208.0;
const homeSideColumnWidth = 336.0;

/// The space at both sides of a page.
const pageGutter = 24.0;

/// The space under a page's last block.
const double pageFoot = Gap.xxl;

/// What a page's content needs for its side column to stand beside the rest.
const twoColumnWidth = 860.0;

/// The width of a page whose content is [twoColumnWidth] wide.
const double twoColumnPageWidth = twoColumnWidth + 2 * pageGutter;

/// The spacing scale. Things that belong together stand closer than the
/// groups they form.
abstract final class Gap {
  /// Between the lines of one label.
  static const xxs = 2.0;
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
}

/// From a panel's edge to its content, and from the ends of a full-width row
/// to what it shows; no wider than the gap between panels.
const double panelInset = Gap.lg;

/// The same for the panel a page opens with, which holds a large cover.
const double heroInset = Gap.xl;

/// The same for a dialog or a drawer.
const double dialogInset = Gap.xl;

/// The type scale. Sizes outside it are not used; bold (700) is for titles
/// and headings only, never for text at [small] or below.
abstract final class FontSize {
  /// Numbers, key caps and badges of a word or two only: rounded Chinese
  /// strokes crowd at this size, so sentences and labels take [small].
  static const caption = 11.0;
  static const small = 12.0;
  static const body = 13.0;

  /// Text read as sentences, and the default where nothing else is said.
  static const prose = 14.0;
  static const emphasis = 15.0;
  static const title = 17.0;
  static const page = 22.0;
  static const headline = 24.0;
}

/// Text styles without a colour, so they take that of what holds them; the
/// theme's text styles are the same sizes in the page's colours.
abstract final class TextRole {
  /// What a control or a row says.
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

  /// A number or a word in a badge.
  static const caption = TextStyle(
    fontSize: FontSize.caption,
    fontWeight: FontWeight.w700,
  );
}

/// Digits of one width, for numbers that change or stand in a column.
const tabularFigures = [FontFeature.tabularFigures()];

/// The interface typeface. A style that replaces a widget's whole text style,
/// as button and chip label styles do, starts from it; a bare [TextStyle]
/// there renders in the system font.
const appFont = TextStyle(
  fontFamily: 'Resource Han Rounded',
  fontFamilyFallback: ['Microsoft YaHei UI', 'PingFang SC'],
);

/// Icon sizes, by what the icon stands in.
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

/// Heights of buttons, fields and segmented controls; those side by side
/// share one. A button takes it as its least height, of which the desktop's
/// compact density leaves 8 less.
abstract final class ControlHeight {
  static const regular = 36.0;

  /// In a toolbar or a panel's heading.
  static const small = 32.0;

  /// Inside a row or a card.
  static const compact = 28.0;
}

/// Covers in lists; posters size themselves by their grid.
abstract final class CoverSize {
  static const row = Size(40, 56);
  static const compact = Size(34, 46);
  static const mini = Size(30, 42);
}

/// Widths of drawn lines.
abstract final class Stroke {
  static const hairline = 1.0;

  /// The outline of a small mark, such as a check box or an episode cell.
  static const mark = 1.5;

  /// Around what has the focus or is being played.
  static const ring = 2.0;
}

/// Opacities of what still shows but is not to be used or trusted.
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

/// Dialogs and drawers: a step rounder than the panels they float over.
const dialogBorderRadius = BorderRadius.all(Radius.circular(16));

/// The smallest corner: a check box, a key cap, a highlight inset in a badge.
const tightBorderRadius = BorderRadius.all(Radius.circular(4));

/// Fully rounded ends, for progress tracks and stadium-shaped fields.
const pillBorderRadius = BorderRadius.all(Radius.circular(999));

/// [outer] shrunk by [padding]: the corner of something inset in a rounded
/// box, such as a menu item's highlight, so both corners share one centre.
/// Write nested corners with this rather than reusing the outer radius; an
/// inset as wide as the corner or wider takes a radius of its own.
BorderRadius insetRadius(BorderRadius outer, double padding) =>
    BorderRadius.all(Radius.circular(math.max(4, outer.topLeft.x - padding)));
