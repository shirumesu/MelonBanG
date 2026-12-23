import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/notices.dart';
import '../../domain/catalog.dart';
import '../../features/discovery/discovery_controller.dart';
import '../core/action_feedback.dart';
import '../core/motion.dart';
import '../core/page_widgets.dart';
import '../core/selection_controls.dart';
import '../core/subject_posters.dart';
import '../core/theme.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.discovery,
    required this.onOpenSubject,
    required this.onQuery,
  });
  final DiscoveryController discovery;
  final ValueChanged<Subject> onOpenSubject;

  /// A filter or the order changed.
  final ValueChanged<SubjectQuery> onQuery;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  DiscoveryController get discovery => widget.discovery;
  SearchResults get search => discovery.search;

  bool loadMoreIfNeeded(ScrollMetrics metrics) {
    if (metrics.axis == Axis.vertical &&
        metrics.extentAfter < 480 &&
        search.hasMore &&
        !discovery.searching &&
        search.error == null &&
        search.items.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(discovery.loadMore());
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: discovery, builder: _results);

  Widget _results(BuildContext _, Widget? _) {
    final query = search.query;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) =>
          notification.depth == 0 && loadMoreIfNeeded(notification.metrics),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (notification) =>
            notification.depth == 0 && loadMoreIfNeeded(notification.metrics),
        child: PageScroll(
          children: [
            _title(query),
            _Filters(query: query, onQuery: widget.onQuery),
            const SizedBox(height: Gap.lg),
            // Over the previous filters' results, which stay in view.
            IssueBanner(
              issue: search.stale && search.error != null
                  ? '没能按新的条件搜索：${search.error}'
                  : null,
              actions: [
                NoticeAction('重试', () => unawaited(discovery.retrySearch())),
              ],
            ),
            _body(query),
            ?_footer(),
          ],
        ),
      ),
    );
  }

  Widget _title(SubjectQuery query) => SectionTitle.page(
    title: query.keyword.isNotEmpty
        ? '“${query.keyword}” 的搜索结果'
        : query.tag != null
        ? '#${query.tag}'
        : query.filtered
        ? '筛选结果'
        : '全部番剧',
    // Bangumi counts at most 1000 matches.
    subtitle:
        search.stale ||
            search.items.isEmpty &&
                (discovery.searching || search.error != null)
        ? null
        : search.total >= 1000
        ? '1000+ 部'
        : '${search.total} 部',
    icon: query.keyword.isEmpty && query.tag != null
        ? Icons.sell_outlined
        : Icons.search,
    trailing: MelonChoiceMenu<SubjectSort>(
      options: {
        for (final sort in SubjectSort.values)
          if (sort != SubjectSort.match || query.keyword.isNotEmpty)
            sort: sort.label,
      },
      value: query.order,
      onSelected: (sort) => widget.onQuery(query.copyWith(sort: sort)),
      icon: Icons.sort,
      tooltip: '排序',
    ),
  );

  /// The results, or why there are none.
  Widget _body(SubjectQuery query) {
    final results = search.items;
    final error = search.error;
    if (results.isNotEmpty) {
      // The previous filters' results, dimmed until the new ones arrive.
      return PageSliver(
        child: SliverAnimatedOpacity(
          opacity: search.stale ? Dim.stale : 1,
          duration: motionOpacityDuration(context, 160),
          sliver: SubjectPosterGrid(
            onOpen: widget.onOpenSubject,
            items: results,
          ),
        ),
      );
    }
    if (discovery.searching) {
      return DelayedBusy(
        busy: true,
        builder: (context, shown) =>
            shown ? const PosterGridSkeleton() : const SizedBox.shrink(),
      );
    }
    if (error != null) {
      return EmptyState(
        text: '暂时无法搜索',
        detail: error,
        action: () => unawaited(discovery.retrySearch()),
      );
    }
    if (query.filtered) {
      return EmptyState(
        text: '没有符合筛选的番剧',
        action: () => widget.onQuery(query.unfiltered),
        actionLabel: '清除筛选',
      );
    }
    if (query.keyword.isEmpty) return const EmptyState(text: '没有带这个标签的番剧');
    return const EmptyState(text: '没有找到匹配的番剧', detail: '可用原名或别名搜索');
  }

  /// Under the results: why more failed to load, or how to load more. The
  /// previous filters' results, still shown, have neither.
  Widget? _footer() {
    final busy = discovery.searching;
    final error = search.error;
    if (search.items.isEmpty || search.stale) return null;
    if (error != null) {
      return Padding(
        padding: const EdgeInsets.only(top: Gap.xl),
        child: Center(
          child: InlineIssue(
            '加载更多失败：$error',
            onRetry: busy ? null : () => unawaited(discovery.retrySearch()),
          ),
        ),
      );
    }
    if (!search.hasMore) return null;
    return Padding(
      padding: const EdgeInsets.only(top: Gap.xl),
      child: Center(
        child: MotionSwap(
          value: busy,
          child: busy
              ? const BusyIndicator(size: 22)
              // Short result lists do not scroll, so loading stays reachable.
              : TextButton.icon(
                  onPressed: () => unawaited(discovery.loadMore()),
                  icon: const Icon(Icons.expand_more, size: IconSize.control),
                  label: const Text('加载更多'),
                ),
        ),
      ),
    );
  }
}

/// Bangumi's public tags and air time narrowing the results; each menu
/// picks one value, genres combine.
class _Filters extends StatelessWidget {
  const _Filters({required this.query, required this.onQuery});
  final SubjectQuery query;
  final ValueChanged<SubjectQuery> onQuery;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      _SingleFilter(
        label: '分类',
        values: SubjectQuery.kinds,
        value: query.kind,
        onChanged: (v) => onQuery(query.copyWith(kind: v)),
      ),
      _SingleFilter(
        label: '来源',
        values: SubjectQuery.sources,
        value: query.source,
        onChanged: (v) => onQuery(query.copyWith(source: v)),
      ),
      _SingleFilter(
        label: '地区',
        values: SubjectQuery.regions,
        value: query.region,
        onChanged: (v) => onQuery(query.copyWith(region: v)),
      ),
      _GenreFilter(query: query, onQuery: onQuery),
      _TimeFilter(query: query, onQuery: onQuery),
      if (query.filtered)
        TextButton(
          onPressed: () => onQuery(query.unfiltered),
          child: const Text('清除筛选'),
        ),
    ],
  );
}

/// A menu picking one of [values], or none.
class _SingleFilter extends StatelessWidget {
  const _SingleFilter({
    required this.label,
    required this.values,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final List<String> values;
  final String? value;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) => MelonFilterMenu<String>(
    label: label,
    multiple: false,
    summary: value,
    sections: [
      MelonFilterSection([for (final v in values) MelonFilterOption(v, v)]),
    ],
    selected: {?value},
    onToggle: (v, on) => onChanged(on ? v : null),
  );
}

class _GenreFilter extends StatelessWidget {
  const _GenreFilter({required this.query, required this.onQuery});
  final SubjectQuery query;
  final ValueChanged<SubjectQuery> onQuery;

  @override
  Widget build(BuildContext context) => MelonFilterMenu<String>(
    label: '类型',
    columns: 4,
    summary: query.genres.length == 1
        ? query.genres.single
        : '${query.genres.length} 项',
    tooltip: '同时符合所选类型',
    sections: [
      MelonFilterSection([
        for (final genre in SubjectQuery.genreTags)
          MelonFilterOption(genre, genre),
      ]),
    ],
    selected: query.genres,
    onToggle: (genre, on) => onQuery(
      query.copyWith(
        genres: on
            ? {...query.genres, genre}
            : ({...query.genres}..remove(genre)),
      ),
    ),
    actions: [
      if (query.genres.isNotEmpty)
        ('清除', () => onQuery(query.copyWith(genres: {}))),
    ],
  );
}

/// The year, a season of it, or before the years listed.
class _TimeFilter extends StatelessWidget {
  const _TimeFilter({required this.query, required this.onQuery});
  final SubjectQuery query;
  final ValueChanged<SubjectQuery> onQuery;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now().year;
    final year = query.year;
    final time = year == null
        ? null
        : query.before
        ? '<$year'
        : query.month == null
        ? '$year'
        : '$year-${query.month}';
    return MelonFilterMenu<String>(
      label: '时间',
      multiple: false,
      columns: 4,
      finerHint: '选好年份后可再选季度',
      summary: query.before
          ? '更早'
          : '$year年${query.month == null ? '' : '${query.month}月'}',
      sections: [
        MelonFilterSection([
          for (var y = now + 1; y > now - 10; y--)
            MelonFilterOption(
              '$y',
              '$y年',
              more: [
                for (final month in const [1, 4, 7, 10])
                  MelonFilterOption('$y-$month', '$month月'),
              ],
            ),
          MelonFilterOption('<${now - 9}', '更早'),
        ]),
      ],
      selected: {?time},
      onToggle: (value, on) {
        final [y, ...month] = value.replaceFirst('<', '').split('-');
        onQuery(
          query.copyWith(
            year: on ? int.parse(y) : null,
            month: on && month.isNotEmpty ? int.parse(month.single) : null,
            before: on && value.startsWith('<'),
          ),
        );
      },
    );
  }
}
