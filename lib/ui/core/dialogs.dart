import 'package:material_ui/material_ui.dart';

import 'motion.dart';
import 'pointer_lamp.dart';
import 'theme.dart';

/// [showDialog] whose dialog settles in from slightly smaller as it fades.
/// The page behind only dims: moving or blurring the whole window to set a
/// dialog off read as the window lurching.
Future<T?> showMelonDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) => _pushDialog<T>(context: context, builder: builder, preview: false);

/// A window opened by clicking content: grows a little from the click
/// point as it fades in.
Future<T?> showMelonPreviewDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Offset? origin,
}) => _pushDialog<T>(
  context: context,
  builder: builder,
  preview: true,
  origin: origin ?? LampPointer.instance.position,
);

Future<T?> _pushDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  required bool preview,
  Offset? origin,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  final reduced = motionReduced(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  return navigator.push<T>(
    _MelonDialogRoute<T>(
      builder: builder,
      themes: themes,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black.withValues(alpha: dark ? 0.44 : 0.28),
      style: _DialogStyle(preview: preview, reduced: reduced, origin: origin),
    ),
  );
}

/// A sheet that slides in from the window's right edge over a light
/// barrier, such as the collection editor: in over 280 ms, settling without
/// a bounce, and out over 180 ms, gathering speed. Under reduced motion it
/// fades.
Future<T?> showMelonDrawer<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  required String barrierLabel,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final dark = Theme.of(context).brightness == Brightness.dark;
  return navigator.push<T>(
    _MelonDrawerRoute<T>(
      builder: builder,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierLabel: barrierLabel,
      barrierColor: Colors.black.withValues(alpha: dark ? .3 : .18),
      reduced: motionReduced(context),
    ),
  );
}

class _MelonDrawerRoute<T> extends _WindowRoute<T> {
  _MelonDrawerRoute({
    required super.builder,
    required super.themes,
    required super.barrierLabel,
    required super.barrierColor,
    required super.reduced,
  });

  @override
  Duration get transitionDuration =>
      Duration(milliseconds: reduced ? 100 : 280);

  @override
  Duration get reverseTransitionDuration =>
      Duration(milliseconds: reduced ? 100 : 180);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => themes.wrap(
    Align(
      alignment: AlignmentDirectional.centerEnd,
      child: AnimatedBuilder(
        animation: animation,
        child: Builder(builder: builder),
        builder: (context, child) {
          final t = animation.value.clamp(0.0, 1.0);
          if (reduced) {
            return Opacity(
              opacity: MotionCurves.fade.transform(t),
              child: child,
            );
          }
          // Out: still at first, then faster and faster.
          final shown = motionReversing(animation)
              ? 1 - MotionCurves.exitForward.transform(1 - t)
              : MotionCurves.drawer.transform(t);
          final rtl = Directionality.of(context) == TextDirection.rtl;
          return FractionalTranslation(
            translation: Offset((rtl ? -1 : 1) * (1 - shown), 0),
            child: child,
          );
        },
      ),
    ),
  );
}

/// Staggers a preview window's own floating actions 60ms after the window,
/// from scale 0.7 on a softer spring.
class PreviewActionAppear extends StatelessWidget {
  const PreviewActionAppear({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (motionReduced(context)) return child;
    const delay = 45;
    const duration = 240;
    const total = delay + duration;
    const start = delay / total;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: total),
      child: child,
      builder: (context, raw, child) {
        final local = ((raw - start) / (1 - start)).clamp(0.0, 1.0);
        final scale =
            0.7 + 0.3 * MotionCurves.previewActionSpring.transform(local);
        final opacity = MotionCurves.fade.transform(
          (local / 0.35).clamp(0.0, 1.0),
        );
        return Opacity(
          opacity: opacity,
          child: Transform.scale(scale: scale, child: child),
        );
      },
    );
  }
}

/// Asks to confirm [title], with [message] or [content]; [show] completes
/// with true only when confirmed. [destructive] is for what cannot be undone:
/// confirming is red and cancelling takes the focus, so Enter changes nothing.
class ConfirmDialog extends StatelessWidget {
  const ConfirmDialog({
    required this.title,
    required this.confirmLabel,
    this.message,
    this.content,
    this.destructive = false,
    this.enabled = true,
    super.key,
  }) : assert(
         (message == null) != (content == null),
         'Provide either message or content, not both',
       );

  final String title;
  final String confirmLabel;
  final String? message;
  final Widget? content;
  final bool destructive;
  final bool enabled;

  Future<bool> show(BuildContext context) async {
    final confirmed = await showMelonDialog<bool>(
      context: context,
      builder: (context) => this,
    );
    return confirmed ?? false;
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(title),
    content: SizedBox(width: 420, child: content ?? Text(message!)),
    actions: [
      TextButton(
        autofocus: destructive,
        onPressed: () => Navigator.pop(context, false),
        child: const Text('取消'),
      ),
      FilledButton(
        style: destructive
            ? destructiveButtonStyle(Theme.of(context).colorScheme)
            : null,
        onPressed: enabled ? () => Navigator.pop(context, true) : null,
        child: Text(confirmLabel),
      ),
    ],
  );
}

/// A dialog's title row with a close button at its end; what follows it
/// stands [dialogInset] from the sides.
class DialogHeader extends StatelessWidget {
  const DialogHeader(
    this.title, {
    super.key,
    this.onClose,
    this.actions = const [],
  });
  final String title;

  /// Closes the dialog; popping its route by default.
  final VoidCallback? onClose;

  /// Before the close button.
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(dialogInset, Gap.lg, Gap.md, Gap.xs),
    child: Row(
      children: [
        Expanded(
          child: Text(title, style: Theme.of(context).textTheme.titleMedium),
        ),
        ...actions,
        IconButton(
          tooltip: '关闭',
          onPressed: onClose ?? () => Navigator.pop(context),
          icon: const Icon(Icons.close),
        ),
      ],
    ),
  );
}

class _DialogStyle {
  const _DialogStyle({
    required this.preview,
    required this.reduced,
    this.origin,
  });
  final bool preview;
  final bool reduced;
  final Offset? origin;
}

/// A window over the page, a dialog or a drawer, built in the themes of
/// the page that opened it and dismissed by a click on the dimmed page.
abstract class _WindowRoute<T> extends PopupRoute<T> {
  _WindowRoute({
    required this.builder,
    required this.themes,
    required this.barrierLabel,
    required this.barrierColor,
    required this.reduced,
  });
  final WidgetBuilder builder;
  final CapturedThemes themes;
  @override
  final String barrierLabel;
  @override
  final Color barrierColor;
  final bool reduced;

  @override
  bool get barrierDismissible => true;
}

class _MelonDialogRoute<T> extends _WindowRoute<T> {
  _MelonDialogRoute({
    required super.builder,
    required super.themes,
    required super.barrierLabel,
    required super.barrierColor,
    required this.style,
  }) : super(reduced: style.reduced);
  final _DialogStyle style;

  @override
  Duration get transitionDuration =>
      Duration(milliseconds: style.reduced ? 100 : (style.preview ? 260 : 220));

  @override
  Duration get reverseTransitionDuration =>
      Duration(milliseconds: style.reduced ? 100 : (style.preview ? 150 : 140));

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => themes.wrap(SafeArea(child: Builder(builder: builder)));

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final t = animation.value.clamp(0.0, 1.0);
    if (style.reduced) {
      return Opacity(opacity: MotionCurves.fade.transform(t), child: child);
    }
    final reversing = motionReversing(animation);
    if (style.preview) {
      return _previewTransition(context, child, t, reversing);
    }
    return _panelTransition(child, t, reversing);
  }

  Widget _panelTransition(Widget child, double t, bool reversing) {
    final opacity = reversing
        ? MotionCurves.exit.transform(t)
        : MotionCurves.fade.transform((t / 0.31).clamp(0.0, 1.0));
    final p = reversing
        ? MotionCurves.exit.transform(t)
        : MotionCurves.standard.transform(t);
    final scale = reversing ? 0.98 + 0.02 * p : 0.97 + 0.03 * p;
    final dy = (reversing ? 2.0 : 4.0) * (1 - p);
    return Opacity(
      opacity: opacity,
      child: Transform.translate(
        offset: Offset(0, dy),
        child: Transform.scale(scale: scale, child: child),
      ),
    );
  }

  Widget _previewTransition(
    BuildContext context,
    Widget child,
    double t,
    bool reversing,
  ) {
    final opacity = reversing
        ? MotionCurves.exit.transform(t)
        : MotionCurves.fade.transform((t / 0.26).clamp(0.0, 1.0));
    final p = reversing
        ? MotionCurves.exit.transform(t)
        : MotionCurves.standard.transform(t);
    final scale = reversing ? 0.96 + 0.04 * p : 0.92 + 0.08 * p;
    final alignment = _clickAlignment(context, style.origin);
    return Opacity(
      opacity: opacity,
      child: Transform.scale(scale: scale, alignment: alignment, child: child),
    );
  }

  static Alignment _clickAlignment(BuildContext context, Offset? click) {
    if (click == null) return Alignment.center;
    final size = MediaQuery.sizeOf(context);
    if (size.width <= 0 || size.height <= 0) return Alignment.center;
    return Alignment(
      (click.dx / size.width * 2 - 1).clamp(-0.85, 0.85),
      (click.dy / size.height * 2 - 1).clamp(-0.85, 0.85),
    );
  }
}
