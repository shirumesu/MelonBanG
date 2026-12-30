import 'dart:convert';
import 'dart:io';

/// Writes [text] to [path] by way of a file beside it, so that one cut short
/// by a crash or a full disk leaves the earlier version whole.
Future<void> replaceFile(String path, String text) =>
    replaceFileBytes(path, utf8.encode(text));

/// [replaceFile] for [bytes].
Future<void> replaceFileBytes(String path, List<int> bytes) async {
  await File(path).parent.create(recursive: true);
  final pending = File('$path.pending');
  await pending.writeAsBytes(bytes, flush: true);
  await pending.rename(path);
}
