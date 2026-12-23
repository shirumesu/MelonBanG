import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/catalog.dart';
import '../core/dialogs.dart';
import '../core/help_hint.dart';
import '../core/motion.dart';
import '../core/page_widgets.dart';
import '../core/rolling_text.dart';
import '../core/selection_controls.dart';
import '../core/theme.dart';

/// One version of a resource, such as its 简日 subtitles or Baha rip: the
/// episodes it holds and those already added from it.
typedef BatchVersion = ({Set<int> available, Set<int> added});

/// A resource to download episodes of: its name and source, the subject's
/// episodes and the versions it comes in.
class ResourceBatch {
  const ResourceBatch({
    required this.title,
    required this.source,
    required this.episodes,
    required this.versions,
    this.version,
    this.cached = const {},
  });
  final String title;
  final String source;
  final List<Episode> episodes;
  final Map<String, BatchVersion> versions;

  /// The version offered first; null for the first of [versions].
  final String? version;

  /// Episodes with a cache task from elsewhere.
  final Set<int> cached;
}

/// Lets the user pick the episodes of [batch] to download, by range text
/// (`1-3, 5, 8-12`) or by cells; Shift-click selects a run. A resource in
/// several versions offers them by name, starting at its version. Returns
/// the chosen version and episodes in order, or null when cancelled.
Future<(String, List<Episode>)?> showResourceBatchDialog(
  BuildContext context,
  ResourceBatch batch,
) => showMelonDialog<(String, List<Episode>)>(
  context: context,
  builder: (_) => _BatchDialog(batch),
);

/// `1–5, 7, 9–12` for episode numbers.
String episodeSpans(Iterable<double> numbers) {
  String show(double n) => n == n.roundToDouble() ? '${n.toInt()}' : '$n';
  final sorted = numbers.toSet().toList()..sort();
  final spans = <String>[];
  for (var i = 0; i < sorted.length; i++) {
    var j = i;
    while (j + 1 < sorted.length && sorted[j + 1] == sorted[j] + 1) {
      j++;
    }
    spans.add(
      i == j ? show(sorted[i]) : '${show(sorted[i])}–${show(sorted[j])}',
    );
    i = j;
  }
  return spans.join(', ');
}

class _BatchDialog extends StatefulWidget {
  const _BatchDialog(this.batch);
  final ResourceBatch batch;

  @override
  State<_BatchDialog> createState() => _BatchDialogState();
}

class _BatchDialogState extends State<_BatchDialog> {
  final range = TextEditingController();
  ResourceBatch get batch => widget.batch;
  late String version = batch.version ?? batch.versions.keys.first;
  late final Set<int> selected;
  int? anchor;

  BatchVersion get current => batch.versions[version]!;

  /// Episodes that can be chosen, in order.
  List<Episode> get choices => [
    for (final episode in batch.episodes)
      if (current.available.contains(episode.id) &&
          !current.added.contains(episode.id))
        episode,
  ];

  @override
  void initState() {
    super.initState();
    selected = {
      for (final episode in choices)
        if (!batch.cached.contains(episode.id)) episode.id,
    };
    writeRange();
  }

  /// Switches to [value], keeping the selected episodes it holds and
  /// selecting those only it holds as a fresh dialog would.
  void choose(String value) => setState(() {
    final before = {for (final episode in choices) episode.id};
    version = value;
    final now = {for (final episode in choices) episode.id};
    selected
      ..retainWhere(now.contains)
      ..addAll(
        now.where((id) => !before.contains(id) && !batch.cached.contains(id)),
      );
    anchor = null;
    writeRange();
  });

  @override
  void dispose() {
    range.dispose();
    super.dispose();
  }

  /// Shows the selection as spans over the choosable episodes, so a gap the
  /// resource does not hold stays inside one span.
  void writeRange() {
    final choices = this.choices;
    final spans = <String>[];
    for (var i = 0; i < choices.length; i++) {
      if (!selected.contains(choices[i].id)) continue;
      var j = i;
      while (j + 1 < choices.length && selected.contains(choices[j + 1].id)) {
        j++;
      }
      spans.add(
        i == j
            ? choices[i].number
            : '${choices[i].number}-${choices[j].number}',
      );
      i = j;
    }
    range.text = spans.join(', ');
  }

  static final _dash = RegExp(r'\s*[-–~～]\s*');
  static final _separators = RegExp(r'[,，、;；\s]+');
  static final _range = RegExp(r'^(\d+(?:\.\d+)?)(?:-(\d+(?:\.\d+)?))?$');

  void readRange(String text) {
    final choices = this.choices;
    final ids = <int>{};
    final parts = text.replaceAll(_dash, '-').split(_separators);
    for (final part in parts) {
      final match = _range.firstMatch(part);
      if (match == null) continue;
      final a = double.parse(match[1]!);
      final b = double.parse(match[2] ?? match[1]!);
      for (final episode in choices) {
        if (episode.sort >= math.min(a, b) && episode.sort <= math.max(a, b)) {
          ids.add(episode.id);
        }
      }
    }
    setState(
      () => selected
        ..clear()
        ..addAll(ids),
    );
  }

  void toggle(Episode episode) {
    final choices = this.choices;
    final on = !selected.contains(episode.id);
    final from = anchor == null || !HardwareKeyboard.instance.isShiftPressed
        ? null
        : choices.indexWhere((e) => e.id == anchor);
    final to = choices.indexOf(episode);
    setState(() {
      for (final e
          in from == null || from < 0
              ? [episode]
              : choices.sublist(math.min(from, to), math.max(from, to) + 1)) {
        on ? selected.add(e.id) : selected.remove(e.id);
      }
      anchor = episode.id;
      writeRange();
    });
  }

  void selectAll(bool on) => setState(() {
    on ? selected.addAll(choices.map((e) => e.id)) : selected.clear();
    writeRange();
  });

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    final count = selected.length;
    final choices = this.choices;
    return AlertDialog(
      title: const Row(
        children: [
          Text('批量下载'),
          SizedBox(width: Gap.xs),
          HelpHint(message: '输入集数区间，或点击格子增减；按住 Shift 点击选择连续的集数'),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ..._heading(small),
            const SizedBox(height: Gap.lg),
            _rangeField(count: count, choosable: choices.length),
            const SizedBox(height: Gap.md),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 248),
              child: ScrollEdgeFade(
                child: SingleChildScrollView(
                  child: Wrap(
                    spacing: Gap.sm,
                    runSpacing: Gap.sm,
                    children: [
                      for (final episode in batch.episodes) _cell(episode),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: count == 0
              ? null
              : () => Navigator.pop(context, (
                  version,
                  [
                    for (final episode in choices)
                      if (selected.contains(episode.id)) episode,
                  ],
                )),
          child: RollingText(count == 0 ? '下载' : '下载 $count 话'),
        ),
      ],
    );
  }

  /// The resource's name and source, with its versions when several.
  List<Widget> _heading(TextStyle? small) => [
    Text(
      batch.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontSize: FontSize.body,
        fontWeight: FontWeight.w700,
      ),
    ),
    const SizedBox(height: 2),
    Text(batch.source, style: small),
    if (batch.versions.length > 1) ...[
      const SizedBox(height: Gap.md),
      Row(
        children: [
          Text('版本', style: small),
          const SizedBox(width: Gap.md),
          Flexible(
            child: SizedBox(
              width: 116.0 * batch.versions.length,
              child: MelonSegmentedControl<String>(
                options: {for (final name in batch.versions.keys) name: name},
                value: version,
                onChanged: choose,
              ),
            ),
          ),
        ],
      ),
    ],
  ];

  Widget _rangeField({required int count, required int choosable}) => TextField(
    controller: range,
    autofocus: true,
    onChanged: readRange,
    decoration: InputDecoration(
      prefixText: '集数  ',
      // Without it the prefix hides while the field is empty and unfocused.
      floatingLabelBehavior: FloatingLabelBehavior.always,
      hintText: '如 1-3, 5, 8-12',
      suffixIcon: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextButton(
            onPressed: count == choosable ? null : () => selectAll(true),
            child: const Text('全选'),
          ),
          TextButton(
            onPressed: count == 0 ? null : () => selectAll(false),
            child: const Text('清空'),
          ),
          const SizedBox(width: Gap.xs),
        ],
      ),
    ),
  );

  Widget _cell(Episode episode) {
    final id = episode.id;
    final held = current.available.contains(id);
    final added = current.added.contains(id);
    return _EpisodeCell(
      episode: episode,
      held: held,
      added: added,
      on: selected.contains(id),
      cached: batch.cached.contains(id),
      onTap: held && !added ? () => toggle(episode) : null,
    );
  }
}

/// One episode's cell: selected, already added, held by the resource or
/// not; a dot marks a cache task from elsewhere.
class _EpisodeCell extends StatelessWidget {
  const _EpisodeCell({
    required this.episode,
    required this.held,
    required this.added,
    required this.on,
    required this.cached,
    required this.onTap,
  });
  final Episode episode;
  final bool held;
  final bool added;
  final bool on;
  final bool cached;
  final VoidCallback? onTap;

  (Color, Color, Color) _colors(ColorScheme scheme) => on
      ? (scheme.primary, scheme.onPrimary, scheme.primary)
      : added
      ? (
          scheme.primaryContainer,
          scheme.onPrimaryContainer,
          scheme.primaryContainer,
        )
      : held
      ? (Colors.transparent, scheme.onSurfaceVariant, scheme.outlineVariant)
      : (
          scheme.surfaceContainerHigh,
          scheme.onSurfaceVariant.withValues(alpha: .4),
          scheme.surfaceContainerHigh,
        );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (background, foreground, border) = _colors(scheme);
    return Tooltip(
      message: !held
          ? '这个资源没有${episode.label}'
          : added
          ? '已加入缓存'
          : cached
          ? '已有其他缓存'
          : episode.label,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: badgeBorderRadius,
          onTap: onTap,
          child: AnimatedContainer(
            duration: motionDuration(context, 120),
            width: 44,
            height: 30,
            decoration: BoxDecoration(
              color: background,
              borderRadius: badgeBorderRadius,
              border: Border.all(color: border),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (added)
                  Icon(Icons.check_rounded, size: 15, color: foreground)
                else
                  Text(
                    episode.number,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: FontSize.small,
                      color: foreground,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                if (cached && !added)
                  Positioned(
                    top: 3,
                    right: 3,
                    child: Container(
                      width: 5,
                      height: 5,
                      decoration: BoxDecoration(
                        color: on ? scheme.onPrimary : sky,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
