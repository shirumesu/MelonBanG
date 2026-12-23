import 'package:flutter/gestures.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import 'external_link.dart';
import 'text_blocks.dart';
import 'theme.dart';

/// Markdown in the app's text styles, selectable as text: headings,
/// paragraphs, lists, quotes and GitHub alerts, code, tables and rules, with
/// bold, italic, strikethrough, inline code and links that open in the
/// browser. Inline HTML stays as written; an image shows its description.
class MarkdownText extends StatefulWidget {
  const MarkdownText(this.source, {super.key});
  final String source;

  @override
  State<MarkdownText> createState() => _MarkdownTextState();
}

List<md.Node> _parse(String source) => md.Document(
  extensionSet: md.ExtensionSet.none,
  blockSyntaxes: const [
    md.FencedCodeBlockSyntax(),
    md.TableSyntax(),
    md.AlertBlockSyntax(),
  ],
  inlineSyntaxes: [md.StrikethroughSyntax(), md.AutolinkExtensionSyntax()],
  encodeHtml: false,
).parse(source);

class _MarkdownTextState extends State<MarkdownText> {
  late List<md.Node> _nodes = _parse(widget.source);

  /// Tap handlers of the links, in the order they appear.
  final _taps = <TapGestureRecognizer>[];

  @override
  void didUpdateWidget(MarkdownText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) _nodes = _parse(widget.source);
  }

  @override
  void dispose() {
    for (final tap in _taps) {
      tap.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final renderer = _Renderer(this, context);
    final blocks = renderer.blocks(_nodes, top: true);
    while (_taps.length > renderer._tap) {
      _taps.removeLast().dispose();
    }
    return SelectionArea(child: _column(blocks));
  }
}

final _trailingNewline = RegExp(r'\n$');

Widget _column(List<Widget> children) =>
    Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);

/// Builds one pass of widgets; links take their tap handlers in order, so
/// the handlers carry over to the next pass.
class _Renderer {
  _Renderer(this.state, this.context)
    : text = Theme.of(context).textTheme,
      scheme = Theme.of(context).colorScheme;
  final _MarkdownTextState state;
  final BuildContext context;
  final TextTheme text;
  final ColorScheme scheme;
  int _tap = 0;

  /// Body text at [FontSize.body], the smallest size bold may take.
  TextStyle get body => text.titleSmall!.copyWith(fontWeight: FontWeight.w400);

  static const _blockTags = {
    'p',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'ul',
    'ol',
    'blockquote',
    'pre',
    'hr',
    'table',
    'div',
  };

  static bool _isBlock(md.Node node) =>
      node is md.Element && _blockTags.contains(node.tag);

  /// [nodes] top to bottom, a run of inline nodes (a tight list item's
  /// text) making one paragraph. A heading at the [top] has no space above.
  List<Widget> blocks(
    List<md.Node> nodes, {
    TextStyle? style,
    bool top = false,
  }) {
    final base = style ?? body;
    final result = <Widget>[];
    var inline = <md.Node>[];
    void flush() {
      if (inline.isEmpty) return;
      result.add(_paragraph(inline, base));
      inline = [];
    }

    for (final node in nodes) {
      if (_isBlock(node)) {
        flush();
        result.add(
          _block(node as md.Element, base, top: top && result.isEmpty),
        );
      } else {
        inline.add(node);
      }
    }
    flush();
    return result;
  }

  Widget _paragraph(List<md.Node> nodes, TextStyle style) =>
      Text.rich(TextSpan(style: style, children: spans(nodes, style)));

  Widget _block(md.Element node, TextStyle style, {required bool top}) {
    final children = node.children ?? const <md.Node>[];
    switch (node.tag) {
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        final level = int.parse(node.tag.substring(1));
        final heading = switch (level) {
          1 => text.titleMedium!,
          2 => text.titleSmall!.copyWith(fontSize: FontSize.emphasis),
          _ => text.titleSmall!,
        };
        return Padding(
          padding: EdgeInsets.only(
            top: top ? 0 : (level <= 2 ? Gap.md : Gap.sm),
            bottom: level <= 2 ? Gap.xs : 2,
          ),
          child: _paragraph(children, heading),
        );
      case 'p':
        return Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: _paragraph(children, style),
        );
      case 'ul' || 'ol':
        return _list(node, style);
      case 'blockquote':
        final quoted = style.copyWith(color: QuoteBlock.quoteColor(context));
        return QuoteBlock(child: _column(blocks(children, style: quoted)));
      case 'div'
          when node.attributes['class']?.contains('markdown-alert') ?? false:
        return _alert(node, style);
      case 'pre':
        return CodeBlock(
          node.textContent.replaceFirst(_trailingNewline, ''),
          style: style,
        );
      case 'hr':
        return const Divider(height: Gap.lg);
      case 'table':
        return _table(node, style);
      default:
        return _column(blocks(children, style: style));
    }
  }

  Widget _list(md.Element list, TextStyle style) {
    final ordered = list.tag == 'ol';
    final start = int.tryParse(list.attributes['start'] ?? '') ?? 1;
    final items = list.children!.whereType<md.Element>().toList();
    return _column([
      for (final (index, item) in items.indexed)
        Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: ordered ? 24 : 14,
                child: Text(ordered ? '${start + index}.' : '•', style: style),
              ),
              Expanded(
                child: _column(blocks(item.children ?? const [], style: style)),
              ),
            ],
          ),
        ),
    ]);
  }

  /// A GitHub alert (`> [!IMPORTANT]`): a quote under its kind's name.
  Widget _alert(md.Element alert, TextStyle style) {
    final kind = alert.attributes['class']!.split('markdown-alert-').last;
    final quoted = style.copyWith(color: QuoteBlock.quoteColor(context));
    return QuoteBlock(
      child: _column([
        Text(switch (kind) {
          'tip' => '提示',
          'important' => '重要',
          'warning' => '警告',
          'caution' => '注意',
          _ => '说明',
        }, style: style.copyWith(fontWeight: FontWeight.w700)),
        // The first child is the alert's English title.
        ...blocks(alert.children!.skip(1).toList(), style: quoted),
      ]),
    );
  }

  Widget _table(md.Element table, TextStyle style) {
    final rows = [
      for (final section in table.children!.whereType<md.Element>())
        for (final row in section.children!.whereType<md.Element>())
          (
            header: section.tag == 'thead',
            cells: row.children!.whereType<md.Element>().toList(),
          ),
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Table(
        defaultColumnWidth: const IntrinsicColumnWidth(),
        border: TableBorder(
          horizontalInside: BorderSide(color: scheme.outlineVariant),
        ),
        children: [
          for (final row in rows)
            TableRow(
              children: [
                for (final cell in row.cells)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: Gap.sm,
                      vertical: Gap.xs,
                    ),
                    child: _paragraph(
                      cell.children ?? const [],
                      row.header
                          ? style.copyWith(fontWeight: FontWeight.w700)
                          : style,
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  /// [nodes] as spans in [style].
  List<InlineSpan> spans(List<md.Node> nodes, TextStyle style) => [
    for (final node in nodes)
      ...switch (node) {
        // A line break inside a paragraph reads on, as on GitHub.
        md.Text(:final text) => [
          TextSpan(text: text.replaceAll('\n', ' '), style: style),
        ],
        md.Element(tag: 'strong') => _children(
          node,
          style.copyWith(fontWeight: FontWeight.w700),
        ),
        md.Element(tag: 'em') => _children(
          node,
          style.copyWith(fontStyle: FontStyle.italic),
        ),
        md.Element(tag: 'del') => _children(
          node,
          style.copyWith(decoration: TextDecoration.lineThrough),
        ),
        md.Element(tag: 'code') => [
          TextSpan(
            text: node.textContent,
            style: style
                .merge(monospace)
                .copyWith(
                  fontSize: (style.fontSize ?? 13) - 1,
                  backgroundColor: scheme.surfaceContainerHigh,
                ),
          ),
        ],
        md.Element(tag: 'br') => [TextSpan(text: '\n', style: style)],
        md.Element(tag: 'img') => [
          TextSpan(text: node.attributes['alt'], style: style),
        ],
        md.Element(tag: 'a') => _link(node, style),
        md.Element() => _children(node, style),
        _ => [TextSpan(text: node.textContent, style: style)],
      },
  ];

  List<InlineSpan> _children(md.Element node, TextStyle style) =>
      spans(node.children ?? const [], style);

  List<InlineSpan> _link(md.Element link, TextStyle style) {
    final taps = state._taps;
    if (_tap == taps.length) taps.add(TapGestureRecognizer());
    final address = link.attributes['href']!;
    final tap = taps[_tap++]
      ..onTap = () => openExternal(state.context, address);
    return [
      for (final span in _children(
        link,
        style.copyWith(color: scheme.primary, decorationColor: scheme.primary),
      ))
        switch (span) {
          TextSpan(:final text, :final style) => TextSpan(
            text: text,
            style: style,
            recognizer: tap,
            mouseCursor: SystemMouseCursors.click,
          ),
          _ => span,
        },
    ];
  }
}
