import 'package:material_ui/material_ui.dart';

import '../core/overlay_glass.dart';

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

final ButtonStyle overlayOutlinedButtonStyle = OutlinedButton.styleFrom(
  foregroundColor: Colors.white,
  backgroundColor: overlayFill,
  side: const BorderSide(color: overlayOutline),
);
