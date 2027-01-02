import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// Text with an ellipsis past [maxLines], shown whole on hover when it is cut.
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

  /// Checked on hover, so a list pays nothing for rows nobody points at.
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
