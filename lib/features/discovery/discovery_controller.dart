import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/app_log.dart';
import '../../domain/catalog.dart';

/// One catalogue search: the query, the pages received so far, and where the
/// next request starts.
class SearchResults {
  const SearchResults({
    this.query = const SubjectQuery(),
    this.items = const [],
    this.offset = 0,
    this.total = 0,
    this.hasMore = false,
    this.error,
    this.requestOffset = 0,
    this.stale = false,
  });
  final SubjectQuery query;
  final List<Subject> items;
  final int offset;
  final int total;
  final bool hasMore;
  final String? error;

  /// Offset of the latest request, retried on failure.
  final int requestOffset;

  /// [items] are the previous filters' results, kept in place until the
  /// first page of [query] replaces them.
  final bool stale;

  /// These results while the page at [offset] loads, or after it failed
  /// with [error].
  SearchResults requesting(int offset, {String? error}) => SearchResults(
    query: query,
    items: items,
    offset: this.offset,
    total: total,
    hasMore: hasMore,
    error: error,
    requestOffset: offset,
    stale: stale,
  );
}

/// Home feeds, the weekly calendar and catalogue search.
class DiscoveryController extends ChangeNotifier {
  DiscoveryController(this.catalog);
  final Catalog catalog;

  List<Subject> trending = [];
  List<Subject> today = [];
  String? todayDate;
  bool trendingLoading = true;
  bool todayLoading = true;
  String? trendingError;
  String? todayError;
  List<ScheduleDay> calendar = [];
  bool calendarLoading = false;
  String? calendarError;
  SearchResults search = const SearchResults();
  bool searching = false;
  int _searchTicket = 0;
  int _homeTicket = 0;
  int _calendarTicket = 0;

  /// Whether [today] is a day that has ended.
  bool get dayPassed => todayDate != null && todayDate != catalog.scheduleDate;

  /// Loads trending and today's schedule, showing cached values first, and
  /// returns a message when either failed. A newer load drops the results
  /// and failures of one still running.
  Future<String?> loadHome({bool refresh = false}) async {
    final ticket = ++_homeTicket;
    bool current() => ticket == _homeTicket;
    trendingLoading = todayLoading = true;
    trendingError = todayError = null;
    if (dayPassed) today = [];
    notifyListeners();
    void showTrending(List<Subject> value, {bool done = false}) {
      if (!current()) return;
      trending = value;
      if (done) trendingLoading = false;
      notifyListeners();
    }

    void showToday(SchedulePage value, {bool done = false}) {
      if (!current()) return;
      today = value.items;
      todayDate = value.date;
      if (done) todayLoading = false;
      notifyListeners();
    }

    var trendingFailed = false;
    var todayFailed = false;
    await Future.wait([
      catalog
          .trending(refresh: refresh, limit: 8, onCached: showTrending)
          .then((value) => showTrending(value, done: true))
          .catchError((Object e) {
            if (!current()) return;
            trendingFailed = true;
            trendingError = appLog.failed('读取热门番剧', e);
            trendingLoading = false;
            notifyListeners();
          }),
      catalog
          .today(refresh: refresh, onCached: showToday)
          .then((value) => showToday(value, done: true))
          .catchError((Object e) {
            if (!current()) return;
            todayFailed = true;
            todayError = appLog.failed('读取今日放送', e);
            todayLoading = false;
            notifyListeners();
          }),
    ]);
    if (!current()) return null;
    if (trendingFailed && todayFailed) {
      return trending.isNotEmpty || today.isNotEmpty
          ? '刷新失败，仍显示上次内容'
          : '刷新失败：${trendingError ?? todayError}';
    }
    if (trendingFailed) return '今日放送已更新，本季热度刷新失败';
    if (todayFailed) return '本季热度已更新，今日放送刷新失败';
    return null;
  }

  /// Whether a failed home feed still shows its earlier content, so its
  /// failure has no place on the page; an empty feed names it there.
  bool get homeShowsStale =>
      (trendingError != null && trending.isNotEmpty) ||
      (todayError != null && today.isNotEmpty);

  /// Loads the weekly calendar, showing cached days first; a failure stays
  /// in [calendarError] for the calendar page to show.
  Future<void> loadCalendar() async {
    final ticket = ++_calendarTicket;
    calendarLoading = true;
    calendarError = null;
    notifyListeners();
    void show(List<ScheduleDay> value) {
      if (ticket != _calendarTicket) return;
      calendar = value;
      notifyListeners();
    }

    try {
      final result = await catalog.calendar(onCached: show);
      if (ticket == _calendarTicket) {
        calendar = result;
        calendarLoading = false;
        notifyListeners();
      }
    } on Object catch (e) {
      if (ticket == _calendarTicket) {
        calendarError = appLog.failed('读取放送日历', e);
        calendarLoading = false;
        notifyListeners();
      }
    }
  }

  /// The Monday of the schedule week shown, `yyyy-MM-dd`; this week's until
  /// another is chosen.
  String get weekMonday => _weekMonday ?? mondayOf(catalog.scheduleDate);
  String? _weekMonday;
  ScheduleWeek? week;
  bool weekLoading = false;
  String? weekError;
  int _weekTicket = 0;
  int _weekRetries = 0;
  Timer? _weekRetry;

  /// The Monday, `yyyy-MM-dd`, of the week holding [date].
  static String mondayOf(String date) {
    final day = DateTime.parse('${date}T00:00:00Z');
    return day
        .subtract(Duration(days: day.weekday - 1))
        .toIso8601String()
        .substring(0, 10);
  }

  /// Loads the schedule week starting [monday], by default the one shown,
  /// showing a cached copy first; a failure stays in [weekError]. While the
  /// Melon API is still fetching some shows' details, the week loads again
  /// a little later, a few times.
  Future<void> loadWeek([String? monday]) async {
    final target = monday ?? weekMonday;
    final ticket = ++_weekTicket;
    _weekRetry?.cancel();
    if (target != weekMonday) {
      _weekRetries = 0;
      week = null;
    }
    _weekMonday = target;
    weekLoading = true;
    weekError = null;
    notifyListeners();
    unawaited(loadHeat());
    void show(ScheduleWeek value) {
      if (ticket != _weekTicket) return;
      week = value;
      notifyListeners();
    }

    try {
      final result = await catalog.week(target, onCached: show);
      if (ticket == _weekTicket) {
        week = result;
        weekLoading = false;
        notifyListeners();
        if (result.incomplete > 0 && _weekRetries++ < 5) {
          // The API keeps a week missing details for a minute.
          _weekRetry = Timer(
            const Duration(seconds: 65),
            () => loadWeek(target),
          );
        }
      }
    } on Object catch (e) {
      if (ticket == _weekTicket) {
        weekError = appLog.failed('读取一周放送', e);
        weekLoading = false;
        notifyListeners();
      }
    }
  }

  /// The shown week's heat, once loaded; a failure stays in [heatError].
  WeekHeat? heat;
  bool heatLoading = false;
  String? heatError;
  int _heatTicket = 0;
  Timer? _heatPoll;
  bool _followingHeat = false;

  /// While [on], as when the schedule is on screen, the heat loads again
  /// whenever the Melon API recomputes it.
  void followHeat(bool on) {
    if (_followingHeat == on) return;
    _followingHeat = on;
    final expires = heat?.expiresAt;
    // Back on the schedule after the heat expired, it loads at once.
    if (on &&
        !heatLoading &&
        expires != null &&
        expires.isBefore(DateTime.now())) {
      unawaited(loadHeat());
    } else {
      _pollHeat();
    }
  }

  /// Loads the shown week's heat, showing a cached copy first.
  Future<void> loadHeat() async {
    final target = weekMonday;
    final ticket = ++_heatTicket;
    _heatPoll?.cancel();
    if (heat?.monday != target) heat = null;
    heatLoading = true;
    heatError = null;
    notifyListeners();
    void show(WeekHeat value) {
      if (ticket != _heatTicket) return;
      heat = value;
      notifyListeners();
    }

    try {
      final result = await catalog.weekHeat(target, onCached: show);
      if (ticket == _heatTicket) {
        heat = result;
        heatLoading = false;
        notifyListeners();
        _pollHeat();
      }
    } on Object catch (e) {
      if (ticket == _heatTicket) {
        heatError = appLog.failed('读取放送热度', e);
        heatLoading = false;
        notifyListeners();
        _pollHeat();
      }
    }
  }

  /// Asks for the heat again just after it expires on the server, at most
  /// once a minute; a failed load waits a minute too.
  void _pollHeat() {
    _heatPoll?.cancel();
    if (!_followingHeat || heatLoading) return;
    final expires = heatError == null ? heat?.expiresAt : null;
    final wait = expires == null
        ? const Duration(minutes: 1)
        : expires.difference(DateTime.now()) + const Duration(seconds: 5);
    _heatPoll = Timer(
      wait < const Duration(minutes: 1) ? const Duration(minutes: 1) : wait,
      () => unawaited(loadHeat()),
    );
  }

  @override
  void dispose() {
    _weekRetry?.cancel();
    _heatPoll?.cancel();
    super.dispose();
  }

  /// Starts a new search for [query]. With [keepShown], as when only the
  /// filters or the order change, the results shown stay until the new
  /// ones arrive, so the page neither empties nor jumps.
  Future<void> searchSubjects(SubjectQuery query, {bool keepShown = false}) {
    search = keepShown && search.items.isNotEmpty
        ? SearchResults(query: query, items: search.items, stale: true)
        : SearchResults(query: query);
    return _loadSearchPage(0);
  }

  Future<void> loadMore() async {
    if (searching || !search.hasMore) return;
    await _loadSearchPage(search.offset);
  }

  Future<void> retrySearch() => _loadSearchPage(search.requestOffset);

  /// Stops delivering the running search page.
  void cancelSearch() {
    _searchTicket++;
    searching = false;
  }

  /// Shows an earlier search again, reloading it when it was unfinished.
  void restoreSearch(SearchResults value, {required bool reload}) {
    cancelSearch();
    search = value;
    notifyListeners();
    if (reload) unawaited(_loadSearchPage(value.requestOffset));
  }

  Future<void> _loadSearchPage(int offset) async {
    final ticket = ++_searchTicket;
    final previous = search.items.take(offset).toList();
    final query = search.query;
    searching = true;
    search = search.requesting(offset);
    notifyListeners();
    void showPage(SubjectResults page) {
      if (ticket != _searchTicket) return;
      search = SearchResults(
        query: query,
        items: [...previous, ...page.items],
        offset: page.offset,
        total: page.total,
        hasMore: page.hasMore,
        requestOffset: offset,
      );
      notifyListeners();
    }

    try {
      final page = await catalog.search(
        query,
        offset: offset,
        onCached: showPage,
      );
      if (ticket == _searchTicket) {
        search = SearchResults(
          query: query,
          items: [...previous, ...page.items],
          offset: page.offset,
          total: page.total,
          hasMore: page.hasMore,
          requestOffset: offset,
        );
        searching = false;
        notifyListeners();
      }
    } on Object catch (e) {
      if (ticket == _searchTicket) {
        search = search.requesting(offset, error: appLog.failed('搜索番剧', e));
        searching = false;
        notifyListeners();
      }
    }
  }
}
