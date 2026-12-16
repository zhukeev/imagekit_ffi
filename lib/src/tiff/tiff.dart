// ignore_for_file: non_constant_identifier_names
import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as cstr;
import 'package:meta/meta.dart';

import '../core/glue_codec.dart';
import '../core/imagekit_core.dart';

/// TIFF-specific exception.
class TiffException extends ImageKitException {
  const TiffException(super.code, super.message);
}

/// TIFF compression schemes supported by [TiffCodec.encode].
enum TiffCompression {
  none(0),
  lzw(1),
  deflate(2),
  packBits(3);

  const TiffCompression(this.value);
  final int value;
}

/// TIFF codec on top of libtiff (built with zlib, LZW and PackBits).
///
/// Decoding reads the first page. 8-bit gray/RGB with optional alpha is
/// read exactly; other layouts (palette, 1/4/16-bit, CMYK, YCbCr, tiled,
/// rotated) go through libtiff's RGBA reader. Alpha is returned straight
/// (not premultiplied). JPEG-compressed TIFFs are not supported.
///
/// Encoding writes 8-bit gray ([PixelFormat.gray]), RGBA (formats with
/// alpha; unassociated alpha) or RGB, Deflate-compressed with the
/// horizontal predictor by default. `quality`, `subsampling` and `flags`
/// are ignored.
final class TiffCodec extends GlueCodec {
  @override
  ImageKitException error(int code, String message) =>
      TiffException(code, message);

  @override
  int nativeVersion(NativeBytes out, int cap) => _ik_tiff_version_str(out, cap);

  @override
  int nativeInfo(
    NativeBytes data,
    int len,
    ffi.Pointer<ffi.Int32> w,
    ffi.Pointer<ffi.Int32> h,
    NativeBytes err,
    int cap,
  ) => _ik_tiff_get_info(data, len, w, h, err, cap);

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
  ) => _ik_tiff_decode(data, len, out, stride, w, h, pixelFormat, err, cap);

  @override
  ffi.Pointer<ffi.NativeFinalizerFunction> get nativeFree => _tiffFree;

  /// Number of pages (image file directories) in [data].
  int pageCount(Uint8List data) {
    final p = copyToNative(data);
    final n = cstr.calloc<ffi.Int32>();
    final err = allocBuf();
    try {
      final rc = _ik_tiff_page_count(p, data.length, n, err, errCap);
      if (rc != 0) throw error(rc, readCString(err));
      return n.value;
    } finally {
      freeAll([p, n, err]);
    }
  }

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
    TiffCompression compression = TiffCompression.deflate,
    int deflateLevel = 6,
  }) => encodeCopy(
    pixels,
    width,
    height,
    pixelFormat,
    pitchBytes,
    (px, pitch) => _encode(
      px,
      width,
      height,
      pixelFormat,
      pitch,
      compression,
      deflateLevel,
    ),
  );

  /// Encodes with the defaults of [encode]: deflate at level 6.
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
  }) => _encode(
    pixels,
    width,
    height,
    pixelFormat,
    pitchBytes,
    TiffCompression.deflate,
    6,
  );

  Uint8List _encode(
    NativeBytes pixels,
    int width,
    int height,
    PixelFormat pixelFormat,
    int pitch,
    TiffCompression compression,
    int deflateLevel,
  ) => runEncoder(
    (out, outLen, err) => _ik_tiff_encode(
      pixels,
      width,
      height,
      pitch,
      pixelFormat.value,
      compression.value,
      deflateLevel,
      out,
      outLen,
      err,
      errCap,
    ),
  );
}

@ffi.Native<ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.Int32)>(
  symbol: 'ik_tiff_version_str',
)
external int _ik_tiff_version_str(ffi.Pointer<ffi.Uint8> out, int cap);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
    ffi.Pointer<ffi.Int32>,
    ffi.Pointer<ffi.Int32>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_tiff_get_info')
external int _ik_tiff_get_info(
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
>(symbol: 'ik_tiff_decode')
external int _ik_tiff_decode(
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
    ffi.Pointer<ffi.Pointer<ffi.Uint8>>,
    ffi.Pointer<ffi.Int64>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_tiff_encode')
external int _ik_tiff_encode(
  ffi.Pointer<ffi.Uint8> pixels,
  int w,
  int h,
  int stride,
  int pixelFormat,
  int compression,
  int deflateLevel,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> out,
  ffi.Pointer<ffi.Int64> outLen,
  ffi.Pointer<ffi.Uint8> err,
  int cap,
);

@ffi.Native<ffi.Void Function(ffi.Pointer<ffi.Void>)>(symbol: 'ik_tiff_free')
external void _ik_tiff_free(ffi.Pointer<ffi.Void> p);

final ffi.Pointer<ffi.NativeFinalizerFunction> _tiffFree =
    ffi.Native.addressOf<
          ffi.NativeFunction<ffi.Void Function(ffi.Pointer<ffi.Void>)>
        >(_ik_tiff_free)
        .cast();

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
    ffi.Pointer<ffi.Int32>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>(symbol: 'ik_tiff_page_count')
external int _ik_tiff_page_count(
  ffi.Pointer<ffi.Uint8> data,
  int len,
  ffi.Pointer<ffi.Int32> count,
  ffi.Pointer<ffi.Uint8> err,
  int cap,
);
