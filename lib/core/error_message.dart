import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

final _chinese = RegExp('[一-鿿]');

/// A failure of the app's own whose [userMessage] is written for the user;
/// its `toString` may keep diagnostics, which are never shown.
abstract interface class UserFacingError implements Exception {
  String get userMessage;
}

/// One plain sentence for the user saying what [error] was, without
/// addresses, status codes or diagnostics: the app's own Chinese message, or
/// the kind of a system or library failure.
String errorMessage(Object error) => _clean(switch (error) {
  String() => error,
  UserFacingError() => error.userMessage,
  TimeoutException(:final message) => _detail(message) ?? '连接超时，请检查网络后重试',
  // The app's own, such as a download link gone stale.
  HttpException(:final message) when _own(message) != null => message,
  SocketException() ||
  TlsException() ||
  HttpException() ||
  http.ClientException() => _unreachable(error),
  FileSystemException(:final osError, :final message) => _withDetail(
    fileFailure(osError?.errorCode),
    osError?.message ?? message,
  ),
  FormatException(:final message) => _detail(message) ?? '收到的数据无法识别',
  StateError(:final message) => _detail(message) ?? _unexpected,
  ArgumentError(:final message) => _detail('$message') ?? _unexpected,
  PlatformException(:final code, :final message) => _withDetail(
    '系统功能暂时无法使用',
    message ?? code,
  ),
  MissingPluginException(:final message) => _withDetail('系统功能暂时无法使用', message),
  Error() => _detail('$error') ?? _unexpected,
  _ =>
    _detail('$error'.replaceFirst(RegExp(r'^Exception:\s*'), '')) ??
        _unexpected,
});

const _unexpected = '出了点问题，请重试';

String? _own(String? message) =>
    message != null && _chinese.hasMatch(message) ? message : null;

String? _detail(String? message) {
  if (message == null) return null;
  final trimmed = message.trim();
  if (trimmed.isEmpty || trimmed == 'null') return null;
  return _short(trimmed);
}

String _withDetail(String summary, String? detail) {
  final text = _detail(detail);
  if (text == null || summary.contains(text)) return summary;
  return '$summary（$text）';
}

String _short(String text) {
  final singleLine = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  return singleLine.length <= 160
      ? singleLine
      : '${singleLine.substring(0, 159)}…';
}

String _clean(String message) {
  final text = message.replaceAll(RegExp(r'[：:，,\s]+$'), '').trim();
  return text.isEmpty ? _unexpected : text;
}

/// A file operation's failure by its system error code, on macOS, Linux and
/// Windows.
String fileFailure(int? code) => switch (code) {
  28 || 39 || 112 => '磁盘空间不足',
  1 || 5 || 13 => '没有权限读写这个位置',
  2 || 3 => '文件不存在或已被移动',
  // Windows' sharing and lock violations: another program has it open.
  32 || 33 => '文件正被其他程序使用',
  _ => '文件读写失败',
};

/// Which site could not be reached, by its host alone, and why.
String _unreachable(Object error) {
  final host = switch (error) {
    http.ClientException(:final uri?) || HttpException(:final uri?) => uri.host,
    SocketException(:final address?) => address.host,
    _ => '',
  };
  final summary = host.isEmpty ? '网络连接失败' : '无法连接 $host';
  return switch (networkFailure(error)) {
    final reason? => '$summary：$reason',
    null => _withDetail(summary, _systemWords(error)),
  };
}

/// What the system or a library says of a failed connection, without the
/// address it was to.
String _systemWords(Object error) => switch (error) {
  SocketException(:final message, :final osError) ||
  TlsException(
    :final message,
    :final osError,
  ) => [message, ?osError?.message].join(' '),
  http.ClientException(:final message) => message,
  HttpException(:final message) => message,
  _ => '$error',
};

/// Why a connection failed, when its error names a known cause.
String? networkFailure(Object error) {
  if (error is HandshakeException) return '安全连接失败';
  final text = _systemWords(error);
  if (text.contains('Failed host lookup') || text.contains('nodename')) {
    return '无法解析域名';
  }
  if (text.contains('timed out')) return '连接超时';
  if (text.contains('refused')) return '连接被拒绝';
  if (text.contains('reset') || text.contains('Connection closed')) {
    return '连接被中断';
  }
  if (text.contains('unreachable')) return '网络不可用';
  if (text.contains('CERTIFICATE')) return '安全连接失败';
  if (text.toLowerCase().contains('proxy')) return '代理连接失败';
  return null;
}

/// What an mpv or FFmpeg error line means for the user; [host] is where an
/// online video comes from.
String playerFailure(String line, {String? host}) {
  final text = line.toLowerCase();
  if (RegExp(r'\b(403|404|410)\b|forbidden|not found').hasMatch(text)) {
    return '播放地址已失效';
  }
  if (text.contains('failed to open') ||
      text.contains('connection') ||
      text.contains('timed out') ||
      text.contains('network')) {
    return host == null ? '无法打开视频' : '无法从 $host 读取视频，可能是网络或来源出了问题';
  }
  if (text.contains('codec') ||
      text.contains('decoder') ||
      text.contains('demux') ||
      text.contains('invalid data')) {
    return '视频格式无法解码';
  }
  return _own(line) ?? '视频播放出错';
}

/// What a libtorrent task error means for the user.
String torrentFailure(String message) {
  final text = message.toLowerCase();
  if (text.contains('no space') || text.contains('disk full')) {
    return '磁盘空间不足，腾出空间后可以继续';
  }
  if (text.contains('permission') || text.contains('access is denied')) {
    return '没有权限写入缓存位置';
  }
  if (text.contains('no such file') ||
      text.contains('cannot find') ||
      text.contains('not found')) {
    return '缓存文件不见了，可以重新下载';
  }
  if (text.contains('torrent') && text.contains('invalid')) {
    return '种子文件无效';
  }
  return _own(message) ?? '下载出错，可以重试';
}
