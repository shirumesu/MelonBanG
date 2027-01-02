import 'dart:io';

import 'package:http/http.dart' as http;

int bytesKept(File part) => part.existsSync() ? part.lengthSync() : 0;

/// Downloads into [part], going on from the bytes it already holds. `total` is
/// 0 when the site does not say, and [size] while it is not known; a
/// connection that ends short of it is the failure of [source].
///
/// [request] gets the headers that name the rest of the file. It may throw on
/// a refusal, except on one that is [pastEnd].
Stream<({int received, int total})> resumeDownload(
  File part, {
  required Future<http.StreamedResponse> Function(Map<String, String> headers)
  request,
  required int size,
  required Duration idle,
  required String source,
}) async* {
  var received = bytesKept(part);
  // Whole already, as when putting it in place failed: a range past its end
  // would be refused.
  if (size > 0 && received == size) {
    yield (received: received, total: size);
    return;
  }
  if (size > 0 && received > size) received = 0;
  var response = await request({
    if (received > 0) HttpHeaders.rangeHeader: 'bytes=$received-',
  });
  if (received > 0 && _anotherFile(response, received, size)) {
    await response.stream.listen(null).cancel();
    received = 0;
    response = await request(const {});
  }
  if (response.statusCode != HttpStatus.partialContent) received = 0;
  final total = switch (_rangeTotal.firstMatch(_rangeOf(response))) {
    final match? => int.parse(match[1]!),
    null => received + (response.contentLength ?? 0),
  };
  final output = await part.open(
    mode: received == 0 ? FileMode.write : FileMode.append,
  );
  try {
    yield (received: received, total: total);
    await for (final chunk in response.stream.timeout(idle)) {
      await output.writeFrom(chunk);
      received += chunk.length;
      yield (received: received, total: total);
    }
  } finally {
    await output.close();
  }
  if (total > 0 && received < total) throw HttpException('$source连接提前结束');
}

/// The range asked for lies past the file's end, which leaves the file to be
/// fetched whole.
bool pastEnd(http.BaseResponse response, Map<String, String> headers) =>
    response.statusCode == HttpStatus.requestedRangeNotSatisfiable &&
    headers.containsKey(HttpHeaders.rangeHeader);

final _rangeTotal = RegExp(r'/(\d+)$');
final _range = RegExp(r'^bytes\s+(\d+)-\d+/(\d+|\*)$');

String _rangeOf(http.StreamedResponse response) =>
    (response.headers[HttpHeaders.contentRangeHeader] ?? '').trim();

/// The site now serves another version, such as another quality, or answered
/// another range; appending it would join two files. [size] is 0 when unknown.
bool _anotherFile(http.StreamedResponse response, int start, int size) {
  if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
    return true;
  }
  if (response.statusCode != HttpStatus.partialContent) return false;
  final range = _range.firstMatch(_rangeOf(response));
  if (range == null || int.parse(range[1]!) != start) return true;
  return size > 0 && range[2] != '*' && int.parse(range[2]!) != size;
}
