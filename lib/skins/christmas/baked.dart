import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// What [painter] draws, kept as a picture. The window is put together
/// again for every frame of the snow, and copying a picture costs next to
/// nothing where fine lines and soft edges would be worked out each time.
class Baked extends StatefulWidget {
  const Baked(this.painter, {super.key});
  final CustomPainter painter;

  @override
  State<Baked> createState() => _BakedState();
}

class _BakedState extends State<Baked> {
  ui.Image? _image;
  Size _size = Size.zero;
  double _ratio = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ratio = MediaQuery.devicePixelRatioOf(context);
    if (ratio != _ratio) _forget();
    _ratio = ratio;
  }

  @override
  void didUpdateWidget(Baked oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.painter.shouldRepaint(oldWidget.painter)) _forget();
  }

  @override
  void dispose() {
    _forget();
    super.dispose();
  }

  void _forget() {
    _image?.dispose();
    _image = null;
  }

  void _paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    if (size != _size) {
      _size = size;
      _forget();
    }
    final image = _image ??= _bake(size);
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromLTWH(0, 0, image.width / _ratio, image.height / _ratio),
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  ui.Image _bake(Size size) {
    final recorder = ui.PictureRecorder();
    widget.painter.paint(Canvas(recorder)..scale(_ratio), size);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(
      (size.width * _ratio).ceil(),
      (size.height * _ratio).ceil(),
    );
    picture.dispose();
    return image;
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: CustomPaint(size: Size.infinite, painter: _BakedPainter(this)),
  );
}

class _BakedPainter extends CustomPainter {
  const _BakedPainter(this.baked);
  final _BakedState baked;

  @override
  void paint(Canvas canvas, Size size) => baked._paint(canvas, size);

  @override
  bool shouldRepaint(_BakedPainter old) => baked._image == null;
}
