import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as cstr;
import 'package:meta/meta.dart';

import 'ffi_utils.dart';
import 'imagekit_core.dart';
import 'native_codec.dart';
import 'rgba_transform.dart';

typedef NativeBytes = ffi.Pointer<ffi.Uint8>;
typedef NativeOut = ffi.Pointer<ffi.Pointer<ffi.Uint8>>;
typedef NativeLen = ffi.Pointer<ffi.Int64>;

/// Shared plumbing for codecs whose C glue follows the `ik_<codec>_*`
/// convention:
///
/// ```c
/// int ik_x_version_str(uint8_t *out, int cap);
/// int ik_x_get_info(const uint8_t *d, int len, int *w, int *h, char *err, int cap);
/// int ik_x_decode(const uint8_t *d, int len, uint8_t *out, int stride,
///                 int w, int h, int pixel_format, char *err, int cap);
/// int ik_x_encode(const uint8_t *px, int w, int h, int stride, int pixel_format,
///                 /* codec options */, uint8_t **out, int64_t *out_len,
///                 char *err, int cap);
/// void ik_x_free(void *p);
/// ```
///
/// Subclasses bind those functions and implement [encodeNative] with
/// [runEncoder]; this class does the memory handling. Results are returned
/// without copying (see [FfiHelpers.adoptNative]).
abstract base class GlueCodec extends ImageCodec
    with FfiHelpers
    implements NativeCodec {
  int nativeVersion(NativeBytes out, int cap);

  int nativeInfo(
    NativeBytes data,
    int len,
    ffi.Pointer<ffi.Int32> w,
    ffi.Pointer<ffi.Int32> h,
    NativeBytes err,
    int cap,
  );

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
  );

  /// The codec's `ik_x_free` as a finalizer.
  ffi.Pointer<ffi.NativeFinalizerFunction> get nativeFree;

  /// Codec-specific exception.
  ImageKitException error(int code, String message);

  /// Reported in [Header.subsampling]; most formats here are full chroma.
  Subsampling get headerSubsampling => Subsampling.s444;

  @override
  String versionString() {
    final buf = allocBuf();
    try {
      return nativeVersion(buf, errCap) == 0 ? readCString(buf) : 'unknown';
    } finally {
      freeAll([buf]);
    }
  }

  @override
  Header getHeader(Uint8List data) {
    final p = copyToNative(data);
    try {
      return headerOf(p, data.length);
    } finally {
      freeAll([p]);
    }
  }

  /// Header of an image already in native memory.
  Header headerOf(NativeBytes data, int len) {
    final w = cstr.calloc<ffi.Int32>(), h = cstr.calloc<ffi.Int32>();
    final err = allocBuf();
    try {
      final rc = nativeInfo(data, len, w, h, err, errCap);
      if (rc != 0) throw error(rc, readCString(err));
      return Header(
        width: w.value,
        height: h.value,
        subsampling: headerSubsampling,
        colorspace: 0,
      );
    } finally {
      freeAll([w, h, err]);
    }
  }

  @override
  Uint8List decode(
    Uint8List data, {
    PixelFormat pixelFormat = PixelFormat.rgba,
    int flags = Flags.none,
  }) {
    final inp = copyToNative(data);
    try {
      final picture = decodeNative(
        inp,
        data.length,
        pixelFormat: pixelFormat,
        flags: flags,
      );
      return adoptMalloced(
        picture.pixels,
        picture.width * picture.height * pixelFormat.bytesPerPixel,
      );
    } finally {
      freeAll([inp]);
    }
  }

  @override
  @internal
  NativePicture decodeNative(
    NativeBytes data,
    int length, {
    required PixelFormat pixelFormat,
    int? flags,
    int minWidth = 0,
    int minHeight = 0,
  }) {
    final hdr = headerOf(data, length);
    final out = allocOut(hdr.width * hdr.height * pixelFormat.bytesPerPixel);
    final err = allocBuf();
    try {
      final rc = nativeDecode(
        data,
        length,
        out,
        0, // tight pitch
        hdr.width,
        hdr.height,
        pixelFormat.value,
        err,
        errCap,
      );
      if (rc != 0) throw error(rc, readCString(err));
      return (pixels: out, width: hdr.width, height: hdr.height);
    } catch (_) {
      freeAll([out]);
      rethrow;
    } finally {
      freeAll([err]);
    }
  }

  /// Encodes with the options every codec has. A codec with a different
  /// default or with options of its own overrides this.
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

  /// Validates the pixel buffer, copies it to native memory and runs [call]
  /// on the copy and its row pitch. Returns what [call] returns.
  Uint8List encodeCopy(
    Uint8List pixels,
    int width,
    int height,
    PixelFormat pixelFormat,
    int? pitchBytes,
    Uint8List Function(NativeBytes px, int pitch) call,
  ) {
    final pitch = checkEncodeArgs(
      pixels,
      width,
      height,
      pixelFormat,
      pitchBytes,
    );
    final inPtr = copyToNative(pixels, len: pitch * height);
    try {
      return call(inPtr, pitch);
    } finally {
      freeAll([inPtr]);
    }
  }

  /// Runs [call], which must invoke the codec's encode function with the
  /// given output slots, and returns the encoded bytes.
  Uint8List runEncoder(
    int Function(NativeOut out, NativeLen outLen, NativeBytes err) call,
  ) {
    final outPtr = cstr.calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = cstr.calloc<ffi.Int64>();
    final err = allocBuf();
    try {
      final rc = call(outPtr, outLen, err);
      if (rc != 0) throw error(rc, readCString(err));
      final buf = outPtr.value;
      if (buf == ffi.nullptr) {
        throw error(-999, 'Native encoder returned null buffer');
      }
      return adoptNative(buf, outLen.value, nativeFree);
    } finally {
      freeAll([outPtr, outLen, err]);
    }
  }

  /// Decodes to RGBA, applies the transform and re-encodes with the codec's
  /// default options. The pixels stay in native memory throughout.
  @override
  Uint8List transform(
    Uint8List data, {
    TransformOp op = TransformOp.none,
    int options = XformOptions.none,
    int cropX = 0,
    int cropY = 0,
    int cropW = 0,
    int cropH = 0,
    int flags = Flags.none,
  }) {
    final inp = copyToNative(data);
    final NativePicture decoded;
    try {
      decoded = decodeNative(inp, data.length, pixelFormat: PixelFormat.rgba);
    } finally {
      freeAll([inp]);
    }
    final turned = transformNativeRgba(
      decoded,
      op: op,
      options: options,
      cropX: cropX,
      cropY: cropY,
      cropW: cropW,
      cropH: cropH,
    );
    try {
      return encodeNative(
        turned.pixels,
        turned.width,
        turned.height,
        pixelFormat: PixelFormat.rgba,
        pitchBytes: turned.width * 4,
      );
    } finally {
      freeOutput(turned.pixels, turned.width * turned.height * 4);
    }
  }
}
