import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Under the selected [SidebarTile], moved by a `MotionSelection`.
Widget sidebarHighlight(BuildContext context) => DecoratedBox(
  decoration: BoxDecoration(
    borderRadius: controlBorderRadius,
    gradient: accentOf(context).navigation,
  ),
);

/// An entry of the main sidebar or the settings contents column.
class SidebarTile extends StatelessWidget {
  const SidebarTile({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.trailing,
  });
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: ListTile(
      dense: true,
      selected: selected,
      selectedColor: accentOf(context).onNavigation,
      iconColor: Theme.of(context).colorScheme.onSurfaceVariant,
      titleTextStyle: Theme.of(context).textTheme.titleSmall,
      selectedTileColor: Colors.transparent,
      shape: const RoundedRectangleBorder(borderRadius: controlBorderRadius),
      contentPadding: const EdgeInsets.symmetric(horizontal: Gap.md),
      horizontalTitleGap: Gap.lg,
      leading: Icon(icon, size: IconSize.row),
      title: Text(label),
      trailing: trailing,
      onTap: onTap,
    ),
  );
}
