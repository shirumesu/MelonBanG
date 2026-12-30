import 'dart:convert';
import 'dart:io';

import 'json.dart';

/// Writes [text] to [path] by way of a file beside it, so that one cut short
/// by a crash or a full disk leaves the earlier version whole. That file has
/// one name, which the next write takes over from an interrupted one: writes to
/// the same [path] must not overlap.
Future<void> replaceFile(String path, String text) =>
    replaceFileBytes(path, utf8.encode(text));

/// The object [file] holds as JSON. One that cannot be made out fails with
/// [damaged], what the user is told, and the file's place.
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

/// What the files in [folder] take, 0 when there is none.
Future<int> folderSize(String folder) async {
  final directory = Directory(folder);
  if (!directory.existsSync()) return 0;
  var bytes = 0;
  await for (final entry in directory.list(recursive: true)) {
    if (entry is File) bytes += await entry.length();
  }
  return bytes;
}

/// Deletes [folder] with all it holds, if it is there.
Future<void> deleteFolder(String folder) async {
  final directory = Directory(folder);
  if (directory.existsSync()) await directory.delete(recursive: true);
}

/// [replaceFile] for [bytes].
Future<void> replaceFileBytes(String path, List<int> bytes) async {
  await File(path).parent.create(recursive: true);
  final pending = File('$path.pending');
  await pending.writeAsBytes(bytes, flush: true);
  await pending.rename(path);
}
