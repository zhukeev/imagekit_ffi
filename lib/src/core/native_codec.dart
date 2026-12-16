import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'imagekit_core.dart';

/// A picture in native memory: `width * height * bytesPerPixel` bytes at
/// [pixels], tightly packed.
///
/// The buffer comes from `allocOutput`. Whoever receives a [NativePicture]
/// owns it: it either hands the buffer on or frees it with `malloc.free`.
typedef NativePicture = ({
  ffi.Pointer<ffi.Uint8> pixels,
  int width,
  int height,
});

/// Decoding and encoding straight from and to native memory, without a copy
/// of the pixels through a Dart list. `NativeImage` works through it.
///
/// Every codec of this package implements it. It is not part of the public
/// API: the methods are marked `@internal` where they are implemented.
abstract interface class NativeCodec {
  /// Decodes the [length] bytes at [data] into a new buffer in [pixelFormat].
  ///
  /// [flags] left as `null` are the codec's own default. With a [minWidth]
  /// or [minHeight] above zero, a codec that can decode at a reduced size
  /// (JPEG) may return a smaller picture than the file holds, never smaller
  /// than that; the others ignore them.
  NativePicture decodeNative(
    ffi.Pointer<ffi.Uint8> data,
    int length, {
    required PixelFormat pixelFormat,
    int? flags,
    int minWidth = 0,
    int minHeight = 0,
  });

  /// Encodes [height] rows of [width] pixels in [pixelFormat], [pitchBytes]
  /// apart, at [pixels]. The caller has checked the sizes and keeps the
  /// buffer. An option left as `null` is the codec's own default.
  Uint8List encodeNative(
    ffi.Pointer<ffi.Uint8> pixels,
    int width,
    int height, {
    required PixelFormat pixelFormat,
    required int pitchBytes,
    Subsampling? subsampling,
    int? quality,
    int? flags,
  });
}
