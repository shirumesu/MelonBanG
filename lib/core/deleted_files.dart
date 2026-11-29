import 'dart:io';

/// Whether every file at [paths], each a finished cache task's, was deleted
/// outside the app (neither it nor its `.part` copy is left), so the task can
/// go too. False while [directory] is missing, such as on an unplugged drive.
Future<bool> deletedOutside(Iterable<String> paths, String directory) {
  if (paths.isEmpty || !Directory(directory).existsSync()) {
    return Future.value(false);
  }
  for (final path in paths) {
    if (File(path).existsSync() || File('$path.part').existsSync()) {
      return Future.value(false);
    }
  }
  return Future.value(true);
}
