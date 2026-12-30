import 'package:material_ui/material_ui.dart';

import 'scroll_edge_fade.dart';
import 'theme.dart';

/// Monospace text on each desktop system, its Chinese in the interface's
/// typeface.
const monospace = TextStyle(
  fontFamily: 'Menlo',
  fontFamilyFallback: ['Consolas', 'monospace', 'Resource Han Rounded'],
);

const _blockGap = EdgeInsets.symmetric(vertical: Gap.xs);

/// A block of code in rich text (BBCode, Markdown): monospace on a tinted
/// panel, scrolling sideways rather than wrapping.
class CodeBlock extends StatelessWidget {
  const CodeBlock(this.text, {super.key, required this.style});
  final String text;

  /// The surrounding text's style, made monospace and a size smaller.
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final background = Theme.of(context).colorScheme.surfaceContainerHigh;
    return Container(
      margin: _blockGap,
      padding: const EdgeInsets.all(Gap.sm),
      decoration: BoxDecoration(
        color: background,
        borderRadius: badgeBorderRadius,
      ),
      child: ScrollEdgeFade(
        axis: Axis.horizontal,
        color: background,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Text(
            text,
            style: style
                .merge(monospace)
                .copyWith(fontSize: (style.fontSize ?? 13) - 1, height: 1.45),
          ),
        ),
      ),
    );
  }
}

/// A quotation in rich text (BBCode, Markdown): a tinted panel with a bar
/// on its left. Its text takes [quoteColor].
class QuoteBlock extends StatelessWidget {
  const QuoteBlock({super.key, required this.child});
  final Widget child;

  static Color quoteColor(BuildContext context) =>
      Theme.of(context).colorScheme.onSurfaceVariant;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: _blockGap,
      padding: const EdgeInsets.fromLTRB(Gap.md, Gap.sm, Gap.sm, Gap.sm),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: badgeBorderRadius,
        border: Border(
          left: BorderSide(color: scheme.outlineVariant, width: 3),
        ),
      ),
      child: child,
    );
  }
}
