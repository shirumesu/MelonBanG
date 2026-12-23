import 'package:material_ui/material_ui.dart';

import '../core/notices.dart';
import '../ui/core/account_avatar.dart';
import '../ui/core/motion.dart';
import '../ui/core/rolling_text.dart';
import '../ui/core/sidebar_tile.dart';
import '../ui/core/skin.dart';
import '../ui/core/theme.dart';
import '../ui/core/tone.dart';

class AppSidebar extends StatelessWidget {
  const AppSidebar({
    super.key,
    required this.route,
    required this.nickname,
    required this.onNavigate,
    required this.onOpenAccount,
    this.watchingCount = 0,
    this.downloadCount = 0,
    this.attentionCount = 0,
    this.attentionFailed = false,
    this.username,
    this.avatarUrl,
    this.selectedRoute,
    this.sourcesWarning = false,
    this.accountIssue,
  });
  final String route;
  final String nickname;
  final String? username;
  final String? avatarUrl;

  /// Why the signed-in account cannot sync, shown in place of its handle.
  final String? accountIssue;
  final String? selectedRoute;
  final int watchingCount;
  final int downloadCount;

  /// Subscriptions waiting on the user, marked on 缓存 where they show:
  /// failed when one of them failed, a warning when episodes are only late.
  final int attentionCount;
  final bool attentionFailed;
  final bool sourcesWarning;
  final ValueChanged<String> onNavigate;
  final VoidCallback onOpenAccount;

  /// The entry standing for the current page; detail pages reached from
  /// 首页 keep it selected.
  String? get _selected {
    final active = selectedRoute ?? route;
    if (const ['subject', 'calendar', 'search', 'resources'].contains(active)) {
      return 'home';
    }
    return _entries.containsKey(active) ? active : null;
  }

  /// Each entry's label and icon, by the route it leads to.
  static const _entries = <String, (String, IconData)>{
    'home': ('首页', Icons.explore_outlined),
    'tracking': ('追番', Icons.favorite_border),
    'downloads': ('缓存', Icons.download_outlined),
    'sources': ('数据源', Icons.hub_outlined),
    'settings': ('设置', Icons.settings_outlined),
  };

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(gradient: sidebarSurface(context)),
    child: Stack(
      fit: StackFit.expand,
      children: [
        // The top edge fades into the title bar the way the right edge
        // fades into the page.
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: Gap.xl,
          child: DecoratedBox(
            decoration: BoxDecoration(gradient: sidebarTopFade(context)),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(Gap.md),
          // One highlight glides between entries instead of each lighting up.
          child: MotionSelection<String>(
            selected: _selected,
            highlight: sidebarHighlight(context),
            builder: (context, keyOf) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SkinSlot(
                  SkinSpot.brand,
                  child: _BrandHome(onTap: () => onNavigate('home')),
                ),
                _entry(keyOf, 'home'),
                _entry(
                  keyOf,
                  'tracking',
                  count: watchingCount > 0 ? '$watchingCount' : null,
                ),
                _entry(
                  keyOf,
                  'downloads',
                  count: downloadCount > 0 ? '$downloadCount' : null,
                  alert: attentionCount > 0 ? '有订阅需要处理' : null,
                  tone: attentionFailed
                      ? NoticeTone.failed
                      : NoticeTone.warning,
                ),
                const Expanded(child: SkinSlot(SkinSpot.sidebarRest)),
                _entry(
                  keyOf,
                  'sources',
                  alert: sourcesWarning ? '有数据源需要处理' : null,
                  tone: NoticeTone.warning,
                ),
                _entry(keyOf, 'settings'),
                const SizedBox(height: Gap.sm),
                _AccountCard(
                  nickname: nickname,
                  username: username,
                  avatarUrl: avatarUrl,
                  accountIssue: accountIssue,
                  onTap: onOpenAccount,
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Widget _entry(
    Key Function(String) keyOf,
    String target, {
    String? count,

    /// What the dot marking something to deal with says; null for no dot.
    String? alert,
    NoticeTone tone = NoticeTone.failed,
  }) {
    final (label, icon) = _entries[target]!;
    return _SidebarEntry(
      tileKey: keyOf(target),
      label: label,
      icon: icon,
      selected: _selected == target,
      onTap: () => onNavigate(target),
      count: count,
      alert: alert,
      tone: tone,
    );
  }
}

class _BrandHome extends StatelessWidget {
  const _BrandHome({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: Gap.lg),
    child: Tooltip(
      message: '返回首页',
      child: Material(
        color: Colors.transparent,
        borderRadius: controlBorderRadius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey('brand-home'),
          onTap: onTap,
          child: Semantics(
            button: true,
            label: 'MelonBanG，返回首页',
            excludeSemantics: true,
            child: Padding(
              padding: const EdgeInsets.all(Gap.sm),
              child: Image.asset('assets/images/logotype.png', width: 150),
            ),
          ),
        ),
      ),
    ),
  );
}

class _SidebarEntry extends StatelessWidget {
  const _SidebarEntry({
    required this.tileKey,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    required this.count,
    required this.alert,
    required this.tone,
  });

  /// The [MotionSelection] key that places the highlight on this entry.
  final Key tileKey;
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  final String? count;
  final String? alert;
  final NoticeTone tone;

  @override
  Widget build(BuildContext context) {
    final count = this.count;
    final alert = this.alert;
    final accent = accentOf(context);
    final dot = Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        color: toneColor(context, tone),
        shape: BoxShape.circle,
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: Gap.xs),
      child: SidebarTile(
        key: tileKey,
        label: label,
        icon: icon,
        selected: selected,
        onTap: onTap,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Fades as the count comes and goes, such as when the last
            // download finishes.
            MotionSwap(
              value: count != null,
              scale: .6,
              child: count == null
                  ? const SizedBox.shrink()
                  : _CountBump(
                      count: count,
                      child: AnimatedDefaultTextStyle(
                        duration: motionDuration(context, 200),
                        style: appFont.copyWith(
                          fontSize: FontSize.caption,
                          color: selected
                              ? accent.onNavigation
                              : Theme.of(context).colorScheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                        child: RollingText(count),
                      ),
                    ),
            ),
            if (alert != null) ...[
              if (count != null) const SizedBox(width: Gap.sm),
              Tooltip(
                message: alert,
                child: Semantics(label: alert, child: dot),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The signed-in account at the sidebar's foot, opening 设置.
class _AccountCard extends StatelessWidget {
  const _AccountCard({
    required this.nickname,
    required this.username,
    required this.avatarUrl,
    required this.accountIssue,
    required this.onTap,
  });
  final String nickname;
  final String? username;
  final String? avatarUrl;
  final String? accountIssue;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    // The sidebar's own ground, which fades into the page beside it.
    color: Colors.transparent,
    borderRadius: controlBorderRadius,
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(Gap.sm),
        child: Row(
          children: [
            SkinSlot(
              SkinSpot.avatar,
              child: AccountAvatar(
                url: avatarUrl,
                name: username == null ? '' : nickname,
                size: 32,
              ),
            ),
            const SizedBox(width: Gap.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    nickname,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: FontSize.small,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                  Text(
                    accountIssue ??
                        (username == null ? '登录 Bangumi' : '@$username'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: FontSize.small,
                      color: accountIssue == null
                          ? Theme.of(context).colorScheme.onSurfaceVariant
                          : toneColor(context, NoticeTone.failed),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

// Swells a sidebar count for a moment when it grows, such as a download
/// just added from another page, so the eye finds where it went.
class _CountBump extends StatefulWidget {
  const _CountBump({required this.count, required this.child});
  final String count;
  final Widget child;

  @override
  State<_CountBump> createState() => _CountBumpState();
}

class _CountBumpState extends State<_CountBump>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  late final Animation<double> _scale = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(
        begin: 1.0,
        end: 1.4,
      ).chain(CurveTween(curve: Curves.easeOut)),
      weight: 35,
    ),
    TweenSequenceItem(
      tween: Tween(
        begin: 1.4,
        end: 1.0,
      ).chain(CurveTween(curve: Curves.easeIn)),
      weight: 65,
    ),
  ]).animate(_controller);

  /// When the first count showed: counts restored as the app starts
  /// appear without a swell.
  static DateTime? _firstShown;

  @override
  void initState() {
    super.initState();
    final first = _firstShown ??= DateTime.now();
    // A count appearing later went from none to one or more.
    if (DateTime.now().difference(first) > const Duration(seconds: 3)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _bump());
    }
  }

  @override
  void didUpdateWidget(_CountBump oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = int.tryParse(oldWidget.count) ?? 0;
    final after = int.tryParse(widget.count) ?? 0;
    if (after > before) _bump();
  }

  void _bump() {
    if (mounted && !MediaQuery.disableAnimationsOf(context)) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      ScaleTransition(scale: _scale, child: widget.child);
}
