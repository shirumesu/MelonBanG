import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Decodes [bytes] on the CPU in a reusable background worker isolate, scales
/// the first frame to [width] pixels wide and hands its RGBA bytes to [read],
/// which runs in that isolate too.
///
/// Pixels are never read back with `ui.Image.toByteData`: Impeller on
/// Windows copies them off the GPU on the IO thread while holding ANGLE's
/// global lock, so frames stall behind every read, and that extra GPU work
/// made Flutter 3.50's race between the IO and raster threads
/// (flutter/flutter#196618) crash the GPU driver far more often.
Future<T> sampleImage<T>(
  Uint8List bytes,
  int width,
  FutureOr<T> Function(Uint8List rgba) read,
) => _pool.run(
  _SampleJob<T>(TransferableTypedData.fromList([bytes]), width, read),
);

/// Whether [bytes] decodes to a single flat colour (such as Bangumi's plain
/// white "no artwork" placeholder). Runs in the reusable worker pool with
/// zero-copy byte transfer and fast-paths directly on a low-scale decode
/// without resizing or format conversion.
Future<bool> isBlankImage(Uint8List bytes) =>
    _pool.run(_BlankJob(TransferableTypedData.fromList([bytes])));

/// Reusable worker pool (at most 2 isolates) that spawns lazily and shuts
/// down workers after 20 seconds of inactivity so idle RAM and thread count
/// drop back to zero.
final _pool = _ImageWorkerPool(2);

sealed class _Job<T> {
  const _Job(this.data);
  final TransferableTypedData data;
  FutureOr<T> execute();
}

final class _SampleJob<T> extends _Job<T> {
  const _SampleJob(super.data, this.width, this.read);
  final int width;
  final FutureOr<T> Function(Uint8List rgba) read;

  @override
  FutureOr<T> execute() =>
      read(_sample(data.materialize().asUint8List(), width));
}

final class _BlankJob extends _Job<bool> {
  const _BlankJob(super.data);

  @override
  bool execute() => _isFlatImage(data.materialize().asUint8List());
}

class _ImageWorkerPool {
  _ImageWorkerPool(this.maxWorkers);
  final int maxWorkers;
  final _idle = Queue<_Worker>();
  final _waiting = Queue<Completer<_Worker>>();
  int _total = 0;

  Future<T> run<T>(_Job<T> job) async {
    final worker = await _acquire();
    try {
      return await worker.run(job);
    } finally {
      _release(worker);
    }
  }

  Future<_Worker> _acquire() async {
    if (_idle.isNotEmpty) return _idle.removeLast()..cancelIdle();
    if (_total < maxWorkers) {
      _total++;
      try {
        return await _Worker.spawn();
      } catch (_) {
        _total--;
        rethrow;
      }
    }
    final waiter = Completer<_Worker>();
    _waiting.add(waiter);
    return await waiter.future;
  }

  void _release(_Worker worker) {
    if (worker.closed) {
      _total--;
      if (_waiting.isNotEmpty) {
        final next = _waiting.removeFirst();
        unawaited(_acquire().then(next.complete, onError: next.completeError));
      }
      return;
    }
    if (_waiting.isNotEmpty) {
      _waiting.removeFirst().complete(worker);
      return;
    }
    _idle.add(worker);
    worker.scheduleIdle(() {
      if (_idle.remove(worker)) {
        _total--;
        worker.close();
      }
    });
  }
}

/// One isolate that decodes jobs sent to it, one at a time.
class _Worker {
  _Worker._(this._isolate, this._send, this._receive) {
    _receive.listen(_onMessage);
  }

  final Isolate _isolate;
  final SendPort _send;

  /// Each job's reply, then null when the isolate exits.
  final ReceivePort _receive;
  final _pending = <int, Completer<Object?>>{};
  Timer? _idleTimer;
  int _nextId = 0;
  bool closed = false;

  static Future<_Worker> spawn() async {
    final ready = ReceivePort();
    final receive = ReceivePort();
    final Isolate isolate;
    try {
      isolate = await Isolate.spawn(
        _entry,
        ready.sendPort,
        onExit: receive.sendPort,
      );
    } catch (_) {
      receive.close();
      ready.close();
      rethrow;
    }
    return _Worker._(isolate, await ready.first as SendPort, receive);
  }

  void cancelIdle() {
    _idleTimer?.cancel();
    _idleTimer = null;
  }

  void scheduleIdle(void Function() onIdle) {
    _idleTimer?.cancel();
    _idleTimer = Timer(const Duration(seconds: 20), onIdle);
  }

  Future<T> run<T>(_Job<T> job) {
    if (closed) return Future.error(StateError('图片解码线程已关闭'));
    final id = ++_nextId;
    final completer = _pending[id] = Completer<Object?>();
    _send.send((id, _receive.sendPort, job));
    return completer.future.then((value) => value as T);
  }

  void _onMessage(Object? message) {
    if (message == null) return _exited();
    final (id, ok, payload) = message as (int, bool, Object?);
    final completer = _pending.remove(id)!;
    if (ok) return completer.complete(payload);
    final (error, stack) = payload! as (Object, String);
    completer.completeError(error, StackTrace.fromString(stack));
  }

  /// The isolate died with jobs in flight, as [Isolate.run] reports it.
  void _exited() {
    closed = true;
    cancelIdle();
    _receive.close();
    for (final completer in _pending.values) {
      completer.completeError(StateError('图片解码线程意外退出'));
    }
    _pending.clear();
  }

  /// Ends an idle worker.
  void close() {
    if (closed) return;
    closed = true;
    cancelIdle();
    _receive.close();
    _isolate.kill();
  }

  static void _entry(SendPort parent) {
    final inbox = ReceivePort();
    parent.send(inbox.sendPort);
    inbox.listen((message) => unawaited(_handle(message)));
  }

  static Future<void> _handle(Object? message) async {
    final (id, reply, job) = message! as (int, SendPort, _Job<Object?>);
    try {
      reply.send((id, true, await job.execute()));
    } on Object catch (error, stack) {
      // Handed to the caller, as Isolate.run does.
      reply.send((id, false, (error, '$stack')));
    }
  }
}

Uint8List _sample(Uint8List bytes, int width) {
  final image = _decode(bytes, width);
  if (image == null) throw const FormatException('无法解码图片');
  return img
      .copyResize(image, width: width, interpolation: img.Interpolation.average)
      .convert(format: img.Format.uint8, numChannels: 4, alpha: 255)
      .getBytes(order: img.ChannelOrder.rgba);
}

bool _isFlatImage(Uint8List bytes) {
  final image = _decode(bytes, 24);
  if (image == null) throw const FormatException('无法解码图片');
  final w = image.width;
  final h = image.height;
  if (w == 0 || h == 0) return true;
  final stepX = math.max(1, w ~/ 16);
  final stepY = math.max(1, h ~/ 16);
  var minR = 255;
  var maxR = 0;
  var minG = 255;
  var maxG = 0;
  var minB = 255;
  var maxB = 0;
  var minA = 255;
  var maxA = 0;
  for (var y = 0; y < h; y += stepY) {
    for (var x = 0; x < w; x += stepX) {
      final p = image.getPixel(x, y);
      final r = p.r.toInt();
      final g = p.g.toInt();
      final b = p.b.toInt();
      final a = p.a.toInt();
      minR = math.min(minR, r);
      maxR = math.max(maxR, r);
      minG = math.min(minG, g);
      maxG = math.max(maxG, g);
      minB = math.min(minB, b);
      maxB = math.max(maxB, b);
      minA = math.min(minA, a);
      maxA = math.max(maxA, a);
      if (maxR - minR > 12 ||
          maxG - minG > 12 ||
          maxB - minB > 12 ||
          maxA - minA > 12) {
        return false;
      }
    }
  }
  return true;
}

/// JPEGs, nearly every cover, decode straight at the smallest of 1/8, 1/4
/// or 1/2 size still at least [width] wide, several times faster than in
/// full.
img.Image? _decode(Uint8List bytes, int width) {
  final isJpeg = bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xd8;
  if (!isJpeg) return img.decodeImage(bytes, frame: 0);
  final full = img.JpegDecoder().startDecode(bytes)?.width;
  if (full == null) return null;
  final scale = [8, 4, 2].firstWhere(
    (scale) => (full + scale - 1) ~/ scale >= width,
    orElse: () => 1,
  );
  return img.JpegDecoder(scale: scale).decode(bytes);
}
