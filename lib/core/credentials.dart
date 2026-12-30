import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'app_log.dart';
import 'files.dart';

abstract interface class Credentials {
  Future<String?> read(String key, {bool allowInteraction = true});
  Future<void> write(String key, String? value);
}

Credentials platformCredentials(String directory) {
  if (Platform.isWindows) {
    return CachedCredentials(WindowsCredentials(directory));
  }
  return CachedCredentials(KeyringCredentials(directory));
}

class CredentialInteractionRequired implements Exception {
  const CredentialInteractionRequired();
  @override
  String toString() => '没有获得钥匙串授权，无法同步到 Bangumi';
}

/// Caches successful reads and runs each credential's reads and writes one
/// at a time.
class CachedCredentials implements Credentials {
  CachedCredentials(this.storage);
  final Credentials storage;
  final _values = <String, String?>{};
  final _pending = <String, Future<void>>{};

  Future<void> _settle(Future<void> future) async {
    try {
      await future;
    } on Object catch (_) {
      // Caller receives errors on [future].
    }
  }

  Future<T> _serial<T>(String key, Future<T> Function() operation) {
    final previous = _pending[key] ?? Future<void>.value();
    final result = previous.then((_) => operation());
    // The caller gets [result]'s error; the chain only waits for it.
    final settled = _settle(result);
    _pending[key] = settled;
    unawaited(
      settled.then((_) {
        if (identical(_pending[key], settled)) unawaited(_pending.remove(key));
      }),
    );
    return result;
  }

  @override
  Future<String?> read(String key, {bool allowInteraction = true}) {
    if (_values.containsKey(key) && !_pending.containsKey(key)) {
      return Future.value(_values[key]);
    }
    return _serial(key, () async {
      if (_values.containsKey(key)) return _values[key];
      final value = await storage.read(key, allowInteraction: allowInteraction);
      _values[key] = value;
      return value;
    });
  }

  @override
  Future<void> write(String key, String? value) => _serial(key, () async {
    await storage.write(key, value);
    _values[key] = value;
  });
}

/// Store account tokens in the login keychain on macOS or the Secret Service
/// keyring on Linux, isolated by data directory.
class KeyringCredentials implements Credentials {
  KeyringCredentials(String directory) : _service = serviceFor(directory);

  /// The keyring service holding the items of [directory]'s data.
  static String serviceFor(String directory) =>
      'org.melonbang.credentials.${sha256.convert(utf8.encode(p.normalize(p.absolute(directory))))}';

  static const _channel = MethodChannel('org.melonbang/credentials');
  final String _service;

  @override
  Future<String?> read(String key, {bool allowInteraction = true}) async {
    try {
      return await _channel.invokeMethod<String>('read', {
        'service': _service,
        'key': key,
        'allowInteraction': allowInteraction,
      });
    } on PlatformException catch (e, stackTrace) {
      // macOS -25308: the keychain may not ask now. Without a prompt, -25293
      // (authorization failed) and Linux `secret` (keyring locked or no
      // Secret Service) also wait for an unlock instead of failing startup.
      if (e.code == 'keychain_-25308' ||
          (!allowInteraction &&
              (e.code == 'keychain_-25293' || e.code == 'secret'))) {
        Error.throwWithStackTrace(
          const CredentialInteractionRequired(),
          stackTrace,
        );
      }
      rethrow;
    }
  }

  @override
  Future<void> write(String key, String? value) => _channel.invokeMethod<void>(
    'write',
    {'service': _service, 'key': key, 'value': value},
  );
}

final class _DataBlob extends Struct {
  @Uint32()
  external int length;
  external Pointer<Uint8> data;
}

typedef _CryptNative = Int32 Function(
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<Void>,
  Uint32,
  Pointer<_DataBlob>,
);
typedef _CryptDart = int Function(
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<Void>,
  int,
  Pointer<_DataBlob>,
);

/// Encrypt credentials using the current Windows user's DPAPI identity.
class WindowsCredentials implements Credentials {
  WindowsCredentials(this.directory);
  final String directory;

  static final _crypt32 = DynamicLibrary.open('crypt32.dll');
  static final _CryptDart _protect = _crypt32
      .lookupFunction<_CryptNative, _CryptDart>('CryptProtectData');
  static final _CryptDart _unprotect = _crypt32
      .lookupFunction<_CryptNative, _CryptDart>('CryptUnprotectData');
  static final Pointer<Void> Function(Pointer<Void>) _localFree =
      DynamicLibrary.open('kernel32.dll').lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)
      >('LocalFree');

  Uint8List _crypt(Uint8List bytes, bool decrypt) {
    final call = decrypt ? _unprotect : _protect;
    final input = calloc<_DataBlob>();
    final output = calloc<_DataBlob>();
    input.ref.length = bytes.length;
    input.ref.data = calloc<Uint8>(bytes.length);
    input.ref.data.asTypedList(bytes.length).setAll(0, bytes);
    try {
      if (call(input, nullptr, nullptr, nullptr, nullptr, 1, output) == 0) {
        throw const _WindowsCredentialException();
      }
      return Uint8List.fromList(output.ref.data.asTypedList(output.ref.length));
    } finally {
      if (output.ref.data != nullptr) _localFree(output.ref.data.cast());
      calloc.free(input.ref.data);
      calloc.free(input);
      calloc.free(output);
    }
  }

  File _file(String key) => File(p.join(directory, '$key.bin'));

  @override
  Future<String?> read(String key, {bool allowInteraction = true}) async {
    final file = _file(key);
    final Uint8List raw;
    try {
      raw = await file.readAsBytes();
    } on PathNotFoundException {
      return null;
    }
    try {
      return utf8.decode(_crypt(raw, true));
    } on _WindowsCredentialException catch (error) {
      appLog.ignored('解密登录信息', error);
      // Encrypted by another Windows user or installation, as when the data
      // folder was restored elsewhere: it can never be read, so it counts as
      // signed out until the next sign-in replaces it.
      return null;
    } on FormatException catch (error) {
      // A damaged file reads the same way.
      appLog.ignored('解密登录信息', error);
      return null;
    }
  }

  /// [CachedCredentials] serializes the writes of each key.
  @override
  Future<void> write(String key, String? value) async {
    final file = _file(key);
    if (value == null) {
      try {
        await file.delete();
      } on PathNotFoundException {
        // Already absent.
      }
      return;
    }
    await replaceFileBytes(file.path, _crypt(utf8.encode(value), false));
  }
}

class _WindowsCredentialException implements Exception {
  const _WindowsCredentialException();
  @override
  String toString() => 'Windows 凭据加密操作失败';
}
