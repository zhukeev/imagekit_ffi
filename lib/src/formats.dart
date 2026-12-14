import 'dart:typed_data';

import 'avif/avif.dart';
import 'bmp/bmp.dart';
import 'core/imagekit_core.dart';
import 'gif/gif.dart';
import 'jpeg/turbo_jpeg.dart';
import 'jxl/jxl.dart';
import 'png/png_kit.dart';
import 'qoi/qoi.dart';
import 'tiff/tiff.dart';
import 'webp/webp.dart';

/// Image formats this package can decode and encode.
enum ImageFormat {
  jpeg,
  png,
  webp,
  gif,
  bmp,
  qoi,
  tiff,
  avif,
  jxl;

  /// Detects the format from the first bytes of [bytes] (magic numbers
  /// only, no parsing). Returns null when no supported format matches.
  static ImageFormat? detect(Uint8List bytes) {
    bool at(int offset, List<int> sig) {
      if (bytes.length < offset + sig.length) return false;
      for (var i = 0; i < sig.length; i++) {
        if (bytes[offset + i] != sig[i]) return false;
      }
      return true;
    }

    if (at(0, const [0xFF, 0xD8, 0xFF])) return jpeg;
    if (at(0, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
      return png;
    }
    if (at(0, 'RIFF'.codeUnits) && at(8, 'WEBP'.codeUnits)) return webp;
    if (at(0, 'GIF87a'.codeUnits) || at(0, 'GIF89a'.codeUnits)) return gif;
    if (at(0, 'qoif'.codeUnits)) return qoi;
    // Classic and BigTIFF, little and big endian.
    if (at(0, const [0x49, 0x49, 0x2A, 0x00]) ||
        at(0, const [0x4D, 0x4D, 0x00, 0x2A]) ||
        at(0, const [0x49, 0x49, 0x2B, 0x00]) ||
        at(0, const [0x4D, 0x4D, 0x00, 0x2B])) {
      return tiff;
    }
    // Bare codestream or ISO BMFF container.
    if (at(0, const [0xFF, 0x0A]) ||
        at(0, const [0, 0, 0, 0x0C, 0x4A, 0x58, 0x4C, 0x20, 0x0D, 0x0A])) {
      return jxl;
    }
    if (_isAvif(bytes)) return avif;
    if (at(0, 'BM'.codeUnits) && bytes.length >= 26) return bmp;
    return null;
  }

  /// `ftyp` box with an AVIF major or compatible brand.
  static bool _isAvif(Uint8List b) {
    if (b.length < 16 ||
        b[4] != 0x66 || // f
        b[5] != 0x74 || // t
        b[6] != 0x79 || // y
        b[7] != 0x70) {
      // p
      return false;
    }
    final size = (b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3];
    final end = size.clamp(16, b.length);
    bool brand(int o) =>
        o + 4 <= end &&
        b[o] == 0x61 && // a
        b[o + 1] == 0x76 && // v
        b[o + 2] == 0x69 && // i
        (b[o + 3] == 0x66 || b[o + 3] == 0x73); // f | s
    if (brand(8)) return true;
    for (var o = 16; o + 4 <= end; o += 4) {
      if (brand(o)) return true;
    }
    return false;
  }

  /// A new codec for this format.
  ImageCodec codec() => switch (this) {
    jpeg => TurboJpeg(),
    png => PngKit(),
    webp => WebpKit(),
    gif => GifCodec(),
    bmp => BmpCodec(),
    qoi => QoiCodec(),
    tiff => TiffCodec(),
    avif => AvifCodec(),
    jxl => JxlCodec(),
  };
}
