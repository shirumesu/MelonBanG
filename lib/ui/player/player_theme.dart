import 'package:material_ui/material_ui.dart';

import '../core/overlay_glass.dart';

/// Player tweaks on top of the shell theme; the side panel follows the app's
/// light or dark theme.
ThemeData playerTheme(ThemeData base) {
  final scheme = base.colorScheme;
  return base.copyWith(
    iconTheme: IconThemeData(color: scheme.onSurfaceVariant, size: 20),
    progressIndicatorTheme: base.progressIndicatorTheme.copyWith(
      color: scheme.primary,
      linearTrackColor: scheme.onSurface.withValues(alpha: .12),
    ),
    listTileTheme: base.listTileTheme.copyWith(
      selectedTileColor: scheme.primary.withValues(alpha: .1),
      selectedColor: scheme.primary,
    ),
  );
}

/// Outlined buttons on the dark overlay: a faint fill with a light edge.
final ButtonStyle overlayOutlinedButtonStyle = OutlinedButton.styleFrom(
  foregroundColor: Colors.white,
  backgroundColor: overlayFill,
  side: const BorderSide(color: overlayOutline),
);
