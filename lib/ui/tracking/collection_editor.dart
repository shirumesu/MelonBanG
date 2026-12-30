import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/notices.dart';
import '../../domain/catalog.dart';
import '../../domain/collection_edit.dart';
import '../core/action_feedback.dart';
import '../core/collection_labels.dart';
import '../core/cut_text.dart';
import '../core/dialogs.dart';
import '../core/floating_surface.dart';
import '../core/motion.dart';
import '../core/scroll_edge_fade.dart';
import '../core/selection_controls.dart';
import '../core/subject_cover.dart';
import '../core/theme.dart';
import 'collection_controls.dart';

/// An unsaved drawer edit.
class CollectionDraft {
  const CollectionDraft(
    this.collection, {
    this.completeEpisodes = false,
    this.tagInput = '',
  });
  final SubjectCollection collection;
  final bool completeEpisodes;

  /// A tag typed but not yet added; saving adds it.
  final String tagInput;

  /// Whether it holds anything [saved] does not. A score set before switching
  /// to 想看 is not saved, so it is no change.
  bool changes(SubjectCollection saved) =>
      collection.status != saved.status ||
      (collection.status != CollectionStatus.wish &&
          collection.score != saved.score) ||
      !listEquals(collection.tags, saved.tags) ||
      collection.comment != saved.comment ||
      completeEpisodes ||
      tagInput.trim().isNotEmpty;
}

/// Unsaved drawer edits, kept per account and subject for this app run.
abstract final class CollectionDrafts {
  static final _values = <String, CollectionDraft>{};
  static String key(String user, int? subjectId) => '$user:$subjectId';
  static CollectionDraft? read(String key) => _values[key];
  static bool has(String key) => _values.containsKey(key);
  static void write(String key, CollectionDraft value) => _values[key] = value;
  static void clear(String key) => _values.remove(key);
}

/// Opens the right-side editor. Returns the changed fields, or null when the
/// drawer was closed; closing keeps any difference as a draft.
Future<CollectionChange?> showCollectionDrawer(
  BuildContext context, {
  required Subject subject,
  required String draftKey,
  bool focusComment = false,
}) => showMelonDrawer<CollectionChange>(
  context: context,
  barrierLabel: '关闭编辑收藏',
  builder: (_) => _CollectionDrawer(
    subject: subject,
    draftKey: draftKey,
    focusComment: focusComment,
  ),
);

class _CollectionDrawer extends StatefulWidget {
  const _CollectionDrawer({
    required this.subject,
    required this.draftKey,
    this.focusComment = false,
  });
  final Subject subject;
  final String draftKey;
  final bool focusComment;

  @override
  State<_CollectionDrawer> createState() => _CollectionDrawerState();
}

class _CollectionDrawerState extends State<_CollectionDrawer> {
  late final SubjectCollection saved =
      widget.subject.collection ?? const SubjectCollection();
  late final bool restored = CollectionDrafts.has(widget.draftKey);
  late CollectionDraft draft =
      CollectionDrafts.read(widget.draftKey) ?? CollectionDraft(saved);
  late final comment = TextEditingController(text: draft.collection.comment);
  final commentFocus = FocusNode();
  final GlobalKey commentSection = GlobalKey();

  /// Set once saving found text Bangumi cannot keep, so the hint then follows
  /// each edit.
  bool commentChecked = false;
  late final tagInput = TextEditingController(text: draft.tagInput);
  String? tagError;

  /// How many times saving or adding was refused, each shaking its field.
  int commentRefusals = 0;
  int tagRefusals = 0;

  CollectionStatus? get status => draft.collection.status;
  int get score => draft.collection.score;
  List<String> get tags => draft.collection.tags;

  bool get changed => draft.changes(saved);

  @override
  void dispose() {
    comment.dispose();
    commentFocus.dispose();
    tagInput.dispose();
    super.dispose();
  }

  void _update({
    CollectionStatus? status,
    int? score,
    List<String>? tags,
    String? comment,
    bool? completeEpisodes,
  }) {
    final current = draft.collection;
    setState(
      () => draft = CollectionDraft(
        SubjectCollection(
          status: status ?? current.status,
          score: score ?? current.score,
          tags: tags ?? current.tags,
          comment: comment ?? current.comment,
        ),
        completeEpisodes: completeEpisodes ?? draft.completeEpisodes,
        tagInput: tagInput.text,
      ),
    );
    if (changed) {
      CollectionDrafts.write(widget.draftKey, draft);
    } else {
      CollectionDrafts.clear(widget.draftKey);
    }
  }

  void _discard() {
    CollectionDrafts.clear(widget.draftKey);
    Navigator.pop(context);
  }

  bool _addTags(String text) {
    try {
      final updated = normalizeCollectionTags([
        ...tags,
        ...splitCollectionTags(text),
      ]);
      setState(() => tagError = null);
      tagInput.clear();
      _update(tags: updated);
      return true;
    } on FormatException catch (error) {
      setState(() {
        tagError = error.message;
        tagRefusals++;
      });
      return false;
    }
  }

  void _toggleTag(String tag) {
    if (tags.contains(tag)) {
      _update(tags: [...tags]..remove(tag));
    } else {
      _addTags(tag);
    }
  }

  bool get _canSave =>
      status != null &&
      changed &&
      comment.text.runes.length <= collectionCommentLimit;

  String? get _commentError {
    if (comment.text.runes.length > collectionCommentLimit) return '吐槽超过字数上限';
    return commentChecked ? collectionTextIssue(comment.text) : null;
  }

  /// Points at the comment, scrolled into view and focused, when Bangumi
  /// cannot keep its text.
  bool _commentAccepted() {
    if (collectionTextIssue(comment.text) == null) return true;
    setState(() {
      commentChecked = true;
      commentRefusals++;
    });
    commentFocus.requestFocus();
    Scrollable.ensureVisible(
      commentSection.currentContext!,
      duration: motionDuration(context, 220),
      curve: MotionCurves.standard,
    );
    return false;
  }

  void _save() {
    if (!_canSave) return;
    final tagsAdded = draft.tagInput.trim().isEmpty || _addTags(tagInput.text);
    if (!_commentAccepted() || !tagsAdded) return;
    final value = draft.collection;
    Navigator.pop(
      context,
      CollectionChange(
        status: status != saved.status ? status : null,
        score: score != saved.score && status != CollectionStatus.wish
            ? score
            : null,
        tags: listEquals(tags, saved.tags) ? null : tags,
        comment: value.comment != saved.comment ? value.comment : null,
        completeEpisodes:
            status == CollectionStatus.completed && draft.completeEpisodes,
      ),
    );
  }

  void _rate(int value) {
    if (status != null && status != CollectionStatus.wish) {
      _update(score: value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, meta: true): _save,
        const SingleActivator(LogicalKeyboardKey.enter, control: true): _save,
        const SingleActivator(LogicalKeyboardKey.numpadEnter, meta: true):
            _save,
        const SingleActivator(LogicalKeyboardKey.numpadEnter, control: true):
            _save,
      },
      // Holds focus when nothing in the drawer has it, so the shortcuts work
      // from the moment it opens.
      child: Focus(
        autofocus: !widget.focusComment,
        skipTraversal: true,
        child: FloatingSurface(
          color: scheme.surface,
          borderRadius: BorderRadius.horizontal(
            left: dialogBorderRadius.topLeft,
          ),
          child: SizedBox(
            width: 440,
            height: double.infinity,
            child: Column(
              children: [
                _DrawerHeader(subject: widget.subject),
                // Every field stays built, so saving can scroll to the comment.
                Expanded(
                  child: ScrollEdgeFade(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: dialogInset,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: _fields(context),
                      ),
                    ),
                  ),
                ),
                const Divider(),
                _DrawerActions(
                  onDiscard: changed ? _discard : null,
                  onSave: _canSave ? _save : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _fields(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final wish = status == CollectionStatus.wish;
    return [
      IssueBanner(
        issue: restored && changed ? '已恢复上次未保存的编辑' : null,
        tone: NoticeTone.info,
      ),
      _Section(
        title: '状态',
        detail: status == null ? '选择收藏状态后可保存' : null,
        child: MelonSegmentedControl<CollectionStatus>(
          options: collectionLabels,
          value: status,
          semanticLabel: '收藏状态',
          onChanged: (value) => _update(
            status: value,
            completeEpisodes: value == CollectionStatus.completed,
          ),
        ),
      ),
      _Section(
        title: '我的评分',
        detail: wish ? '想看状态不能评分' : null,
        child: Container(
          padding: const EdgeInsets.fromLTRB(Gap.sm, Gap.sm, Gap.xs, Gap.sm),
          decoration: BoxDecoration(
            color: scheme.surfaceContainer,
            borderRadius: controlBorderRadius,
          ),
          child: Row(
            children: [
              StarRating(
                value: wish ? 0 : score,
                size: 22,
                labelWidth: 80,
                enabled: status != null && !wish,
                onTap: _rate,
              ),
              const Spacer(),
              if (score > 0 && !wish)
                TextButton(
                  style: insetTextButtonStyle,
                  onPressed: () => _update(score: 0),
                  child: const Text('清除'),
                ),
            ],
          ),
        ),
      ),
      _Section(
        title: '标签',
        detail: '${tags.length} / $collectionTagLimit',
        child: _tagEditor(context),
      ),
      _commentField(),
      if (status == CollectionStatus.completed)
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: draft.completeEpisodes,
          onChanged: (value) => _update(completeEpisodes: value ?? false),
          title: const Text('同时将全部正片标为已看'),
        ),
    ];
  }

  Widget _commentField() => _Section(
    key: commentSection,
    title: '吐槽',
    child: MotionShake(
      trigger: commentRefusals,
      child: TextField(
        controller: comment,
        focusNode: commentFocus,
        autofocus: widget.focusComment,
        minLines: 4,
        maxLines: 8,
        onChanged: (value) => _update(comment: value),
        decoration: InputDecoration(
          hintText: '写一句吐槽…',
          counterText: '${comment.text.runes.length}/$collectionCommentLimit',
          errorText: _commentError,
          errorMaxLines: 2,
        ),
      ),
    ),
  );

  /// The tags chosen, a field to add more and the popular ones to toggle.
  Widget _tagEditor(BuildContext context) {
    final popular = widget.subject.tags.map((tag) => tag.name).take(16);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(Gap.sm),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHigh,
            borderRadius: controlBorderRadius,
          ),
          child: Wrap(
            spacing: Gap.sm,
            runSpacing: Gap.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final tag in tags)
                InputChip(
                  label: Text(tag),
                  onDeleted: () => _toggleTag(tag),
                  deleteButtonTooltipMessage: '移除 $tag',
                ),
              MotionShake(
                trigger: tagRefusals,
                child: SizedBox(
                  width: 180,
                  child: TextField(
                    controller: tagInput,
                    decoration: const InputDecoration(
                      hintText: '回车或逗号添加',
                      filled: false,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: Gap.xs,
                        vertical: Gap.sm,
                      ),
                    ),
                    onSubmitted: _addTags,
                    onChanged: (value) {
                      if (endsWithTagSeparator(value)) {
                        _addTags(value);
                      } else {
                        _update();
                      }
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        if (tagError case final error?)
          Padding(
            padding: const EdgeInsets.only(top: Gap.sm),
            child: InlineIssue(error),
          ),
        if (popular.isNotEmpty) ...[
          const SizedBox(height: Gap.sm),
          TagToggles(
            tags: popular,
            selected: tags.toSet(),
            onToggle: _toggleTag,
          ),
        ],
      ],
    );
  }
}

/// A titled part of the drawer, with an optional note beside the title.
class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.child,
    this.detail,
    super.key,
  });
  final String title;
  final Widget child;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: Gap.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(title, style: text.titleSmall),
              if (detail case final detail?) ...[
                const SizedBox(width: Gap.sm),
                Expanded(
                  child: Text(
                    detail,
                    style: text.bodySmall,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: Gap.sm),
          child,
        ],
      ),
    );
  }
}

/// The subject's cover and title, with a way to close keeping the draft.
class _DrawerHeader extends StatelessWidget {
  const _DrawerHeader({required this.subject});
  final Subject subject;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(dialogInset, Gap.lg, Gap.md, Gap.md),
      child: Row(
        children: [
          SizedBox.fromSize(
            size: CoverSize.row,
            child: CoverFrame(
              radius: badgeBorderRadius,
              child: SubjectCover(
                url: subject.coverUrl,
                title: subject.title,
                id: subject.id,
              ),
            ),
          ),
          const SizedBox(width: Gap.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('编辑收藏', style: text.titleMedium),
                CutText(subject.title, style: text.bodySmall),
              ],
            ),
          ),
          IconButton(
            tooltip: '关闭（保留草稿）',
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }
}

/// Discarding, offered with [onDiscard] only, and saving, enabled with
/// [onSave].
class _DrawerActions extends StatelessWidget {
  const _DrawerActions({required this.onDiscard, required this.onSave});
  final VoidCallback? onDiscard;
  final VoidCallback? onSave;

  @override
  Widget build(BuildContext context) {
    final saveKeys = defaultTargetPlatform == TargetPlatform.macOS
        ? '⌘ + Enter'
        : 'Ctrl + Enter';
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: dialogInset,
        vertical: Gap.md,
      ),
      child: Row(
        children: [
          const Spacer(),
          if (onDiscard case final discard?)
            TextButton(onPressed: discard, child: const Text('放弃修改')),
          const SizedBox(width: Gap.sm),
          Tooltip(
            message: saveKeys,
            child: FilledButton(onPressed: onSave, child: const Text('保存')),
          ),
        ],
      ),
    );
  }
}
