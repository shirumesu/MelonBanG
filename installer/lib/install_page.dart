import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'bot.dart';
import 'install.dart';
import 'shell.dart';

enum _Step { options, media, installing, done }

class InstallPage extends StatefulWidget {
  const InstallPage({super.key, required this.installer});
  final Installer installer;
  @override
  State<InstallPage> createState() => _InstallPageState();
}

class _InstallPageState extends State<InstallPage> {
  final location = TextEditingController();
  _Step step = _Step.options;
  bool desktop = true;
  bool startMenu = true;
  bool updating = false;

  /// The app has no data yet, so the media page follows the options.
  bool firstInstall = false;

  /// Where downloads go, once the media page has been shown.
  String? media;
  bool mediaNonEmpty = false;
  double progress = 0;
  String current = '';
  String? error;
  int errors = 0;
  int? bytes;

  Installer get installer => widget.installer;

  @override
  void initState() {
    super.initState();
    location.addListener(_detectInstallation);
    unawaited(
      installer.defaultLocation().then((value) {
        if (mounted) location.text = value;
      }),
    );
    firstInstall = fresh();
    unawaited(
      installer.contents.then((value) {
        if (mounted) setState(() => bytes = value.bytes);
      }),
    );
  }

  @override
  void dispose() {
    location
      ..removeListener(_detectInstallation)
      ..dispose();
    super.dispose();
  }

  void _detectInstallation() {
    final installed = installer.isInstalled(location.text.trim());
    if (mounted && installed != updating) {
      setState(() => updating = installed);
    }
  }

  Future<void> browse() async {
    final String? picked;
    try {
      picked = await installer.pick(location.text.trim());
    } on InstallError catch (e) {
      refuse(e.message);
      return;
    }
    if (mounted && picked != null) location.text = picked;
  }

  Future<void> browseMedia() async {
    final picked = await installer.pickMedia(media!, location.text.trim());
    if (picked == null) return;
    final nonEmpty = await installer.hasOtherFiles(picked);
    if (mounted) {
      setState(() {
        media = picked;
        mediaNonEmpty = nonEmpty;
        error = null;
      });
    }
  }

  Future<void> next() async {
    final String target;
    try {
      target = await installer.target(location.text.trim());
    } on InstallError catch (e) {
      return refuse(e.message);
    }
    if (!mounted) return;
    location.text = target;
    if (updating || !firstInstall) {
      await install();
      return;
    }
    setState(() {
      step = _Step.media;
      media ??= mediaIn(const {});
      error = null;
    });
  }

  Future<void> install() async {
    setState(() {
      step = _Step.installing;
      error = null;
      progress = 0;
    });
    try {
      await installer.install(
        location.text.trim(),
        media: media,
        desktop: desktop,
        startMenu: startMenu,
        onProgress: _showProgress,
      );
      if (!mounted) return;
      setState(() => step = _Step.done);
    } on InstallError catch (e) {
      fail(e.message);
    } on PlatformException catch (e) {
      fail(e.message ?? e.code);
    } on FileSystemException catch (e) {
      // Such as a shortcut or an old update folder held open; the page must
      // not stay on the progress it cannot close.
      fail('无法写入 ${e.path ?? '安装位置'}，请关闭占用它的程序后重试');
    } on Object {
      fail('安装没有完成，请重新运行安装程序');
    }
  }

  void _showProgress(double value, String file) {
    if (!mounted) return;
    setState(() {
      progress = value;
      current = file;
    });
  }

  void fail(String message) {
    if (!mounted) return;
    setState(() {
      step = media == null ? _Step.options : _Step.media;
      error = message;
      errors++;
    });
  }

  /// A location that cannot hold the install, shown on the options page.
  void refuse(String message) {
    if (!mounted) return;
    setState(() {
      error = message;
      errors++;
    });
  }

  Future<void> launch() async {
    await installer.launch(location.text.trim());
    await closeWindow();
  }

  @override
  Widget build(BuildContext context) => SetupShell(
    step: step,
    mode: switch (step) {
      _Step.options ||
      _Step.media => error == null ? BotMode.idle : BotMode.error,
      _Step.installing => BotMode.spin,
      _Step.done => BotMode.cheer,
    },
    tone: error == null ? BotTone.mint : BotTone.coral,
    closable: step != _Step.installing,
    content: switch (step) {
      _Step.options => _options(),
      _Step.media => _media(),
      _Step.installing => _installing(),
      _Step.done => _done(),
    },
  );

  Widget _options() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Rise(0, Text(updating ? '更新 MelonBanG' : '安装 MelonBanG', style: heading)),
      const SizedBox(height: 10),
      Rise(
        1,
        Text(
          updating ? '会覆盖这里的旧版本，追番记录和设置都会保留。' : '追番、找资源、看番，一个应用就够了。',
          style: intro,
        ),
      ),
      const SizedBox(height: 30),
      Rise(
        2,
        Shake(
          trigger: errors,
          child: _FolderPanel(
            icon: Icons.folder_outlined,
            label: '安装位置',
            failed: error != null,
            onChange: () => unawaited(browse()),
            field: TextField(
              controller: location,
              // Wraps so that a long path shows its end.
              maxLines: null,
              textInputAction: TextInputAction.done,
              style: const TextStyle(fontSize: 13, color: ink),
              decoration: const InputDecoration.collapsed(hintText: ''),
            ),
          ),
        ),
      ),
      if (error case final message?) ...[
        const SizedBox(height: 10),
        _ErrorLine(message),
      ],
      const SizedBox(height: 14),
      Rise(
        3,
        Row(
          children: [
            _Toggle(
              label: '桌面快捷方式',
              value: desktop,
              onChanged: (value) => setState(() => desktop = value),
            ),
            const SizedBox(width: 10),
            _Toggle(
              label: '开始菜单',
              value: startMenu,
              onChanged: (value) => setState(() => startMenu = value),
            ),
          ],
        ),
      ),
      const Spacer(),
      Rise(
        4,
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(child: _Terms(bytes: bytes)),
            SetupButton(
              updating
                  ? '更新'
                  : firstInstall
                  ? '下一步'
                  : '安装',
              onPressed: () => unawaited(next()),
              trailing: Icons.arrow_forward_rounded,
            ),
          ],
        ),
      ),
    ],
  );

  Widget _media() {
    final media = this.media!;
    final inside = p.isWithin(location.text.trim(), media);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Rise(0, Text('下载位置', style: heading)),
        const SizedBox(height: 10),
        const Rise(1, Text('番剧会下载到这里。视频很占空间，建议放在剩余空间较大的磁盘上。', style: intro)),
        const SizedBox(height: 30),
        Rise(
          2,
          Shake(
            trigger: errors,
            child: _FolderPanel(
              icon: Icons.download_outlined,
              label: '媒体缓存',
              failed: error != null,
              onChange: () => unawaited(browseMedia()),
              field: Text(
                media,
                style: const TextStyle(fontSize: 13, color: ink),
              ),
            ),
          ),
        ),
        if (mediaNonEmpty) ...[
          const SizedBox(height: 10),
          const _Warning('此文件夹已有其他文件，将直接使用并保留原有文件，不会删除它们。'),
        ],
        if (inside) ...[
          const SizedBox(height: 10),
          const _Warning('下载位置在安装目录里：卸载时选择删除数据，或手动删除安装目录，已下载的番剧会被一起删除。'),
        ],
        if (error case final message?) ...[
          const SizedBox(height: 10),
          _ErrorLine(message),
        ],
        const SizedBox(height: 10),
        const Rise(3, Text('之后可以在 设置 › 存储 › 媒体缓存 里更改', style: note)),
        const Spacer(),
        Rise(
          4,
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              SetupButton(
                '上一步',
                onPressed: () => setState(() {
                  step = _Step.options;
                  error = null;
                }),
                style: ActionStyle.ghost,
              ),
              const SizedBox(width: 10),
              SetupButton(
                '安装',
                onPressed: () => unawaited(install()),
                trailing: Icons.arrow_forward_rounded,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _installing() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Rise(0, Text(updating ? '正在更新' : '正在安装', style: heading)),
      const Spacer(),
      Rise(1, ProgressBlock(progress: progress, task: current, colour: deep)),
    ],
  );

  Widget _done() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Rise(0, Text(updating ? '更新完成' : '安装完成', style: heading)),
      const SizedBox(height: 10),
      const Rise(1, Text('MelonBanG $appVersion 已经准备好了，开始追番吧。', style: intro)),
      const Spacer(),
      Rise(
        2,
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            SetupButton(
              '关闭',
              onPressed: () => unawaited(closeWindow()),
              style: ActionStyle.ghost,
            ),
            const SizedBox(width: 10),
            SetupButton(
              '启动 MelonBanG',
              onPressed: () => unawaited(launch()),
              icon: Icons.play_arrow_rounded,
            ),
          ],
        ),
      ),
    ],
  );
}

/// A folder to choose, with the button that changes it.
class _FolderPanel extends StatelessWidget {
  const _FolderPanel({
    required this.icon,
    required this.label,
    required this.field,
    required this.failed,
    required this.onChange,
  });
  final IconData icon;
  final String label;
  final Widget field;
  final bool failed;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) => Panel(
    ring: failed ? coral : null,
    child: Row(
      children: [
        Icon(icon, size: 20, color: deep),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: note),
              field,
            ],
          ),
        ),
        TextButton(
          onPressed: onChange,
          style: TextButton.styleFrom(
            foregroundColor: deep,
            textStyle: const TextStyle(fontSize: 13),
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(10)),
            ),
          ),
          child: const Text('更改'),
        ),
      ],
    ),
  );
}

class _ErrorLine extends StatelessWidget {
  const _ErrorLine(this.message);
  final String message;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const Icon(Icons.error_outline, size: 15, color: danger),
      const SizedBox(width: 8),
      Text(message, style: const TextStyle(fontSize: 12, color: danger)),
    ],
  );
}

class _Warning extends StatelessWidget {
  const _Warning(this.message);
  final String message;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Padding(
        padding: EdgeInsets.only(top: 2),
        child: Icon(Icons.warning_amber_rounded, size: 15, color: gold),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          message,
          style: const TextStyle(fontSize: 12, height: 1.6, color: ink),
        ),
      ),
    ],
  );
}

/// The space the install takes and the licence it is under.
class _Terms extends StatelessWidget {
  const _Terms({required this.bytes});
  final int? bytes;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(switch (bytes) {
        null => '不需要管理员权限',
        final bytes => '需要 ${(bytes / 1024 / 1024).ceil()} MB，不需要管理员权限',
      }, style: note),
      Row(
        children: [
          const Text('安装即表示同意 ', style: note),
          InkWell(
            onTap: () => openLink('https://www.gnu.org/licenses/gpl-3.0.html'),
            child: const Text(
              'GPL-3.0 许可',
              style: TextStyle(fontSize: 12, height: 1.6, color: deep),
            ),
          ),
        ],
      ),
    ],
  );
}

/// A pill that toggles one option, with a tick when on.
class _Toggle extends StatelessWidget {
  const _Toggle({
    required this.label,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Semantics(
    checked: value,
    child: Material(
      color: value ? const Color(0xffe1f4eb) : canvas,
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: () => onChanged(!value),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: 34,
          padding: const EdgeInsets.fromLTRB(10, 0, 14, 0),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                value ? Icons.check_circle_rounded : Icons.circle_outlined,
                size: 17,
                color: value ? deep : muted,
              ),
              const SizedBox(width: 7),
              Text(
                label,
                style: TextStyle(fontSize: 13, color: value ? deep : muted),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
