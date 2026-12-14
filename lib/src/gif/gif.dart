// ignore_for_file: non_constant_identifier_names
import 'dart:ffi' as ffi;
import 'dart:typed_data';

import '../core/animation.dart';
import '../core/animation_ffi.dart';
import '../core/glue_codec.dart';
import '../core/imagekit_core.dart';

/// GIF-specific exception.
class GifException extends ImageKitException {
  const GifException(super.code, super.message);
}

/// GIF codec (giflib, MIT), including animation.
///
/// [decode] returns the first frame; [decodeAnimation] every frame,
/// composited with disposal and transparency applied, on a transparent
/// canvas. Encoding keeps an exact palette when a frame has at most 256
/// colours and otherwise quantises with median cut; alpha below 128 becomes
/// transparent. `quality`, `subsampling` and `flags` are ignored.
///
/// [ImageAnimation.loopCount] is total plays (0 = forever), as for WebP; the
/// GIF NETSCAPE field (repeats) is converted both ways.
final class GifCodec extends GlueCodec
    with AnimationFfi
    implements AnimatedCodec {
  @override
  ImageAnimation decodeAnimation(Uint8List data) => decodeAnimationWith(
    data,
    (d, len, frames, durs, count, w, h, loop, err) => _ik_gif_anim_decode(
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
    free: _gifFree,
    freeNow: (p) => _ik_gif_free(p.cast()),
    error: GifException.new,
  );

  /// [quality] is ignored (GIF is palette-based).
  @override
  Uint8List encodeAnimation(ImageAnimation animation, {int quality = 90}) =>
      encodeAnimationWith(
        animation,
        (frames, durs, out, outLen, err) => _ik_gif_anim_encode(
          frames,
          animation.width,
          animation.height,
          animation.frames.length,
          durs,
          animation.loopCount,
          out,
          outLen,
          err,
          errCap,
        ),
        free: _gifFree,
        error: GifException.new,
      );

  @override
  ImageKitException error(int code, String message) =>
      GifException(code, message);

  @override
  int nativeVersion(NativeBytes out, int cap) => _ik_gif_version_str(out, cap);

  @override
  int nativeInfo(
    NativeBytes data,
    int len,
    ffi.Pointer<ffi.Int32> w,
    ffi.Pointer<ffi.Int32> h,
    NativeBytes err,
    int cap,
  ) => _ik_gif_get_info(data, len, w, h, err, cap);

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
  ) => _ik_gif_decode(data, len, out, stride, w, h, pixelFormat, err, cap);

  @override
  ffi.Pointer<ffi.NativeFinalizerFunction> get nativeFree => _gifFree;

  @override
  Uint8List encode(
    Uint8List pixels,
    int width,
    int height, {
    PixelFormat pixelFormat = PixelFormat.rgba,
    Subsampling subsampling = Subsampling.s444,
    int quality = 90,
    int flags = Flags.none,
    int? pitchBytes,
  }) => encodeWith(
    pixels,
    width,
    height,
    pixelFormat,
    pitchBytes,
    (px, stride, out, outLen, err) => _ik_gif_encode(
      px,
      width,
      height,
      stride,
      pixelFormat.value,
      out,
      outLen,
      err,
      errCap,
    ),
  );
}

@ffi.Native<ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.Int32)>(
  symbol: 'ik_gif_version_str',
)
external int _ik_gif_version_str(ffi.Pointer<ffi.Uint8> out, int cap);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
    ffi.Pointer<ffi.Int32>,
    ffi.Pointer<ffi.Int32>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_gif_get_info')
external int _ik_gif_get_info(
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
>(symbol: 'ik_gif_decode')
external int _ik_gif_decode(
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
    ffi.Pointer<ffi.Pointer<ffi.Uint8>>,
    ffi.Pointer<ffi.Int64>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_gif_encode')
external int _ik_gif_encode(
  ffi.Pointer<ffi.Uint8> pixels,
  int w,
  int h,
  int stride,
  int pixelFormat,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> out,
  ffi.Pointer<ffi.Int64> outLen,
  ffi.Pointer<ffi.Uint8> err,
  int cap,
);

@ffi.Native<ffi.Void Function(ffi.Pointer<ffi.Void>)>(symbol: 'ik_gif_free')
external void _ik_gif_free(ffi.Pointer<ffi.Void> p);

final ffi.Pointer<ffi.NativeFinalizerFunction> _gifFree =
    ffi.Native.addressOf<
          ffi.NativeFunction<ffi.Void Function(ffi.Pointer<ffi.Void>)>
        >(_ik_gif_free)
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
>(symbol: 'ik_gif_anim_decode')
external int _ik_gif_anim_decode(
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
    ffi.Pointer<ffi.Pointer<ffi.Uint8>>,
    ffi.Pointer<ffi.Int64>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_gif_anim_encode')
external int _ik_gif_anim_encode(
  ffi.Pointer<ffi.Uint8> frames,
  int w,
  int h,
  int count,
  ffi.Pointer<ffi.Int32> durationsMs,
  int loopCount,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> out,
  ffi.Pointer<ffi.Int64> outLen,
  ffi.Pointer<ffi.Uint8> err,
  int cap,
);
