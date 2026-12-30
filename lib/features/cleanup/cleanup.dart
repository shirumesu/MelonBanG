import 'package:flutter/foundation.dart';

import '../../core/app_log.dart';
import '../../core/labeled.dart';

/// How old something has to be to be cleaned.
enum CleanupRange implements Labeled {
  all('全部'),
  week('7 天前'),
  month('30 天前'),
  season('上季及更早');

  const CleanupRange(this.label);
  @override
  final String label;

  /// Reckoned at [now]: what was used or changed from then on stays; null
  /// when nothing does.
  DateTime? before(DateTime now) => switch (this) {
    all => null,
    week => now.subtract(const Duration(days: 7)),
    month => now.subtract(const Duration(days: 30)),
    season => DateTime(now.year, (now.month - 1) ~/ 3 * 3 + 1),
  };
}

/// What an item holds: its size, and what that is where it says more, such as
/// a number of episodes.
typedef CleanupUsage = ({int bytes, String? note});

/// One sort of thing the user can clean.
class CleanupItem {
  const CleanupItem({
    required this.label,
    required this.usage,
    required this.clean,
    this.risk,
    this.dated = true,
    this.restarts = false,
  });
  final String label;

  /// What is lost with it, told once it is picked; null for a cache, which
  /// fills again by itself.
  final String Function()? risk;

  /// Whether its parts have a time. One without is cleaned whole in every
  /// range, and always measured and cleaned with none.
  final bool dated;

  /// Whether the app starts again afterwards.
  final bool restarts;
  final Future<CleanupUsage> Function(DateTime? before) usage;
  final Future<void> Function(DateTime? before) clean;

  bool get cache => risk == null;
}

/// What is in the cleaning window: what there is to clean, what of it is
/// picked and how old, and how the last cleaning went.
class Cleanup extends ChangeNotifier {
  Cleanup(this.items, {required this.compact})
    : picked = {
        for (final item in items)
          if (item.cache) item,
      };
  final List<CleanupItem> items;

  /// Gives the space of what was removed back to the disk.
  final Future<void> Function() compact;
  final Set<CleanupItem> picked;
  CleanupRange range = CleanupRange.all;

  /// What each item holds in all and within [range]; absent until measured.
  Map<CleanupItem, ({CleanupUsage all, CleanupUsage within})> usages = {};

  /// Why an item could not be measured or cleaned.
  Map<CleanupItem, String> get issues => {..._uncleaned, ..._unmeasured};
  Map<CleanupItem, String> _unmeasured = {};
  final _uncleaned = <CleanupItem, String>{};
  bool running = false;

  /// What the last cleaning freed, null before one.
  int? freed;

  /// Why the space did not all go back to the disk.
  String? unfreed;
  int _measurement = 0;
  bool _disposed = false;

  /// What the caches take in all.
  Future<int> cacheBytes() async {
    final usages = await Future.wait([
      for (final item in items)
        if (item.cache) item.usage(null),
    ]);
    return usages.fold<int>(0, (sum, usage) => sum + usage.bytes);
  }

  DateTime? _before(CleanupItem item, DateTime now) =>
      item.dated ? range.before(now) : null;

  /// Whether [item] has something to clean within [range]; true until that
  /// is known.
  bool holds(CleanupItem item) => switch (usages[item]?.within) {
    (:final bytes, :final note) => bytes > 0 || note != null,
    null => true,
  };

  Iterable<CleanupItem> get _due =>
      items.where((item) => picked.contains(item) && holds(item));
  bool get destructive => _due.any((item) => !item.cache);
  bool get idle => _due.isEmpty;

  /// What cleaning now frees.
  int get bytes =>
      _due.fold(0, (sum, item) => sum + (usages[item]?.within.bytes ?? 0));

  void toggle(CleanupItem item) {
    if (!picked.remove(item)) picked.add(item);
    freed = null;
    notifyListeners();
  }

  Future<void> select(CleanupRange value) {
    range = value;
    freed = null;
    notifyListeners();
    return measure();
  }

  Future<void> measure() async {
    final ticket = ++_measurement;
    final now = DateTime.now();
    final measured = <CleanupItem, ({CleanupUsage all, CleanupUsage within})>{};
    final unmeasured = <CleanupItem, String>{};
    await Future.wait([
      for (final item in items)
        () async {
          try {
            final all = await item.usage(null);
            final before = _before(item, now);
            measured[item] = (
              all: all,
              within: before == null ? all : await item.usage(before),
            );
          } on Object catch (error, stack) {
            unmeasured[item] =
                '无法统计：${appLog.failed('统计「${item.label}」', error, stack)}';
          }
        }(),
    ]);
    if (ticket != _measurement || _disposed) return;
    usages = measured;
    _unmeasured = unmeasured;
    notifyListeners();
  }

  /// Cleans what is picked, in the order listed; one that fails says so and
  /// the others go on. Returns whether the app has to start again.
  Future<bool> run() async {
    final due = _due.toList();
    final now = DateTime.now();
    var bytes = 0;
    var restart = false;
    running = true;
    freed = null;
    unfreed = null;
    _uncleaned.clear();
    notifyListeners();
    for (final item in due) {
      try {
        await item.clean(_before(item, now));
        bytes += usages[item]?.within.bytes ?? 0;
        restart |= item.restarts;
        // What cannot be undone takes another pick to do again.
        if (!item.cache) picked.remove(item);
      } on Object catch (error, stack) {
        _uncleaned[item] =
            '没能清理：${appLog.failed('清理「${item.label}」', error, stack)}';
      }
    }
    try {
      await compact();
    } on Object catch (error, stack) {
      unfreed = appLog.failed('整理数据库文件', error, stack);
    }
    running = false;
    freed = bytes;
    await measure();
    return restart;
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
