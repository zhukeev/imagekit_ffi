// Encode/decode throughput for each codec, with package:image (pure Dart) as
// a reference.
//
//   dart run benchmark/codec_benchmark.dart [width] [height]
//
// Throughput is megapixels per second of the uncompressed image. Run it on an
// idle machine and compare numbers from the same machine only.
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:imagekit_ffi/imagekit_ffi.dart';

void main(List<String> args) {
  final width = args.isNotEmpty ? int.parse(args[0]) : 1920;
  final height = args.length > 1 ? int.parse(args[1]) : 1080;
  final rgba = _photoLikeRgba(width, height);
  final megapixels = width * height / 1e6;

  print('Image: ${width}x$height RGBA (${megapixels.toStringAsFixed(2)} MP)\n');
  print(
    '${'codec'.padRight(22)}${'encode MP/s'.padLeft(12)}'
    '${'decode MP/s'.padLeft(13)}${'size KB'.padLeft(10)}',
  );

  final codecs = <String, ImageCodec>{
    'imagekit jpeg q90': TurboJpeg(),
    'imagekit png': PngKit(),
    'imagekit webp q90': WebpKit(),
  };
  for (final MapEntry(key: name, value: codec) in codecs.entries) {
    late Uint8List encoded;
    final enc = _measure(() {
      encoded = codec.encode(rgba, width, height, quality: 90);
    });
    final dec = _measure(() => codec.decode(encoded));
    _row(name, megapixels, enc, dec, encoded.length);
  }

  final image = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: rgba.buffer,
    numChannels: 4,
  );
  final reference =
      <String, (Uint8List Function(), img.Image? Function(Uint8List))>{
        'package:image jpeg q90': (
          () => img.encodeJpg(image, quality: 90),
          img.decodeJpg,
        ),
        'package:image png': (() => img.encodePng(image), img.decodePng),
      };
  for (final MapEntry(key: name, value: (encode, decode))
      in reference.entries) {
    late Uint8List encoded;
    final enc = _measure(() => encoded = encode());
    final dec = _measure(() => decode(encoded));
    _row(name, megapixels, enc, dec, encoded.length);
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

void _row(String name, double mp, double enc, double dec, int bytes) {
  print(
    '${name.padRight(22)}${(mp / enc).toStringAsFixed(1).padLeft(12)}'
    '${(mp / dec).toStringAsFixed(1).padLeft(13)}'
    '${(bytes / 1024).toStringAsFixed(0).padLeft(10)}',
  );
}

/// Smooth gradients plus deterministic noise, so codecs see something closer
/// to a photo than a flat gradient (which compresses unrealistically well).
Uint8List _photoLikeRgba(int w, int h) {
  final px = Uint8List(w * h * 4);
  var seed = 0x2545F491;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      seed ^= seed << 13;
      seed ^= seed >> 17;
      seed ^= seed << 5;
      seed &= 0xFFFFFFFF;
      final noise = (seed & 0x1F) - 16;
      final i = (y * w + x) * 4;
      px[i] = (x * 255 ~/ w + noise).clamp(0, 255);
      px[i + 1] = (y * 255 ~/ h + noise).clamp(0, 255);
      px[i + 2] = ((x + y) * 255 ~/ (w + h) - noise).clamp(0, 255);
      px[i + 3] = 255;
    }
  }
  return px;
}
