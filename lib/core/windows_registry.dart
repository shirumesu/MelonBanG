import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'error_message.dart';

/// A registry call that failed for a reason other than the value missing.
class RegistryException implements UserFacingError {
  const RegistryException(this.action, this.status);

  /// 读取, 写入 or 删除.
  final String action;

  /// The Windows error code.
  final int status;

  @override
  String get userMessage => '无法$action系统设置（Windows 错误 $status）';

  @override
  String toString() => 'Registry $action failed with Windows error $status';
}

typedef _GetValueNative = Int32 Function(
  IntPtr,
  Pointer<Utf16>,
  Pointer<Utf16>,
  Uint32,
  Pointer<Uint32>,
  Pointer<Void>,
  Pointer<Uint32>,
);
typedef _GetValueDart = int Function(
  int,
  Pointer<Utf16>,
  Pointer<Utf16>,
  int,
  Pointer<Uint32>,
  Pointer<Void>,
  Pointer<Uint32>,
);
typedef _SetValueNative = Int32 Function(
  IntPtr,
  Pointer<Utf16>,
  Pointer<Utf16>,
  Uint32,
  Pointer<Void>,
  Uint32,
);
typedef _SetValueDart = int Function(
  int,
  Pointer<Utf16>,
  Pointer<Utf16>,
  int,
  Pointer<Void>,
  int,
);
typedef _DeleteValueNative = Int32 Function(
  IntPtr,
  Pointer<Utf16>,
  Pointer<Utf16>,
);
typedef _DeleteValueDart = int Function(int, Pointer<Utf16>, Pointer<Utf16>);

/// Values under HKEY_CURRENT_USER. A missing key or value reads as null and
/// deletes as done; any other failure throws a [RegistryException].
abstract final class WindowsRegistry {
  // (HKEY)(ULONG_PTR)(LONG)0x80000001: sign-extended on 64-bit Windows.
  static const _currentUser = -0x7fffffff;
  static const _notFound = 2;
  static const _restrictString = 0x02;
  static const _restrictBinary = 0x08;
  static const _restrictDword = 0x10;
  static const _typeString = 1;

  static final _advapi = DynamicLibrary.open('advapi32.dll');
  static final _GetValueDart _get = _advapi
      .lookupFunction<_GetValueNative, _GetValueDart>('RegGetValueW');
  static final _SetValueDart _set = _advapi
      .lookupFunction<_SetValueNative, _SetValueDart>('RegSetKeyValueW');
  static final _DeleteValueDart _delete = _advapi
      .lookupFunction<_DeleteValueNative, _DeleteValueDart>(
        'RegDeleteKeyValueW',
      );

  static int? dword(String key, String name) => using((arena) {
    final data = arena<Uint32>();
    final size = arena<Uint32>()..value = 4;
    final status = _get(
      _currentUser,
      key.toNativeUtf16(allocator: arena),
      name.toNativeUtf16(allocator: arena),
      _restrictDword,
      nullptr,
      data.cast(),
      size,
    );
    return _found(status, '读取') ? data.value : null;
  });

  static String? string(String key, String name) =>
      _bytes(key, name, _restrictString)?.utf16Text;

  static Uint8List? binary(String key, String name) =>
      _bytes(key, name, _restrictBinary);

  /// Writes a string value, creating [key] when missing.
  static void setString(String key, String name, String value) =>
      using((arena) {
        final data = value.toNativeUtf16(allocator: arena);
        final status = _set(
          _currentUser,
          key.toNativeUtf16(allocator: arena),
          name.toNativeUtf16(allocator: arena),
          _typeString,
          data.cast(),
          (value.length + 1) * 2,
        );
        if (status != 0) throw RegistryException('写入', status);
      });

  static void delete(String key, String name) => using((arena) {
    final status = _delete(
      _currentUser,
      key.toNativeUtf16(allocator: arena),
      name.toNativeUtf16(allocator: arena),
    );
    _found(status, '删除');
  });

  static const _moreData = 234;
  static const _initialBufferBytes = 512;

  static Uint8List? _bytes(String key, String name, int restrict) =>
      using((arena) {
        final path = key.toNativeUtf16(allocator: arena);
        final value = name.toNativeUtf16(allocator: arena);
        final size = arena<Uint32>()..value = _initialBufferBytes;
        var data = arena<Uint8>(_initialBufferBytes);
        var status = _get(
          _currentUser,
          path,
          value,
          restrict,
          nullptr,
          data.cast(),
          size,
        );
        if (status == _moreData) {
          data = arena<Uint8>(size.value);
          status = _get(
            _currentUser,
            path,
            value,
            restrict,
            nullptr,
            data.cast(),
            size,
          );
        }
        return _found(status, '读取')
            ? Uint8List.fromList(data.asTypedList(size.value))
            : null;
      });

  static bool _found(int status, String action) {
    if (status == 0) return true;
    if (status == _notFound) return false;
    throw RegistryException(action, status);
  }
}

extension on Uint8List {
  /// The UTF-16 text these bytes hold, up to its terminating zero.
  String get utf16Text {
    final units = buffer.asUint16List(offsetInBytes, length ~/ 2);
    final end = units.indexOf(0);
    return String.fromCharCodes(end < 0 ? units : units.sublist(0, end));
  }
}
