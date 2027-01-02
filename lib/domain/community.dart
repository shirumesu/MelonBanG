import 'catalog.dart';

class CommunityEntry {
  const CommunityEntry({
    required this.id,
    required this.userId,
    required this.author,
    this.avatarUrl,
    this.score = 0,
    this.status,
    this.replies = 0,
    this.title,
    this.text = '',
    this.time,
  });
  final int id;
  final String userId;
  final String author;
  final String? avatarUrl;
  final String? title;
  final int score;
  final int replies;
  final CollectionStatus? status;
  final String text;

  /// Unix seconds.
  final int? time;
}

class TopicPost {
  const TopicPost({
    required this.id,
    required this.author,
    this.avatarUrl,
    this.time,
    this.content = '',
    this.replies = const [],
  });
  final int id;
  final String author;
  final String? avatarUrl;

  /// Unix seconds.
  final int? time;

  /// Bangumi BBCode.
  final String content;
  final List<TopicPost> replies;
}

class CommunityPage {
  const CommunityPage({required this.entries, required this.total});
  final List<CommunityEntry> entries;
  final int total;
}

abstract interface class SubjectCommunitySource {
  String get userId;
  AccountProfile? get profile;

  /// [segment] is `comments`, `reviews` or `topics`.
  Future<CommunityPage> page(
    int subjectId,
    String segment, {
    int offset = 0,
    bool refresh = false,
  });

  /// The opening post, then the replies.
  Future<List<TopicPost>> topic(int topicId);

  /// BBCode; a review's listing holds only its start.
  Future<String> blog(int entryId);

  /// Oldest first.
  Future<List<TopicPost>> episodeComments(
    int episodeId, {
    bool refresh = false,
  });
  Future<List<Subject>> relations(int subjectId, {bool refresh = false});
}
