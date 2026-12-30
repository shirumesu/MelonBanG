import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_log.dart';
import '../../core/notices.dart';
import '../../core/web_address.dart';
import 'notice_cards.dart';

/// Opens [url] in the system browser; a failure shows as a notice. Only
/// web addresses open (see [WebAddress.isWebAddress]).
Future<void> openExternal(BuildContext context, String url) async {
  final notices = NoticesScope.of(context);
  try {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.isWebAddress) throw StateError('不是网页链接');
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      throw StateError('没有可以打开链接的程序');
    }
  } on Object catch (error) {
    showMessage(
      notices,
      '打开失败：${appLog.failed('打开链接', error)}',
      tone: NoticeTone.failed,
    );
  }
}
