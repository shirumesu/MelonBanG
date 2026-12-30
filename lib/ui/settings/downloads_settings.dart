import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_log.dart';
import '../../core/notices.dart';
import '../../domain/bittorrent_settings.dart';
import '../../features/appearance/appearance.dart';
import '../core/byte_units.dart';
import '../core/motion.dart';
import '../core/notice_cards.dart';
import '../core/panel.dart';
import '../core/selection_controls.dart';
import '../core/theme.dart';
import '../core/tone.dart';
import 'setting_rows.dart';

/// Words the BT settings search matches while they wait for cache tasks.
const _keywords =
    'bt 下载 做种 上传 限速 不限速 限制速度 下载速度 上传速度 同时下载 '
    '启动时继续任务 做种方案 适量分享 停止分享 持续分享 目标分享率 累计分享时间 '
    '同时分享 每任务连接上限 监听端口 dht 节点发现 upnp nat 自动端口映射 ipv6 '
    '仅连接加密用户 恢复推荐值';

/// BT downloading and seeding, shown once cache tasks are restored; a row
/// per setting, so the search finds just that row.
SettingsSection downloadsSection({
  required ValueListenable<bool> available,
  required ValueListenable<String?> issue,
  required ValueListenable<BitTorrentSettings> settings,
  required Future<void> Function(BitTorrentSettings) onSave,
}) => SettingsSection.watching(
  id: 'downloads',
  title: '下载与做种',
  icon: Icons.swap_vert,
  listenable: Listenable.merge([available, issue, settings]),
  groups: () {
    if (!available.value) {
      return [
        SettingsGroup([
          SettingsItem(_keywords, _DownloadsUnavailable(issue: issue.value)),
        ]),
      ];
    }
    final rows = _BitTorrentRows(settings.value, onSave);
    return [rows.downloading, rows.sharing, rows.connections];
  },
);

class _BitTorrentRows {
  const _BitTorrentRows(this.settings, this.onSave);
  final BitTorrentSettings settings;
  final Future<void> Function(BitTorrentSettings) onSave;

  SettingsItem item(String keywords, _FormRowBuilder builder) => SettingsItem(
    'bt $keywords',
    _BitTorrentRow(settings: settings, onSave: onSave, builder: builder),
  );

  SettingsGroup get downloading => SettingsGroup([
    item('下载速度 下载 限速 不限速 限制速度', (context, form) => form.speed('downloadKiB')),
    item('上传速度 上传 限速 不限速 限制速度', (context, form) => form.speed('uploadKiB')),
    item(
      '同时下载 任务',
      (context, form) => form.taskSlider('activeDownloads', '同时下载', 5),
    ),
    item(
      '启动时继续任务 下载',
      (context, form) => form.toggle('resumeOnStartup', '启动时继续任务'),
    ),
  ], title: '下载');

  SettingsGroup get sharing => SettingsGroup([
    item(
      '做种 做种方案 分享 适量分享 停止分享 持续分享 目标分享率 分享率 '
      '累计分享时间 分享时间 上传',
      (context, form) => form.seeding(),
    ),
    item(
      '同时分享 做种 任务',
      (context, form) => form.taskSlider('activeSeeds', '同时分享', 3),
    ),
  ], title: '分享');

  SettingsGroup get connections => SettingsGroup([
    item(
      '每任务连接上限 连接 用户',
      (context, form) => SettingRow(
        title: _BitTorrentForm._titles['connectionsPerTask']!,
        help: '每个任务 5–500 位用户\n总数随运行中的任务增加',
        trailing: form.numberField('connectionsPerTask'),
      ),
    ),
    item(
      '监听端口 端口',
      (context, form) => SettingRow(
        title: _BitTorrentForm._titles['listenPort']!,
        help: '0 为自动，固定端口 1–65535',
        trailing: form.numberField('listenPort'),
      ),
    ),
    item(
      'dht 节点发现',
      (context, form) =>
          form.toggle('dht', 'DHT 节点发现', help: '帮公共种子找到更多用户\n私有种子按自身规则'),
    ),
    item(
      '自动端口映射 upnp nat 端口',
      (context, form) =>
          form.toggle('upnp', '自动端口映射', help: '让路由器自动转发端口，可连接更多用户'),
    ),
    item('ipv6', (context, form) => form.toggle('ipv6', 'IPv6')),
    item(
      '仅连接加密用户 加密',
      (context, form) =>
          form.toggle('forceEncryption', '仅连接加密用户', help: '开启后可连接的用户会变少'),
    ),
    item('恢复推荐值 恢复 默认 重置', (context, form) => form.reset(context)),
  ], title: '连接');
}

typedef _FormRowBuilder = Widget Function(
  BuildContext context,
  _BitTorrentForm form,
);

/// One row of the BT settings, editing the form the rows on the page share.
class _BitTorrentRow extends StatefulWidget {
  const _BitTorrentRow({
    required this.settings,
    required this.onSave,
    required this.builder,
  });
  final BitTorrentSettings settings;
  final Future<void> Function(BitTorrentSettings) onSave;
  final _FormRowBuilder builder;

  @override
  State<_BitTorrentRow> createState() => _BitTorrentRowState();
}

class _BitTorrentRowState extends State<_BitTorrentRow> {
  late final _BitTorrentForm form = _BitTorrentForm.acquire(
    widget.settings,
    ByteUnitsScope.of(context),
    widget.onSave,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    form
      ..useUnits(ByteUnitsScope.of(context))
      ..notices = NoticesScope.of(context);
  }

  @override
  void didUpdateWidget(_BitTorrentRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    form.follow(widget.settings);
  }

  @override
  void dispose() {
    form.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: form,
    builder: (context, _) => widget.builder(context, form),
  );
}

/// The BT download and sharing settings being edited, shared by their rows
/// while any of them shows. Switches, menus and sliders apply at once; a
/// number applies when its field is submitted or left, after validation.
class _BitTorrentForm extends ChangeNotifier {
  _BitTorrentForm._(BitTorrentSettings settings, this.units, this.onSave) {
    for (final key in _titles.keys) {
      fields[key] = TextEditingController();
      focusNodes[key] = FocusNode()
        ..addListener(() {
          if (!focusNodes[key]!.hasFocus) commit(field: key);
        });
    }
    load(settings);
  }

  static _BitTorrentForm? _shared;
  static int _users = 0;

  /// The settings the page last handed a form.
  static BitTorrentSettings? _seen;

  /// What forms saved since [_seen]: a form made again before the page is
  /// rebuilt, such as when the search brings the rows back, starts from what
  /// was saved, not the older copy.
  static BitTorrentSettings? _saved;

  factory _BitTorrentForm.acquire(
    BitTorrentSettings settings,
    ByteUnits units,
    Future<void> Function(BitTorrentSettings) onSave,
  ) {
    _users++;
    if (!identical(settings, _seen)) {
      _seen = settings;
      _saved = null;
    }
    return _shared ??= _BitTorrentForm._(_saved ?? settings, units, onSave);
  }

  /// Takes up what changed in [settings] elsewhere, such as on another
  /// device, keeping what is being typed. Settings handed over while a save
  /// is under way are older than the draft and about to be replaced.
  void follow(BitTorrentSettings settings) {
    if (identical(settings, _seen)) return;
    _seen = settings;
    if (_unsaved > 0) return;
    _saved = null;
    _afterBuild(() {
      for (final MapEntry(:key, :value) in settings.toJson().entries) {
        if (draft[key] == value) continue;
        draft[key] = value;
        if (_titles.containsKey(key)) _fill(key);
      }
    });
  }

  /// Makes a [change] that a row being built calls for once the frame is
  /// done, as the fields of the other rows cannot change before.
  void _afterBuild(VoidCallback change) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_disposed) return;
        change();
        _changed();
      });

  /// When the last row goes, such as when a search leaves none, numbers typed
  /// but not yet committed are saved when valid; [notices] name the others,
  /// since the fields that would say why are gone.
  void release() {
    if (--_users > 0) return;
    _shared = null;
    final (:values, :errors) = _check();
    if (!mapEquals(values, draft)) _save(values);
    if (errors.isNotEmpty) {
      // Cards cannot join the tree while the rows are leaving it.
      scheduleMicrotask(
        () => notices.show(
          Notice(
            '下载设置没有全部保存',
            detail: [
              for (final MapEntry(:key, :value) in errors.entries)
                '${_titles[key]}：$value',
            ].join('\n'),
            tone: NoticeTone.failed,
          ),
        ),
      );
    }
    _disposed = true;
    dispose();
  }

  final Future<void> Function(BitTorrentSettings) onSave;

  /// Tell what the rows no longer can.
  late Notices notices;
  final fields = <String, TextEditingController>{};
  final focusNodes = <String, FocusNode>{};
  final fieldErrors = <String, String>{};
  final limited = <String, bool>{};
  late Map<String, dynamic> draft;
  String? error;
  bool _disposed = false;
  Future<void> _saving = Future.value();

  /// How many saves are under way.
  int _unsaved = 0;

  /// The numbers typed, by the titles of their rows.
  static const _titles = {
    'downloadKiB': '下载速度',
    'uploadKiB': '上传速度',
    'seedRatio': '目标分享率',
    'seedMinutes': '累计分享时间',
    'connectionsPerTask': '每任务连接上限',
    'listenPort': '监听端口',
  };

  /// Speeds are typed in the megabytes the app shows: MB or MiB.
  ByteUnits units;
  int get _mega => units.base * units.base;

  void useUnits(ByteUnits next) {
    if (next == units) return;
    units = next;
    _afterBuild(() {
      for (final key in _titles.keys.where((key) => key.endsWith('KiB'))) {
        if (limited[key] == true) fields[key]!.text = _speed(draft[key] as int);
      }
    });
  }

  /// A limit stored in KiB/s, in [units]' megabytes.
  String _speed(int kib) =>
      double.parse((kib * 1024 / _mega).toStringAsFixed(2))
          .toString()
          .replaceFirst(RegExp(r'\.0$'), '');

  @override
  void dispose() {
    _savedMark?.cancel();
    for (final controller in fields.values) {
      controller.dispose();
    }
    for (final node in focusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void load(BitTorrentSettings settings) {
    draft = settings.toJson();
    _titles.keys.forEach(_fill);
    fieldErrors.clear();
  }

  /// Puts the draft's number for [key] into its field.
  void _fill(String key) {
    var value = '${draft[key]}';
    if (key.endsWith('KiB')) {
      limited[key] = (draft[key] as int) > 0;
      value = _speed(draft[key] as int);
    }
    fields[key]!.text = value;
  }

  /// The number field whose change was just saved, marked for a moment.
  String? savedField;
  Timer? _savedMark;

  /// Validates the draft with the typed numbers and saves it when valid;
  /// a change typed into [field] is marked saved once it is.
  void commit({String? field}) {
    if (_disposed) return;
    final (:values, :errors) = _check();
    fieldErrors
      ..clear()
      ..addAll(errors);
    error = null;
    _changed();
    if (errors.isEmpty) {
      _save(values, field: mapEquals(values, draft) ? null : field);
    }
  }

  ({Map<String, dynamic> values, Map<String, String> errors}) _check() {
    final values = {...draft};
    final errors = <String, String>{};
    for (final key in _titles.keys) {
      if (draft['seedMode'] != 'limited' &&
          ['seedRatio', 'seedMinutes'].contains(key)) {
        continue;
      }
      if (key.endsWith('KiB') && limited[key] != true) {
        values[key] = 0;
        continue;
      }
      final text = fields[key]!.text.trim();
      final value = key == 'seedRatio' || key.endsWith('KiB')
          ? double.tryParse(text)
          : int.tryParse(text);
      final (minimum, maximum, message) = switch (key) {
        'seedRatio' => (0, 1000, '请输入 0–1000'),
        'seedMinutes' => (0, 1440, '请输入 0–1440 分钟'),
        'connectionsPerTask' => (5, 500, '请输入 5–500 个连接'),
        'listenPort' => (0, 65535, '请输入 0–65535'),
        _ => (1 / 1024, 1024, '请输入大于 0、不超过 1024 的速度'),
      };
      if (value == null ||
          !value.isFinite ||
          value < minimum ||
          value > maximum) {
        errors[key] = message;
      } else {
        values[key] = key.endsWith('KiB')
            ? math.max(1, (value * _mega / 1024).round())
            : value;
      }
    }
    if (draft['seedMode'] == 'limited' &&
        !errors.containsKey('seedRatio') &&
        !errors.containsKey('seedMinutes') &&
        values['seedRatio'] == 0 &&
        values['seedMinutes'] == 0) {
      errors['seedRatio'] = '分享率和分享时间至少一项大于 0';
      values['seedRatio'] = draft['seedRatio'];
      values['seedMinutes'] = draft['seedMinutes'];
    }
    return (values: values, errors: errors);
  }

  void _save(Map<String, dynamic> values, {String? field}) {
    // Typed numbers join the draft, which a change of byte units shows
    // again and the next commit starts from.
    draft = values;
    final settings = BitTorrentSettings.fromJson(values);
    _saved = settings;
    // Saves apply in order, so a later change never lands before an
    // earlier one.
    _unsaved++;
    _saving = _saving.then((_) async {
      try {
        await onSave(settings);
      } on Object catch (failure) {
        final issue = appLog.failed('保存 BT 设置', failure);
        if (_disposed) {
          notices.show(
            Notice('下载设置没有保存', detail: issue, tone: NoticeTone.failed),
          );
        } else {
          error = '保存失败：$issue';
          _changed();
        }
        return;
      } finally {
        _unsaved--;
      }
      if (field == null || _disposed) return;
      _savedMark?.cancel();
      savedField = field;
      _changed();
      _savedMark = Timer(const Duration(seconds: 2), () {
        savedField = null;
        _changed();
      });
    });
  }

  void change(VoidCallback update) {
    update();
    commit();
  }

  /// A number, saved when submitted or left; a check in the field says a
  /// change was saved, as the proxy address says 已保存.
  Widget numberField(String key, {String? unit, String? hint}) => SizedBox(
    width: 220,
    child: Builder(
      builder: (context) => MotionShake(
        trigger: fieldErrors[key],
        child: TextField(
          controller: fields[key],
          focusNode: focusNodes[key],
          keyboardType: TextInputType.numberWithOptions(
            decimal: key == 'seedRatio' || key.endsWith('KiB'),
          ),
          decoration: InputDecoration(
            suffixText: unit,
            suffixIcon: savedField == key
                ? Semantics(
                    liveRegion: true,
                    label: '已保存',
                    child: Tooltip(
                      message: '已保存',
                      child: Icon(
                        Icons.check_rounded,
                        size: IconSize.small,
                        color: accentOf(context).accent,
                      ),
                    ),
                  )
                : null,
            hintText: hint,
            errorText: fieldErrors[key],
            errorMaxLines: 2,
          ),
          onChanged: (_) {
            if (fieldErrors.remove(key) != null) _changed();
          },
          onSubmitted: (_) => commit(field: key),
        ),
      ),
    ),
  );

  /// How many tasks run at once, up to [maximum], then without a limit.
  Widget taskSlider(String key, String title, int maximum) {
    final count = draft[key] as int;
    return SettingSlider(
      title: title,
      value: count == 0 ? maximum + 1 : count.toDouble(),
      min: 1,
      max: maximum + 1,
      divisions: maximum,
      label: count == 0 ? '无上限' : '$count',
      semanticFormatterCallback: (value) =>
          value > maximum ? '无上限' : '${value.round()} 个任务',
      onChanged: (value) {
        draft[key] = value > maximum ? 0 : value.round();
        _changed();
      },
      onChangeEnd: (_) => commit(),
    );
  }

  Widget toggle(String key, String title, {String? help}) => SettingSwitch(
    title: title,
    help: help,
    value: draft[key] as bool,
    onChanged: (value) => change(() => draft[key] = value),
  );

  Widget speed(String key) => SettingRow(
    title: _titles[key]!,
    trailing: Wrap(
      spacing: Gap.sm,
      runSpacing: Gap.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (limited[key]!) numberField(key, unit: '${units.names[1]}/s'),
        SizedBox(
          width: 180,
          child: MelonSegmentedControl<bool>(
            options: const {false: '不限速', true: '限制速度'},
            value: limited[key],
            onChanged: (value) => change(() {
              limited[key] = value;
              if (value && (double.tryParse(fields[key]!.text) ?? 0) <= 0) {
                fields[key]!.text = key == 'downloadKiB' ? '10' : '1';
              }
            }),
          ),
        ),
      ],
    ),
  );

  /// The seeding plan, with its targets when it stops by itself.
  Widget seeding() {
    const divider = InsetDivider();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingRow(
          title: '做种方案',
          help: '把已下载的内容分享给其他用户，推荐开启\n只在应用运行时做种',
          trailing: MelonChoiceMenu<String>(
            value: draft['seedMode'] as String,
            options: const {
              'limited': '适量分享（推荐）',
              'off': '停止分享',
              'unlimited': '持续分享',
            },
            onSelected: (value) => change(() => draft['seedMode'] = value),
          ),
        ),
        if (draft['seedMode'] == 'limited') ...[
          divider,
          SettingRow(
            title: _titles['seedRatio']!,
            help: '上传量 ÷ 文件大小，最高 1000\n与分享时间任一达到即停止',
            trailing: numberField('seedRatio', hint: '0 表示不限'),
          ),
          divider,
          SettingRow(
            title: _titles['seedMinutes']!,
            help: '只计实际做种时间，重启不清零，最多 1440 分钟\n与分享率任一达到即停止',
            trailing: numberField('seedMinutes', unit: '分钟', hint: '0 表示不限'),
          ),
        ],
      ],
    );
  }

  Widget reset(BuildContext context) => SettingRow(
    title: '恢复推荐值',
    subtitle: error,
    subtitleColor: error == null ? null : toneColor(context, NoticeTone.failed),
    trailing: TextButton(
      onPressed: () {
        final previous = BitTorrentSettings.fromJson({...draft});
        load(const BitTorrentSettings());
        commit();
        showMessage(
          notices,
          '已恢复推荐值',
          actionLabel: '撤销',
          onAction: () {
            // The rows may have gone since, or come back with another form.
            final shown = _shared;
            if (shown == null) return _save(previous.toJson());
            shown
              ..load(previous)
              ..commit();
          },
        );
      },
      child: const Text('恢复'),
    ),
  );
}

/// Shown instead of the BT settings until download tasks are restored.
class _DownloadsUnavailable extends StatelessWidget {
  const _DownloadsUnavailable({this.issue});
  final String? issue;

  @override
  Widget build(BuildContext context) => SettingRow(
    leading: issue == null
        ? const BusyIndicator()
        : Icon(
            toneIcon(NoticeTone.failed),
            color: toneColor(context, NoticeTone.failed),
          ),
    title: issue == null ? '正在恢复缓存任务…' : '缓存任务恢复失败',
    subtitle: issue,
  );
}
