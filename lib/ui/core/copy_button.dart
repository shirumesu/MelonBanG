import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'motion.dart';

/// Copies [text] and says so in its own place for a moment.
class CopyButton extends StatefulWidget {
  const CopyButton({super.key, required this.text, this.style});
  final String Function() text;
  final ButtonStyle? style;

  @override
  State<CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<CopyButton> {
  Timer? _told;
  bool _copied = false;

  @override
  void dispose() {
    _told?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text()));
    if (!mounted) return;
    setState(() => _copied = true);
    _told?.cancel();
    _told = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) => TextButton(
    style: widget.style,
    onPressed: () => unawaited(_copy()),
    child: MotionSwap(value: _copied, child: Text(_copied ? '已复制' : '复制')),
  );
}
