import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// The skin's pictures by name, each with 2.0x and 3.0x beside it.
String _path(String name) => 'assets/skins/christmas/$name.png';

const _names = [
  'avatar-frame',
  'bell',
  'fir',
  'gift-box',
  'gift-lid',
  'hat',
  'melon',
  'wreath',
  'wreath-open',
];

/// One of the skin's pictures, purely for looks.
class SkinArt extends StatelessWidget {
  const SkinArt(this.name, {super.key, this.width});
  final String name;
  final double? width;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Image.asset(_path(name), width: width, excludeFromSemantics: true),
  );
}

ImageConfiguration get _screen => ImageConfiguration(
  devicePixelRatio:
      WidgetsBinding.instance.platformDispatcher.views.first.devicePixelRatio,
);

/// Frees the memory of every picture, once the skin is taken off.
void forgetArt() {
  for (final name in _names) {
    unawaited(AssetImage(_path(name)).evict(configuration: _screen));
  }
}

/// A picture for a painter.
class SkinPicture {
  /// Calls [onReady] once it can be drawn.
  SkinPicture(String name, VoidCallback onReady) {
    _stream = AssetImage(_path(name)).resolve(_screen)
      ..addListener(
        _listener = ImageStreamListener((info, _) {
          _info?.dispose();
          _info = info;
          onReady();
        }),
      );
  }
  late final ImageStream _stream;
  late final ImageStreamListener _listener;
  ImageInfo? _info;

  ui.Image? get image => _info?.image;

  void dispose() {
    _stream.removeListener(_listener);
    _info?.dispose();
  }
}
