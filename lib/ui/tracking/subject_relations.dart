import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../domain/catalog.dart';
import '../../domain/community.dart';
import '../core/action_feedback.dart';
import '../core/cut_text.dart';
import '../core/motion.dart';
import '../core/page_widgets.dart';
import '../core/subject_cover.dart';
import '../core/theme.dart';

/// Related subjects grouped by relation, as a compact list.
class SubjectRelations extends StatefulWidget {
  const SubjectRelations({
    super.key,
    required this.client,
    required this.subjectId,
    required this.onOpenSubject,
  });
  final SubjectCommunitySource client;
  final int subjectId;
  final ValueChanged<Subject> onOpenSubject;

  @override
  State<SubjectRelations> createState() => _SubjectRelationsState();
}

class _SubjectRelationsState extends State<SubjectRelations> {
  static const _groups = ['前传', '续集', '番外', '总集篇', '其他'];
  final _feedback = ActionFeedback();
  List<Subject> _relations = [];
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _feedback.dispose();
    super.dispose();
  }

  Future<void> _load({bool refresh = false}) =>
      _feedback.run('读取关联条目', () async {
        final values = await widget.client.relations(
          widget.subjectId,
          refresh: refresh,
        );
        if (mounted) setState(() => _relations = values);
        return null;
      });

  String _group(Subject row) {
    final relation = '${row.relation}';
    if (relation.contains('前传')) return '前传';
    if (relation.contains('续集')) return '续集';
    if (relation.contains('番外') || relation.contains('外传')) return '番外';
    if (relation.contains('总集')) return '总集篇';
    return '其他';
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final ordered = [
      for (final group in _groups)
        ..._relations.where((row) => _group(row) == group),
    ];
    final shown = _expanded ? ordered : ordered.take(6).toList();
    return TitledPanel(
      title: '关联作品',
      padding: TitledPanel.rows,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.sm),
            child: FeedbackIssue(
              feedback: _feedback,
              onRetry: () => unawaited(_load(refresh: true)),
            ),
          ),
          ListenableBuilder(
            listenable: _feedback,
            builder: (context, _) =>
                _relations.isNotEmpty || _feedback.issue != null
                ? const SizedBox.shrink()
                : _feedback.busy
                ? const _RelationsSkeleton()
                : const Padding(
                    padding: EdgeInsets.symmetric(horizontal: Gap.sm),
                    child: EmptyState.compact(text: '暂无关联作品', center: false),
                  ),
          ),
          for (final (index, row) in shown.indexed) ...[
            if (index == 0 || _group(shown[index - 1]) != _group(row))
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  Gap.sm,
                  Gap.xs,
                  Gap.sm,
                  Gap.xxs,
                ),
                child: Text(_group(row), style: text.bodySmall),
              ),
            _RelationRow(
              row: row,
              group: _group(row),
              onTap: () => widget.onOpenSubject(row),
            ),
          ],
          if (ordered.length > 6)
            TextButton(
              style: compactTextButtonStyle,
              onPressed: () => setState(() => _expanded = !_expanded),
              child: Text(_expanded ? '收起' : '全部 ${ordered.length} 部'),
            ),
        ],
      ),
    );
  }
}

const _rowPadding = EdgeInsets.symmetric(horizontal: Gap.sm, vertical: Gap.xs);

class _RelationRow extends StatelessWidget {
  const _RelationRow({
    required this.row,
    required this.group,
    required this.onTap,
  });
  final Subject row;
  final String group;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return InkWell(
      borderRadius: TitledPanel.rowRadius,
      onTap: onTap,
      child: Padding(
        padding: _rowPadding,
        child: Row(
          children: [
            SizedBox.fromSize(
              size: CoverSize.row,
              child: CoverFrame(
                radius: badgeBorderRadius,
                child: SubjectCover(
                  url: row.coverUrl,
                  title: row.title,
                  id: row.id,
                ),
              ),
            ),
            const SizedBox(width: Gap.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CutText(row.title, maxLines: 2, style: TextRole.bodyStrong),
                  Text(
                    [
                      if (row.relation != group) ?row.relation,
                      ?row.platform,
                      ?row.season?.year,
                    ].join('  '),
                    style: text.bodySmall?.copyWith(
                      fontFeatures: tabularFigures,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A group of rows in grey while the relations load, after [busyDelay].
class _RelationsSkeleton extends StatelessWidget {
  const _RelationsSkeleton();

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return DelayedBusy(
      busy: true,
      builder: (context, shown) => SkeletonGroup(
        label: '正在加载关联作品',
        shown: shown,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                Gap.sm,
                Gap.xs,
                Gap.sm,
                Gap.xxs,
              ),
              child: SkeletonLine(style: small, width: 28),
            ),
            for (final share in const [.8, .55, .7])
              Padding(
                padding: _rowPadding,
                child: Row(
                  children: [
                    SkeletonBlock(
                      width: CoverSize.row.width,
                      height: CoverSize.row.height,
                    ),
                    const SizedBox(width: Gap.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SkeletonLine(
                            style: TextRole.body,
                            widthFactor: share,
                          ),
                          SkeletonLine(style: small, width: 64),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
