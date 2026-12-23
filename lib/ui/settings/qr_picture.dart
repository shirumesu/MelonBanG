import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

/// [data] as a QR code, black on white whatever the theme, as phone cameras
/// read it.
class QrPicture extends StatefulWidget {
  const QrPicture(
    this.data, {
    required this.size,
    required this.label,
    super.key,
  });
  final String data;
  final double size;

  /// What a screen reader says for the picture.
  final String label;

  @override
  State<QrPicture> createState() => _QrPictureState();
}

class _QrPictureState extends State<QrPicture> {
  late QrImage _image = _encode();

  QrImage _encode() => QrImage(
    QrCode(
      payload: QrPayload.fromString(widget.data),
      errorCorrectLevel: QrErrorCorrectLevel.low,
    ),
  );

  @override
  void didUpdateWidget(QrPicture old) {
    super.didUpdateWidget(old);
    if (old.data != widget.data) _image = _encode();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    image: true,
    label: widget.label,
    child: CustomPaint(
      size: Size.square(widget.size),
      painter: _QrPainter(_image, MediaQuery.devicePixelRatioOf(context)),
    ),
  );
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.image, this.pixelRatio);
  final QrImage image;
  final double pixelRatio;

  /// The empty margin the standard asks for, in cells.
  static const _quiet = 4;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final count = image.moduleCount;
    // A cell is a whole number of screen pixels, so no edge is blurred.
    final cell =
        (size.width * pixelRatio / (count + _quiet * 2)).floor() / pixelRatio;
    final start =
        ((size.width - cell * count) / 2 * pixelRatio).round() / pixelRatio;
    final path = Path();
    for (var row = 0; row < count; row++) {
      for (var from = 0; from < count; from++) {
        if (!image.isDark(row, from)) continue;
        var to = from + 1;
        while (to < count && image.isDark(row, to)) {
          to++;
        }
        path.addRect(
          Rect.fromLTWH(
            start + from * cell,
            start + row * cell,
            (to - from) * cell,
            cell,
          ),
        );
        from = to;
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.black
        ..isAntiAlias = false,
    );
  }

  @override
  bool shouldRepaint(_QrPainter old) =>
      old.image != image || old.pixelRatio != pixelRatio;
}
