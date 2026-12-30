import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/app_log.dart';
import '../../core/cancellation.dart';
import '../../core/notices.dart';
import '../../domain/sources.dart';
import '../../features/sync/library_sync.dart';
import '../../features/sync/settings_sync.dart';
import '../../features/tracking/tracking_controller.dart';
import '../../integrations/sources/bilibili_account.dart';
import '../../integrations/transfer/pikpak.dart';
import '../core/account_avatar.dart';
import '../core/action_feedback.dart';
import '../core/dialogs.dart';
import '../core/external_link.dart';
import '../core/melon_switch.dart';
import '../core/motion.dart';
import '../core/page_widgets.dart';
import '../core/selection_controls.dart';
import '../core/theme.dart';
import '../core/tone.dart';
import 'qr_picture.dart';
import 'setting_rows.dart';
import 'sync_conflicts.dart';

/// The Bangumi account and what the buttons on its row do.
class BangumiAccountControls {
  const BangumiAccountControls({
    required this.personal,
    required this.onAccountAction,
    required this.onCancelSignIn,
    required this.onUnlock,
    required this.onSaveCredentials,
  });
  final TrackingController personal;
  final VoidCallback onAccountAction;
  final VoidCallback onCancelSignIn;
  final VoidCallback onUnlock;
  final VoidCallback onSaveCredentials;

  bool get signedIn =>
      personal.profile != null &&
      !personal.needsAuthorization &&
      !personal.sessionExpired;
}

/// 账户与同步: the Bangumi account first, as everything personal follows
/// it; other services get one compact row each whose sign-in opens in place.
SettingsSection accountSection({
  required BangumiAccountControls bangumi,
  required SettingsSync sync,
  required LibrarySync library,
  required Future<void> Function(SubscriptionSync value) onSubscriptionSync,
  required PikPakTransfer pikpak,
  required BilibiliAccount bilibili,
}) => SettingsSection(
  id: 'account',
  title: '账户与同步',
  icon: Icons.person_outline,
  groups: [
    SettingsGroup([
      SettingsItem('账户 登录 退出 Bangumi 收藏 进度', _BangumiRow(controls: bangumi)),
      SettingsItem(
        '设置同步 云端 多设备 同步 冲突 上传 下载 订阅 来源 弹幕匹配 播放记录',
        _SyncRow(sync: sync),
      ),
      SettingsItem(
        '订阅同步 其他设备 临时 不缓存 只同步 同步并缓存 下载',
        watch(
          library.settings,
          (context) => SettingRow(
            title: '订阅同步',
            subtitle: switch (library.subscriptionSync) {
              SubscriptionSync.off => '这台设备的订阅只留在本机，也不显示其他设备的订阅',
              SubscriptionSync.keep => '其他设备的订阅在这里显示，新一话不下载',
              SubscriptionSync.cache => '其他设备的订阅在这里也缓存新一话',
            },
            help:
                '只对这台设备生效，其他设备的订阅不受影响\n'
                '在这台设备上订阅的番照常缓存；某部番也可在订阅窗口中单独开关缓存',
            trailing: SizedBox(
              width: 300,
              child: MelonSegmentedControl<SubscriptionSync>(
                semanticLabel: '订阅同步',
                options: {
                  for (final value in SubscriptionSync.values)
                    value: value.label,
                },
                value: library.subscriptionSync,
                onChanged: (value) => unawaited(onSubscriptionSync(value)),
              ),
            ),
          ),
        ),
      ),
    ]),
    SettingsGroup([
      SettingsItem('PikPak 登录 云盘 离线下载 账号 密码', _PikPakRow(pikpak: pikpak)),
      SettingsItem(
        'B 站 哔哩哔哩 bilibili 扫码 登录 大会员 弹幕',
        _BilibiliRow(account: bilibili),
      ),
    ], title: '其他服务'),
  ],
);

class _BangumiRow extends StatelessWidget {
  const _BangumiRow({required this.controls});
  final BangumiAccountControls controls;

  @override
  Widget build(BuildContext context) => watch(
    controls.personal,
    (context) => Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: panelInset,
        vertical: Gap.md,
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: Gap.md,
        spacing: Gap.xl,
        children: [
          _BangumiIdentity(controls: controls),
          _BangumiActions(controls: controls),
        ],
      ),
    ),
  );
}

class _BangumiIdentity extends StatelessWidget {
  const _BangumiIdentity({required this.controls});
  final BangumiAccountControls controls;

  @override
  Widget build(BuildContext context) {
    final personal = controls.personal;
    final account = personal.profile;
    final theme = Theme.of(context);
    final problem =
        account != null && (!controls.signedIn || personal.credentialsUnsaved);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AccountAvatar(
          url: account?.avatarUrl,
          name: account?.nickname ?? '',
          size: 52,
        ),
        const SizedBox(width: Gap.lg),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                account?.nickname ?? '登录 Bangumi',
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: Gap.xs),
              Text(
                _bangumiStatus(personal),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: problem ? toneColor(context, NoticeTone.failed) : null,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

String _bangumiStatus(TrackingController personal) {
  final account = personal.profile;
  if (account == null) return '登录后同步收藏、观看进度和设置';
  if (personal.sessionExpired) return '登录已过期，重新登录后继续同步';
  if (personal.needsAuthorization) return '没有获得钥匙串授权，暂时无法同步';
  if (personal.credentialsUnsaved) return '登录信息未保存，下次启动需重新登录';
  return '@${account.username ?? ''}';
}

class _BangumiActions extends StatelessWidget {
  const _BangumiActions({required this.controls});
  final BangumiAccountControls controls;

  @override
  Widget build(BuildContext context) {
    final personal = controls.personal;
    final signedIn = controls.signedIn;
    return Wrap(
      spacing: Gap.sm,
      runSpacing: Gap.sm,
      children: [
        if (personal.accountBusy && !signedIn)
          TextButton(
            onPressed: controls.onCancelSignIn,
            child: const Text('取消登录'),
          ),
        if (signedIn && personal.credentialsUnsaved)
          FilledButton(
            onPressed: controls.onSaveCredentials,
            child: const Text('保存'),
          ),
        if (signedIn)
          OutlinedButton.icon(
            onPressed: personal.accountBusy
                ? null
                : () => _confirmSignOut(
                    context,
                    title: '退出 Bangumi 登录？',
                    message:
                        '退出后不再同步收藏、观看进度和设置，需要时可以重新在浏览器中授权登录。'
                        '已缓存的番剧、订阅和本机的设置不受影响。',
                    onSignOut: controls.onAccountAction,
                  ),
            icon: const Icon(Icons.logout, size: IconSize.control),
            label: Text(
              !personal.accountBusy
                  ? '退出登录'
                  : personal.signingIn
                  ? '登录中…'
                  : '退出中…',
            ),
          )
        else
          FilledButton.icon(
            onPressed: personal.accountBusy
                ? null
                : personal.needsAuthorization && !personal.sessionExpired
                ? controls.onUnlock
                : controls.onAccountAction,
            icon: const Icon(
              Icons.account_circle_outlined,
              size: IconSize.control,
            ),
            label: Text(
              personal.accountBusy
                  ? '等待浏览器授权…'
                  : personal.sessionExpired
                  ? '重新登录'
                  : personal.needsAuthorization
                  ? '授权钥匙串'
                  : '登录 Bangumi',
            ),
          ),
      ],
    );
  }
}

Future<void> _confirmSignOut(
  BuildContext context, {
  required String title,
  required String message,
  required VoidCallback onSignOut,
}) async {
  final confirmed = await ConfirmDialog(
    title: title,
    message: message,
    confirmLabel: '退出登录',
    destructive: true,
  ).show(context);
  if (confirmed) onSignOut();
}

class _SyncRow extends StatelessWidget {
  const _SyncRow({required this.sync});
  final SettingsSync sync;

  @override
  Widget build(BuildContext context) => ShownClock(
    period: const Duration(seconds: 30),
    builder: (context) => watch(sync, (context) {
      final (String? subtitle, NoticeTone? tone) = switch (sync.status) {
        SettingsSyncStatus.off => (null, null),
        SettingsSyncStatus.signedOut => ('登录 Bangumi 后，设置在登录同一账号的设备间同步', null),
        SettingsSyncStatus.syncing => ('正在同步…', null),
        SettingsSyncStatus.conflict => (
          '${sync.conflicts.length} 项在这台和其他设备上改得不一样，选好保留哪边后同步这几项',
          NoticeTone.warning,
        ),
        SettingsSyncStatus.failed => ('同步失败：${sync.error!}', NoticeTone.failed),
        SettingsSyncStatus.idle => switch (sync.syncedAt) {
          final at? => (_syncedAgo(at), null),
          null => ('等待第一次同步', null),
        },
      };
      final busy = sync.status == SettingsSyncStatus.syncing;
      // Tapping the row flips the switch, as a switch row does; the switch
      // stays its own keyboard stop beside the other actions.
      return SettingRow(
        title: '设置同步',
        subtitle: subtitle,
        subtitleColor: tone == null ? null : toneColor(context, tone),
        help: '订阅、偏好来源、手动匹配的弹幕、播放记录等非设置项会一起同步',
        onTap: () => unawaited(sync.setEnabled(!sync.enabled)),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: Gap.sm,
          children: [
            // Syncing carries on while a choice waits; the button stays.
            if (sync.conflicts.isNotEmpty)
              FilledButton(
                onPressed: () => showSyncConflicts(context, sync),
                child: const Text('选择'),
              )
            else if (sync.enabled &&
                sync.status != SettingsSyncStatus.signedOut)
              IconButton(
                tooltip: '立即同步',
                onPressed: busy ? null : () => unawaited(sync.syncNow()),
                icon: DelayedBusy(
                  busy: busy,
                  builder: (context, shown) => shown
                      ? const BusyIndicator()
                      : const Icon(Icons.sync_rounded, size: IconSize.row),
                ),
              ),
            MelonSwitch(
              value: sync.enabled,
              onChanged: (value) => unawaited(sync.setEnabled(value)),
            ),
          ],
        ),
      );
    }),
  );
}

String _syncedAgo(DateTime at) {
  final passed = DateTime.now().difference(at);
  if (passed.inMinutes < 1) return '刚刚同步';
  if (passed.inHours < 1) return '${passed.inMinutes} 分钟前已同步';
  if (passed.inDays < 1) return '${passed.inHours} 小时前已同步';
  return '${at.month} 月 ${at.day} 日已同步';
}

/// A service's row with one action; its sign-in opens below the row instead
/// of in a dialog.
class _ServiceRow extends StatelessWidget {
  const _ServiceRow({
    required this.logo,
    required this.name,
    required this.status,
    required this.action,
    this.badge,
    this.statusColor,
    this.expanded,
  });

  /// The service's own app icon, from `assets/images/services`.
  final String logo;
  final String name;
  final String status;
  final Widget? badge;
  final Widget? expanded;
  final Color? statusColor;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: motionDuration(context, 240),
      curve: MotionCurves.standard,
      alignment: Alignment.topCenter,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingRow(
            leading: ClipRRect(
              borderRadius: controlBorderRadius,
              child: Image.asset(
                logo,
                width: 36,
                height: 36,
                excludeFromSemantics: true,
              ),
            ),
            title: name,
            subtitle: status,
            subtitleColor: statusColor,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (badge case final badge?) ...[
                  badge,
                  const SizedBox(width: Gap.md),
                ],
                action,
              ],
            ),
          ),
          if (expanded case final child?)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                // Under the row's words, past its icon.
                panelInset + 36 + Gap.lg,
                0,
                panelInset,
                Gap.md,
              ),
              child: child,
            ),
        ],
      ),
    );
  }
}

class _PikPakRow extends StatefulWidget {
  const _PikPakRow({required this.pikpak});
  final PikPakTransfer pikpak;

  @override
  State<_PikPakRow> createState() => _PikPakRowState();
}

class _PikPakRowState extends State<_PikPakRow> {
  final username = TextEditingController();
  final password = TextEditingController();
  final passwordFocus = FocusNode();
  bool open = false;
  bool busy = false;
  String? error;
  String? captcha;
  RequestCancellation? _login;

  PikPakTransfer get pikpak => widget.pikpak;

  @override
  void dispose() {
    username.dispose();
    password.dispose();
    passwordFocus.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = captcha = null;
    });
    try {
      await action();
    } on RequestCancelled {
      // As the user asked.
    } on SourceVerificationRequired catch (failure) {
      // The verification hint under the row says what to do.
      if (mounted) setState(() => captcha = failure.url);
    } on Object catch (failure) {
      final issue = appLog.failed('PikPak 账号操作', failure);
      if (mounted) setState(() => error = issue);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> login() => run(() async {
    if (username.text.trim().isEmpty || password.text.isEmpty) {
      throw StateError('请输入 PikPak 账号和密码');
    }
    final cancel = _login = RequestCancellation();
    try {
      await cancel.race(pikpak.signIn(username.text.trim(), password.text));
    } on RequestCancelled {
      // PikPak may still answer, which must not sign in any more.
      await pikpak.signOut();
      rethrow;
    }
    // Signed in all the same when a search has taken the row away meanwhile.
    if (!mounted) return;
    password.clear();
    setState(() => open = false);
  });

  /// Closes the form with what the last try left, dropping one under way.
  void cancelLogin() {
    setState(() {
      open = false;
      error = captcha = null;
    });
    if (busy) {
      _login?.cancel();
    } else if (pikpak.verificationUrl != null) {
      unawaited(run(pikpak.signOut));
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = pikpak.accountName;
    final verification = captcha ?? pikpak.verificationUrl?.toString();
    final locked = pikpak.needsAuthorization;
    return _ServiceRow(
      logo: 'assets/images/services/pikpak.png',
      name: 'PikPak',
      status: locked ? '登录凭据待解锁' : account ?? '登录后可用云端离线下载',
      action: _action(signedIn: account != null, locked: locked),
      expanded: !open && error == null && verification == null
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (open && account == null && !locked) ..._signInForm(),
                if (error case final message?)
                  Padding(
                    padding: const EdgeInsets.only(top: Gap.md),
                    child: InlineIssue(message),
                  ),
                if (verification != null)
                  ..._verification(verification, signedIn: account != null),
              ],
            ),
    );
  }

  Widget _action({required bool signedIn, required bool locked}) {
    if (locked) {
      return FilledButton(
        onPressed: busy ? null : () => run(pikpak.unlock),
        child: const Text('解锁'),
      );
    }
    if (signedIn) {
      return TextButton(
        onPressed: busy
            ? null
            : () => _confirmSignOut(
                context,
                title: '退出 PikPak 登录？',
                message: '退出后订阅和缓存不能再使用 PikPak 云端离线下载，需要时可以重新登录。',
                onSignOut: () => run(pikpak.signOut),
              ),
        child: Text(busy ? '退出中…' : '退出登录'),
      );
    }
    if (open) {
      return TextButton(onPressed: cancelLogin, child: const Text('取消'));
    }
    return OutlinedButton(
      onPressed: () => setState(() => open = true),
      child: const Text('登录'),
    );
  }

  List<Widget> _signInForm() => [
    ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 380),
      child: AutofillGroup(
        child: Column(
          children: [
            TextField(
              key: const ValueKey('pikpak-username'),
              controller: username,
              enabled: !busy,
              autofocus: true,
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.username],
              onSubmitted: (_) => passwordFocus.requestFocus(),
              decoration: const InputDecoration(
                labelText: 'PikPak 账号',
                hintText: '邮箱或手机号',
              ),
            ),
            const SizedBox(height: Gap.md),
            TextField(
              key: const ValueKey('pikpak-password'),
              controller: password,
              focusNode: passwordFocus,
              enabled: !busy,
              obscureText: true,
              autofillHints: const [AutofillHints.password],
              onSubmitted: (_) => login(),
              decoration: const InputDecoration(labelText: '密码'),
            ),
          ],
        ),
      ),
    ),
    const SizedBox(height: Gap.lg),
    FilledButton(
      onPressed: busy ? null : () => unawaited(login()),
      child: Text(busy ? '连接中…' : '登录 PikPak'),
    ),
  ];

  List<Widget> _verification(String url, {required bool signedIn}) => [
    const SizedBox(height: Gap.sm),
    InlineIssue(
      signedIn
          ? '在 PikPak 官方页面完成验证后，回到缓存页继续下载任务'
          : '在 PikPak 官方页面完成验证后，再点「登录 PikPak」重试',
      tone: NoticeTone.warning,
    ),
    TextButton.icon(
      onPressed: busy ? null : () => openExternal(context, url),
      icon: const Icon(Icons.open_in_new, size: IconSize.small),
      label: const Text('打开 PikPak 验证'),
    ),
  ];
}

class _BilibiliRow extends StatefulWidget {
  const _BilibiliRow({required this.account});
  final BilibiliAccount account;

  @override
  State<_BilibiliRow> createState() => _BilibiliRowState();
}

class _BilibiliRowState extends State<_BilibiliRow> {
  BilibiliQr? qr;
  BilibiliQrState state = BilibiliQrState.waiting;
  Timer? timer;
  bool busy = false;

  /// The code the running request asks about.
  BilibiliQr? asked;
  String? error;

  BilibiliAccount get account => widget.account;

  @override
  void initState() {
    super.initState();
    // The membership may have changed since the app started.
    unawaited(check());
  }

  /// Reads the account's name and membership, showing why it could not.
  Future<void> check() async {
    try {
      await account.refresh();
    } on Object catch (failure) {
      final issue = appLog.failed('读取 B 站登录状态', failure);
      if (mounted) setState(() => error = issue);
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } on Object catch (failure) {
      final issue = appLog.failed('B 站账号操作', failure);
      if (mounted) setState(() => error = issue);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> start() => run(() async {
    timer?.cancel();
    final code = await account.startLogin();
    if (!mounted) return;
    setState(() {
      qr = code;
      state = BilibiliQrState.waiting;
    });
    timer = Timer.periodic(const Duration(seconds: 2), (_) => poll());
  });

  Future<void> poll() async {
    final code = qr;
    if (code == null || identical(asked, code)) return;
    asked = code;
    try {
      final next = await account.poll(code);
      // Signed in even if the code was cancelled meanwhile; the name and
      // membership follow.
      if (next == BilibiliQrState.signedIn) unawaited(check());
      if (!mounted || !identical(qr, code)) return;
      setState(() {
        state = next;
        error = null;
        if (next == BilibiliQrState.signedIn) qr = null;
      });
      if (next == BilibiliQrState.signedIn || next == BilibiliQrState.expired) {
        timer?.cancel();
      }
    } on Object catch (failure) {
      // Shown under the code until the timer asks again with success.
      if (mounted && identical(qr, code)) {
        setState(() => error = appLog.failed('B 站扫码登录', failure));
      }
    } finally {
      if (identical(asked, code)) asked = null;
    }
  }

  void cancel() {
    timer?.cancel();
    setState(() {
      qr = null;
      error = null;
    });
  }

  @override
  Widget build(BuildContext context) => watch(account, (context) {
    final signedIn = account.signedIn && qr == null;
    final code = qr;
    return _ServiceRow(
      logo: 'assets/images/services/bilibili.png',
      name: '哔哩哔哩',
      status: signedIn
          ? account.name ?? 'B 站账号'
          : account.lapsed ?? '登录后可获取更多弹幕，大会员可播放会员剧集',
      statusColor: !signedIn && account.lapsed != null
          ? toneColor(context, NoticeTone.failed)
          : null,
      badge: signedIn
          ? switch (account.membership) {
              final membership? => MelonBadge(membership, color: coral),
              null => null,
            }
          : null,
      action: signedIn
          ? TextButton(
              onPressed: busy
                  ? null
                  : () => _confirmSignOut(
                      context,
                      title: '退出 B 站登录？',
                      message: '退出后按访客读取 B 站的弹幕和视频，弹幕会变少，会员剧集无法播放。需要时可以重新扫码登录。',
                      onSignOut: () => run(account.signOut),
                    ),
              child: Text(busy ? '退出中…' : '退出登录'),
            )
          : code != null
          ? TextButton(onPressed: cancel, child: const Text('取消'))
          : OutlinedButton(
              onPressed: busy ? null : () => unawaited(start()),
              child: Text(busy ? '获取二维码…' : '扫码登录'),
            ),
      expanded: code == null && error == null
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (code != null) _scanning(context, code),
                if (error case final message?)
                  Padding(
                    padding: const EdgeInsets.only(top: Gap.md),
                    child: InlineIssue(message),
                  ),
              ],
            ),
    );
  });

  Widget _scanning(BuildContext context, BilibiliQr code) {
    final expired = state == BilibiliQrState.expired;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Black on white whatever the theme, as phone cameras read it.
        Opacity(
          opacity: expired ? .25 : 1,
          child: ClipRRect(
            borderRadius: controlBorderRadius,
            child: QrPicture(code.url, size: 148, label: 'B 站登录二维码'),
          ),
        ),
        const SizedBox(width: Gap.lg),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(switch (state) {
                BilibiliQrState.scanned => '已扫码，在手机上确认登录',
                BilibiliQrState.expired => '二维码已过期',
                _ => '用 B 站 App 扫码，在手机上确认登录',
              }),
              const SizedBox(height: Gap.xs),
              Text(
                '二维码 3 分钟内有效，不用输入密码',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (expired) ...[
                const SizedBox(height: Gap.md),
                FilledButton.icon(
                  onPressed: busy ? null : () => unawaited(start()),
                  icon: const Icon(
                    Icons.refresh_rounded,
                    size: IconSize.control,
                  ),
                  label: const Text('刷新二维码'),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
