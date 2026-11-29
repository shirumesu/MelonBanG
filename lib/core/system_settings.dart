import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// The proxy servers the operating system is set to, as `host:port` or
/// `scheme://host:port`.
class SystemProxy {
  const SystemProxy({
    this.http,
    this.https,
    this.socks,
    this.exceptions = const [],
  });

  /// Used for plain HTTP; null when the system sends it directly.
  final String? http;

  /// Used for HTTPS; null when the system sends it directly.
  final String? https;

  /// Used for SOCKS5 when configured; null otherwise.
  final String? socks;

  /// Hosts the system sends directly, in the system's own notation
  /// (`*.local`, `192.168.*`, `169.254/16`, `<local>`).
  final List<String> exceptions;

  bool get enabled => http != null || https != null || socks != null;
}

/// Reads appearance and network settings of the operating system: macOS
/// through the runner's `org.melonbang/system` channel, Windows from the
/// current user's registry, Linux from GNOME settings and the environment.
abstract final class SystemSettings {
  static const _channel = MethodChannel('org.melonbang/system');

  /// The user's pictures folder: the one Windows records for the user, or
  /// the XDG user directories name on Linux; ~/Pictures, where each system
  /// puts it, when neither names one.
  static Future<String> picturesFolder() async {
    final home =
        Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'];
    if (home == null || home.isEmpty) throw StateError('找不到用户文件夹');
    if (Platform.isWindows) {
      // The expanded path of the folder the user moved it to, kept here
      // for programs that read it.
      final folder = _Registry.string(
        r'Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders',
        'My Pictures',
      );
      if (folder != null && folder.isNotEmpty) return folder;
    } else if (Platform.isLinux) {
      final config =
          Platform.environment['XDG_CONFIG_HOME'] ?? p.join(home, '.config');
      final dirs = File(p.join(config, 'user-dirs.dirs'));
      if (dirs.existsSync()) {
        for (final line in await dirs.readAsLines()) {
          final match = RegExp(r'^XDG_PICTURES_DIR="(.*)"$')
              .firstMatch(line.trim());
          if (match != null) return match[1]!.replaceFirst(r'$HOME', home);
        }
      }
    }
    return p.join(home, 'Pictures');
  }

  /// The system accent colour, or null when it cannot be read.
  static Future<Color?> accentColor() async {
    if (Platform.isLinux) return null;
    if (Platform.isMacOS) {
      final value = await _channel.invokeMethod<int>('accentColor');
      return value == null ? null : Color(value);
    }
    // ABGR, as DWM stores it.
    final value = _Registry.dword(
      r'Software\Microsoft\Windows\DWM',
      'AccentColor',
    );
    if (value == null) return null;
    return Color.fromARGB(
      0xff,
      value & 0xff,
      (value >> 8) & 0xff,
      (value >> 16) & 0xff,
    );
  }

  /// The system's manual proxy configuration; automatic configuration
  /// scripts (PAC) are not evaluated.
  static Future<SystemProxy> proxy() async {
    if (Platform.isWindows) return _windowsProxy();
    if (Platform.isLinux) return await _linuxProxy();
    final value = await _channel.invokeMapMethod<String, Object?>('proxy');
    if (value == null) return const SystemProxy();
    return SystemProxy(
      http: value['http'] as String?,
      https: value['https'] as String?,
      socks: value['socks'] as String?,
      exceptions: [
        for (final item in value['exceptions'] as List? ?? const []) '$item',
      ],
    );
  }

  /// GNOME's manual proxy, or else the `http_proxy` family of variables the
  /// app was started with.
  static Future<SystemProxy> _linuxProxy() async {
    final gnome = await _gnomeProxySettings();
    return gnome['mode'] == 'manual' ? _gnomeProxy(gnome) : _environmentProxy();
  }

  /// GNOME's `org.gnome.system.proxy` settings by key, such as `http.host`;
  /// none on a desktop without GNOME settings.
  static Future<Map<String, String>> _gnomeProxySettings() async {
    final gnome = <String, String>{};
    try {
      final result = await Process.run('gsettings', [
        'list-recursively',
        'org.gnome.system.proxy',
      ]);
      // "org.gnome.system.proxy.http host '127.0.0.1'"
      final line = RegExp(
        r"^org\.gnome\.system\.proxy(?:\.(\w+))? (\S+) '?(.*?)'?$",
      );
      for (final text in '${result.stdout}'.split('\n')) {
        if (line.firstMatch(text.trim()) case final match?) {
          gnome[[?match[1], match[2]].join('.')] = match[3]!;
        }
      }
    } on ProcessException {
      // A desktop without GNOME settings.
    }
    return gnome;
  }

  static SystemProxy _gnomeProxy(Map<String, String> gnome) {
    String? server(String scheme) {
      final host = gnome['$scheme.host'] ?? '';
      final port = gnome['$scheme.port'] ?? '0';
      return host.isEmpty || port == '0' ? null : '$host:$port';
    }

    return SystemProxy(
      http: server('http'),
      https: server('https'),
      socks: switch (server('socks')) {
        final address? => 'socks5://$address',
        null => null,
      },
      // "['localhost', '127.0.0.0/8', '::1']"
      exceptions: [
        for (final match in RegExp(
          "'([^']+)'",
        ).allMatches(gnome['ignore-hosts'] ?? ''))
          match[1]!,
      ],
    );
  }

  static SystemProxy _environmentProxy() {
    final environment = Platform.environment;
    String? variable(String name) =>
        environment[name] ?? environment[name.toUpperCase()];
    String? server(String name) {
      final value = variable(name)?.trim() ?? '';
      if (value.isEmpty) return null;
      final uri = Uri.tryParse(value.contains('://') ? value : 'http://$value');
      if (uri == null || uri.host.isEmpty || !uri.hasPort) return null;
      final auth = uri.userInfo.isEmpty ? '' : '${uri.userInfo}@';
      final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
      return '${uri.scheme}://$auth$host:${uri.port}';
    }

    return SystemProxy(
      http: server('http_proxy'),
      https: server('https_proxy'),
      socks: server('all_proxy'),
      exceptions: [
        for (final rule in (variable('no_proxy') ?? '').split(','))
          if (rule.trim().replaceFirst(RegExp(r'^\.'), '') case final host
              when host.isNotEmpty)
            host,
      ],
    );
  }

  static SystemProxy _windowsProxy() {
    const key = r'Software\Microsoft\Windows\CurrentVersion\Internet Settings';
    if (_Registry.dword(key, 'ProxyEnable') != 1) return const SystemProxy();
    final server = _Registry.string(key, 'ProxyServer')?.trim() ?? '';
    if (server.isEmpty) return const SystemProxy();
    String? http;
    String? https;
    String? socks;
    if (server.contains('=')) {
      // Per protocol: "http=host:port;https=host:port;socks=host:port".
      for (final part in server.split(';')) {
        final pair = part.split('=');
        if (pair.length != 2) continue;
        final scheme = pair[0].trim().toLowerCase();
        final address = pair[1].trim();
        if (address.isEmpty) continue;
        if (scheme == 'http') http = address;
        if (scheme == 'https') https = address;
        if (scheme == 'socks') {
          socks = address.contains('://') ? address : 'socks5://$address';
        }
      }
    } else if (server.toLowerCase().startsWith('socks')) {
      socks = server;
    } else {
      http = https = server;
    }
    return SystemProxy(
      http: http,
      https: https,
      socks: socks,
      exceptions: (_Registry.string(key, 'ProxyOverride') ?? '')
          .split(';')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(),
    );
  }
}

typedef _RegGetValueNative = Int32 Function(
  IntPtr,
  Pointer<Utf16>,
  Pointer<Utf16>,
  Uint32,
  Pointer<Uint32>,
  Pointer<Void>,
  Pointer<Uint32>,
);
typedef _RegGetValueDart = int Function(
  int,
  Pointer<Utf16>,
  Pointer<Utf16>,
  int,
  Pointer<Uint32>,
  Pointer<Void>,
  Pointer<Uint32>,
);

/// Values under HKEY_CURRENT_USER.
abstract final class _Registry {
  // (HKEY)(ULONG_PTR)(LONG)0x80000001: sign-extended on 64-bit Windows.
  static const _currentUser = -0x7fffffff;
  static const _dword = 0x10;
  static const _string = 0x02;
  static final _RegGetValueDart _get = DynamicLibrary.open('advapi32.dll')
      .lookupFunction<_RegGetValueNative, _RegGetValueDart>('RegGetValueW');

  static int? dword(String key, String name) => using((arena) {
    final data = arena<Uint32>();
    final size = arena<Uint32>()..value = 4;
    final status = _get(
      _currentUser,
      key.toNativeUtf16(allocator: arena),
      name.toNativeUtf16(allocator: arena),
      _dword,
      nullptr,
      data.cast(),
      size,
    );
    return status == 0 ? data.value : null;
  });

  static String? string(String key, String name) => using((arena) {
    final path = key.toNativeUtf16(allocator: arena);
    final value = name.toNativeUtf16(allocator: arena);
    final size = arena<Uint32>();
    if (_get(_currentUser, path, value, _string, nullptr, nullptr, size) != 0) {
      return null;
    }
    final data = arena<Uint8>(size.value);
    if (_get(_currentUser, path, value, _string, nullptr, data.cast(), size) !=
        0) {
      return null;
    }
    return data.cast<Utf16>().toDartString();
  });
}
