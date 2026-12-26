import 'package:flutter/foundation.dart';

import '../core/network.dart';
import '../core/notices.dart';

/// Tells of requests being sent again, all in one card, so that a wait says
/// what it is for. One settled at once goes unmentioned: it went through, or
/// its own error follows.
class RetryNotice {
  RetryNotice(this._notices);
  final Notices _notices;

  static const _key = 'retrying';
  static const _noticeable = Duration(seconds: 1);
  static const _readable = Duration(milliseconds: 1500);

  /// The service of each request under way, named once per request.
  final _services = <String>[];
  Set<String> _told = const {};

  Future<void> watch(Uri uri, Future<bool> recovered) async {
    final settled = await Future.any([
      recovered.then((_) => true),
      Future.delayed(_noticeable, () => false),
    ]);
    if (settled) return;
    final service = serviceName(uri.host);
    _services.add(service);
    _tell();
    final readable = Future<void>.delayed(_readable);
    if (await recovered) await readable;
    _services.remove(service);
    _tell();
  }

  void _tell() {
    final services = _services.toSet();
    if (setEquals(services, _told)) return;
    _told = services;
    if (services.isEmpty) return _notices.withdraw(_key);
    _notices.show(
      Notice(
        '没能连上 ${services.join('、')}，正在重试…',
        tone: NoticeTone.warning,
        key: _key,
        sticky: true,
      ),
    );
  }
}
