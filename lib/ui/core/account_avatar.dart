import 'package:material_ui/material_ui.dart';

import 'cached_image.dart';
import 'motion.dart';
import 'theme.dart';

class AccountAvatar extends StatelessWidget {
  const AccountAvatar({
    required this.name,
    super.key,
    this.url,
    this.size = 36,
  });
  final String? url;
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // The name is empty before signing in.
    final fallback = ColoredBox(
      color: name.isEmpty
          ? scheme.surfaceContainerHigh
          : badgeInk(grape, false),
      child: Center(
        child: name.isEmpty
            ? Icon(
                Icons.person_outline,
                size: size * .55,
                color: scheme.onSurfaceVariant,
              )
            : Text(
                name.characters.first,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
      ),
    );
    return ClipOval(
      child: SizedBox.square(
        dimension: size,
        child: url == null || url!.isEmpty
            ? fallback
            : CachedImage(
                url: url!,
                cacheWidth: imageDecodeWidth(context, size),
                fit: BoxFit.cover,
                frameBuilder: (_, child, frame, synchronous) => ImageFadeIn(
                  frame: frame,
                  synchronous: synchronous,
                  placeholder: fallback,
                  child: child,
                ),
                errorBuilder: (_, error, stack) => fallback,
              ),
      ),
    );
  }
}
