// ignore_for_file: non_constant_identifier_names

part of 'bmp.dart';

/* ========================== Native FFI (C glue) ========================== */

// version
@ffi.Native<ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.Int32)>(
  symbol: 'bmpx_version_str',
)
external int _bmpx_version_str(ffi.Pointer<ffi.Uint8> out, int outLen);

// header
@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<ffi.Uint8>, // data
    ffi.Int32, // dataLen
    ffi.Pointer<ffi.Int32>, // outW
    ffi.Pointer<ffi.Int32>, // outH
    ffi.Pointer<ffi.Int32>, // outColorspace
    ffi.Pointer<ffi.Uint8>, // err
    ffi.Int32, // errLen
  )
>(symbol: 'bmpx_get_header')
external int _bmpx_get_header(
  ffi.Pointer<ffi.Uint8> data,
  int dataLen,
  ffi.Pointer<ffi.Int32> outW,
  ffi.Pointer<ffi.Int32> outH,
  ffi.Pointer<ffi.Int32> outColorspace,
  ffi.Pointer<ffi.Uint8> err,
  int errLen,
);

// BMP -> pixels
@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<ffi.Uint8>, // data
    ffi.Int32, // dataLen
    ffi.Pointer<ffi.Uint8>, // outPixels
    ffi.Int32, // outStride
    ffi.Int32, // outW
    ffi.Int32, // outH
    ffi.Int32, // pixelFormat
    ffi.Int32, // flags
    ffi.Pointer<ffi.Uint8>, // err
    ffi.Int32, // errLen
  )
>(symbol: 'bmpx_decode_to_pixels')
external int _bmpx_decode_to_pixels(
  ffi.Pointer<ffi.Uint8> data,
  int dataLen,
  ffi.Pointer<ffi.Uint8> outPixels,
  int outStride,
  int outW,
  int outH,
  int pixelFormat,
  int flags,
  ffi.Pointer<ffi.Uint8> err,
  int errLen,
);

// pixels -> BMP
@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<ffi.Uint8>, // pixels
    ffi.Int32, // width
    ffi.Int32, // height
    ffi.Int32, // inStride
    ffi.Int32, // pixelFormat
    ffi.Int32, // flags
    ffi.Pointer<ffi.Pointer<ffi.Uint8>>, // outBmp**
    ffi.Pointer<ffi.Int64>, // outSize
    ffi.Pointer<ffi.Uint8>, // err
    ffi.Int32, // errLen
  )
>(symbol: 'bmpx_encode_from_pixels')
external int _bmpx_encode_from_pixels(
  ffi.Pointer<ffi.Uint8> pixels,
  int width,
  int height,
  int inStride,
  int pixelFormat,
  int flags,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> outBmp,
  ffi.Pointer<ffi.Int64> outSize,
  ffi.Pointer<ffi.Uint8> err,
  int errLen,
);

// free
@ffi.Native<ffi.Void Function(ffi.Pointer<ffi.Uint8>)>(
  symbol: 'bmpx_free',
  isLeaf: true,
)
external void _bmpx_free(ffi.Pointer<ffi.Uint8> p);