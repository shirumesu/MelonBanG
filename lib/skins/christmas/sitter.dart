import 'package:material_ui/material_ui.dart';

import 'art.dart';

/// The melon in a hat that sits on the edge of one of the page's blocks, in
/// the gap above it.
class Sitter extends ChangeNotifier {
  Sitter() {
    _picture = SkinPicture('melon', notifyListeners);
  }
  late final SkinPicture _picture;

  static const _size = Size(25, 29);

  /// Off the block's right end.
  static const _inset = 46.0;

  static final _paint = Paint()..filterQuality = FilterQuality.medium;

  /// Sits on the upper edge of [seat], sunk a little into its snow.
  void paint(Canvas canvas, Rect seat) {
    final image = _picture.image;
    if (image == null) return;
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Offset(seat.right - _inset - _size.width, seat.top - _size.height + 2) &
          _size,
      _paint,
    );
  }

  @override
  void dispose() {
    _picture.dispose();
    super.dispose();
  }
}
