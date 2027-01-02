import 'dart:convert';
import 'dart:io';

import 'json.dart';

/// Writes by way of a file beside [path], so a crash or a full disk leaves the
/// earlier version whole. Writes to the same [path] must not overlap.
Future<void> replaceFile(String path, String text) =>
    replaceFileBytes(path, utf8.encode(text));

/// A file that cannot be made out fails with [damaged], written for the user.
Future<Json> readObject(File file, {required String damaged}) async {
  final bytes = await file.readAsBytes();
  try {
    return object(jsonDecode(utf8.decode(bytes)) as Map);
  } on Object catch (error, stack) {
    Error.throwWithStackTrace(
      FormatException('$damaged：${file.path}', '$error'),
      stack,
    );
  }
}

/// 0 when there is none.
Future<int> folderSize(String folder) async {
  final directory = Directory(folder);
  if (!directory.existsSync()) return 0;
  var bytes = 0;
  await for (final entry in directory.list(recursive: true)) {
    if (entry is File) bytes += await entry.length();
  }
  return bytes;
}

Future<void> deleteFolder(String folder) async {
  final directory = Directory(folder);
  if (directory.existsSync()) await directory.delete(recursive: true);
}

Future<void> replaceFileBytes(String path, List<int> bytes) async {
  await File(path).parent.create(recursive: true);
  final pending = File('$path.pending');
  await pending.writeAsBytes(bytes, flush: true);
  await pending.rename(path);
}
