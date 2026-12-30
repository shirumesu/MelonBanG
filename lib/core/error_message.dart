import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final _chinese = RegExp('[一-鿿]');
final _endsPlain = RegExp(r'[!-~]$');

/// Whether [text] has Chinese in it, as what the user is told does.
bool hasChinese(String text) => _chinese.hasMatch(text);

/// [text] as it goes before Chinese, which stands apart from Latin text and
/// numbers.
String beforeChinese(String text) =>
    _endsPlain.hasMatch(text) ? '$text ' : text;

/// A failure of the app's own whose [userMessage] is written for the user;
/// its `toString` may keep diagnostics, which are never shown.
abstract interface class UserFacingError implements Exception {
  String get userMessage;
}

/// One plain sentence for the user saying what [error] was: the app's own
/// Chinese message, or the kind of a system or library failure. What a
/// library said in its own words is for the log alone.
String errorMessage(Object error) => switch (error) {
  String() => error,
  UserFacingError(:final userMessage) => userMessage,
  TimeoutException(:final message) => _own(message) ?? '连接超时，请检查网络后重试',
  // The app's own, such as a download link gone stale.
  HttpException(:final message) when _own(message) != null => message,
  SocketException() ||
  TlsException() ||
  HttpException() ||
  http.ClientException() => _unreachable(error),
  FileSystemException(:final osError, :final message) =>
    _own(message) ?? fileFailure(osError),
  DatabaseException() =>
    // SQLITE_FULL.
    error.getResultCode() == 13 ? _diskFull : '本地数据库读写失败',
  FormatException(:final message) => _own(message) ?? '收到的数据格式不对，无法读取',
  PlatformException(:final code, :final message) =>
    _own(message) ??
        (code.startsWith('keychain') || code == 'secret'
            ? '系统钥匙串没有允许读写'
            : '系统拒绝了这项操作'),
  ProcessException() || MissingPluginException() => '系统没有提供这项功能',
  StateError(:final message) => _own(message) ?? _fault(error),
  ArgumentError(:final message) => _own('$message') ?? _fault(error),
  _ =>
    _own('$error'.replaceFirst(RegExp(r'^Exception:\s*'), '')) ?? _fault(error),
};

/// [message] when it is the app's own words, which are Chinese.
String? _own(String? message) =>
    message != null && hasChinese(message) ? message.trim() : null;

/// A fault in the app itself, by its kind: nothing the user can act on, but
/// they can name it and find the rest in the log.
String _fault(Object error) {
  final kind = switch (error) {
    StackOverflowError() => '栈溢出错误',
    OutOfMemoryError() => '内存不足错误',
    RangeError() => '数据越界错误',
    TypeError() when '$error'.startsWith('Null check') => '空值错误',
    TypeError() => '数据类型错误',
    NoSuchMethodError() => '调用错误',
    ConcurrentModificationError() => '并发修改错误',
    UnsupportedError() || UnimplementedError() => '不支持的操作',
    ArgumentError() => '参数错误',
    StateError() => '状态错误',
    AssertionError() => '断言错误',
    _ => ' ${error.runtimeType} 错误',
  };
  return '程序出现$kind，$seeLog';
}

/// Ends a message whose cause means nothing to the user.
const seeLog = '详情见软件日志';

const _diskFull = '磁盘空间不足';
const _diskGone = '磁盘没有响应，可能已断开或损坏';
const _denied = '没有权限读写这个位置';
const _missing = '文件不存在或已被移动';

/// A file operation's failure by its system error code, or as a Chinese
/// system puts it.
String fileFailure(OSError? error) =>
    (Platform.isWindows ? _windowsFailure : _posixFailure)(error?.errorCode) ??
    _own(error?.message) ??
    '文件读写失败，$seeLog';

String? _windowsFailure(int? code) => switch (code) {
  2 || 3 => _missing,
  5 => _denied,
  // Not ready, failed its check, failed as a device and not connected.
  21 || 23 || 1117 || 1167 => _diskGone,
  // Sharing and lock violations: another program has it open.
  32 || 33 => '文件正被其他程序使用',
  39 || 112 => _diskFull,
  _ => null,
};

/// The same on macOS and Linux.
String? _posixFailure(int? code) => switch (code) {
  1 || 13 => _denied,
  2 => _missing,
  5 || 6 => _diskGone,
  28 => _diskFull,
  _ => null,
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
    null => summary,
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
  if (text.contains('audio device') || text.contains('audio output')) {
    return '没能打开音频设备，请检查系统的声音输出';
  }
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
      text.contains('decod') ||
      text.contains('demux') ||
      text.contains('invalid data')) {
    return '视频格式无法解码';
  }
  return _own(line) ?? '播放器报告了错误，$seeLog';
}

/// What a libtorrent task error means for the user.
String torrentFailure(String message) {
  final text = message.toLowerCase();
  if (text.contains('no space') || text.contains('disk full')) {
    return '磁盘空间不足，腾出空间后可以继续';
  }
  if (text.contains('input/output') || text.contains('i/o ')) return _diskGone;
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
  return _own(message) ?? '下载引擎报告了错误，可以重试；$seeLog';
}
