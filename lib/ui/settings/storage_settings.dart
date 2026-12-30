import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/app_log.dart';
import '../../core/notices.dart';
import '../../core/storage_locations.dart';
import '../../core/storage_usage.dart';
import '../../domain/transfer.dart';
import '../../features/update/uninstall.dart';
import '../core/action_feedback.dart';
import '../core/byte_units.dart';
import '../core/dialogs.dart';
import '../core/page_widgets.dart';
import '../core/progress_line.dart';
import '../core/theme.dart';
import 'setting_rows.dart';

/// Where the data and the media are now.
typedef StorageFolders = ({String data, String media});

SettingsSection storageSection({
  required StorageLocations? storage,
  required StorageFolders folders,
  required List<DownloadTask> Function() readTasks,
  required Future<void> Function() onClearCache,
  required Future<int> Function() readCacheSize,
  required VoidCallback onRelaunch,
}) => SettingsSection(
  id: 'storage',
  title: '存储',
  icon: Icons.folder_outlined,
  groups: [
    SettingsGroup([
      SettingsItem(
        '存储 缓存 应用缓存 图片 资料 清理 应用数据 媒体缓存 下载位置 迁移 空间 文件夹',
        _StorageSettings(
          readCacheSize: readCacheSize,
          onClearCache: onClearCache,
          onRelaunch: onRelaunch,
          storage: storage,
          folders: folders,
          readTasks: readTasks,
        ),
      ),
    ]),
  ],
);

/// The folder to use for the [chosen] one. A drive's root or a folder that
/// already holds files gets a subfolder of its own, as Steam and Windows do
/// for their libraries. Updates replace the install directory and uninstalling
/// removes it, so media there goes to its downloads folder, which neither
/// touches, and data cannot go there.
Future<String> storageTarget(String chosen, {required bool media}) async {
  var target = p.normalize(chosen);
  final root =
      p.dirname(target) == target ||
      (Platform.isMacOS && p.dirname(target) == '/Volumes');
  if (root ||
      (!media &&
          Directory(target).existsSync() &&
          !await isEmptyFolder(target))) {
    target = p.join(target, media ? 'MelonBanG Media' : 'MelonBanG');
  }
  final installation = AppUninstall.installation;
  if (!p.equals(installation, target) && !p.isWithin(installation, target)) {
    return target;
  }
  if (!media || !Platform.isWindows) {
    throw StateError('不能放在安装目录里，更新或卸载时会被删除，请选择其他位置');
  }
  final downloads = p.join(installation, 'downloads');
  return p.equals(downloads, target) || p.isWithin(downloads, target)
      ? target
      : downloads;
}

/// A season's usual length, for how many shows still fit.
const _seasonEpisodes = 12;

/// What an episode usually takes, while none is cached to go by.
const int _usualEpisodeBytes = 600 * 1000 * 1000;

const _syncedNote = '此位置在网盘同步文件夹中，下载时会占用网络并可能损坏文件，建议更换';
const _nonEmptyMediaNote = '此文件夹已有其他文件，将直接使用并保留原有文件，不会删除它们。';

class _StorageSettings extends StatefulWidget {
  const _StorageSettings({
    required this.storage,
    required this.folders,
    required this.readTasks,
    required this.onClearCache,
    required this.readCacheSize,
    required this.onRelaunch,
  });
  final StorageLocations? storage;
  final VoidCallback onRelaunch;
  final StorageFolders folders;

  /// The caches there are, for what an episode takes.
  final List<DownloadTask> Function() readTasks;
  final Future<void> Function() onClearCache;
  final Future<int> Function() readCacheSize;
  @override
  State<_StorageSettings> createState() => _StorageSettingsState();
}

class _StorageSettingsState extends State<_StorageSettings> {
  bool busy = false;
  String? error;
  StorageUsage? usage;
  DiskSpace? space;
  int? cacheBytes;
  String? usageIssue;
  String? spaceIssue;
  String? cacheIssue;
  bool measuring = false;
  int measurement = 0;
  final cleanup = ActionFeedback();

  @override
  void dispose() {
    cleanup.dispose();
    super.dispose();
  }

  Future<void> clearCache() => cleanup.run(() async {
    await widget.onClearCache();
    if (mounted) await refreshUsage();
    return null;
  });

  @override
  void initState() {
    super.initState();
    unawaited(refreshUsage());
  }

  @override
  void didUpdateWidget(covariant _StorageSettings oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.folders != widget.folders) {
      unawaited(refreshUsage());
    }
  }

  Future<(T?, String?)> _measure<T>(Future<T> Function() run) async {
    try {
      return (await run(), null);
    } on Object catch (e) {
      return (null, appLog.failed('统计空间用量', e));
    }
  }

  Future<void> refreshUsage() async {
    final request = ++measurement;
    setState(() => measuring = true);
    final (
      (measuredUsage, measuredUsageIssue),
      (measuredCache, measuredCacheIssue),
      (measuredSpace, measuredSpaceIssue),
    ) = await (
      _measure(
        () => StorageUsage.measure(widget.folders.data, widget.folders.media),
      ),
      _measure(widget.readCacheSize),
      _measure(() => DiskSpace.of(widget.folders.media)),
    ).wait;
    if (!mounted || request != measurement) return;
    setState(() {
      usage = measuredUsage;
      cacheBytes = measuredCache;
      usageIssue = measuredUsageIssue;
      cacheIssue = measuredCacheIssue;
      space = measuredSpace;
      spaceIssue = measuredSpaceIssue;
      measuring = false;
    });
  }

  String usageLabel(int? bytes, String? issue) {
    if (measuring) return '正在统计…';
    if (issue != null) return '无法统计：$issue';
    return '已用 ${ByteUnitsScope.of(context).format(bytes!)}';
  }

  /// The space left where media goes and about how much it still takes; null
  /// while it is read.
  String? get spaceLabel {
    if (measuring) return null;
    if (spaceIssue case final issue?) return '无法读取剩余空间：$issue';
    final free = space!.free;
    final fit = free ~/ episodeBytes.bytes;
    final room = switch (fit) {
      0 => '不够再缓存一话',
      < _seasonEpisodes => '约能再缓存 $fit 话',
      _ => '约能再缓存 ${fit ~/ _seasonEpisodes} 部',
    };
    return '所在磁盘可用 ${ByteUnitsScope.of(context).format(free)}，$room';
  }

  /// What an episode takes: the mean of the videos cached, else a usual one.
  ({int bytes, bool cached}) get episodeBytes {
    var videos = 0;
    var bytes = 0;
    for (final task in widget.readTasks()) {
      if (!task.complete) continue;
      for (final video in task.videos) {
        videos++;
        bytes += video.size;
      }
    }
    return bytes == 0
        ? (bytes: _usualEpisodeBytes, cached: false)
        : (bytes: bytes ~/ videos, cached: true);
  }

  String get roomBasis {
    final (:bytes, :cached) = episodeBytes;
    final size = ByteUnitsScope.of(context).format(bytes);
    return [
      '还能缓存多少按每部 $_seasonEpisodes 话、每话 $size 估算',
      if (cached) '每话大小取自已缓存的视频',
    ].join('，');
  }

  Future<void> choose(bool media) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final picked = await getDirectoryPath(confirmButtonText: '选择文件夹');
      if (picked == null || !mounted) return;
      final plan = await _planMove(picked, media: media);
      if (!mounted) return;
      final confirmed = await ConfirmDialog(
        title: media ? '迁移媒体缓存？' : '迁移应用数据？',
        confirmLabel: '确认迁移',
        enabled: !plan.short,
        content: _MoveConfirmation(plan),
      ).show(context);
      if (!confirmed || !mounted) return;
      await widget.storage!.schedule(
        dataPath: media ? null : plan.selected,
        mediaPath: media ? plan.selected : null,
        allowNonEmptyMedia: media,
      );
    } on Object catch (e) {
      error = appLog.failed('更改存储位置', e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// Where [picked] moves the data or media to, checked that it can.
  Future<_MovePlan> _planMove(String picked, {required bool media}) async {
    final current = media ? widget.folders.media : widget.folders.data;
    final selected = await storageTarget(picked, media: media);
    if (p.equals(picked, current) || p.equals(selected, current)) {
      throw StateError(media ? '媒体缓存已经在这个位置' : '应用数据已经在这个位置');
    }
    final nonEmpty =
        media &&
        Directory(selected).existsSync() &&
        !await isEmptyFolder(selected);
    await widget.storage!.check(
      dataPath: media ? null : selected,
      mediaPath: media ? selected : null,
      allowNonEmptyMedia: media,
    );
    final (space, source) = await (
      DiskSpace.of(selected),
      DiskSpace.of(current),
    ).wait;
    return _MovePlan(
      picked: picked,
      selected: selected,
      media: media,
      nonEmpty: nonEmpty,
      space: space,
      // Within a volume the folder is renamed and takes no extra space.
      needed: space.volume == source.volume
          ? null
          : media
          ? usage?.mediaBytes
          : usage?.dataBytes,
    );
  }

  Future<void> _cancelMove(StorageLocations storage) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await storage.cancel();
    } on Object catch (e) {
      error = appLog.failed('取消迁移', e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// The pending move: its background copy, then the restart that switches.
  Widget move(StorageLocations storage, MoveCopy? copy) {
    final plan = storage.pending;
    if (plan == null) return const SizedBox.shrink();
    final small = Theme.of(context).textTheme.bodySmall;
    final copied = plan['copied'] == true;
    final total = copy?.total ?? 0;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: panelInset,
        vertical: Gap.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(copied ? '迁移已准备好' : '正在后台迁移', style: TextRole.bodyStrong),
          const SizedBox(height: Gap.sm),
          if (plan['data'] != widget.folders.data)
            SelectableText('应用数据 → ${plan['data']}', style: small),
          if (plan['media'] != widget.folders.media)
            SelectableText('媒体缓存 → ${plan['media']}', style: small),
          const SizedBox(height: Gap.sm),
          if (copy?.error case final message?)
            InlineIssue('复制已停止：$message')
          else if (copied)
            Text(
              '重启应用即可完成迁移，并删除原位置的文件'
              '${(copy?.left ?? 0) > 0 ? '；${copy!.left} 个正在使用的文件届时补上' : ''}',
              style: small,
            )
          else ...[
            ProgressLine(value: total == 0 ? null : copy!.done / total),
            const SizedBox(height: Gap.sm),
            Text(
              total == 0
                  ? '正在准备…'
                  : '${copy!.done * 100 ~/ total}%，共 ${ByteUnitsScope.of(context).format(total)}',
              style: small,
            ),
            if (total > 0 && copy!.file.isNotEmpty)
              Text(
                copy.file,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: small,
              ),
            const SizedBox(height: Gap.xs),
            Text('期间可以照常使用，复制完成后重启应用即可完成迁移', style: small),
          ],
          const SizedBox(height: Gap.md),
          Wrap(
            spacing: Gap.md,
            children: [
              if (copied)
                FilledButton(
                  onPressed: busy ? null : widget.onRelaunch,
                  child: const Text('重启并完成迁移'),
                ),
              if (copy?.error != null)
                OutlinedButton(
                  onPressed: busy ? null : () => unawaited(storage.prepare()),
                  child: const Text('重试'),
                ),
              TextButton(
                onPressed: busy ? null : () => unawaited(_cancelMove(storage)),
                child: const Text('取消迁移'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _location(bool media) => SettingRow(
    title: media ? '媒体缓存' : '应用数据',
    subtitle: [
      usageLabel(media ? usage?.mediaBytes : usage?.dataBytes, usageIssue),
      if (media) ?spaceLabel,
      if (widget.storage == null) '位置由启动参数指定，移除该参数后才能更改',
    ].join('；'),
    help: media ? roomBasis : null,
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Usage is measured on opening, after cleaning and after moving;
        // this catches files changed outside the app.
        IconButton(
          tooltip: '刷新空间用量',
          visualDensity: VisualDensity.compact,
          onPressed: measuring ? null : () => unawaited(refreshUsage()),
          icon: const Icon(Icons.refresh, size: IconSize.control),
        ),
        const SizedBox(width: Gap.xs),
        OutlinedButton.icon(
          // Without location management (a data folder given at launch)
          // there is nothing to move.
          onPressed:
              busy || widget.storage == null || widget.storage!.pending != null
              ? null
              : () => choose(media),
          icon: const Icon(
            Icons.drive_file_move_outline,
            size: IconSize.control,
          ),
          label: const Text('更改位置'),
        ),
      ],
    ),
  );

  Widget _path(String value) => Padding(
    padding: const EdgeInsets.fromLTRB(panelInset, 0, panelInset, Gap.md),
    child: SelectableText(value, style: Theme.of(context).textTheme.bodySmall),
  );

  @override
  Widget build(BuildContext context) {
    const divider = InsetDivider();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingRow(
          title: '应用缓存',
          subtitle: usageLabel(cacheBytes, cacheIssue),
          help:
              '图片与番剧资料，超过 120 天自动清理，图片最多 100 MiB\n'
              '清理不影响已下载的视频、追番、订阅和观看进度',
          trailing: FeedbackButton(
            feedback: cleanup,
            label: '清理缓存',
            runningLabel: '清理中',
            successLabel: '已清理',
            icon: Icons.cleaning_services_outlined,
            onPressed: () => unawaited(clearCache()),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: panelInset),
          child: FeedbackIssue(
            feedback: cleanup,
            onRetry: () => unawaited(clearCache()),
          ),
        ),
        divider,
        _location(false),
        _path(widget.folders.data),
        divider,
        _location(true),
        _path(widget.folders.media),
        if (widget.storage case final storage?
            when storage.pending != null) ...[
          divider,
          ValueListenableBuilder<MoveCopy?>(
            valueListenable: storage.copy,
            builder: (context, copy, _) => move(storage, copy),
          ),
        ],
        if (error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              panelInset,
              0,
              panelInset,
              Gap.md,
            ),
            child: InlineIssue(error!),
          ),
      ],
    );
  }
}

/// A move of the app data or media to [selected], the folder [picked]
/// resolves to.
class _MovePlan {
  const _MovePlan({
    required this.picked,
    required this.selected,
    required this.media,
    required this.nonEmpty,
    required this.space,
    required this.needed,
  });
  final String picked;
  final String selected;
  final bool media;
  final bool nonEmpty;
  final DiskSpace space;

  /// What the copy takes on the new disk; null when the folder is renamed.
  final int? needed;

  bool get short => needed != null && needed! > space.free;
  bool get inside => p.isWithin(AppUninstall.installation, selected);
}

class _MoveConfirmation extends StatelessWidget {
  const _MoveConfirmation(this.plan);
  final _MovePlan plan;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    final units = ByteUnitsScope.of(context);
    final _MovePlan(:selected, :space, :needed, :inside) = plan;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('新位置'),
        const SizedBox(height: Gap.sm),
        SelectableText(selected),
        if (!p.equals(selected, plan.picked)) ...[
          const SizedBox(height: Gap.sm),
          Text(
            inside
                ? '所选位置在安装目录里，将使用其中的 downloads 文件夹，更新时不会被替换。'
                : '将在所选位置下新建 ${p.basename(selected)} 文件夹，不会和那里的其他文件混在一起。',
            style: small,
          ),
        ],
        const SizedBox(height: Gap.sm),
        if (plan.short)
          InlineIssue(
            '所在磁盘可用 ${units.format(space.free)}'
            '，迁移约需 ${units.format(needed!)}，空间不足',
          )
        else
          Text(
            '所在磁盘可用 ${units.format(space.free)}'
            '${needed == null ? '' : '，迁移约需 ${units.format(needed)}'}',
            style: small,
          ),
        if (plan.nonEmpty) ...[
          const SizedBox(height: Gap.sm),
          const InlineIssue(_nonEmptyMediaNote, tone: NoticeTone.warning),
        ],
        if (plan.media && space.system) ...[
          const SizedBox(height: Gap.sm),
          const InlineIssue(
            '这是系统盘。番剧很占空间，系统盘空间紧张会拖慢整个系统，建议选择其他磁盘。',
            tone: NoticeTone.warning,
          ),
        ],
        if (cloudSynced(selected)) ...[
          const SizedBox(height: Gap.sm),
          const InlineIssue(_syncedNote, tone: NoticeTone.warning),
        ],
        if (inside) ...[
          const SizedBox(height: Gap.md),
          const InlineIssue(
            '卸载时选择删除数据，或手动删除安装目录，已下载的番剧会被一起删除。',
            tone: NoticeTone.warning,
          ),
        ],
        const SizedBox(height: Gap.lg),
        const Text('重新打开应用后生效，原位置的文件会被删除；跨磁盘时会先在后台复制'),
        const SizedBox(height: Gap.md),
        const Text('迁移完成前请保持原位置和新位置的磁盘连接。'),
      ],
    );
  }
}

// The first launch: where downloaded episodes go, before anything is stored.
class StorageSetup extends StatefulWidget {
  const StorageSetup({super.key, required this.storage, required this.onDone});
  final StorageLocations storage;
  final VoidCallback onDone;
  @override
  State<StorageSetup> createState() => _StorageSetupState();
}

class _StorageSetupState extends State<StorageSetup> {
  late String media = widget.storage.media;
  DiskSpace? space;
  bool nonEmpty = false;
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    unawaited(measure());
  }

  Future<void> measure() async {
    final measured = media;
    final hasFiles =
        Directory(measured).existsSync() && !await isEmptyFolder(measured);
    if (mounted && measured == media) setState(() => nonEmpty = hasFiles);
    final DiskSpace result;
    try {
      result = await DiskSpace.of(measured);
    } on FileSystemException {
      // Free space is a hint; the folder can be chosen without it.
      return;
    }
    if (mounted && measured == media) setState(() => space = result);
  }

  Future<void> pick() async {
    try {
      final picked = await getDirectoryPath(confirmButtonText: '选择文件夹');
      if (picked == null) return;
      final selected = await storageTarget(picked, media: true);
      if (!mounted) return;
      setState(() {
        media = selected;
        space = null;
        nonEmpty = false;
        error = null;
      });
      await measure();
    } on Object catch (e) {
      final issue = appLog.failed('选择存储位置', e);
      if (mounted) setState(() => error = issue);
    }
  }

  Future<void> confirm() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (media != widget.storage.media) {
        await widget.storage.choose(media, allowNonEmpty: true);
      }
      widget.onDone();
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        busy = false;
        error = appLog.failed('选择存储位置', e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(Gap.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('欢迎使用 MelonBanG', style: text.headlineSmall),
              const SizedBox(height: Gap.sm),
              const Text('先选好番剧下载到哪里。视频很占空间，建议放在剩余空间较大的磁盘上。'),
              const SizedBox(height: Gap.lg),
              MelonPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('下载位置', style: text.titleSmall),
                    const SizedBox(height: Gap.sm),
                    SelectableText(media, style: text.bodySmall),
                    if (space case final space?)
                      Text(
                        '所在磁盘可用 ${ByteUnitsScope.of(context).format(space.free)}'
                        '${space.system ? '（系统盘）' : ''}',
                        style: text.bodySmall,
                      ),
                    if (nonEmpty) ...[
                      const SizedBox(height: Gap.xs),
                      const InlineIssue(
                        _nonEmptyMediaNote,
                        tone: NoticeTone.warning,
                      ),
                    ],
                    if (cloudSynced(media)) ...[
                      const SizedBox(height: Gap.xs),
                      const InlineIssue(_syncedNote, tone: NoticeTone.warning),
                    ],
                    const SizedBox(height: Gap.md),
                    OutlinedButton.icon(
                      onPressed: busy ? null : () => unawaited(pick()),
                      icon: const Icon(Icons.folder_open_outlined),
                      label: const Text('更改位置'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: Gap.sm),
              Text('之后可以在 设置 › 存储 › 媒体缓存 里更改', style: text.bodySmall),
              if (error != null) ...[
                const SizedBox(height: Gap.md),
                InlineIssue(error!),
              ],
              const SizedBox(height: Gap.lg),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: busy ? null : () => unawaited(confirm()),
                  child: const Text('开始使用'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
