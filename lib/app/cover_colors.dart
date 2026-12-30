import 'dart:async';
import 'dart:typed_data';

import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_log.dart';
import '../core/content_cache.dart';
import '../core/image_sample.dart';
import '../core/json.dart';

/// Theme colours taken from subject covers, read from the shared image
/// cache and kept in a bounded LRU for the rest of the run.
class CoverColors {
  CoverColors(this.cache);
  final ContentCache cache;
  static const _maxEntries = 64;
  final _seeds = <String, Future<Color?>>{};
  int _generation = -1;

  /// The cover's most representative colour, or null when the cover cannot
  /// be read.
  Future<Color?> seed(String? coverUrl) {
    final address = coverAddress(coverUrl);
    if (address == null) return Future.value();
    if (_generation != cache.generation) {
      _seeds.clear();
      _generation = cache.generation;
    }
    final existing = _seeds.remove(address);
    if (existing != null) {
      _seeds[address] = existing;
      return existing;
    }
    if (_seeds.length >= _maxEntries) {
      unawaited(_seeds.remove(_seeds.keys.first));
    }
    return _seeds[address] = _compute(address);
  }

  Future<Color?> _compute(String address) async {
    try {
      // What ColorScheme.fromImageProvider does, but decoding and
      // quantizing off the UI isolate, where it takes long enough to
      // drop frames.
      final source = await sampleImage(
        await cache.image(address),
        96,
        _sourceColor,
      );
      return ColorScheme.fromSeed(seedColor: Color(source)).primary;
    } on Object catch (error) {
      // A failed read can succeed on the next visit.
      if (error is! MissingImage) appLog.ignored('读取封面颜色', error);
      unawaited(_seeds.remove(address));
      return null;
    }
  }
}

/// The best theme source colour among [rgba] pixels.
Future<int> _sourceColor(Uint8List rgba) async {
  final pixels = rgba.buffer.asUint32List(
    rgba.offsetInBytes,
    rgba.lengthInBytes ~/ 4,
  );
  final quantized = await QuantizerCelebi().quantize(pixels, 128);
  return Score.score({
    // Little-endian RGBA bytes read as ABGR words; Score takes ARGB.
    for (final MapEntry(key: abgr, :value) in quantized.colorToCount.entries)
      (abgr & 0xff00ff00) | (abgr & 0xff) << 16 | (abgr >> 16) & 0xff: value,
  }, desired: 1).first;
}
