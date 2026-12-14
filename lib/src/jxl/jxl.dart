// ignore_for_file: non_constant_identifier_names
import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as cstr;

import '../core/animation.dart';
import '../core/animation_ffi.dart';
import '../core/glue_codec.dart';
import '../core/imagekit_core.dart';

/// JPEG XL-specific exception.
class JxlException extends ImageKitException {
  const JxlException(super.code, super.message);
}

/// JPEG XL codec (libjxl, BSD-3), including animation and lossless JPEG
/// recompression.
///
/// [decode] returns the first frame at 8 bits per channel with the
/// orientation applied and straight alpha; lossy (XYB) images come out as
/// sRGB. Higher bit depths are scaled down.
///
/// [encode] maps `quality` 0–100 onto a Butteraugli distance with libjxl's
/// own curve (90 ≈ distance 1.0, "visually lossless"); `quality: 100` is
/// mathematically lossless. [PixelFormat.gray] writes a grayscale image; an
/// alpha channel is written only if some pixel is not opaque. `subsampling`
/// and `flags` are ignored.
///
/// [fromJpeg] recompresses an existing JPEG without decoding it (about 20 %
/// smaller), and [toJpeg] gives the original file back bit for bit.
///
/// [ImageAnimation.loopCount] is total plays (0 = forever).
final class JxlCodec extends GlueCodec
    with AnimationFfi
    implements AnimatedCodec {
  /// Encoder effort, 1 (fastest) to 10 (smallest). Default 7.
  final int effort;

  /// Encoder/decoder threads; 0 uses the number of CPUs (at most 16), 1 is
  /// single-threaded.
  final int threads;

  JxlCodec({this.effort = 7, this.threads = 0})
    : assert(effort >= 1 && effort <= 10),
      assert(threads >= 0);

  /// Losslessly recompresses a JPEG file (no decoding to pixels). The
  /// result decodes like any JPEG XL image, and [toJpeg] rebuilds the exact
  /// original bytes.
  Uint8List fromJpeg(Uint8List jpeg) => _bytesCall(
    jpeg,
    (p, len, out, outLen, err) =>
        _ik_jxl_from_jpeg(p, len, effort, threads, out, outLen, err, errCap),
  );

  /// Rebuilds the original JPEG from a file made by [fromJpeg] (or by
  /// `cjxl` from a JPEG). Throws [JxlException] if [data] carries no JPEG
  /// reconstruction data.
  Uint8List toJpeg(Uint8List data) => _bytesCall(
    data,
    (p, len, out, outLen, err) =>
        _ik_jxl_to_jpeg(p, len, out, outLen, err, errCap),
  );

  Uint8List _bytesCall(
    Uint8List input,
    int Function(
      NativeBytes p,
      int len,
      NativeOut out,
      NativeLen outLen,
      NativeBytes err,
    )
    call,
  ) {
    final inp = copyToNative(input);
    final out = cstr.calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = cstr.calloc<ffi.Int64>();
    final err = allocBuf();
    try {
      final rc = call(inp, input.length, out, outLen, err);
      if (rc != 0) throw error(rc, readCString(err));
      return adoptNative(out.value, outLen.value, _jxlFree);
    } finally {
      freeAll([inp, out, outLen, err]);
    }
  }

  @override
  ImageAnimation decodeAnimation(Uint8List data) => decodeAnimationWith(
    data,
    (d, len, frames, durs, count, w, h, loop, err) => _ik_jxl_anim_decode(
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
    free: _jxlFree,
    freeNow: (p) => _ik_jxl_free(p.cast()),
    error: JxlException.new,
  );

  /// Frames are encoded at [quality] (100 = lossless).
  @override
  Uint8List encodeAnimation(ImageAnimation animation, {int quality = 90}) =>
      encodeAnimationWith(
        animation,
        (frames, durs, out, outLen, err) => _ik_jxl_anim_encode(
          frames,
          animation.width,
          animation.height,
          animation.frames.length,
          durs,
          animation.loopCount,
          quality,
          effort,
          threads,
          out,
          outLen,
          err,
          errCap,
        ),
        free: _jxlFree,
        error: JxlException.new,
      );

  @override
  ImageKitException error(int code, String message) =>
      JxlException(code, message);

  @override
  int nativeVersion(NativeBytes out, int cap) => _ik_jxl_version_str(out, cap);

  @override
  int nativeInfo(
    NativeBytes data,
    int len,
    ffi.Pointer<ffi.Int32> w,
    ffi.Pointer<ffi.Int32> h,
    NativeBytes err,
    int cap,
  ) => _ik_jxl_get_info(data, len, w, h, err, cap);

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
  ) => _ik_jxl_decode(data, len, out, stride, w, h, pixelFormat, err, cap);

  @override
  ffi.Pointer<ffi.NativeFinalizerFunction> get nativeFree => _jxlFree;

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
    (px, stride, out, outLen, err) => _ik_jxl_encode(
      px,
      width,
      height,
      stride,
      pixelFormat.value,
      quality,
      effort,
      threads,
      out,
      outLen,
      err,
      errCap,
    ),
  );
}

@ffi.Native<ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.Int32)>(
  symbol: 'ik_jxl_version_str',
)
external int _ik_jxl_version_str(ffi.Pointer<ffi.Uint8> out, int cap);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
    ffi.Pointer<ffi.Int32>,
    ffi.Pointer<ffi.Int32>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_jxl_get_info')
external int _ik_jxl_get_info(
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
>(symbol: 'ik_jxl_decode')
external int _ik_jxl_decode(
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
    ffi.Pointer<ffi.Pointer<ffi.Uint8>>,
    ffi.Pointer<ffi.Int64>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_jxl_encode')
external int _ik_jxl_encode(
  ffi.Pointer<ffi.Uint8> pixels,
  int w,
  int h,
  int stride,
  int pixelFormat,
  int quality,
  int effort,
  int threads,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> out,
  ffi.Pointer<ffi.Int64> outLen,
  ffi.Pointer<ffi.Uint8> err,
  int cap,
);

@ffi.Native<ffi.Void Function(ffi.Pointer<ffi.Void>)>(symbol: 'ik_jxl_free')
external void _ik_jxl_free(ffi.Pointer<ffi.Void> p);

final ffi.Pointer<ffi.NativeFinalizerFunction> _jxlFree =
    ffi.Native.addressOf<
          ffi.NativeFunction<ffi.Void Function(ffi.Pointer<ffi.Void>)>
        >(_ik_jxl_free)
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
>(symbol: 'ik_jxl_anim_decode')
external int _ik_jxl_anim_decode(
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
>(symbol: 'ik_jxl_anim_encode')
external int _ik_jxl_anim_encode(
  ffi.Pointer<ffi.Uint8> frames,
  int w,
  int h,
  int count,
  ffi.Pointer<ffi.Int32> durationsMs,
  int loopCount,
  int quality,
  int effort,
  int threads,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> out,
  ffi.Pointer<ffi.Int64> outLen,
  ffi.Pointer<ffi.Uint8> err,
  int cap,
);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Pointer<ffi.Pointer<ffi.Uint8>>,
    ffi.Pointer<ffi.Int64>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_jxl_from_jpeg')
external int _ik_jxl_from_jpeg(
  ffi.Pointer<ffi.Uint8> jpeg,
  int len,
  int effort,
  int threads,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> out,
  ffi.Pointer<ffi.Int64> outLen,
  ffi.Pointer<ffi.Uint8> err,
  int cap,
);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
    ffi.Pointer<ffi.Pointer<ffi.Uint8>>,
    ffi.Pointer<ffi.Int64>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_jxl_to_jpeg')
external int _ik_jxl_to_jpeg(
  ffi.Pointer<ffi.Uint8> data,
  int len,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> out,
  ffi.Pointer<ffi.Int64> outLen,
  ffi.Pointer<ffi.Uint8> err,
  int cap,
);
