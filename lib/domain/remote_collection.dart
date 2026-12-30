import '../core/json.dart';
import 'catalog.dart';

/// The signed-in user's collection and progress as Bangumi holds them.
/// Entries are in the shape the collection is stored in.
abstract interface class RemoteCollection {
  /// Every anime collected, by its subject. Unless `complete`, some that
  /// Bangumi still holds may be missing.
  Future<({Map<String, Json> entries, bool complete})> entries();

  /// How [subjectId] is collected, null when it is not.
  Future<Json?> entry(int subjectId);

  /// The status of every episode of [subjectId].
  Future<Map<int, EpisodeStatus>> progress(int subjectId);

  /// Collects [subjectId], or changes its entry, as [fields] say.
  Future<void> save(int subjectId, Json fields);

  /// Sets the status of [episodeIds]; the subject has to be collected.
  Future<void> mark(int subjectId, List<int> episodeIds, EpisodeStatus status);
}
