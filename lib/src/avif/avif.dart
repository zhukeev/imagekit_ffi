// ignore_for_file: non_constant_identifier_names
import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../core/animation.dart';
import '../core/animation_ffi.dart';
import '../core/glue_codec.dart';
import '../core/imagekit_core.dart';

/// AVIF-specific exception.
class AvifException extends ImageKitException {
  const AvifException(super.code, super.message);
}

/// AVIF codec: libavif with libaom (BSD-2 / BSD-3 with the AOM patent
/// licence) for both encoding and decoding, including image sequences.
///
/// [decode] returns the primary image (first frame) at 8 bits per channel;
/// 10/12-bit images are scaled down. Alpha is returned straight.
///
/// [encode] maps `quality` 0–100 onto AV1 quantizers; `quality: 100` is
/// lossless (4:4:4, identity matrix). `subsampling` picks 4:4:4 (default),
/// 4:2:2 or 4:2:0 (`Subsampling.y420`) for lossy images.
/// [PixelFormat.gray] writes a monochrome image. An alpha plane is written
/// only if some pixel is not opaque. [speed] trades time for size: 0 is
/// slowest/smallest, 10 fastest.
///
/// [ImageAnimation.loopCount] is total plays (0 = forever).
final class AvifCodec extends GlueCodec
    with AnimationFfi
    implements AnimatedCodec {
  /// Encoder speed, 0 (slowest, smallest) to 10 (fastest). Default 6.
  final int speed;

  /// Encoder/decoder threads; 0 uses the number of CPUs (at most 16).
  final int threads;

  AvifCodec({this.speed = 6, this.threads = 0})
    : assert(speed >= 0 && speed <= 10),
      assert(threads >= 0);

  @override
  ImageAnimation decodeAnimation(Uint8List data) => decodeAnimationWith(
    data,
    (d, len, frames, durs, count, w, h, loop, err) => _ik_avif_anim_decode(
      d,
      len,
      frames,
      durs,
      count,
      w,
      h,
      loop,
      err,
      errCap,
    ),
    free: _avifFree,
    freeNow: (p) => _ik_avif_free(p.cast()),
    error: AvifException.new,
  );

  /// Frames are encoded as 4:2:0 at [quality] (100 = lossless 4:4:4).
  @override
  Uint8List encodeAnimation(ImageAnimation animation, {int quality = 75}) =>
      encodeAnimationWith(
        animation,
        (frames, durs, out, outLen, err) => _ik_avif_anim_encode(
          frames,
          animation.width,
          animation.height,
          animation.frames.length,
          durs,
          animation.loopCount,
          quality,
          speed,
          threads,
          out,
          outLen,
          err,
          errCap,
        ),
        free: _avifFree,
        error: AvifException.new,
      );

  @override
  ImageKitException error(int code, String message) =>
      AvifException(code, message);

  @override
  int nativeVersion(NativeBytes out, int cap) => _ik_avif_version_str(out, cap);

  @override
  int nativeInfo(
    NativeBytes data,
    int len,
    ffi.Pointer<ffi.Int32> w,
    ffi.Pointer<ffi.Int32> h,
    NativeBytes err,
    int cap,
  ) => _ik_avif_get_info(data, len, w, h, err, cap);

  @override
  int nativeDecode(
    NativeBytes data,
    int len,
    NativeBytes out,
    int stride,
    int w,
    int h,
    int pixelFormat,
    NativeBytes err,
    int cap,
  ) => _ik_avif_decode(data, len, out, stride, w, h, pixelFormat, err, cap);

  @override
  ffi.Pointer<ffi.NativeFinalizerFunction> get nativeFree => _avifFree;

  @override
  Uint8List encode(
    Uint8List pixels,
    int width,
    int height, {
    PixelFormat pixelFormat = PixelFormat.rgba,
    Subsampling subsampling = Subsampling.s444,
    int quality = 75,
    int flags = Flags.none,
    int? pitchBytes,
  }) => encodeCopy(
    pixels,
    width,
    height,
    pixelFormat,
    pitchBytes,
    (px, pitch) => encodeNative(
      px,
      width,
      height,
      pixelFormat: pixelFormat,
      pitchBytes: pitch,
      subsampling: subsampling,
      quality: quality,
      flags: flags,
    ),
  );

  @override
  @internal
  Uint8List encodeNative(
    NativeBytes pixels,
    int width,
    int height, {
    required PixelFormat pixelFormat,
    required int pitchBytes,
    Subsampling? subsampling,
    int? quality,
    int? flags,
  }) => runEncoder(
    (out, outLen, err) => _ik_avif_encode(
      pixels,
      width,
      height,
      pitchBytes,
      pixelFormat.value,
      quality ?? 75,
      (subsampling ?? Subsampling.s444).value,
      speed,
      threads,
      out,
      outLen,
      err,
      errCap,
    ),
  );
}

@ffi.Native<ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.Int32)>(
  symbol: 'ik_avif_version_str',
)
external int _ik_avif_version_str(ffi.Pointer<ffi.Uint8> out, int cap);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
    ffi.Pointer<ffi.Int32>,
    ffi.Pointer<ffi.Int32>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_avif_get_info')
external int _ik_avif_get_info(
  ffi.Pointer<ffi.Uint8> data,
  int len,
  ffi.Pointer<ffi.Int32> w,
  ffi.Pointer<ffi.Int32> h,
  ffi.Pointer<ffi.Uint8> err,
  int cap,
);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_avif_decode')
external int _ik_avif_decode(
  ffi.Pointer<ffi.Uint8> data,
  int len,
  ffi.Pointer<ffi.Uint8> out,
  int stride,
  int w,
  int h,
  int pixelFormat,
  ffi.Pointer<ffi.Uint8> err,
  int cap,
);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Pointer<ffi.Pointer<ffi.Uint8>>,
    ffi.Pointer<ffi.Int64>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_avif_encode')
external int _ik_avif_encode(
  ffi.Pointer<ffi.Uint8> pixels,
  int w,
  int h,
  int stride,
  int pixelFormat,
  int quality,
  int subsampling,
  int speed,
  int threads,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> out,
  ffi.Pointer<ffi.Int64> outLen,
  ffi.Pointer<ffi.Uint8> err,
  int cap,
);

@ffi.Native<ffi.Void Function(ffi.Pointer<ffi.Void>)>(symbol: 'ik_avif_free')
external void _ik_avif_free(ffi.Pointer<ffi.Void> p);

final ffi.Pointer<ffi.NativeFinalizerFunction> _avifFree =
    ffi.Native.addressOf<
          ffi.NativeFunction<ffi.Void Function(ffi.Pointer<ffi.Void>)>
        >(_ik_avif_free)
        .cast();

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
    ffi.Pointer<ffi.Pointer<ffi.Uint8>>,
    ffi.Pointer<ffi.Pointer<ffi.Int32>>,
    ffi.Pointer<ffi.Int32>,
    ffi.Pointer<ffi.Int32>,
    ffi.Pointer<ffi.Int32>,
    ffi.Pointer<ffi.Int32>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_avif_anim_decode')
external int _ik_avif_anim_decode(
  ffi.Pointer<ffi.Uint8> data,
  int len,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> frames,
  ffi.Pointer<ffi.Pointer<ffi.Int32>> durations,
  ffi.Pointer<ffi.Int32> count,
  ffi.Pointer<ffi.Int32> w,
  ffi.Pointer<ffi.Int32> h,
  ffi.Pointer<ffi.Int32> loop,
  ffi.Pointer<ffi.Uint8> err,
  int cap,
);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Pointer<ffi.Int32>,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Pointer<ffi.Pointer<ffi.Uint8>>,
    ffi.Pointer<ffi.Int64>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_avif_anim_encode')
external int _ik_avif_anim_encode(
  ffi.Pointer<ffi.Uint8> frames,
  int w,
  int h,
  int count,
  ffi.Pointer<ffi.Int32> durationsMs,
  int loopCount,
  int quality,
  int speed,
  int threads,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> out,
  ffi.Pointer<ffi.Int64> outLen,
  ffi.Pointer<ffi.Uint8> err,
  int cap,
);
