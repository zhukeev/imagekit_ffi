import 'dart:ffi' as ffi;
import 'dart:typed_data';
import 'package:ffi/ffi.dart' as cstr;
import 'package:imagekit_ffi/src/core/imagekit_core.dart' show ImageCodec;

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
    final p = cstr.calloc<ffi.Uint8>(n);
    p.asTypedList(n).setRange(0, n, data);
    return p;
  }

  String readCString(ffi.Pointer<ffi.Uint8> p) =>
      p.cast<cstr.Utf8>().toDartString();

  void freeAll(Iterable<ffi.Pointer<ffi.NativeType>> ptrs) {
    for (final p in ptrs) {
      if (p != ffi.nullptr) cstr.calloc.free(p);
    }
  }
}
