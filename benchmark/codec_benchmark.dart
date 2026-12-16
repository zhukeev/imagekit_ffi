// Encode/decode throughput for each codec, with package:image (pure Dart) as
// a reference.
//
//   dart run benchmark/codec_benchmark.dart [image.png|image.jpg] [section...]
//
// Sections: codecs, jpeg-scale, operations, transform, thumbnail. All of them
// by default.
//
// Defaults to example/image.png (a real photo: synthetic gradients and noise
// favour different PNG filters than real images do). Throughput is megapixels per second of the uncompressed image. Run it on an
// idle machine and compare numbers from the same machine only.
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as img;
import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:imagekit_ffi/src/ops/ops.dart';

void main(List<String> args) {
  final path = args.isNotEmpty ? args[0] : 'example/image.png';
  final source = File(path).readAsBytesSync();
  final reader = path.toLowerCase().endsWith('.png')
      ? PngKit() as ImageCodec
      : TurboJpeg();
  final header = reader.getHeader(source);
  final width = header.width, height = header.height;
  final rgba = reader.decode(source);
  final megapixels = width * height / 1e6;
  final sections = args.skip(1).toSet();
  bool wanted(String section) => sections.isEmpty || sections.contains(section);

  print(
    'Image: $path, ${width}x$height RGBA (${megapixels.toStringAsFixed(2)} MP)',
  );
  if (wanted('codecs')) _codecs(rgba, width, height);
  if (wanted('jpeg-scale')) _jpegScale(rgba, width, height);
  if (wanted('operations')) _operations(rgba, width, height);
  if (wanted('transform')) _transform(rgba, width, height);
  if (wanted('thumbnail')) _thumbnail(rgba, width, height);
}

void _codecs(Uint8List rgba, int width, int height) {
  final megapixels = width * height / 1e6;
  print('');
  print(
    '${'codec'.padRight(22)}${'encode MP/s'.padLeft(12)}'
    '${'decode MP/s'.padLeft(13)}${'size KB'.padLeft(10)}',
  );

  final codecs = <String, ImageCodec>{
    'imagekit jpeg q90': TurboJpeg(),
    'imagekit png': PngKit(),
    'imagekit webp q90': WebpKit(),
    'imagekit webp q90 m2': WebpKit(method: 2),
    'imagekit webp q90 m0': WebpKit(method: 0),
    'imagekit qoi': QoiCodec(),
    'imagekit bmp': BmpCodec(),
    'imagekit tiff deflate': TiffCodec(),
    'imagekit avif q90': AvifCodec(),
    'imagekit jxl q90': JxlCodec(),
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

/// A JPEG decoded straight to a fraction of its size, as for a thumbnail.
/// Megapixels are those of the full picture.
void _jpegScale(Uint8List rgba, int width, int height) {
  final megapixels = width * height / 1e6;
  print('\n${'jpeg decoded at'.padRight(22)}${'decode MP/s'.padLeft(12)}');
  final tj = TurboJpeg();
  final jpeg = tj.encode(rgba, width, height, quality: 90);
  for (final scale in JpegScale.values) {
    final dec = _measure(() => tj.decodeScaled(jpeg, scale: scale));
    final r = tj.decodeScaled(jpeg, scale: scale);
    print(
      '${'1/${scale.denominator} (${r.width}x${r.height})'.padRight(22)}'
      '${(megapixels / dec).toStringAsFixed(1).padLeft(12)}',
    );
  }
}

/// `transform` of each codec: decode, rotate by 90 degrees, encode again
/// (JPEG rotates its coefficients instead and decodes nothing).
void _transform(Uint8List rgba, int width, int height) {
  print('\n${'transform rot90'.padRight(38)}${'ms'.padLeft(9)}');
  final codecs = <String, ImageCodec>{
    'jpeg (lossless)': TurboJpeg(),
    'png': PngKit(),
    'webp q90': WebpKit(),
    'qoi': QoiCodec(),
    'bmp': BmpCodec(),
  };
  for (final MapEntry(key: name, value: codec) in codecs.entries) {
    final encoded = codec.encode(rgba, width, height, quality: 90);
    final seconds = _measure(
      () => codec.transform(encoded, op: TransformOp.rot90),
    );
    print(
      '${name.padRight(38)}${(seconds * 1e3).toStringAsFixed(1).padLeft(9)}',
    );
  }
}

/// Rotate, flip and resize on the decoded picture: through the `Uint8List`
/// API, on native buffers, and in package:image (pure Dart) as a reference.
void _operations(Uint8List rgba, int width, int height) {
  final megapixels = width * height / 1e6;
  final image = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: rgba.buffer,
    numChannels: 4,
  );
  print('\n${'operation'.padRight(46)}${'ms'.padLeft(9)}${'MP/s'.padLeft(9)}');
  void row(String name, void Function() body) {
    final seconds = _measure(body);
    print(
      '${name.padRight(46)}${(seconds * 1e3).toStringAsFixed(2).padLeft(9)}'
      '${(megapixels / seconds).toStringAsFixed(0).padLeft(9)}',
    );
  }

  for (final op in [TransformOp.rot90, TransformOp.hflip, TransformOp.rot180]) {
    row(
      'transformRgba ${op.name}',
      () => transformRgba(rgba, width, height, op: op),
    );
  }

  final bytes = width * height * 4;
  final src = malloc<Uint8>(bytes);
  final dst = malloc<Uint8>(bytes);
  src.asTypedList(bytes).setAll(0, rgba);
  final thumbWidth = width < 512 ? width : 512;
  final thumbHeight = (height * thumbWidth / width).round();
  try {
    row(
      'native rot90',
      () => opsTransform(
        src,
        width,
        height,
        0,
        4,
        TransformOp.rot90.value,
        dst,
        0,
      ),
    );
    row(
      'native hflip, in place',
      () => opsTransformInPlace(
        src,
        width,
        height,
        0,
        4,
        TransformOp.hflip.value,
      ),
    );
    row(
      'native rot180, in place',
      () => opsTransformInPlace(
        src,
        width,
        height,
        0,
        4,
        TransformOp.rot180.value,
      ),
    );
    void resizeRow(String name, PixelFormat format, int filter, int flags) =>
        row(
          'native resize to ${thumbWidth}x$thumbHeight, $name',
          () => opsResize(
            src,
            width,
            height,
            0,
            dst,
            thumbWidth,
            thumbHeight,
            0,
            format.value,
            filter,
            flags,
          ),
        );
    final mitchell = ResizeFilter.mitchell.value;
    // An opaque picture is resized without alpha weights; see ik_ops_resize.
    resizeRow('rgba', PixelFormat.rgba, 0, 0);
    resizeRow('rgba, one pass', PixelFormat.rgba, mitchell, 0);
    // The same bytes read as four plain channels: what RGB costs per byte.
    resizeRow('rgbx', PixelFormat.rgbx, 0, 0);
    // Some transparency, so that the colours are weighted by alpha.
    final view = src.asTypedList(bytes);
    for (var i = 3; i < bytes; i += 4) {
      view[i] = 128 + (i >> 2) % 128;
    }
    resizeRow('translucent', PixelFormat.rgba, 0, 0);
    resizeRow('translucent, one pass', PixelFormat.rgba, mitchell, 0);
  } finally {
    malloc.free(src);
    malloc.free(dst);
  }

  row('package:image copyRotate 90', () => img.copyRotate(image, angle: 90));
  row('package:image flipHorizontal', () => img.flipHorizontal(image.clone()));
  row(
    'package:image copyResize ${thumbWidth}x$thumbHeight',
    () => img.copyResize(
      image,
      width: thumbWidth,
      height: thumbHeight,
      interpolation: img.Interpolation.average,
    ),
  );
}

/// The whole way from a file to a smaller file: decode, resize to 512 pixels
/// wide, encode. With NativeImage the pixels stay in native memory; with
/// package:image everything is Dart.
void _thumbnail(Uint8List rgba, int width, int height) {
  const thumbWidth = 512;
  if (width <= thumbWidth) {
    print('\nthumbnail: the picture is not wider than $thumbWidth pixels');
    return;
  }
  final jpeg = TurboJpeg().encode(rgba, width, height, quality: 90);
  final png = PngKit().encode(rgba, width, height);
  print('\n${'file to a 512 px wide file'.padRight(46)}${'ms'.padLeft(9)}');
  void row(String name, void Function() body) {
    print(
      '${name.padRight(46)}'
      '${(_measure(body) * 1e3).toStringAsFixed(1).padLeft(9)}',
    );
  }

  Uint8List viaNative(Uint8List file, ImageFormat to, {int minWidth = 0}) {
    final image = NativeImage.decode(file, minWidth: minWidth);
    try {
      return image.resize(width: thumbWidth).encode(to);
    } finally {
      image.dispose();
    }
  }

  row('jpeg -> jpeg', () => viaNative(jpeg, ImageFormat.jpeg));
  row(
    'jpeg -> jpeg, decoded at a reduced size',
    () => viaNative(jpeg, ImageFormat.jpeg, minWidth: thumbWidth),
  );
  row('jpeg -> webp', () => viaNative(jpeg, ImageFormat.webp));
  row('png -> png', () => viaNative(png, ImageFormat.png));
  row('png -> webp', () => viaNative(png, ImageFormat.webp));
  row(
    'package:image jpeg -> jpeg',
    () => img.encodeJpg(
      img.copyResize(
        img.decodeJpg(jpeg)!,
        width: thumbWidth,
        interpolation: img.Interpolation.average,
      ),
      quality: 90,
    ),
  );
  row(
    'package:image png -> png',
    () => img.encodePng(
      img.copyResize(
        img.decodePng(png)!,
        width: thumbWidth,
        interpolation: img.Interpolation.average,
      ),
    ),
  );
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
