import '../../core/app_log.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../domain/catalog.dart';
import '../../domain/chinese_script.dart';
import '../../domain/sources.dart';
import '../../domain/torrent_identity.dart';
import '../../domain/transfer.dart';
import '../downloads/download_repository.dart';
import 'resource_metadata.dart';
import 'source_registry.dart';

/// Torrent search across the usable index sources, and enqueueing of its
/// results with their subject/chapter context.
class ReleaseSearch {
  ReleaseSearch(this.api, this.registry, this.downloads);
  final ApiClient api;
  final SourceRegistry registry;
  final DownloadRepository downloads;

  /// Searches every name of [terms], each with its episode term. Each
  /// keyword/source pair publishes through [onUpdate] as soon as its RSS
  /// arrives; optional metadata pages enrich results later and never discard
  /// usable downloads. Releases they list beyond a search feed's limit join
  /// when their title holds every word of the keyword.
  Future<ReleaseSearchResult> search(
    Subject subject,
    ResourceTerms terms, {
    int? episodeId,
    void Function(ReleaseSearchResult)? onUpdate,
    RequestCancellation? cancel,
    bool includeMetadata = true,
  }) async {
    cancel?.throwIfCancelled();
    final keywords = terms.searchNames
        .map(
          (e) => [
            e,
            terms.episodeKeyword.trim(),
          ].where((e) => e.isNotEmpty).join(' '),
        )
        .toList();
    if (keywords.isEmpty) return const ReleaseSearchResult();
    for (final transfer in downloads.transfers.whereType<PreparedTransfer>()) {
      transfer.prepare();
    }
    final run = _ReleaseSearchRun(
      registry,
      keywords,
      subject: subject,
      episodeId: episodeId,
      onUpdate: onUpdate,
      cancel: cancel,
    )..emit();
    await Future.wait(
      run.sources.expand(
        (source) => keywords.map((name) async {
          if (!run.current()) return;
          final succeeded = await run.searchKeyword(source, name);
          if (succeeded && includeMetadata) await run.enrich(source, name);
        }),
      ),
    );
    cancel?.throwIfCancelled();
    return run.snapshot();
  }

  Future<DownloadTask> enqueue(
    ReleaseCandidate candidate, {
    required CacheMethod method,
    int? episodeId,
    RequestCancellation? cancel,
  }) async {
    final release = candidate.release;
    final context = TaskContext(
      subjectId: candidate.subjectId,
      episodeId: episodeId ?? candidate.episodeId,
      coverUrl: candidate.coverUrl,
      releaseGroups: release.releaseGroups,
    );
    if (release.locator.startsWith('magnet:')) {
      return await downloads.addMagnet(
        release.locator,
        method: method,
        context: context,
      );
    }
    final bytes = await api.bytes(
      Uri.parse(release.locator),
      // Even a season's batch torrent is a few hundred kilobytes.
      maxBytes: 8 << 20,
      tooLarge: '种子文件过大，可能不是种子',
      cancel: cancel,
    );
    return await downloads.addTorrent(
      bytes,
      release.title,
      method: method,
      context: context,
    );
  }
}

final _keywordWhitespace = RegExp(r'\s+');

/// Whether [title] holds every word of [keyword], as the site search matched
/// it, ignoring case and script.
bool _mentions(String title, String keyword) {
  String fold(String text) => simplifiedChinese(text).toLowerCase();
  final text = fold(title);
  return fold(keyword)
      .split(_keywordWhitespace)
      .where((e) => e.isNotEmpty)
      .every(text.contains);
}

/// One [ReleaseSearch.search]: its sources' progress and the candidates
/// found so far.
class _ReleaseSearchRun {
  _ReleaseSearchRun(
    this.registry,
    this.keywords, {
    required this.subject,
    required this.episodeId,
    required this.onUpdate,
    required this.cancel,
  }) : sources = registry.usableOf(SourceKind.torrent) {
    for (final source in sources) {
      progress[source.id] = SourceProgress(
        sourceId: source.id,
        sourceName: source.name,
        total: keywords.length,
      );
      listed[source.id] = <String>{};
    }
  }

  final SourceRegistry registry;
  final List<String> keywords;
  final Subject subject;
  final int? episodeId;
  final void Function(ReleaseSearchResult)? onUpdate;
  final RequestCancellation? cancel;
  final List<SourceInstance> sources;
  final progress = <String, SourceProgress>{};

  // One candidate per torrent, whichever sites list it; each site counts
  // the torrents it lists.
  final candidates = <String, ReleaseCandidate>{};
  final listed = <String, Set<String>>{};
  final metadata = <String, TorrentRelease>{};
  final pages = <Uri, Future<String>>{};
  final failures = <String, Object>{};

  bool current() => cancel?.isCancelled != true;

  ReleaseSearchResult snapshot() => ReleaseSearchResult(
    candidates: candidates.values.toList(),
    sources: progress.values.toList(),
  );

  void emit() {
    if (current()) onUpdate?.call(snapshot());
  }

  ReleaseCandidate _found(SourceInstance source, TorrentRelease release) =>
      ReleaseCandidate(
        candidateId: newId(),
        sourceId: source.id,
        sourceName: source.name,
        release: release,
        subjectId: subject.id,
        episodeId: episodeId,
        coverUrl: subject.coverUrl,
      );

  /// Searches [source] for [name]; true when its feed answered.
  Future<bool> searchKeyword(SourceInstance source, String name) async {
    try {
      final rows = await registry
          .torrent(source.id)
          .search(name, cancel: cancel);
      if (!current()) return false;
      _addListed(source, rows);
      return true;
    } on Object catch (e) {
      failures[source.id] = e;
      final state = progress[source.id]!;
      progress[source.id] = state.copyWith(
        failed: state.failed + 1,
        message: appLog.failed('在「${source.name}」搜索', e),
      );
      return false;
    } finally {
      _completeKeyword(source);
    }
  }

  void _addListed(SourceInstance source, List<TorrentRelease> rows) {
    for (final row in rows) {
      final identity = torrentIdentity(row.locator);
      listed[source.id]!.add(identity);
      if (candidates[identity] case final candidate?) {
        candidates[identity] = candidate.listedBy(source.id);
        continue;
      }
      final known = metadata[identity];
      candidates[identity] = _found(
        source,
        known == null ? row : row.enrich(known),
      );
    }
  }

  void _completeKeyword(SourceInstance source) {
    final state = progress[source.id]!;
    final completed = state.completed + 1;
    progress[source.id] = state.copyWith(
      completed: completed,
      resultCount: listed[source.id]!.length,
      status: completed < state.total
          ? null
          : state.failed == 0
          ? SearchStatus.ready
          : state.failed == state.total
          ? SearchStatus.error
          : SearchStatus.partial,
    );
    // The Sources page and sidebar learn how the index did once
    // every keyword answered.
    if (completed == state.total && current()) {
      if (state.failed < state.total) {
        registry.succeeded(source.id);
      } else {
        registry.failed(source.id, failures[source.id]!);
      }
    }
    emit();
  }

  Future<void> enrich(SourceInstance source, String name) async {
    try {
      await for (final rows
          in registry
              .torrent(source.id)
              .metadata(name, pages: pages, cancel: cancel)) {
        if (!current()) return;
        _addMetadata(source, name, rows);
        emit();
      }
    } on Object catch (error) {
      // Optional site metadata must never discard usable RSS downloads.
      appLog.ignored('读取「${source.name}」的字幕组信息', error);
      if (current()) {
        progress[source.id] = progress[source.id]!.copyWith(
          metadataMessage: '部分字幕组信息暂不可用',
        );
        emit();
      }
    }
  }

  void _addMetadata(
    SourceInstance source,
    String name,
    List<TorrentRelease> rows,
  ) {
    for (final row in rows) {
      final identity = torrentIdentity(row.locator);
      metadata[identity] = row;
      final candidate = candidates[identity];
      if (candidate != null) {
        listed[source.id]!.add(identity);
        candidates[identity] = candidate
            .listedBy(source.id)
            .withRelease(candidate.release.enrich(row));
      } else if (_mentions(row.title, name)) {
        listed[source.id]!.add(identity);
        candidates[identity] = _found(source, row);
      }
    }
  }
}
