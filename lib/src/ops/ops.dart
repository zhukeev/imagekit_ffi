// Bindings of the pixel operations library (native/ops/ik_ops.h): rotate,
// flip, crop, resize and pixel format conversion on raw pixel buffers.
//
// Not part of the public API. Every function takes native pointers and
// allocates nothing for its result: the caller owns all the buffers.
// ignore_for_file: non_constant_identifier_names
import 'dart:ffi' as ffi;

typedef NativePixels = ffi.Pointer<ffi.Uint8>;

/// `IK_OPS_*` return codes.
const opsOk = 0;
const opsBadArguments = -1;
const opsOutOfMemory = -2;

/// `IK_RESIZE_*` flags.
const resizeNoAlphaWeight = 1 << 0;
const resizeSrgb = 1 << 1;

/// `IK_CONVERT_*` flags.
const convertFlatten = 1 << 0;

@ffi.Native<ffi.Int32 Function(NativePixels, ffi.Int32)>(
  symbol: 'ik_ops_version_str',
)
external int opsVersionStr(NativePixels out, int cap);

/// Writes [src] transformed by [op] (a `TransformOp` value) into [dst].
/// [dst] is [w] × [h], or [h] × [w] when the transform swaps the sides.
@ffi.Native<
  ffi.Int32 Function(
    NativePixels,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    NativePixels,
    ffi.Int32,
  )
>(symbol: 'ik_ops_transform')
external int opsTransform(
  NativePixels src,
  int w,
  int h,
  int srcStride,
  int bpp,
  int op,
  NativePixels dst,
  int dstStride,
);

/// Transforms [px] in place: only `none`, `hflip`, `vflip` and `rot180`.
@ffi.Native<
  ffi.Int32 Function(
    NativePixels,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
  )
>(symbol: 'ik_ops_transform_in_place')
external int opsTransformInPlace(
  NativePixels px,
  int w,
  int h,
  int stride,
  int bpp,
  int op,
);

/// Copies the [cw] × [ch] rectangle at ([x], [y]) into [dst].
@ffi.Native<
  ffi.Int32 Function(
    NativePixels,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    NativePixels,
    ffi.Int32,
  )
>(symbol: 'ik_ops_crop')
external int opsCrop(
  NativePixels src,
  int w,
  int h,
  int srcStride,
  int bpp,
  int x,
  int y,
  int cw,
  int ch,
  NativePixels dst,
  int dstStride,
);

/// Resizes [src] ([sw] × [sh]) into [dst] ([dw] × [dh]). [pixelFormat] is a
/// `PixelFormat` value, [filter] a `ResizeFilter` value.
@ffi.Native<
  ffi.Int32 Function(
    NativePixels,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    NativePixels,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
  )
>(symbol: 'ik_ops_resize')
external int opsResize(
  NativePixels src,
  int sw,
  int sh,
  int srcStride,
  NativePixels dst,
  int dw,
  int dh,
  int dstStride,
  int pixelFormat,
  int filter,
  int flags,
);

/// Converts [src] from the `PixelFormat` value [srcFormat] to [dstFormat]
/// into [dst]. [background] is 0xRRGGBB, used with [convertFlatten].
@ffi.Native<
  ffi.Int32 Function(
    NativePixels,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    NativePixels,
    ffi.Int32,
    ffi.Int32,
    ffi.Uint32,
    ffi.Int32,
  )
>(symbol: 'ik_ops_convert')
external int opsConvert(
  NativePixels src,
  int w,
  int h,
  int srcStride,
  int srcFormat,
  NativePixels dst,
  int dstStride,
  int dstFormat,
  int background,
  int flags,
);

/// Makes [px] gray in place, keeping its format and its alpha.
@ffi.Native<
  ffi.Int32 Function(NativePixels, ffi.Int32, ffi.Int32, ffi.Int32, ffi.Int32)
>(symbol: 'ik_ops_desaturate')
external int opsDesaturate(
  NativePixels px,
  int w,
  int h,
  int stride,
  int pixelFormat,
);

/// 1 when no pixel of [px] is transparent, 0 when at least one is.
@ffi.Native<
  ffi.Int32 Function(NativePixels, ffi.Int32, ffi.Int32, ffi.Int32, ffi.Int32)
>(symbol: 'ik_ops_is_opaque')
external int opsIsOpaque(
  NativePixels px,
  int w,
  int h,
  int stride,
  int pixelFormat,
);

/// The EXIF orientation, 1 to 8, of the JPEG, PNG or WebP file at [data];
/// 1 when there is none or the file does not parse.
@ffi.Native<ffi.Int32 Function(NativePixels, ffi.Int32)>(
  symbol: 'ik_ops_exif_orientation',
)
external int opsExifOrientation(NativePixels data, int len);
