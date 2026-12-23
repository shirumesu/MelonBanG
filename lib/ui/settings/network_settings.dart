import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/notices.dart';
import '../../core/proxy.dart';
import '../../features/network/connectivity.dart';
import '../core/action_feedback.dart';
import '../core/cut_text.dart';
import '../core/motion.dart';
import '../core/notice_cards.dart';
import '../core/page_widgets.dart';
import '../core/selection_controls.dart';
import '../core/theme.dart';
import '../core/tone.dart';
import 'setting_rows.dart';

SettingsSection networkSection({
  required NetworkProxy proxy,
  required ConnectivityCheck connectivity,
}) => SettingsSection(
  id: 'network',
  title: '网络',
  icon: Icons.lan_outlined,
  groups: [
    SettingsGroup([
      SettingsItem(
        '代理 proxy 系统代理 http https socks5 vpn 翻墙 梯子 代理地址 端口 自定义',
        ListenableBuilder(
          listenable: proxy,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingRow(
                title: '网络代理',
                subtitle: proxy.describe(),
                help:
                    '自动检测：有系统代理就用系统代理；没有时，检测到 TUN 模式就把连接都交给它，由代理软件的规则决定走不走代理，否则找 Clash、v2rayN 等软件常用的本机端口（7890、7897、10808 等）\n'
                    '作用于 Bangumi、资源站、弹幕、PikPak、更新和在线播放\n'
                    'BT 下载与做种不走这里的代理\n'
                    'TUN 模式会接管所有流量，BT 没速度时给 MelonBanG 加直连规则\n'
                    '系统代理只读手动设置的地址，不支持 PAC',
                trailing: MelonChoiceMenu<ProxyMode>(
                  options: {
                    for (final mode in ProxyMode.values) mode: mode.label,
                  },
                  value: proxy.mode,
                  onSelected: (mode) => unawaited(proxy.setMode(mode)),
                ),
              ),
              if (proxy.mode == ProxyMode.custom) ...[
                const InsetDivider(),
                _ProxyAddress(proxy: proxy),
              ],
            ],
          ),
        ),
      ),
      SettingsItem(
        '直连 代理 分流 记住 网站 自动切换 连不上 回退',
        ListenableBuilder(
          listenable: proxy.routes,
          builder: (context, _) {
            final sites = proxy.routes.proxied.keys.toList().reversed.toList();
            return SettingRow(
              title: '改为经由代理的网站',
              subtitle: sites.isEmpty
                  ? '暂无'
                  : sites.length <= 4
                  ? sites.join('、')
                  : '${sites.take(4).join('、')} 等 ${sites.length} 个',
              help:
                  '请求默认直接连接，不经过代理\n'
                  '某个网站直连不上或被拦截、经由代理能访问时，自动改为经由代理并记在这台设备上；'
                  '之后经代理失败时会再试直连\n'
                  '5 秒内连接没建立视为连不上',
              trailing: TextButton(
                onPressed: sites.isEmpty
                    ? null
                    : () => unawaited(proxy.routes.clear()),
                child: const Text('清空'),
              ),
            );
          },
        ),
      ),
    ], title: '代理'),
    SettingsGroup([
      SettingsItem(
        '连通性 测试 网络 诊断 延迟 bangumi 资源 弹幕',
        _Connectivity(check: connectivity),
      ),
    ], title: '连通性测试'),
  ],
);

class _ProxyAddress extends StatefulWidget {
  const _ProxyAddress({required this.proxy});
  final NetworkProxy proxy;
  @override
  State<_ProxyAddress> createState() => _ProxyAddressState();
}

class _ProxyAddressState extends State<_ProxyAddress> {
  late final input = TextEditingController(text: widget.proxy.address);
  final focus = FocusNode();
  String? error;
  bool saved = false;
  late Notices notices;

  @override
  void initState() {
    super.initState();
    focus.addListener(() {
      if (!focus.hasFocus) unawaited(save());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    notices = NoticesScope.of(context);
  }

  /// An address typed but not yet saved, when the row goes before the
  /// field loses focus, such as on leaving settings: saved when valid, and
  /// otherwise said in a notice, since the field that would say why is gone.
  @override
  void deactivate() {
    if (input.text.trim() != widget.proxy.address) {
      unawaited(
        widget.proxy
            .setAddress(input.text)
            .catchError(
              (Object e) => notices.show(
                Notice(
                  '代理地址没有保存',
                  detail: (e as FormatException).message,
                  tone: NoticeTone.failed,
                ),
              ),
              test: (e) => e is FormatException,
            ),
      );
    }
    super.deactivate();
  }

  @override
  void dispose() {
    input.dispose();
    focus.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (input.text.trim() == widget.proxy.address && error == null) return;
    try {
      await widget.proxy.setAddress(input.text);
      if (mounted) {
        setState(() {
          error = null;
          saved = true;
        });
      }
    } on FormatException catch (e) {
      if (mounted) {
        setState(() {
          error = e.message;
          saved = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => SettingRow(
    title: '代理地址',
    subtitle: saved ? '已保存' : null,
    trailing: SizedBox(
      width: 300,
      child: MotionShake(
        trigger: error,
        child: TextField(
          controller: input,
          focusNode: focus,
          decoration: InputDecoration(
            hintText: 'http:// 或 https:// 或 socks5://127.0.0.1:7890',
            errorText: error,
            errorMaxLines: 2,
          ),
          onChanged: (_) {
            if (saved || error != null) {
              setState(() {
                saved = false;
                error = null;
              });
            }
          },
          onSubmitted: (_) => save(),
        ),
      ),
    ),
  );
}

/// The connectivity test: a summary that filters the results, then one row
/// per group, open when the group has a problem or is opened by hand.
class _Connectivity extends StatefulWidget {
  const _Connectivity({required this.check});
  final ConnectivityCheck check;

  @override
  State<_Connectivity> createState() => _ConnectivityState();
}

enum _ProbeFilter { all, problems }

class _ConnectivityState extends State<_Connectivity> {
  _ProbeFilter _filter = _ProbeFilter.all;

  /// Groups opened or closed by hand; the rest follow their results.
  final _toggled = <String, bool>{};

  /// Tested again on their own: they stay listed among the problems, so that
  /// how they did is seen.
  final _retested = <String>{};
  bool _wasRunning = false;

  ConnectivityCheck get check => widget.check;

  static bool _problem(ProbeResult? result) =>
      result?.state == ProbeState.failed || result?.state == ProbeState.limited;

  void _show(_ProbeFilter filter) => setState(() {
    _filter = filter;
    _retested.clear();
  });

  void _retest(Iterable<ProbeTarget> targets) {
    final ids = [for (final target in targets) target.id];
    setState(() => _retested.addAll(ids));
    unawaited(check.retest(ids));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: check,
    builder: (context, _) {
      final targets = check.targets;
      final results = check.results;
      // A finished test with problems shows only those first.
      if (_wasRunning && !check.running) {
        _filter = targets.any((t) => _problem(results[t.id]))
            ? _ProbeFilter.problems
            : _ProbeFilter.all;
        _toggled.clear();
        _retested.clear();
      }
      _wasRunning = check.running;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ConnectivityHeader(check: check),
          if (results.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                panelInset,
                0,
                panelInset,
                Gap.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _filters(targets, results),
                  const SizedBox(height: Gap.sm),
                  // Grows with its open groups: the settings page scrolls,
                  // so opened results are never clipped into a nested list.
                  _groups(context, targets, results),
                  if (check.proxy.throughTun &&
                      targets.any(
                        (t) => results[t.id]?.state == ProbeState.failed,
                      )) ...[
                    const SizedBox(height: Gap.sm),
                    Text(
                      'TUN 模式下由代理软件的分流规则决定走不走代理，连不上的网站多半被设成了直连，请在代理软件里改为走代理',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ],
              ),
            ),
        ],
      );
    },
  );

  Widget _filters(List<ProbeTarget> targets, Map<String, ProbeResult> results) {
    int count(ProbeState state) =>
        targets.where((t) => results[t.id]?.state == state).length;
    final failed = count(ProbeState.failed);
    final limited = count(ProbeState.limited);
    return Wrap(
      spacing: Gap.sm,
      runSpacing: Gap.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        MelonChip(
          tinted: true,
          label: '全部',
          count: '${targets.length}',
          selected: _filter == _ProbeFilter.all,
          onPressed: () => _show(_ProbeFilter.all),
        ),
        MelonChip(
          tinted: true,
          label: '有问题',
          count: '${failed + limited}',
          selected: _filter == _ProbeFilter.problems,
          onPressed: failed + limited == 0
              ? null
              : () => _show(_ProbeFilter.problems),
        ),
        const SizedBox(width: Gap.xs),
        _Tally(
          tone: NoticeTone.done,
          count: count(ProbeState.reachable),
          label: '正常',
        ),
        if (limited > 0)
          _Tally(tone: NoticeTone.warning, count: limited, label: '受限'),
        if (failed > 0)
          _Tally(tone: NoticeTone.failed, count: failed, label: '失败'),
      ],
    );
  }

  Widget _groups(
    BuildContext context,
    List<ProbeTarget> targets,
    Map<String, ProbeResult> results,
  ) {
    final groups = <String, List<ProbeTarget>>{};
    for (final target in targets) {
      if (_filter == _ProbeFilter.problems &&
          !_problem(results[target.id]) &&
          !_retested.contains(target.id)) {
        continue;
      }
      (groups[target.group] ??= []).add(target);
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: insetSurface(context),
        borderRadius: controlBorderRadius,
      ),
      child: groups.isEmpty
          ? const EmptyState.compact(text: '没有需要关注的服务')
          : Padding(
              padding: const EdgeInsets.symmetric(vertical: Gap.xs),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final MapEntry(key: name, value: members)
                      in groups.entries)
                    ..._group(context, name, members, results),
                ],
              ),
            ),
    );
  }

  List<Widget> _group(
    BuildContext context,
    String name,
    List<ProbeTarget> members,
    Map<String, ProbeResult> results,
  ) {
    final wrong = members.where((t) => _problem(results[t.id])).toList();
    final problems = wrong.length;
    final failing = members.any(
      (t) => results[t.id]?.state == ProbeState.failed,
    );
    final busy = members.any((t) => results[t.id]?.state == ProbeState.running);
    final open =
        _toggled[name] ?? (_filter == _ProbeFilter.problems || problems > 0);
    final small = Theme.of(context).textTheme.bodySmall;
    final ok = members
        .where((t) => results[t.id]?.state == ProbeState.reachable)
        .length;
    return [
      FoldHeader(
        title: name,
        count: members.length,
        open: open,
        onTap: () => setState(() => _toggled[name] = !open),
        padding: const EdgeInsets.fromLTRB(Gap.md, Gap.sm, Gap.md, Gap.sm),
        trailing: busy
            ? const BusyIndicator(size: 12)
            : problems > 0
            ? Row(
                mainAxisSize: MainAxisSize.min,
                spacing: Gap.sm,
                children: [
                  Text(
                    '$problems 项有问题',
                    style: small?.copyWith(
                      color: toneColor(
                        context,
                        failing ? NoticeTone.failed : NoticeTone.warning,
                      ),
                    ),
                  ),
                  if (problems > 1)
                    TextButton(
                      onPressed: () => _retest(wrong),
                      style: compactTextButtonStyle,
                      child: const Text('全部重试'),
                    ),
                ],
              )
            : ok == members.length
            ? Text(
                '全部正常',
                style: small?.copyWith(
                  color: toneColor(context, NoticeTone.done),
                ),
              )
            : null,
      ),
      MotionReveal(
        visible: open,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final target in members)
              Padding(
                padding: const EdgeInsets.fromLTRB(40, 0, Gap.md, 0),
                child: _ProbeRow(
                  target: target,
                  result: results[target.id],
                  onRetry: _problem(results[target.id])
                      ? () => _retest([target])
                      : null,
                ),
              ),
          ],
        ),
      ),
    ];
  }
}

/// Starts the test and says how far it got.
class _ConnectivityHeader extends StatelessWidget {
  const _ConnectivityHeader({required this.check});
  final ConnectivityCheck check;

  @override
  Widget build(BuildContext context) {
    final targets = check.targets;
    final results = check.results;
    final done = targets
        .where(
          (t) => switch (results[t.id]?.state) {
            ProbeState.reachable ||
            ProbeState.limited ||
            ProbeState.failed => true,
            _ => false,
          },
        )
        .length;
    final route = check.proxy.describe();
    return SettingRow(
      title: '检查各项服务能否连接',
      // Only a proxy in use is worth a line; the proxy row above says
      // the rest.
      subtitle: check.running
          ? '正在测试 $done/${targets.length}'
          : route.contains('经由')
          ? route
          : null,
      trailing: FilledButton.icon(
        onPressed: check.running ? check.stop : () => unawaited(check.runAll()),
        icon: Icon(
          check.running ? Icons.stop_rounded : Icons.network_check,
          size: IconSize.control,
        ),
        label: SteadyLabel(
          labels: const ['停止测试', '开始测试', '重新测试'],
          current: check.running
              ? '停止测试'
              : results.isEmpty
              ? '开始测试'
              : '重新测试',
        ),
      ),
    );
  }
}

class _Tally extends StatelessWidget {
  const _Tally({required this.tone, required this.count, required this.label});
  final NoticeTone tone;
  final int count;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(
        toneIcon(tone),
        size: IconSize.small,
        color: toneColor(context, tone),
      ),
      const SizedBox(width: Gap.xs),
      Text(
        '$label $count',
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(fontFeatures: tabularFigures),
      ),
    ],
  );
}

class _ProbeRow extends StatelessWidget {
  const _ProbeRow({
    required this.target,
    required this.result,
    required this.onRetry,
  });
  final ProbeTarget target;
  final ProbeResult? result;

  /// Null unless the service had a problem.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: ControlHeight.small,
    child: Row(
      children: [
        Expanded(
          child: Tooltip(message: '${target.url}', child: CutText(target.name)),
        ),
        const SizedBox(width: Gap.sm),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 240),
          child: ProbeStatus(result),
        ),
        if (onRetry != null) ...[
          const SizedBox(width: Gap.sm),
          TextButton(
            onPressed: onRetry,
            style: compactTextButtonStyle,
            child: const Text('重试'),
          ),
        ],
      ],
    ),
  );
}

/// A probe's outcome: latency when the service answered, otherwise why not.
/// Probes go without a token, mostly to bare hosts, so 401 or 404 still
/// means the service answered; only the limited codes are worth showing.
class ProbeStatus extends StatelessWidget {
  const ProbeStatus(this.result, {super.key});
  final ProbeResult? result;

  @override
  Widget build(BuildContext context) {
    final value = result;
    final (String? text, NoticeTone? tone) = switch (value?.state) {
      null || ProbeState.waiting => ('—', null),
      ProbeState.running => (null, null),
      ProbeState.reachable => (
        '${value!.elapsed!.inMilliseconds} ms',
        NoticeTone.done,
      ),
      ProbeState.limited => ('HTTP ${value!.status}', NoticeTone.warning),
      ProbeState.failed => (value!.error!, NoticeTone.failed),
    };
    if (text == null) return const BusyIndicator(size: 12);
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (tone != null) ...[
          Icon(
            toneIcon(tone),
            size: IconSize.small,
            color: toneColor(context, tone),
          ),
          const SizedBox(width: Gap.xs),
        ],
        Flexible(
          child: CutText(
            text,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(fontFeatures: tabularFigures),
          ),
        ),
      ],
    );
    // A limited service still answered; how fast shows on hover.
    return switch (value) {
      ProbeResult(state: ProbeState.limited, :final elapsed?) => Tooltip(
        message: '${elapsed.inMilliseconds} ms',
        child: row,
      ),
      _ => row,
    };
  }
}
