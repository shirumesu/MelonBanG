import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../domain/catalog.dart';
import '../core/collection_labels.dart';
import '../core/motion.dart';
import '../core/page_widgets.dart';
import '../core/subject_posters.dart';
import '../core/theme.dart';

/// 收藏统计: how many Bangumi users hold the subject under each status, as a
/// bar of the shares and a row per status.
class SubjectStatsCard extends StatelessWidget {
  const SubjectStatsCard({super.key, required this.stats, required this.total});
  final Map<CollectionStatus, int> stats;

  /// The sum of [stats] over [collectionLabels], above zero.
  final int total;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return MelonPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('收藏统计', style: Theme.of(context).textTheme.titleSmall),
              const Spacer(),
              Text('共 ${thousands(total)} 人', style: small),
            ],
          ),
          const SizedBox(height: Gap.md),
          _ShareBar(stats),
          const SizedBox(height: Gap.md),
          for (final MapEntry(:key, :value) in collectionLabels.entries)
            _StatusRow(
              status: key,
              label: value,
              count: stats[key] ?? 0,
              total: total,
            ),
        ],
      ),
    );
  }
}

/// Each status's share of the collectors, growing in from the left once.
class _ShareBar extends StatelessWidget {
  const _ShareBar(this.stats);
  final Map<CollectionStatus, int> stats;

  @override
  Widget build(BuildContext context) => MotionValue(
    key: const PageStorageKey('collection-stats'),
    value: 1,
    from: 0,
    milliseconds: 800,
    builder: (context, grown) => ClipRRect(
      borderRadius: pillBorderRadius,
      child: Align(
        alignment: Alignment.centerLeft,
        widthFactor: grown,
        child: SizedBox(
          height: 8,
          child: Row(
            children: [
              for (final key in collectionLabels.keys)
                if ((stats[key] ?? 0) > 0)
                  Expanded(
                    flex: math.max(1, stats[key]!),
                    child: Padding(
                      padding: const EdgeInsets.only(right: 2),
                      child: ColoredBox(
                        color: collectionColor(key),
                        child: const SizedBox.expand(),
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

class _StatusRow extends StatelessWidget {
  const _StatusRow({
    required this.status,
    required this.label,
    required this.count,
    required this.total,
  });
  final CollectionStatus status;
  final String label;
  final int count;
  final int total;

  static const _tabular = [FontFeature.tabularFigures()];

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: Gap.xs),
    child: Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: collectionColor(status),
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: Gap.sm),
        Expanded(
          child: Text(label, style: const TextStyle(fontSize: FontSize.small)),
        ),
        Text(
          thousands(count),
          style: const TextStyle(
            fontSize: FontSize.small,
            fontFeatures: _tabular,
          ),
        ),
        SizedBox(
          width: 52,
          child: Text(
            '${(count * 100 / total).toStringAsFixed(1)}%',
            textAlign: TextAlign.right,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(fontFeatures: _tabular),
          ),
        ),
      ],
    ),
  );
}
