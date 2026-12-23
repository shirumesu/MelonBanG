import 'package:material_ui/material_ui.dart';

import '../../domain/catalog.dart';
import 'theme.dart';

/// What an episode's cell says by its colours, wherever a grid of episodes
/// stands: done with (watched, or added already), open to be picked, or not
/// there yet.
enum EpisodeCellTone { done, open, closed }

/// The colours of a cell in [tone]. A [cached] one takes a stronger outline,
/// which says so in any tone.
({Color fill, Color ink, BorderSide side}) episodeCellLook(
  ColorScheme scheme,
  EpisodeCellTone tone, {
  bool cached = false,
}) {
  final (fill, ink, outline) = switch (tone) {
    EpisodeCellTone.done => (
      scheme.primaryContainer,
      scheme.onPrimaryContainer,
      scheme.primaryContainer,
    ),
    EpisodeCellTone.open => (
      Colors.transparent,
      scheme.onSurfaceVariant,
      scheme.outlineVariant,
    ),
    EpisodeCellTone.closed => (
      scheme.surfaceContainerHigh,
      scheme.onSurfaceVariant.withValues(alpha: .6),
      scheme.surfaceContainerHigh,
    ),
  };
  return (
    fill: fill,
    ink: ink,
    side: cached
        ? BorderSide(
            color: scheme.primary.withValues(alpha: .45),
            width: Stroke.mark,
          )
        : BorderSide(color: outline),
  );
}

/// A cell of [tone] in small, with what it means.
class EpisodeLegendEntry extends StatelessWidget {
  const EpisodeLegendEntry(
    this.text, {
    super.key,
    required this.tone,
    this.cached = false,
  });
  final String text;
  final EpisodeCellTone tone;
  final bool cached;

  @override
  Widget build(BuildContext context) {
    final look = episodeCellLook(
      Theme.of(context).colorScheme,
      tone,
      cached: cached,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 12,
          height: 12,
          margin: const EdgeInsets.only(right: Gap.xs),
          decoration: BoxDecoration(
            color: look.fill,
            borderRadius: tightBorderRadius,
            border: Border.fromBorderSide(look.side),
          ),
        ),
        Text(text, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }
}

/// What a screen reader says of an episode's cell, whose state sighted users
/// read from its colours.
String episodeCellLabel(
  Episode episode, {
  required bool watched,
  required bool aired,
  required bool cached,
}) =>
    '${episode.placedLabel} ${watched ? '已看' : (aired ? '未看' : '未更新')}'
    '${cached ? ' 已缓存' : ''}';

/// Explains the specials under the main episodes.
const specialsHelp = '番外与特别篇\n小字为放送位置，17.5 表示在第 17、18 话之间播出';

/// An episode's number in a grid cell, with where a special aired beneath
/// it in smaller type.
class EpisodeNumber extends StatelessWidget {
  const EpisodeNumber(this.episode, {super.key});
  final Episode episode;

  @override
  Widget build(BuildContext context) {
    final between = episode.between;
    if (between == null) return Text(episode.number, maxLines: 1);
    final color = DefaultTextStyle.of(context).style.color;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(episode.number, maxLines: 1, style: const TextStyle(height: 1.1)),
        Text(
          between,
          maxLines: 1,
          style: TextStyle(
            fontSize: FontSize.caption,
            height: 1.1,
            color: color?.withValues(alpha: .7),
          ),
        ),
      ],
    );
  }
}
