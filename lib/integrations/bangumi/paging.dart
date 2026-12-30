import 'dart:math';

import '../../core/json.dart';

/// The rows of a paged list, [size] at a time and a few pages at once:
/// Bangumi limits how fast an account may ask. [whole] names a list that
/// must hold every row: cut short, or changed between its pages, it fails.
Future<List<Json>> everyRow(
  int size,
  Future<dynamic> Function(int offset) page, {
  String? whole,
}) async {
  Future<Json> fetch(int offset) async => object(await page(offset));
  final first = await fetch(0);
  final total = number(first['total']).toInt();
  final offsets = [
    for (var offset = size; offset < total; offset += size) offset,
  ];
  final later = List<Json?>.filled(offsets.length, null);
  var next = 0;
  // One page failing fails the whole list: the others ask for no more.
  var failed = false;
  Future<void> worker() async {
    while (!failed && next < offsets.length) {
      final index = next++;
      try {
        later[index] = await fetch(offsets[index]);
      } on Object {
        failed = true;
        rethrow;
      }
    }
  }

  await Future.wait([
    for (var i = 0; i < min(4, offsets.length); i++) worker(),
  ]);
  final pages = [first, for (final page in later) page!];
  final rows = [for (final page in pages) ...objects(page['data'])];
  if (whole != null &&
      (rows.length != total ||
          pages.any(
            (page) => page['total'] is! int || page['total'] != total,
          ))) {
    throw FormatException('$whole未完整接收，请稍后再试');
  }
  return rows;
}
