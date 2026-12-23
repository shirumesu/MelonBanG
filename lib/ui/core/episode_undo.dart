import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../domain/catalog.dart';
import 'motion.dart';
import 'theme.dart';

/// The last episode mark, while it can be taken back.
/// [EpisodeUndoLine] shows it.
class EpisodeUndo extends ChangeNotifier {
  ({String text, VoidCallback undo})? _offer;
  Timer? _timer;

  /// Says that [episodes] were marked as [status], in place of the mark
  /// before; [undo] puts back the statuses they had.
  void offer(
    List<Episode> episodes,
    EpisodeStatus status, {
    required VoidCallback undo,
  }) {
    final what = episodes.length == 1
        ? episodes.single.label
        : '${episodes.length} 话';
    _show((
      text: '已将$what标为${status == EpisodeStatus.watched ? '已看' : '未看'}',
      undo: undo,
    ));
    _timer = Timer(Linger.undo, withdraw);
  }

  /// Takes the offer away, as when another show takes its place.
  void withdraw() => _show(null);

  void _show(({String text, VoidCallback undo})? offer) {
    _timer?.cancel();
    if (_offer == offer) return;
    _offer = offer;
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// What [undo] offers to take back, with the button; takes no room while
/// there is nothing.
class EpisodeUndoLine extends StatelessWidget {
  const EpisodeUndoLine(this.undo, {super.key, required this.padding});
  final EpisodeUndo undo;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: undo,
    builder: (context, _) {
      final offer = undo._offer;
      if (offer == null) return const SizedBox.shrink();
      return Padding(
        padding: padding,
        child: Semantics(
          liveRegion: true,
          child: Row(
            children: [
              Flexible(
                child: Text(
                  offer.text,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              const SizedBox(width: Gap.xs),
              TextButton(
                style: compactTextButtonStyle,
                onPressed: () {
                  undo.withdraw();
                  offer.undo();
                },
                child: const Text('撤销'),
              ),
            ],
          ),
        ),
      );
    },
  );
}
