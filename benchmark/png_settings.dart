// PNG encode settings side by side, on your own pictures.
//
//   dart run benchmark/png_settings.dart [image.png ...]
//
// Defaults to example/image.png. For each picture it prints the default
// (level and strategy chosen from the picture), zlib's default level 6 as
// libpng writes it and the explicit settings, with the size as
// a percentage of level 6 and how fast the result decodes. Throughput is
// megapixels per second of the uncompressed image. Run it on an idle machine
// and compare numbers from the same machine only.
import 'dart:io';
import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';

void main(List<String> args) {
  final png = PngKit();
  final settings = <String, Uint8List Function(Uint8List, int, int)>{
    'default': (px, w, h) => png.encode(px, w, h),
    'level 6': (px, w, h) => png.encode(px, w, h, compressionLevel: 6),
    'level 1': (px, w, h) => png.encode(px, w, h, compressionLevel: 1),
    'level 9': (px, w, h) => png.encode(px, w, h, compressionLevel: 9),
    'deflate': (px, w, h) =>
        png.encode(px, w, h, strategy: PngStrategy.deflate),
    'rle': (px, w, h) => png.encode(px, w, h, strategy: PngStrategy.rle),
    'huffman': (px, w, h) =>
        png.encode(px, w, h, strategy: PngStrategy.huffman),
  };

  for (final path in args.isEmpty ? ['example/image.png'] : args) {
    final source = File(path).readAsBytesSync();
    final header = png.getHeader(source);
    final width = header.width, height = header.height;
    final rgba = png.decode(source);
    final megapixels = width * height / 1e6;

    print('$path, ${width}x$height RGBA (${megapixels.toStringAsFixed(2)} MP)');
    print(
      '${'settings'.padRight(10)}${'encode MP/s'.padLeft(12)}'
      '${'size KB'.padLeft(10)}${'of level 6'.padLeft(12)}'
      '${'decode MP/s'.padLeft(13)}',
    );
    final level6 = settings['level 6']!(rgba, width, height).length;
    for (final MapEntry(key: name, value: encode) in settings.entries) {
      late Uint8List encoded;
      final enc = _measure(() => encoded = encode(rgba, width, height));
      final dec = _measure(() => png.decode(encoded));
      print(
        '${name.padRight(10)}'
        '${(megapixels / enc).toStringAsFixed(1).padLeft(12)}'
        '${(encoded.length / 1024).toStringAsFixed(0).padLeft(10)}'
        '${'${(encoded.length * 100 / level6).toStringAsFixed(1)} %'.padLeft(12)}'
        '${(megapixels / dec).toStringAsFixed(1).padLeft(13)}',
      );
    }
    print('');
  }
}

/// Median seconds per run after a warm-up; runs for at least ~1 s.
double _measure(void Function() body) {
  body(); // warm-up (also triggers lazy native symbol lookup)
  final times = <double>[];
  final total = Stopwatch()..start();
  while (times.length < 5 ||
      (total.elapsedMilliseconds < 1000 && times.length < 50)) {
    final sw = Stopwatch()..start();
    body();
    times.add(sw.elapsedMicroseconds / 1e6);
  }
  times.sort();
  return times[times.length ~/ 2];
}
