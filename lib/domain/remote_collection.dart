import '../core/json.dart';
import 'catalog.dart';

/// Entries are in the shape the collection is stored in.
abstract interface class RemoteCollection {
  /// By subject. Unless `complete`, some that Bangumi still holds may be
  /// missing.
  Future<({Map<String, Json> entries, bool complete})> entries();

  /// Null when it is not collected.
  Future<Json?> entry(int subjectId);

  Future<Map<int, EpisodeStatus>> progress(int subjectId);

  /// Collects [subjectId] when it is not yet.
  Future<void> save(int subjectId, Json fields);

  /// The subject has to be collected.
  Future<void> mark(int subjectId, List<int> episodeIds, EpisodeStatus status);
}
