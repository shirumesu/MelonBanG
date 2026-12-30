import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// Text that ends in an ellipsis past [maxLines]. Pointing at it then shows
/// the whole of it; text that fits shows nothing.
class CutText extends StatefulWidget {
  const CutText(
    this.data, {
    super.key,
    this.style,
    this.maxLines = 1,
    this.textAlign,
  });
  final String data;
  final TextStyle? style;
  final int maxLines;
  final TextAlign? textAlign;

  @override
  State<CutText> createState() => _CutTextState();
}

class _CutTextState extends State<CutText> {
  bool _cut = false;

  /// Read from the laid out text as the pointer comes in and moves over it,
  /// which can change under it, so a list pays nothing for the rows nobody
  /// points at.
  void _check() {
    RenderParagraph? paragraph;
    void visit(RenderObject child) {
      if (child is RenderParagraph) {
        paragraph = child;
      } else {
        child.visitChildren(visit);
      }
    }

    context.findRenderObject()!.visitChildren(visit);
    final cut = paragraph!.didExceedMaxLines;
    if (cut != _cut) setState(() => _cut = cut);
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    opaque: false,
    onEnter: (_) => _check(),
    onHover: (_) => _check(),
    child: TooltipVisibility(
      visible: _cut && TooltipVisibility.of(context),
      child: Tooltip(
        message: widget.data,
        excludeFromSemantics: true,
        child: Text(
          widget.data,
          maxLines: widget.maxLines,
          overflow: TextOverflow.ellipsis,
          textAlign: widget.textAlign,
          style: widget.style,
        ),
      ),
    ),
  );
}
