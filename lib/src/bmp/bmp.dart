// ignore_for_file: non_constant_identifier_names
import 'dart:ffi' as ffi;
import 'dart:typed_data';

import '../core/glue_codec.dart';
import '../core/imagekit_core.dart';

/// BMP-specific exception.
class BmpException extends ImageKitException {
  const BmpException(super.code, super.message);
}

/// BMP codec. Self-contained C, no third-party library.
///
/// Decodes 1/2/4/8-bit palette, 16/24/32-bit, RLE4/RLE8 and bit-field BMPs
/// with core, V3, V4 or V5 headers. Encodes 24-bit, 32-bit with alpha (when
/// [PixelFormat] has alpha) or 8-bit grayscale (for [PixelFormat.gray]).
/// `quality`, `subsampling` and `flags` are ignored.
final class BmpCodec extends GlueCodec {
  @override
  ImageKitException error(int code, String message) =>
      BmpException(code, message);

  @override
  int nativeVersion(NativeBytes out, int cap) => _ik_bmp_version_str(out, cap);

  @override
  int nativeInfo(
    NativeBytes data,
    int len,
    ffi.Pointer<ffi.Int32> w,
    ffi.Pointer<ffi.Int32> h,
    NativeBytes err,
    int cap,
  ) => _ik_bmp_get_info(data, len, w, h, err, cap);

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
  ) => _ik_bmp_decode(data, len, out, stride, w, h, pixelFormat, err, cap);

  @override
  ffi.Pointer<ffi.NativeFinalizerFunction> get nativeFree => _bmpFree;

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
    (px, stride, out, outLen, err) => _ik_bmp_encode(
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
  symbol: 'ik_bmp_version_str',
)
external int _ik_bmp_version_str(ffi.Pointer<ffi.Uint8> out, int cap);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
    ffi.Pointer<ffi.Int32>,
    ffi.Pointer<ffi.Int32>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_bmp_get_info')
external int _ik_bmp_get_info(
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
>(symbol: 'ik_bmp_decode')
external int _ik_bmp_decode(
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
>(symbol: 'ik_bmp_encode')
external int _ik_bmp_encode(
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

@ffi.Native<ffi.Void Function(ffi.Pointer<ffi.Void>)>(symbol: 'ik_bmp_free')
external void _ik_bmp_free(ffi.Pointer<ffi.Void> p);

final ffi.Pointer<ffi.NativeFinalizerFunction> _bmpFree =
    ffi.Native.addressOf<
          ffi.NativeFunction<ffi.Void Function(ffi.Pointer<ffi.Void>)>
        >(_ik_bmp_free)
        .cast();
