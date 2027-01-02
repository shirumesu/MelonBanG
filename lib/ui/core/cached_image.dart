import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/content_cache.dart';

class ContentCacheScope extends InheritedWidget {
  const ContentCacheScope({
    super.key,
    required this.cache,
    required super.child,
  });
  final ContentCache cache;

  static ContentCache of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ContentCacheScope>()!.cache;

  @override
  bool updateShouldNotify(ContentCacheScope oldWidget) =>
      cache != oldWidget.cache;
}

const _decodeWidths = [64, 128, 256, 384, 512, 768, 1024, 1536, 2048];

/// Device pixels snapped to a coarse ladder, so nearby sizes share one
/// decoded picture and resizing the window rarely decodes again.
int imageDecodeWidth(BuildContext context, double width) {
  final needed = (width * MediaQuery.devicePixelRatioOf(context)).ceil();
  for (final step in _decodeWidths) {
    if (needed <= step) return step;
  }
  return _decodeWidths.last;
}

ImageProvider cachedImageProvider(
  BuildContext context,
  String url, {
  int? cacheWidth,
  bool blurred = false,
}) => _CachedImage(
  ContentCacheScope.of(context),
  url,
  cacheWidth: cacheWidth,
  blurred: blurred,
);

/// An [Image] backed by [ContentCache]. A failed load is retried once, and
/// whenever the address loads elsewhere or its host answers again; a
/// [MissingImage] goes to [onMissing] instead.
class CachedImage extends StatefulWidget {
  const CachedImage({
    super.key,
    required this.url,
    required this.errorBuilder,
    this.cacheWidth,
    this.fit,
    this.alignment = Alignment.center,
    this.frameBuilder,
    this.onMissing,
    this.blurred = false,
  });
  final String url;
  final int? cacheWidth;

  /// Decodes the picture already blurred: a live blur is redone every frame.
  final bool blurred;
  final BoxFit? fit;
  final AlignmentGeometry alignment;
  final ImageFrameBuilder? frameBuilder;
  final ImageErrorWidgetBuilder errorBuilder;
  final ValueChanged<String>? onMissing;

  @override
  State<CachedImage> createState() => _CachedImageState();
}

class _CachedImageState extends State<CachedImage> {
  ContentCache? _cache;
  List<StreamSubscription<String>> _recovery = const [];
  Timer? _retry;
  int _attempt = 0;
  bool _failed = false;
  bool _missing = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cache = ContentCacheScope.of(context);
    if (cache == _cache) return;
    _unwatchRecovery();
    _cache = cache;
    if (_failed && !_missing) _watchRecovery();
    cache.prioritize(widget.url);
  }

  @override
  void didUpdateWidget(CachedImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url == widget.url) return;
    _retry?.cancel();
    _unwatchRecovery();
    _attempt = 0;
    _failed = _missing = false;
    _cache?.prioritize(widget.url);
  }

  @override
  void dispose() {
    _retry?.cancel();
    _unwatchRecovery();
    super.dispose();
  }

  void _watchRecovery() {
    final cache = _cache;
    if (_recovery.isNotEmpty || cache == null) return;
    final host = Uri.tryParse(widget.url)?.host;
    _recovery = [
      cache.available.listen((url) {
        if (url == widget.url) _reload();
      }),
      cache.retries.listen((recovered) {
        if (recovered == host) _reload();
      }),
    ];
  }

  void _unwatchRecovery() {
    for (final subscription in _recovery) {
      unawaited(subscription.cancel());
    }
    _recovery = const [];
  }

  void _failure(Object error) {
    if (_failed) return;
    _failed = true;
    if (error is MissingImage) {
      _missing = true;
      final url = widget.url;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && url == widget.url) widget.onMissing?.call(url);
      });
    } else {
      _watchRecovery();
      if (_attempt == 0) _retry = Timer(const Duration(seconds: 2), _reload);
    }
  }

  void _reload() {
    _retry?.cancel();
    _unwatchRecovery();
    if (!mounted || !_failed || _missing) return;
    setState(() {
      _attempt++;
      _failed = false;
    });
  }

  @override
  Widget build(BuildContext context) => Image(
    key: ValueKey((widget.url, _attempt)),
    image: cachedImageProvider(
      context,
      widget.url,
      cacheWidth: widget.cacheWidth,
      blurred: widget.blurred,
    ),
    gaplessPlayback: true,
    fit: widget.fit,
    alignment: widget.alignment,
    frameBuilder: widget.frameBuilder,
    errorBuilder: (context, error, stack) {
      _failure(error);
      return widget.errorBuilder(context, error, stack);
    },
  );
}

@immutable
class _CachedImage extends ImageProvider<_CachedImage> {
  const _CachedImage(
    this.cache,
    this.url, {
    this.cacheWidth,
    this.blurred = false,
  });
  final ContentCache cache;
  final String url;
  final int? cacheWidth;
  final bool blurred;

  /// Stretched over a panel some four times wider, as soft as a 12 px blur
  /// there.
  static const _blurredWidth = 256.0;
  static const _blur = 3.3;

  @override
  Future<_CachedImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _CachedImage key,
    ImageDecoderCallback decode,
  ) {
    final completer = blurred
        ? OneFrameImageStreamCompleter(_loadBlurred(decode))
        : MultiFrameImageStreamCompleter(
            codec: _load(decode),
            scale: 1,
            debugLabel: url,
          );
    // Otherwise the cache answers every later load with the same failure.
    return completer..addEphemeralErrorListener(
      (_, _) => PaintingBinding.instance.imageCache.evict(this),
    );
  }

  Future<ImageInfo> _loadBlurred(ImageDecoderCallback decode) async {
    final codec = await _load(decode);
    final sharp = (await codec.getNextFrame()).image;
    codec.dispose();
    final size = Size(
      _blurredWidth,
      _blurredWidth * sharp.height / sharp.width,
    );
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawImageRect(
      sharp,
      Offset.zero & Size(sharp.width.toDouble(), sharp.height.toDouble()),
      Offset.zero & size,
      Paint()
        ..filterQuality = FilterQuality.medium
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: _blur,
          sigmaY: _blur,
          tileMode: TileMode.clamp,
        ),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(size.width.ceil(), size.height.ceil());
    picture.dispose();
    sharp.dispose();
    return ImageInfo(image: image, debugLabel: url);
  }

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final bytes = await cache.image(url);
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final target = cacheWidth;
    return await decode(
      buffer,
      getTargetSize: target == null
          ? null
          : (intrinsicWidth, intrinsicHeight) =>
                ui.TargetImageSize(width: math.min(intrinsicWidth, target)),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _CachedImage &&
      other.cache == cache &&
      other.url == url &&
      other.cacheWidth == cacheWidth &&
      other.blurred == blurred;

  @override
  int get hashCode => Object.hash(cache, url, cacheWidth, blurred);
}
