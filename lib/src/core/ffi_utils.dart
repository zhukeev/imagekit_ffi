import 'dart:ffi' as ffi;
import 'dart:typed_data';
import 'package:ffi/ffi.dart' as cstr;
import 'package:imagekit_ffi/src/core/imagekit_core.dart' show ImageCodec;

/// Test hook: when set, [FfiHelpers.allocOut] fills each new output buffer
/// with this byte instead of leaving it uninitialised, and puts guard bytes
/// after it.
///
/// A decoder must write every byte of its output and nothing beyond it. Both
/// mistakes are normally silent:
///
/// * A byte it skips reaches the caller as stale heap memory, and usually
///   nobody notices, because fresh memory tends to be zero. Decoding the same
///   input under two different fill values exposes it: the results must be
///   identical.
/// * A write past the end corrupts the heap. Under this hook it lands on the
///   guard bytes, and [FfiHelpers.adoptMalloced] counts it in
///   [debugOutputOverruns].
///
/// The shared conformance tests check both for every codec. Set it only
/// around whole decode calls, and leave it `null` outside tests.
int? debugOutputFill;

/// How many output buffers were found written past their end while
/// [debugOutputFill] was set.
int debugOutputOverruns = 0;

/// Guard bytes that follow an output buffer while [debugOutputFill] is set.
/// They hold the complement of the fill, so that under two complementary
/// fills no stray value can pass for the guard both times.
const _guardLen = 64;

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
  ///
  /// The decoder must overwrite all [len] bytes and none after them: whatever
  /// it skips reaches the caller as stale heap memory (see [debugOutputFill]).
  ffi.Pointer<ffi.Uint8> allocOut(int len) {
    final fill = debugOutputFill;
    if (fill == null) return cstr.malloc<ffi.Uint8>(len);
    final p = cstr.malloc<ffi.Uint8>(len + _guardLen);
    p.asTypedList(len + _guardLen)
      ..fillRange(0, len, fill & 0xFF)
      ..fillRange(len, len + _guardLen, ~fill & 0xFF);
    return p;
  }

  /// Returns [p] (from [allocOut] with the same [len]) as a list without
  /// copying; the memory is freed when the list is garbage collected.
  Uint8List adoptMalloced(ffi.Pointer<ffi.Uint8> p, int len) {
    final fill = debugOutputFill;
    if (fill != null) {
      final guard = (p + len).asTypedList(_guardLen);
      if (guard.any((b) => b != ~fill & 0xFF)) debugOutputOverruns++;
    }
    return p.asTypedList(len, finalizer: cstr.malloc.nativeFree);
  }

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
