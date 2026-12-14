import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as cstr;

import 'animation.dart';
import 'ffi_utils.dart';
import 'imagekit_core.dart';

/// Native call that decodes an animation into one contiguous RGBA buffer
/// (`count * w * h * 4`) plus `count` int32 durations in milliseconds.
typedef AnimDecodeCall =
    int Function(
      ffi.Pointer<ffi.Uint8> data,
      int len,
      ffi.Pointer<ffi.Pointer<ffi.Uint8>> frames,
      ffi.Pointer<ffi.Pointer<ffi.Int32>> durations,
      ffi.Pointer<ffi.Int32> count,
      ffi.Pointer<ffi.Int32> w,
      ffi.Pointer<ffi.Int32> h,
      ffi.Pointer<ffi.Int32> loop,
      ffi.Pointer<ffi.Uint8> err,
    );

/// Native call that encodes contiguous RGBA frames with int32 durations.
typedef AnimEncodeCall =
    int Function(
      ffi.Pointer<ffi.Uint8> frames,
      ffi.Pointer<ffi.Int32> durations,
      ffi.Pointer<ffi.Pointer<ffi.Uint8>> out,
      ffi.Pointer<ffi.Int64> outLen,
      ffi.Pointer<ffi.Uint8> err,
    );

/// Memory handling shared by animated codecs.
mixin AnimationFfi on FfiHelpers {
  /// Runs [call] and wraps the result without copying the frames: all frames
  /// are views into one native buffer, freed by [free] once none is
  /// reachable. Durations are copied and released with [freeNow].
  ImageAnimation decodeAnimationWith(
    Uint8List data,
    AnimDecodeCall call, {
    required ffi.Pointer<ffi.NativeFinalizerFunction> free,
    required void Function(ffi.Pointer<ffi.Uint8>) freeNow,
    required ImageKitException Function(int code, String message) error,
  }) {
    final inp = copyToNative(data);
    final frames = cstr.calloc<ffi.Pointer<ffi.Uint8>>();
    final durs = cstr.calloc<ffi.Pointer<ffi.Int32>>();
    final count = cstr.calloc<ffi.Int32>();
    final w = cstr.calloc<ffi.Int32>();
    final h = cstr.calloc<ffi.Int32>();
    final loop = cstr.calloc<ffi.Int32>();
    final err = allocBuf();
    try {
      final rc = call(inp, data.length, frames, durs, count, w, h, loop, err);
      if (rc != 0) throw error(rc, readCString(err));
      final n = count.value, width = w.value, height = h.value;
      final frameBytes = width * height * 4;
      final all = adoptNative(frames.value, frameBytes * n, free);
      final ms = durs.value.asTypedList(n).toList();
      freeNow(durs.value.cast());
      return ImageAnimation(
        width: width,
        height: height,
        loopCount: loop.value,
        frames: [
          for (var i = 0; i < n; i++)
            AnimationFrame(
              Uint8List.sublistView(all, i * frameBytes, (i + 1) * frameBytes),
              Duration(milliseconds: ms[i]),
            ),
        ],
      );
    } finally {
      freeAll([inp, frames, durs, count, w, h, loop, err]);
    }
  }

  /// Packs [animation] into native memory, runs [call] and returns the
  /// encoded bytes (freed by [free]).
  Uint8List encodeAnimationWith(
    ImageAnimation animation,
    AnimEncodeCall call, {
    required ffi.Pointer<ffi.NativeFinalizerFunction> free,
    required ImageKitException Function(int code, String message) error,
  }) {
    final frameBytes = animation.width * animation.height * 4;
    final n = animation.frames.length;
    final frames = allocOut(frameBytes * n);
    final durs = cstr.malloc<ffi.Int32>(n);
    final out = cstr.calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = cstr.calloc<ffi.Int64>();
    final err = allocBuf();
    try {
      final view = frames.asTypedList(frameBytes * n);
      for (final (i, f) in animation.frames.indexed) {
        view.setRange(i * frameBytes, (i + 1) * frameBytes, f.rgba);
        durs[i] = f.duration.inMilliseconds;
      }
      final rc = call(frames, durs, out, outLen, err);
      if (rc != 0) throw error(rc, readCString(err));
      if (out.value == ffi.nullptr) {
        throw error(-999, 'Native encoder returned null buffer');
      }
      return adoptNative(out.value, outLen.value, free);
    } finally {
      freeAll([frames, durs, out, outLen, err]);
    }
  }
}
