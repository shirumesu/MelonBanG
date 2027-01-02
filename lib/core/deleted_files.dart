import 'dart:io';

/// Whether neither the files at [paths], a finished cache task's, nor their
/// `.part` copies are left. False while [directory] is missing, such as on an
/// unplugged drive.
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
