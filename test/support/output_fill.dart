import 'package:imagekit_ffi/src/core/ffi_utils.dart';
import 'package:test/test.dart';

/// Runs [decode] with the decoder's output buffers pre-filled with [fill]
/// and followed by guard bytes (see [debugOutputFill]), and fails if the
/// decoder wrote past the end of one of them.
T withOutputFill<T>(int fill, T Function() decode) {
  final overruns = debugOutputOverruns;
  final previous = debugOutputFill;
  debugOutputFill = fill;
  try {
    final result = decode();
    if (debugOutputOverruns != overruns) {
      fail('A decoder wrote past the end of its output buffer.');
    }
    return result;
  } finally {
    debugOutputFill = previous;
  }
}

/// Runs [decode] over output buffers that start as all zeros and then as all
/// ones. A decoder that writes every output byte, and only those, cannot tell
/// the difference; the caller compares the two results.
(T, T) underBothFills<T>(T Function() decode) =>
    (withOutputFill(0x00, decode), withOutputFill(0xFF, decode));
