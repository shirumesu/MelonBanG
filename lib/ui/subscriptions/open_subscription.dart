import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/app_log.dart';
import '../../domain/catalog.dart';
import '../../features/subscriptions/subscription_controller.dart';
import '../core/action_feedback.dart';
import '../core/dialogs.dart';
import '../core/motion.dart';
import 'subscription_dialogs.dart';

/// [showSubscription] for show [id], of which no more is known: the window
/// opens at once and fills in once the episodes are read.
Future<void> openSubscription(
  BuildContext context, {
  required SubscriptionController controller,
  required int id,
  required List<String> preferredGroups,
  required ValueChanged<String> onError,
  MarkWatching markWatching = MarkWatching.unavailable,
}) => showMelonDialog<void>(
  context: context,
  builder: (context) => _Reading(
    title: controller.subscriptions[id]?.title ?? '订阅更新',
    read: () => controller.detail(id),
    builder: (subject) => SubscriptionDialog(
      controller: controller,
      subject: subject,
      preferredGroups: preferredGroups,
      onError: onError,
      markWatching: markWatching,
    ),
  ),
);

class _Reading extends StatefulWidget {
  const _Reading({
    required this.title,
    required this.read,
    required this.builder,
  });
  final String title;
  final Future<Subject> Function() read;
  final Widget Function(Subject subject) builder;

  @override
  State<_Reading> createState() => _ReadingState();
}

class _ReadingState extends State<_Reading> {
  Subject? _subject;
  String? _issue;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read() async {
    try {
      final subject = await widget.read();
      if (mounted) setState(() => _subject = subject);
    } on Object catch (error) {
      final issue = appLog.failed('读取订阅的番剧', error);
      if (mounted) setState(() => _issue = issue);
    }
  }

  void _retry() {
    setState(() => _issue = null);
    unawaited(_read());
  }

  @override
  Widget build(BuildContext context) {
    if (_subject case final subject?) return widget.builder(subject);
    final issue = _issue;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: SubscriptionDialog.width,
        // About what the filter and the preview take, so the window hardly
        // grows as they come.
        height: 220,
        child: Center(
          child: issue == null
              ? DelayedBusy(
                  busy: true,
                  builder: (_, shown) =>
                      shown ? const BusyIndicator() : const SizedBox.shrink(),
                )
              : InlineIssue(issue, onRetry: _retry),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
