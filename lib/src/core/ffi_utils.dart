import 'dart:ffi' as ffi;
import 'dart:typed_data';
import 'package:ffi/ffi.dart' as cstr;
import 'package:imagekit_ffi/src/core/imagekit_core.dart'
    show ImageCodec, PixelFormat;

/// Test hook: when set, [allocOutput] fills each new output buffer with this
/// byte instead of leaving it uninitialised, and puts guard bytes after it.
///
/// A decoder must write every byte of its output and nothing beyond it. Both
/// mistakes are normally silent:
///
/// * A byte it skips reaches the caller as stale heap memory, and usually
///   nobody notices, because fresh memory tends to be zero. Decoding the same
///   input under two different fill values exposes it: the results must be
///   identical.
/// * A write past the end corrupts the heap. Under this hook it lands on the
///   guard bytes, and [checkOutputGuard] counts it in [debugOutputOverruns].
///
/// The shared conformance tests check both for every codec. Set it only
/// around whole decode calls, and leave it `null` outside tests.
int? debugOutputFill;

/// How many output buffers were found written past their end while
/// [debugOutputFill] was set.
int debugOutputOverruns = 0;

/// Guard bytes that follow an output buffer while [debugOutputFill] is set.
/// They hold the complement of the fill, so that under two complementary
/// fills no stray value can pass for the guard both times.
const _guardLen = 64;

/// The most pixels (width × height) a codec takes: 2^28, which is 1 GiB of
/// RGBA. Mirrors `IK_MAX_PIXELS` in `native/common/ik_pixel.h`.
const maxImagePixels = 1 << 28;

/// Uninitialised native buffer of [len] bytes for native code to fill. Hand
/// it to [adoptOutput] on success, or free it with `malloc.free`.
///
/// The native code must overwrite all [len] bytes and none after them:
/// whatever it skips reaches the caller as stale heap memory (see
/// [debugOutputFill]).
ffi.Pointer<ffi.Uint8> allocOutput(int len) {
  final fill = debugOutputFill;
  if (fill == null) return cstr.malloc<ffi.Uint8>(len);
  final p = cstr.malloc<ffi.Uint8>(len + _guardLen);
  p.asTypedList(len + _guardLen)
    ..fillRange(0, len, fill & 0xFF)
    ..fillRange(len, len + _guardLen, ~fill & 0xFF);
  return p;
}

/// Under [debugOutputFill], counts [p] (from [allocOutput] with the same
/// [len]) in [debugOutputOverruns] when something was written past its end.
/// Call it once native code is done with the buffer.
void checkOutputGuard(ffi.Pointer<ffi.Uint8> p, int len) =>
    checkOutputGuardOf(p, len, debugOutputFill);

/// [checkOutputGuard] for a buffer that outlives the call that allocated it:
/// [fill] is the value [debugOutputFill] had at that moment (`null` when the
/// hook was off, and then the buffer has no guard bytes to look at).
void checkOutputGuardOf(ffi.Pointer<ffi.Uint8> p, int len, int? fill) {
  if (fill == null) return;
  final guard = (p + len).asTypedList(_guardLen);
  if (guard.any((b) => b != ~fill & 0xFF)) debugOutputOverruns++;
}

/// Frees [p] (from [allocOutput] with the same [len]) once native code is
/// done with it, after the check of [checkOutputGuard].
void freeOutput(ffi.Pointer<ffi.Uint8> p, int len) {
  checkOutputGuard(p, len);
  cstr.malloc.free(p);
}

/// Checks the description of a pixel buffer of [length] bytes and returns
/// the row pitch in bytes: [pitchBytes], or a tightly packed row when that
/// is null.
///
/// Native code trusts these numbers. It reads [height] rows of
/// `width * bytesPerPixel` bytes, one pitch apart, out of `pitch * height`
/// bytes, so a pitch shorter than a row, or a buffer shorter than that, has
/// it read past the end.
int checkPixelArgs(
  int length,
  int width,
  int height,
  PixelFormat pixelFormat,
  int? pitchBytes,
) {
  if (width <= 0 || height <= 0) {
    throw ArgumentError('Invalid dimensions $width×$height');
  }
  if (width > maxImagePixels ||
      height > maxImagePixels ||
      width * height > maxImagePixels) {
    throw ArgumentError(
      'Image too large: $width×$height is more than 2^28 pixels',
    );
  }
  final rowBytes = width * pixelFormat.bytesPerPixel;
  final pitch = pitchBytes ?? rowBytes;
  if (pitch < rowBytes) {
    throw ArgumentError(
      'pitchBytes=$pitch is shorter than a row: $width pixels of '
      '${pixelFormat.bytesPerPixel} bytes take $rowBytes',
    );
  }
  // The native side takes it as a 32-bit int.
  if (pitch > 0x7FFFFFFF) {
    throw ArgumentError('pitchBytes=$pitch does not fit in 32 bits');
  }
  final required = pitch * height;
  if (length < required) {
    throw ArgumentError(
      'Pixel buffer too small: have=$length, need=$required '
      'for $width×$height, pitch=$pitch, bpp=${pixelFormat.bytesPerPixel}',
    );
  }
  return pitch;
}

/// Returns the [len] bytes at [p] (from [allocOutput] with the same [len])
/// as a list, and frees [p].
///
/// The bytes are copied into the Dart heap. A view of the native memory
/// with a finalizer would save that copy, and 0.1.0 returned one, but such
/// a list must not leave its isolate through `Isolate.exit`, which is how
/// `Isolate.run` and Flutter's `compute` return a result: the finalizer runs
/// when the isolate exits, and the receiver holds a list over freed memory.
Uint8List adoptOutput(ffi.Pointer<ffi.Uint8> p, int len) {
  checkOutputGuard(p, len);
  try {
    return Uint8List.fromList(p.asTypedList(len));
  } finally {
    cstr.malloc.free(p);
  }
}

mixin FfiHelpers on ImageCodec {
  ffi.Pointer<ffi.Uint8> allocBuf([int? cap]) =>
      cstr.calloc<ffi.Uint8>(cap ?? errCap);

  ffi.Pointer<ffi.Uint8> copyToNative(Uint8List data, {int? len}) {
    final n = len ?? data.length;
    if (n > data.length) {
      throw ArgumentError(
        'Requested length $n exceeds source length ${data.length}',
      );
    }
    // malloc, not calloc: every byte is overwritten right away.
    final p = cstr.malloc<ffi.Uint8>(n);
    p.asTypedList(n).setRange(0, n, data);
    return p;
  }

  /// Checks the arguments of an encode call and returns the row pitch in
  /// bytes: see [checkPixelArgs].
  int checkEncodeArgs(
    Uint8List pixels,
    int width,
    int height,
    PixelFormat pixelFormat,
    int? pitchBytes,
  ) => checkPixelArgs(pixels.length, width, height, pixelFormat, pitchBytes);

  /// Uninitialised native buffer for a decoder to fill: see [allocOutput].
  /// Hand it to [adoptMalloced] on success, or release it with [freeAll] on
  /// failure.
  ffi.Pointer<ffi.Uint8> allocOut(int len) => allocOutput(len);

  /// Returns the bytes at [p] (from [allocOut] with the same [len]) as a
  /// list, and frees [p]: see [adoptOutput].
  Uint8List adoptMalloced(ffi.Pointer<ffi.Uint8> p, int len) =>
      adoptOutput(p, len);

  /// Returns the [len] bytes a native encoder allocated at [p] as a list,
  /// and frees them with [free], the codec's own free function. The bytes
  /// are copied, for the reason given at [adoptOutput].
  Uint8List adoptNative(
    ffi.Pointer<ffi.Uint8> p,
    int len,
    ffi.Pointer<ffi.NativeFinalizerFunction> free,
  ) {
    try {
      return Uint8List.fromList(p.asTypedList(len));
    } finally {
      free.asFunction<void Function(ffi.Pointer<ffi.Void>)>(isLeaf: true)(
        p.cast(),
      );
    }
  }

  String readCString(ffi.Pointer<ffi.Uint8> p) =>
      p.cast<cstr.Utf8>().toDartString();

  void freeAll(Iterable<ffi.Pointer<ffi.NativeType>> ptrs) {
    for (final p in ptrs) {
      if (p != ffi.nullptr) cstr.calloc.free(p);
    }
  }
}
