import 'package:flutter/foundation.dart';

import '../../domain/catalog.dart';
import 'tracking_repository.dart';

/// The subject detail page: the shown subject, its loading state and
/// collection edits. A newer [open] or [cancel] discards older results.
class SubjectController extends ChangeNotifier {
  SubjectController(this.tracking);
  final TrackingRepository tracking;

  Subject? subject;
  bool loading = false;

  /// Whether the running load has yet to show a detail: until then the page
  /// has only the card it was opened from. Afterwards its sections show
  /// their own progress, and a saved detail refreshes without one.
  bool waiting = false;
  int _ticket = 0;
  int _saveTicket = 0;

  int? get id => subject?.id;

  /// Shows [item] at once, then its detail and personal progress as they
  /// arrive.
  Future<void> open(Subject item) async {
    final ticket = ++_ticket;
    subject = item;
    loading = waiting = true;
    notifyListeners();
    try {
      final detail = await tracking.subject(
        item.id,
        onAvailable: (value) {
          if (ticket != _ticket) return;
          subject = value.pending?.contains('base') ?? false
              ? item.withSections(value)
              : value;
          waiting = false;
          notifyListeners();
        },
      );
      if (ticket == _ticket) subject = detail;
    } catch (_) {
      // Failures of a replaced load are not this page's to report.
      if (ticket == _ticket) rethrow;
    } finally {
      if (ticket == _ticket) {
        loading = waiting = false;
        notifyListeners();
      }
    }
  }

  /// Shows an earlier subject without loading it.
  void show(Subject? item) {
    _ticket++;
    subject = item;
    loading = waiting = false;
    notifyListeners();
  }

  /// Stops delivering the running load.
  void cancel() {
    _ticket++;
    loading = waiting = false;
  }

  /// Saves [change], returning the episodes it marked
  /// ([TrackingRepository.setCollection]).
  Future<Map<int, EpisodeStatus>> saveCollection(
    int subjectId,
    CollectionChange change,
  ) => _save(
    subjectId,
    () => tracking.setCollection(subjectId, change),
    (item, marked) => item.copyWith(
      collection: (item.collection ?? const SubjectCollection()).apply(change),
      episodes: marked.isEmpty && change.episodes.isEmpty
          ? null
          : [
              for (final episode in item.episodes)
                if (change.episodes[episode.id] case final status?)
                  episode.withStatus(status)
                else if (marked.containsKey(episode.id))
                  episode.withStatus(EpisodeStatus.watched)
                else
                  episode,
            ],
    ),
  );

  Future<void> saveEpisodes(
    int subjectId,
    List<int> ids,
    EpisodeStatus status,
  ) => _save(
    subjectId,
    () => tracking.setEpisodes(subjectId, ids, status),
    (item, _) => item.copyWith(
      episodes: [
        for (final episode in item.episodes)
          if (ids.contains(episode.id)) episode.withStatus(status) else episode,
      ],
    ),
  );

  /// Saves the edit of [subjectId] to Bangumi, then reflects it and what
  /// [write] returns in the detail if that is still the one shown.
  Future<T> _save<T>(
    int subjectId,
    Future<T> Function() write,
    Subject Function(Subject, T) update,
  ) async {
    final ticket = _ticket;
    final user = tracking.account.userId;
    final result = await write();
    if (ticket == _ticket &&
        subject?.id == subjectId &&
        user == tracking.account.userId) {
      _saveTicket++;
      subject = update(subject!, result);
      notifyListeners();
    }
    return result;
  }

  /// Reloads the shown detail after an edit; navigation or a newer edit wins.
  Future<void> reload() async {
    final current = subject;
    if (current == null) return;
    final ticket = _ticket;
    final save = ++_saveTicket;
    final user = tracking.account.userId;
    final detail = await tracking.subject(current.id);
    if (ticket == _ticket &&
        save == _saveTicket &&
        subject?.id == current.id &&
        user == tracking.account.userId) {
      subject = detail;
      notifyListeners();
    }
  }
}
