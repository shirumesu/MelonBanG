import '../../core/app_log.dart';
import '../../core/network.dart';
import '../../domain/sources.dart';

/// The addresses a source answers at, tried in order.
class Mirrors {
  Mirrors(this.addresses);
  final List<String> addresses;

  String get current => _last ?? addresses.firstOrNull ?? '';
  String? _last;

  /// What [read] makes of the first mirror it succeeds with. When it does with
  /// none, the last failure is thrown, or a challenge before it: the user can
  /// act on that, not on a mirror that is merely down.
  Future<T> read<T>(
    Future<T> Function(String address) read, {
    RequestCancellation? cancel,
  }) async {
    (Object, StackTrace)? failure;
    for (final address in {?_last, ...addresses}) {
      try {
        final value = await read(address);
        _last = address;
        return value;
      } on Object catch (error, stack) {
        cancel?.throwIfCancelled();
        // Only one of several failures reaches the caller.
        if (addresses.length > 1) {
          appLog.ignored('从 $address 读取资源', error, stack);
        }
        if (failure?.$1 is! SourceVerificationRequired) {
          failure = (error, stack);
        }
      }
    }
    if (failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
    throw StateError('数据源没有可用的网址');
  }
}
