import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

class StorageUsage {
  const StorageUsage({this.dataBytes, this.mediaBytes});

  final int? dataBytes;
  final int? mediaBytes;

  static Future<StorageUsage> measure(String data, String media) =>
      Isolate.run(() => _measureStorageUsage(data, media));
}

StorageUsage _measureStorageUsage(String data, String media) {
  String canonical(String path) {
    final directory = Directory(path);
    return directory.existsSync()
        ? directory.resolveSymbolicLinksSync()
        : p.normalize(p.absolute(path));
  }

  final dataPath = canonical(data);
  final mediaPath = canonical(media);
  if (Platform.isWindows) {
    return _measureWindows(dataPath, mediaPath);
  }
  var dataBytes = _directoryBytesPosix(dataPath);
  var mediaBytes = p.equals(dataPath, mediaPath)
      ? dataBytes
      : _directoryBytesPosix(mediaPath);
  // Default media lives inside data; each category must count it only once.
  if (p.equals(dataPath, mediaPath) || p.isWithin(dataPath, mediaPath)) {
    dataBytes = max(0, dataBytes - mediaBytes);
  } else if (p.isWithin(mediaPath, dataPath)) {
    mediaBytes = max(0, mediaBytes - dataBytes);
  }
  return StorageUsage(dataBytes: dataBytes, mediaBytes: mediaBytes);
}

/// Walks nested folders in a single pass on Windows so default `<data>/downloads`
/// is never traversed twice.
StorageUsage _measureWindows(String dataPath, String mediaPath) {
  final measurer = _WindowsDirectoryMeasurer();
  if (p.equals(dataPath, mediaPath)) {
    return StorageUsage(dataBytes: 0, mediaBytes: measurer.bytesOf(mediaPath));
  }
  if (p.isWithin(dataPath, mediaPath)) {
    final dataBytes = measurer.bytesOf(dataPath, skip: mediaPath);
    final mediaBytes = measurer.bytesOf(mediaPath);
    return StorageUsage(dataBytes: dataBytes, mediaBytes: mediaBytes);
  }
  if (p.isWithin(mediaPath, dataPath)) {
    final mediaBytes = measurer.bytesOf(mediaPath, skip: dataPath);
    final dataBytes = measurer.bytesOf(dataPath);
    return StorageUsage(dataBytes: dataBytes, mediaBytes: mediaBytes);
  }
  return StorageUsage(
    dataBytes: measurer.bytesOf(dataPath),
    mediaBytes: measurer.bytesOf(mediaPath),
  );
}

int _directoryBytesPosix(String path) {
  final type = FileSystemEntity.typeSync(path);
  if (type == FileSystemEntityType.notFound) return 0;
  if (type != FileSystemEntityType.directory) {
    throw FileSystemException('Storage location is not a directory', path);
  }
  // du counts allocated blocks, including sparse downloads, without following
  // links inside the tree. Run off the UI isolate and never through a shell.
  final result = Process.runSync('/usr/bin/du', ['-skP', path]);
  final match = RegExp(r'^\s*(\d+)\s').firstMatch('${result.stdout}');
  if (result.exitCode != 0 || match == null) {
    throw FileSystemException('Cannot measure storage location', path);
  }
  return int.parse(match.group(1)!) * 1024;
}

/// Fast single-pass Windows folder size via `FindFirstFileExW`, reading file
/// sizes straight from `WIN32_FIND_DATAW` and invoking `GetCompressedFileSizeW`
/// only for sparse or NTFS-compressed files.
class _WindowsDirectoryMeasurer {
  static const _invalidHandle = -1;
  static const _fileAttrDirectory = 0x10;
  static const _fileAttrReparsePoint = 0x400;
  static const _fileAttrCompressed = 0x800;
  static const _fileAttrSparse = 0x200;
  static const _findExInfoBasic = 1;
  static const _findFirstExLargeFetch = 2;
  // WIN32_FIND_DATAW layout: 592 bytes.
  static const _findDataSize = 592;
  static const _fileNameOffset = 44;

  static final _kernel = DynamicLibrary.open('kernel32.dll');
  static final int Function(
    Pointer<Utf16>,
    int,
    Pointer<Void>,
    int,
    Pointer<Void>,
    int,
  )
  _findFirstEx = _kernel
      .lookupFunction<
        IntPtr Function(
          Pointer<Utf16>,
          Int32,
          Pointer<Void>,
          Int32,
          Pointer<Void>,
          Uint32,
        ),
        int Function(
          Pointer<Utf16>,
          int,
          Pointer<Void>,
          int,
          Pointer<Void>,
          int,
        )
      >('FindFirstFileExW');
  static final int Function(int, Pointer<Void>) _findNext = _kernel
      .lookupFunction<
        Int32 Function(IntPtr, Pointer<Void>),
        int Function(int, Pointer<Void>)
      >('FindNextFileW');
  static final int Function(int) _findClose = _kernel
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('FindClose');
  static final int Function(Pointer<Utf16>, Pointer<Uint32>) _compressedSize =
      _kernel.lookupFunction<
        Uint32 Function(Pointer<Utf16>, Pointer<Uint32>),
        int Function(Pointer<Utf16>, Pointer<Uint32>)
      >('GetCompressedFileSizeW');
  static final int Function() _error = _kernel
      .lookupFunction<Uint32 Function(), int Function()>('GetLastError');
  static final void Function(int) _clearError = _kernel
      .lookupFunction<Void Function(Uint32), void Function(int)>(
        'SetLastError',
      );

  int bytesOf(String root, {String? skip}) {
    final type = FileSystemEntity.typeSync(root);
    if (type == FileSystemEntityType.notFound) return 0;
    if (type != FileSystemEntityType.directory) {
      throw FileSystemException('Storage location is not a directory', root);
    }
    final data = calloc<Uint8>(_findDataSize);
    final high = calloc<Uint32>();
    try {
      return _walk(root, skip, data, high);
    } finally {
      calloc.free(data);
      calloc.free(high);
    }
  }

  int _walk(
    String root,
    String? skip,
    Pointer<Uint8> data,
    Pointer<Uint32> high,
  ) {
    final stack = <String>[root];
    final words = data.cast<Uint32>();
    final namePtr = Pointer<Utf16>.fromAddress(data.address + _fileNameOffset);
    var total = 0;
    while (stack.isNotEmpty) {
      final dir = stack.removeLast();
      if (skip != null && p.equals(dir, skip)) continue;
      final pattern = '$dir\\*'.toNativeUtf16();
      final handle = _findFirstEx(
        pattern,
        _findExInfoBasic,
        data.cast(),
        0,
        nullptr,
        _findFirstExLargeFetch,
      );
      final error = handle == _invalidHandle ? _error() : 0;
      calloc.free(pattern);
      if (handle == _invalidHandle) {
        // A folder removed while downloads are being deleted.
        if (error == 2 || error == 3) continue;
        throw FileSystemException(
          'Cannot list folder',
          dir,
          OSError('FindFirstFileExW failed', error),
        );
      }
      try {
        do {
          final name = namePtr.toDartString();
          if (name == '.' || name == '..') continue;
          final attrs = words[0];
          if ((attrs & _fileAttrReparsePoint) != 0) continue;
          final full = '$dir\\$name';
          if ((attrs & _fileAttrDirectory) != 0) {
            if (skip == null || !p.equals(full, skip)) stack.add(full);
          } else if ((attrs & (_fileAttrSparse | _fileAttrCompressed)) != 0) {
            total += _allocated(full, high);
          } else {
            // nFileSizeHigh at byte offset 28 (word 7), nFileSizeLow at 32 (word 8).
            total += (words[7] << 32) | words[8];
          }
        } while (_findNext(handle, data.cast()) != 0);
      } finally {
        _findClose(handle);
      }
    }
    return total;
  }

  int _allocated(String path, Pointer<Uint32> high) {
    final name = path.toNativeUtf16();
    try {
      _clearError(0);
      final low = _compressedSize(name, high);
      if (low == 0xffffffff) {
        final error = _error();
        if (error == 2 || error == 3) return 0;
        if (error != 0) {
          throw FileSystemException(
            'Cannot measure file',
            path,
            OSError('GetCompressedFileSizeW failed', error),
          );
        }
      }
      return (high.value << 32) | low;
    } finally {
      calloc.free(name);
    }
  }
}

/// The volume a folder is on and the space left on it for this user.
class DiskSpace {
  const DiskSpace(this.volume, this.free);

  /// Where the volume is mounted, such as `D:\` or `/Volumes/Media`.
  final String volume;
  final int free;

  /// Whether this is the Windows system drive, which slows the whole system
  /// down once it fills up.
  bool get system =>
      Platform.isWindows &&
      p.equals(volume, '${Platform.environment['SystemDrive']}\\');

  /// The volume of [path], which need not exist yet.
  static Future<DiskSpace> of(String path) =>
      Isolate.run(() => _diskSpace(path));
}

DiskSpace _diskSpace(String path) {
  var existing = p.normalize(p.absolute(path));
  while (!Directory(existing).existsSync() && p.dirname(existing) != existing) {
    existing = p.dirname(existing);
  }
  if (!Platform.isWindows) {
    final result = Process.runSync('/bin/df', ['-kP', existing]);
    // "Filesystem 1024-blocks Used Available Capacity Mounted on".
    final match = RegExp(r'\s(\d+)\s+(\d+)\s+(\d+)\s+\d+%\s+(.+)$')
        .firstMatch('${result.stdout}'.trim().split('\n').last);
    if (result.exitCode != 0 || match == null) {
      throw FileSystemException('Cannot read free space', path);
    }
    return DiskSpace(match.group(4)!, int.parse(match.group(3)!) * 1024);
  }
  if (Platform.isWindows) {
    final kernel = DynamicLibrary.open('kernel32.dll');
    final volumePath = kernel
        .lookupFunction<
          Int32 Function(Pointer<Utf16>, Pointer<Utf16>, Uint32),
          int Function(Pointer<Utf16>, Pointer<Utf16>, int)
        >('GetVolumePathNameW');
    final freeSpace = kernel
        .lookupFunction<
          Int32 Function(
            Pointer<Utf16>,
            Pointer<Uint64>,
            Pointer<Uint64>,
            Pointer<Uint64>,
          ),
          int Function(
            Pointer<Utf16>,
            Pointer<Uint64>,
            Pointer<Uint64>,
            Pointer<Uint64>,
          )
        >('GetDiskFreeSpaceExW');
    return using((arena) {
      final name = existing.toNativeUtf16(allocator: arena);
      final volume = arena<Uint16>(261).cast<Utf16>();
      final free = arena<Uint64>();
      if (volumePath(name, volume, 261) == 0 ||
          freeSpace(name, free, nullptr, nullptr) == 0) {
        throw FileSystemException('Cannot read free space', path);
      }
      return DiskSpace(volume.toDartString(), free.value);
    });
  }
  throw UnsupportedError('Unsupported storage platform');
}
