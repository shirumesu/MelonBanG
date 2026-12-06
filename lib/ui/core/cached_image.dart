import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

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

/// The width to decode a picture drawn [width] logical pixels wide at: the
/// device pixels snapped to a coarse ladder so nearby sizes across pages
/// share one decoded picture, and a resized window decodes visible
/// pictures again only when they cross a step. Never wider than the
/// picture itself ([_CachedImage]).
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
}) => _CachedImage(ContentCacheScope.of(context), url, cacheWidth: cacheWidth);

/// An [Image] backed by [ContentCache]. A failed load is retried once, and
/// again as soon as any other view reads the same address; otherwise it
/// shows [errorBuilder] until it is built anew, since failures are never
/// cached. [MissingImage] failures are reported through [onMissing] instead.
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
  });
  final String url;
  final int? cacheWidth;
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
  StreamSubscription<String>? _available;
  Timer? _retry;
  int _attempt = 0;
  bool _failed = false;
  bool _missing = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cache = ContentCacheScope.of(context);
    if (cache == _cache) return;
    _unwatchAvailable();
    _cache = cache;
    if (_failed && !_missing) _watchAvailable();
    cache.prioritize(widget.url);
  }

  @override
  void didUpdateWidget(CachedImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url == widget.url) return;
    _retry?.cancel();
    _unwatchAvailable();
    _attempt = 0;
    _failed = _missing = false;
    _cache?.prioritize(widget.url);
  }

  @override
  void dispose() {
    _retry?.cancel();
    unawaited(_available?.cancel());
    _available = null;
    super.dispose();
  }

  void _watchAvailable() {
    if (_available != null || _cache == null) return;
    _available = _cache!.available.listen((url) {
      if (url == widget.url) _reload();
    });
  }

  void _unwatchAvailable() {
    final subscription = _available;
    _available = null;
    if (subscription != null) unawaited(subscription.cancel());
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
      _watchAvailable();
      if (_attempt == 0) _retry = Timer(const Duration(seconds: 2), _reload);
    }
  }

  void _reload() {
    _retry?.cancel();
    _unwatchAvailable();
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
  const _CachedImage(this.cache, this.url, {this.cacheWidth});
  final ContentCache cache;
  final String url;
  final int? cacheWidth;

  @override
  Future<_CachedImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _CachedImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _load(decode),
    scale: 1,
    debugLabel: url,
  );

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    try {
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
    } catch (_) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(this));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is _CachedImage &&
      other.cache == cache &&
      other.url == url &&
      other.cacheWidth == cacheWidth;

  @override
  int get hashCode => Object.hash(cache, url, cacheWidth);
}
