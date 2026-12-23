import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'cached_image.dart';
import 'dialogs.dart';
import 'external_link.dart';
import 'motion.dart';
import 'overlay_glass.dart';
import 'progress_line.dart';
import 'theme.dart';

/// Shows the picture at [address] large and zoomable, fitted to the window
/// at its shape ([aspectRatio] until known) but no larger than itself, unless
/// [original], a larger rendition laid over it once loaded, will fill it.
/// [browsable] adds opening [address] in the browser.
Future<void> showImageViewer(
  BuildContext context, {
  required String address,
  required String label,
  String? original,
  double aspectRatio = .72,
  bool browsable = false,
}) => showMelonPreviewDialog<void>(
  context: context,
  builder: (context) => _ImageViewer(
    address: address,
    label: label,
    original: original == address ? null : original,
    aspectRatio: aspectRatio,
    browsable: browsable,
  ),
);

class _ImageViewer extends StatefulWidget {
  const _ImageViewer({
    required this.address,
    required this.label,
    required this.original,
    required this.aspectRatio,
    required this.browsable,
  });
  final String address;
  final String label;
  final String? original;
  final double aspectRatio;
  final bool browsable;

  @override
  State<_ImageViewer> createState() => _ImageViewerState();
}

class _ImageViewerState extends State<_ImageViewer> {
  ImageStream? _stream;
  late final _listener = ImageStreamListener(
    _loaded,
    onError: (_, _) {
      // Base failure is rendered by the CachedImage widget below.
      return;
    },
  );
  ImageProvider? _originalProvider;
  int? _maxOriginalWidth;
  bool _originalReady = false;

  /// The picture's size in pixels, once decoded. Its failure shows through
  /// the [CachedImage] below, which listens to the same stream.
  Size? _natural;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final stream = cachedImageProvider(
      context,
      widget.address,
    ).resolve(createLocalImageConfiguration(context));
    if (stream.key == _stream?.key) return;
    _stream?.removeListener(_listener);
    _stream = stream..addListener(_listener);
  }

  void _loaded(ImageInfo info, bool _) {
    final size = Size(
      info.image.width.toDouble(),
      info.image.height.toDouble(),
    );
    info.dispose();
    if (mounted && size != _natural) setState(() => _natural = size);
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    if (_originalProvider case final provider?) {
      PaintingBinding.instance.imageCache.evict(provider);
    }
    super.dispose();
  }

  /// As large as the window allows at the picture's shape; no larger than
  /// the picture itself unless an original will fill it.
  Size _box(Size window) {
    final natural = _natural;
    final aspect = natural == null || natural.isEmpty
        ? widget.aspectRatio
        : natural.width / natural.height;
    final width = window.width - 2 * Gap.xl;
    final height = math.min(window.height - 2 * Gap.xl, 960.0);
    var box = Size(width, width / aspect);
    if (box.height > height) box = Size(height * aspect, height);
    if (natural != null && widget.original == null && natural < box) {
      return natural;
    }
    return box;
  }

  @override
  Widget build(BuildContext context) {
    final original = widget.original;
    final windowSize = MediaQuery.sizeOf(context);
    // Set at opening, so resizing the window never decodes the original anew.
    final maxOriginalWidth = _maxOriginalWidth ??= math.min(
      2560,
      math.max(
        1024,
        (windowSize.width * MediaQuery.devicePixelRatioOf(context) * 2).round(),
      ),
    );
    if (original != null) {
      _originalProvider = cachedImageProvider(
        context,
        original,
        cacheWidth: maxOriginalWidth,
      );
    }
    return Dialog(
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.all(Gap.xl),
      child: Semantics(
        label: widget.label,
        image: true,
        child: Stack(
          alignment: Alignment.center,
          children: [
            _viewerContent(windowSize, original, maxOriginalWidth),
            _viewerActions(context),
          ],
        ),
      ),
    );
  }

  void _markOriginalReady() {
    if (_originalReady || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_originalReady) setState(() => _originalReady = true);
    });
  }

  Widget _viewerContent(
    Size windowSize,
    String? original,
    int maxOriginalWidth,
  ) => InteractiveViewer(
    maxScale: 4,
    child: SizedBox.fromSize(
      size: _box(windowSize),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!_originalReady)
            CachedImage(
              url: widget.address,
              fit: BoxFit.contain,
              frameBuilder: (_, child, frame, _) =>
                  frame == null ? const SizedBox.expand() : child,
              errorBuilder: (context, _, _) => Center(
                child: Text(
                  '图片加载失败',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ),
          if (original != null)
            _OriginalImage(
              original,
              cacheWidth: maxOriginalWidth,
              onReady: _markOriginalReady,
            ),
        ],
      ),
    ),
  );

  Widget _viewerActions(BuildContext context) => Positioned(
    top: Gap.sm,
    right: Gap.sm,
    child: PreviewActionAppear(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: Gap.xs,
        children: [
          if (widget.browsable)
            _ViewerButton(
              '在浏览器打开',
              Icons.open_in_new,
              () => openExternal(context, widget.address),
            ),
          _ViewerButton('关闭', Icons.close, () => Navigator.pop(context)),
        ],
      ),
    ),
  );
}

/// A larger rendition laid over the picture, fading in once loaded.
class _OriginalImage extends StatelessWidget {
  const _OriginalImage(
    this.url, {
    required this.cacheWidth,
    required this.onReady,
  });
  final String url;
  final int cacheWidth;
  final VoidCallback onReady;

  @override
  Widget build(BuildContext context) => CachedImage(
    url: url,
    cacheWidth: cacheWidth,
    fit: BoxFit.contain,
    frameBuilder: (context, child, frame, synchronous) {
      if (frame != null || synchronous) onReady();
      if (synchronous) return child;
      return Stack(
        fit: StackFit.expand,
        children: [
          AnimatedOpacity(
            opacity: frame == null ? 0 : 1,
            duration: motionOpacityDuration(context, 240),
            curve: MotionCurves.fade,
            child: child,
          ),
          if (frame == null)
            const Align(
              alignment: Alignment.bottomCenter,
              child: ProgressLine(height: 2),
            ),
        ],
      );
    },
    errorBuilder: (_, _, _) => const Align(
      alignment: Alignment.bottomCenter,
      child: _ViewerNote('原图加载失败'),
    ),
  );
}

class _ViewerButton extends StatelessWidget {
  const _ViewerButton(this.tooltip, this.icon, this.onPressed);
  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    style: IconButton.styleFrom(
      backgroundColor: overlayDisc,
      foregroundColor: overlayText,
    ),
    onPressed: onPressed,
    icon: Icon(icon, size: IconSize.control),
  );
}

/// A line over the picture, readable on any picture.
class _ViewerNote extends StatelessWidget {
  const _ViewerNote(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(Gap.md),
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: .55),
        borderRadius: badgeBorderRadius,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Gap.sm,
          vertical: Gap.xs,
        ),
        child: Text(
          text,
          style: const TextStyle(fontSize: FontSize.small, color: overlayText),
        ),
      ),
    ),
  );
}
