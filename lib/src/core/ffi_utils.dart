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
    // malloc, not calloc: every byte is overwritten right away.
    final p = cstr.malloc<ffi.Uint8>(n);
    p.asTypedList(n).setRange(0, n, data);
    return p;
  }

  /// Uninitialised native buffer for a decoder to fill. Hand it to
  /// [adoptMalloced] on success, or release it with [freeAll] on failure.
  ffi.Pointer<ffi.Uint8> allocOut(int len) => cstr.malloc<ffi.Uint8>(len);

  /// Returns [p] (from [allocOut]) as a list without copying; the memory is
  /// freed when the list is garbage collected.
  Uint8List adoptMalloced(ffi.Pointer<ffi.Uint8> p, int len) =>
      p.asTypedList(len, finalizer: cstr.malloc.nativeFree);

  /// Returns a buffer allocated by a native encoder as a list without
  /// copying; [free] (the codec's own free function) runs when the list is
  /// garbage collected.
  Uint8List adoptNative(
    ffi.Pointer<ffi.Uint8> p,
    int len,
    ffi.Pointer<ffi.NativeFinalizerFunction> free,
  ) => p.asTypedList(len, finalizer: free);

  String readCString(ffi.Pointer<ffi.Uint8> p) =>
      p.cast<cstr.Utf8>().toDartString();

  void freeAll(Iterable<ffi.Pointer<ffi.NativeType>> ptrs) {
    for (final p in ptrs) {
      if (p != ffi.nullptr) cstr.calloc.free(p);
    }
  }
}
