import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as cstr;

import 'core/ffi_utils.dart';
import 'core/imagekit_core.dart';
import 'core/native_codec.dart';
import 'formats.dart';
import 'ops/ops.dart';

/// What [NativeImage.resize] does when the width and the height it is given
/// do not have the proportions of the picture.
enum ResizeFit {
  /// The picture gets exactly that width and height and is stretched or
  /// squeezed to fit.
  fill,

  /// The picture keeps its proportions and becomes as large as fits inside
  /// that width and height: one side matches, the other is shorter.
  contain,

  /// The picture keeps its proportions and covers that width and height
  /// completely; what sticks out is cut off, equally on both sides. The
  /// result is exactly that width and height.
  cover,
}

/// How [NativeImage.resize] computes the new pixels.
enum ResizeFilter {
  /// The usual choice. [mitchell] when shrinking, [bicubic] when enlarging.
  ///
  /// A side that shrinks to a quarter or less is first averaged down by a
  /// whole factor, to no less than twice the target, and filtered from
  /// there. That takes about half the time of one pass and gives nearly the
  /// same picture. To get exactly one pass, name the filter.
  auto(0),

  /// The nearest source pixel, no blending. Blocky, and the fastest. For
  /// pixel art, and for masks whose values must not be mixed.
  nearest(1),

  /// The average of the source pixels each new pixel covers. Fast and clean
  /// for shrinking; blocky for enlarging.
  box(2),

  /// Linear blend. Soft.
  bilinear(3),

  /// Catmull-Rom cubic. Sharp; can overshoot a little at hard edges.
  bicubic(4),

  /// Mitchell-Netravali cubic. A little softer than [bicubic], with less
  /// overshoot.
  mitchell(5);

  const ResizeFilter(this.value);

  /// The operations library's `IK_FILTER_*` value.
  final int value;
}

/// A picture whose pixels live in native memory, for doing several things to
/// it in a row: decode, rotate, crop, encode.
///
/// Every step works on the native buffer directly. Nothing is copied into a
/// Dart list on the way, which is what a chain of [ImageCodec.decode],
/// [transformRgba] and [ImageCodec.encode] does at every step.
///
/// ```dart
/// final image = NativeImage.decode(bytes);
/// try {
///   image.rotate90().resize(width: 512);
///   final webp = image.encode(ImageFormat.webp, quality: 80);
/// } finally {
///   image.dispose();
/// }
/// ```
///
/// The operations change this picture and return it, so they can be chained.
/// To keep the original, work on a [clone].
///
/// The pixels are tightly packed, 8 bits per channel, in one of three
/// layouts, see [format]. Call [dispose] when done: the memory is outside
/// the Dart heap and a 12-megapixel picture takes 48 MB of it. A picture
/// that was not disposed is freed when it is garbage collected.
///
/// A picture belongs to the isolate that made it and cannot be sent to
/// another one. To work in the background, run the whole chain inside
/// `Isolate.run` and return the encoded bytes.
final class NativeImage implements ffi.Finalizable {
  static final _finalizer = ffi.NativeFinalizer(cstr.malloc.nativeFree);

  ffi.Pointer<ffi.Uint8> _pixels;
  int _width;
  int _height;
  PixelFormat _format;

  int _orientation;

  /// What `debugOutputFill` was when [_pixels] was allocated: whether guard
  /// bytes follow the buffer, and what they hold.
  int? _guardFill;

  /// Takes over [pixels], a buffer from `allocOutput` made in this call.
  NativeImage._(
    this._pixels,
    this._width,
    this._height,
    this._format, [
    this._orientation = 1,
  ]) : _guardFill = debugOutputFill {
    _finalizer.attach(
      this,
      _pixels.cast(),
      detach: this,
      externalSize: _byteLength,
    );
  }

  /// Decodes [bytes] in any format of this package.
  ///
  /// The format is found from the first bytes of the file unless [format]
  /// names it. A JPEG gives an [PixelFormat.rgb] picture; every other format
  /// gives [PixelFormat.rgba].
  ///
  /// A camera stores a photo as the sensor saw it and adds an EXIF tag that
  /// says how to turn it. With [autoOrient], the default, a JPEG, PNG or WebP
  /// that carries the tag is turned upright after decoding: [width] and
  /// [height] are those of the picture as it is meant to be seen. With
  /// `autoOrient: false` the pixels stay as stored and [orientation] holds
  /// the tag. Encoding writes no tag, so a picture that is not turned here
  /// comes out lying on its side.
  ///
  /// The other formats are as their decoders leave them. A JPEG XL is always
  /// turned by its decoder. A TIFF is mirrored or turned upside down as its
  /// tag says, but not turned by a quarter. The `irot` and `imir` properties
  /// of an AVIF are not applied.
  ///
  /// [minWidth] and [minHeight] say how small a picture is enough, for when
  /// it is going to be shrunk anyway. A JPEG is then decoded at 1/2, 1/4 or
  /// 1/8 of its size, the smallest of them that is still at least that wide
  /// and that high: the full-size picture is never built, which saves most
  /// of the memory and part of the decoding time. The picture may come out
  /// larger than asked, so follow with [resize]. The other formats decode at
  /// full size. With [autoOrient] the two are the size of the upright
  /// picture.
  ///
  /// ```dart
  /// // A 4000×3000 photo is decoded at 1000×750.
  /// final thumb = NativeImage.decode(jpeg, minWidth: 512)..resize(width: 512);
  /// ```
  ///
  /// Throws [ImageKitException] when the format is not recognised or the
  /// file cannot be decoded, and [ArgumentError] for a negative [minWidth]
  /// or [minHeight].
  factory NativeImage.decode(
    Uint8List bytes, {
    ImageFormat? format,
    bool autoOrient = true,
    int minWidth = 0,
    int minHeight = 0,
  }) {
    if (minWidth < 0) {
      throw ArgumentError.value(minWidth, 'minWidth', 'Must not be negative');
    }
    if (minHeight < 0) {
      throw ArgumentError.value(minHeight, 'minHeight', 'Must not be negative');
    }
    final found = format ?? ImageFormat.detect(bytes);
    if (found == null) {
      throw const ImageKitException(-1, 'Not an image in a supported format');
    }
    final codec = found.codec() as NativeCodec;
    final pixelFormat = found == ImageFormat.jpeg
        ? PixelFormat.rgb
        : PixelFormat.rgba;
    final data = cstr.malloc<ffi.Uint8>(bytes.length);
    try {
      data.asTypedList(bytes.length).setRange(0, bytes.length, bytes);
      final orientation = opsExifOrientation(data, bytes.length);
      // From 5 up the stored picture lies on its side: its width is the
      // height of the upright one.
      final onItsSide = autoOrient && orientation >= 5;
      final picture = codec.decodeNative(
        data,
        bytes.length,
        pixelFormat: pixelFormat,
        minWidth: onItsSide ? minHeight : minWidth,
        minHeight: onItsSide ? minWidth : minHeight,
      );
      final image = NativeImage._(
        picture.pixels,
        picture.width,
        picture.height,
        pixelFormat,
        orientation,
      );
      if (autoOrient) {
        try {
          image.autoOrient();
        } catch (_) {
          image.dispose();
          rethrow;
        }
      }
      return image;
    } finally {
      cstr.malloc.free(data);
    }
  }

  /// A picture from raw [pixels]: [height] rows of [width] pixels in
  /// [format], [pitchBytes] apart (a tightly packed row when left out). The
  /// pixels are copied.
  ///
  /// The picture is [PixelFormat.rgba] when [format] has alpha,
  /// [PixelFormat.gray] when it is gray, and [PixelFormat.rgb] otherwise:
  /// the channels are reordered and a padding byte is dropped.
  ///
  /// Throws [ArgumentError] if the size is not positive or more than 2^28
  /// pixels, if [pitchBytes] is shorter than a row, if [pixels] has fewer
  /// than `pitchBytes * height` bytes, or for [PixelFormat.cmyk].
  factory NativeImage.fromPixels(
    Uint8List pixels,
    int width,
    int height, {
    PixelFormat format = PixelFormat.rgba,
    int? pitchBytes,
  }) {
    final kept = _keptFormat(format);
    final pitch = checkPixelArgs(
      pixels.length,
      width,
      height,
      format,
      pitchBytes,
    );
    final rowBytes = width * kept.bytesPerPixel;
    final out = allocOutput(rowBytes * height);

    if (kept == format) {
      // Same layout: the rows are copied as they are.
      final view = out.asTypedList(rowBytes * height);
      if (pitch == rowBytes) {
        view.setRange(0, rowBytes * height, pixels);
      } else {
        for (var y = 0; y < height; y++) {
          view.setRange(y * rowBytes, (y + 1) * rowBytes, pixels, y * pitch);
        }
      }
      return NativeImage._(out, width, height, kept);
    }

    final src = cstr.malloc<ffi.Uint8>(pitch * height);
    try {
      src.asTypedList(pitch * height).setRange(0, pitch * height, pixels);
      final rc = opsConvert(
        src,
        width,
        height,
        pitch,
        format.value,
        out,
        0,
        kept.value,
        0,
        0,
      );
      if (rc != opsOk) {
        cstr.malloc.free(out);
        throw StateError('Native convert failed with code $rc');
      }
      return NativeImage._(out, width, height, kept);
    } finally {
      cstr.malloc.free(src);
    }
  }

  /// The layout a picture given in [format] is kept in.
  static PixelFormat _keptFormat(PixelFormat format) => switch (format) {
    PixelFormat.gray => PixelFormat.gray,
    PixelFormat.rgba ||
    PixelFormat.bgra ||
    PixelFormat.abgr ||
    PixelFormat.argb => PixelFormat.rgba,
    PixelFormat.rgb ||
    PixelFormat.bgr ||
    PixelFormat.rgbx ||
    PixelFormat.bgrx ||
    PixelFormat.xbgr ||
    PixelFormat.xrgb => PixelFormat.rgb,
    PixelFormat.cmyk => throw ArgumentError.value(
      format,
      'format',
      'CMYK pixels are not supported',
    ),
  };

  /// Width in pixels.
  int get width {
    _checkAlive();
    return _width;
  }

  /// Height in pixels.
  int get height {
    _checkAlive();
    return _height;
  }

  /// How the pixels are laid out: [PixelFormat.rgb], [PixelFormat.rgba] or
  /// [PixelFormat.gray].
  PixelFormat get format {
    _checkAlive();
    return _format;
  }

  /// How the pixels have to be turned to stand upright, as the EXIF
  /// orientation tag counts it:
  ///
  /// | value | the pixels are                  | [autoOrient] does        |
  /// |-------|---------------------------------|--------------------------|
  /// | 1     | upright                         | nothing                  |
  /// | 2     | mirrored left to right          | [flipHorizontal]         |
  /// | 3     | upside down                     | [rotate180]              |
  /// | 4     | mirrored top to bottom          | [flipVertical]           |
  /// | 5     | transposed                      | [TransformOp.transpose]  |
  /// | 6     | turned a quarter counterclockwise | [rotate90]             |
  /// | 7     | transversed                     | [TransformOp.transverse] |
  /// | 8     | turned a quarter clockwise      | [rotate270]              |
  ///
  /// It is 1 unless the picture was decoded with `autoOrient: false` from a
  /// file that says otherwise. Only [autoOrient] changes it; [transform] and
  /// the other operations leave it alone.
  int get orientation {
    _checkAlive();
    return _orientation;
  }

  /// Whether [dispose] was called. A disposed picture can only be asked
  /// this; everything else throws [StateError].
  bool get isDisposed => _pixels == ffi.nullptr;

  int get _bpp => _format.bytesPerPixel;
  int get _byteLength => _width * _height * _bpp;

  void _checkAlive() {
    if (_pixels == ffi.nullptr) {
      throw StateError('This NativeImage was disposed');
    }
  }

  /// Frees the current buffer and takes over [pixels], a buffer from
  /// `allocOutput` made in this call.
  void _replace(
    ffi.Pointer<ffi.Uint8> pixels,
    int width,
    int height,
    PixelFormat format,
  ) {
    _release();
    _pixels = pixels;
    _width = width;
    _height = height;
    _format = format;
    _guardFill = debugOutputFill;
    _finalizer.attach(
      this,
      pixels.cast(),
      detach: this,
      externalSize: _byteLength,
    );
  }

  void _release() {
    _finalizer.detach(this);
    checkOutputGuardOf(_pixels, _byteLength, _guardFill);
    cstr.malloc.free(_pixels);
    _pixels = ffi.nullptr;
  }

  /// The arguments were validated before the call, so a failure here is a
  /// bug or the allocator, not bad input.
  static void _check(int rc, String what, [ffi.Pointer<ffi.Uint8>? toFree]) {
    if (rc == opsOk) return;
    if (toFree != null) cstr.malloc.free(toFree);
    throw StateError('Native $what failed with code $rc');
  }

  /// Rotates, flips, transposes or transverses the picture.
  ///
  /// [TransformOp.hflip], [TransformOp.vflip] and [TransformOp.rot180] work
  /// in place; the others, which swap width and height, move the pixels to a
  /// new buffer of the same size.
  NativeImage transform(TransformOp op) {
    _checkAlive();
    switch (op) {
      case TransformOp.none:
        break;
      case TransformOp.hflip || TransformOp.vflip || TransformOp.rot180:
        _check(
          opsTransformInPlace(_pixels, _width, _height, 0, _bpp, op.value),
          'transform',
        );
      case TransformOp.transpose ||
          TransformOp.transverse ||
          TransformOp.rot90 ||
          TransformOp.rot270:
        final out = allocOutput(_byteLength);
        _check(
          opsTransform(_pixels, _width, _height, 0, _bpp, op.value, out, 0),
          'transform',
          out,
        );
        _replace(out, _height, _width, _format);
    }
    return this;
  }

  /// Turns the picture upright as its [orientation] says, and sets that
  /// to 1. Does nothing to a picture that is upright already, which is every
  /// picture that was not decoded with `autoOrient: false`.
  NativeImage autoOrient() {
    _checkAlive();
    transform(switch (_orientation) {
      2 => TransformOp.hflip,
      3 => TransformOp.rot180,
      4 => TransformOp.vflip,
      5 => TransformOp.transpose,
      6 => TransformOp.rot90,
      7 => TransformOp.transverse,
      8 => TransformOp.rot270,
      _ => TransformOp.none,
    });
    _orientation = 1;
    return this;
  }

  /// Rotates the picture a quarter turn clockwise.
  NativeImage rotate90() => transform(TransformOp.rot90);

  /// Rotates the picture half a turn.
  NativeImage rotate180() => transform(TransformOp.rot180);

  /// Rotates the picture a quarter turn counterclockwise.
  NativeImage rotate270() => transform(TransformOp.rot270);

  /// Mirrors the picture left to right.
  NativeImage flipHorizontal() => transform(TransformOp.hflip);

  /// Mirrors the picture top to bottom.
  NativeImage flipVertical() => transform(TransformOp.vflip);

  /// Keeps the [width] × [height] rectangle whose top left corner is at
  /// ([x], [y]).
  ///
  /// Throws [ArgumentError] unless the rectangle is not empty and lies
  /// inside the picture.
  NativeImage crop(int x, int y, int width, int height) {
    _checkAlive();
    if (width <= 0 ||
        height <= 0 ||
        x < 0 ||
        y < 0 ||
        x > _width - width ||
        y > _height - height) {
      throw ArgumentError(
        'Crop $width×$height at ($x,$y) is outside $_width×$_height',
      );
    }
    if (width == _width && height == _height) return this;
    final out = allocOutput(width * height * _bpp);
    _check(
      opsCrop(_pixels, _width, _height, 0, _bpp, x, y, width, height, out, 0),
      'crop',
      out,
    );
    _replace(out, width, height, _format);
    return this;
  }

  /// Changes the size of the picture to [width] × [height] pixels.
  ///
  /// With only one of the two given, the other follows from the proportions
  /// of the picture. With both, [fit] says what happens when they do not
  /// have those proportions: see [ResizeFit].
  ///
  /// ```dart
  /// image.resize(width: 512);                        // 4000×3000 → 512×384
  /// image.resize(width: 256, height: 256);           // stretched to a square
  /// image.resize(width: 256, height: 256, fit: ResizeFit.cover); // cut to one
  /// ```
  ///
  /// The colours of an [PixelFormat.rgba] picture are weighted by their
  /// alpha, so the colour under transparent pixels does not show up at the
  /// edges of what is visible. Values are filtered as they are stored,
  /// without converting to linear light.
  ///
  /// Throws [ArgumentError] when neither [width] nor [height] is given, when
  /// one of them is not positive, or when the new size is more than 2^28
  /// pixels.
  NativeImage resize({
    int? width,
    int? height,
    ResizeFit fit = ResizeFit.fill,
    ResizeFilter filter = ResizeFilter.auto,
  }) {
    _checkAlive();
    if (width == null && height == null) {
      throw ArgumentError('resize needs a width, a height or both');
    }
    for (final (side, name) in [(width, 'width'), (height, 'height')]) {
      if (side != null && (side <= 0 || side > maxImagePixels)) {
        throw ArgumentError.value(side, name, 'Expected 1..2^28');
      }
    }

    // The part of the picture that is resized, and the size it gets.
    var x = 0, y = 0, fromW = _width, fromH = _height;
    final int toW, toH;
    if (height == null) {
      toW = width!;
      toH = _proportional(_height, toW, _width);
    } else if (width == null) {
      toH = height;
      toW = _proportional(_width, toH, _height);
    } else {
      // Whether the picture is wider than the target, proportions compared.
      final wider = _width * height > width * _height;
      switch (fit) {
        case ResizeFit.fill:
          (toW, toH) = (width, height);
        case ResizeFit.contain:
          if (wider) {
            (toW, toH) = (width, _proportional(_height, width, _width));
          } else {
            (toW, toH) = (_proportional(_width, height, _height), height);
          }
        case ResizeFit.cover:
          (toW, toH) = (width, height);
          if (wider) {
            fromW = _proportional(_height, width, height).clamp(1, _width);
            x = (_width - fromW) ~/ 2;
          } else {
            fromH = _proportional(_width, height, width).clamp(1, _height);
            y = (_height - fromH) ~/ 2;
          }
      }
    }
    if (toW > maxImagePixels ||
        toH > maxImagePixels ||
        toW * toH > maxImagePixels) {
      throw ArgumentError(
        'Image too large: $toW×$toH is more than 2^28 pixels',
      );
    }
    if (toW == _width &&
        toH == _height &&
        fromW == _width &&
        fromH == _height) {
      return this;
    }

    final out = allocOutput(toW * toH * _bpp);
    _check(
      opsResize(
        _pixels + (y * _width + x) * _bpp,
        fromW,
        fromH,
        _width * _bpp,
        out,
        toW,
        toH,
        0,
        _format.value,
        filter.value,
        0,
      ),
      'resize',
      out,
    );
    _replace(out, toW, toH, _format);
    return this;
  }

  /// [side] scaled by [to] / [from], rounded, and at least one pixel.
  static int _proportional(int side, int to, int from) {
    final scaled = (2 * side * to + from) ~/ (2 * from);
    return scaled < 1 ? 1 : scaled;
  }

  /// Turns the colours into shades of gray: the BT.601 luma of each pixel.
  ///
  /// An [PixelFormat.rgb] picture becomes [PixelFormat.gray], one byte per
  /// pixel. An [PixelFormat.rgba] picture stays [PixelFormat.rgba] and keeps
  /// its alpha: red, green and blue all get the luma. To get one byte per
  /// pixel from it, [flatten] it first.
  NativeImage toGray() {
    _checkAlive();
    switch (_format) {
      case PixelFormat.gray:
        break;
      case PixelFormat.rgba:
        _check(
          opsDesaturate(_pixels, _width, _height, 0, _format.value),
          'gray',
        );
      default:
        _convert(PixelFormat.gray, 0, 0);
    }
    return this;
  }

  /// Removes the alpha channel by putting the picture on a [background]
  /// colour, `0xRRGGBB` (white when left out).
  ///
  /// An [PixelFormat.rgba] picture becomes [PixelFormat.rgb]; the others
  /// have no alpha and stay as they are. Do it before encoding to a format
  /// without transparency, such as JPEG: an encoder given alpha just drops
  /// it, and whatever colour lay under the transparent pixels shows.
  NativeImage flatten({int background = 0xFFFFFF}) {
    _checkAlive();
    if (background < 0 || background > 0xFFFFFF) {
      throw ArgumentError.value(background, 'background', 'Expected 0xRRGGBB');
    }
    if (_format == PixelFormat.rgba) {
      _convert(PixelFormat.rgb, background, convertFlatten);
    }
    return this;
  }

  void _convert(PixelFormat to, int background, int flags) {
    final out = allocOutput(_width * _height * to.bytesPerPixel);
    _check(
      opsConvert(
        _pixels,
        _width,
        _height,
        0,
        _format.value,
        out,
        0,
        to.value,
        background,
        flags,
      ),
      'convert',
      out,
    );
    _replace(out, _width, _height, to);
  }

  /// Encodes the picture in [format] with that format's default settings.
  ///
  /// [quality] and [subsampling] are passed to the codec when given and mean
  /// what they mean in its `encode`; left out, they are the codec's own
  /// defaults. For the other settings of a codec, use [encodeWith].
  ///
  /// The picture is not changed and can be encoded again.
  Uint8List encode(
    ImageFormat format, {
    int? quality,
    Subsampling? subsampling,
  }) => encodeWith(format.codec(), quality: quality, subsampling: subsampling);

  /// Encodes the picture with [codec], which carries its own settings:
  ///
  /// ```dart
  /// image.encodeWith(WebpKit(method: 2), quality: 80);
  /// ```
  ///
  /// [quality] and [subsampling] are as in [encode].
  Uint8List encodeWith(
    ImageCodec codec, {
    int? quality,
    Subsampling? subsampling,
  }) {
    _checkAlive();
    if (codec is NativeCodec) {
      return (codec as NativeCodec).encodeNative(
        _pixels,
        _width,
        _height,
        pixelFormat: _format,
        pitchBytes: _width * _bpp,
        subsampling: subsampling,
        quality: quality,
      );
    }
    // A codec from outside this package takes its pixels as a list.
    return codec.encode(
      toBytes(),
      _width,
      _height,
      pixelFormat: _format,
      subsampling: subsampling ?? Subsampling.s444,
      quality: quality ?? 90,
    );
  }

  /// A copy of the pixels as a list, tightly packed, in [format] or, when
  /// left out, in the picture's own [NativeImage.format].
  ///
  /// Going from [PixelFormat.rgba] to a format without alpha drops the
  /// alpha and keeps the colour; [PixelFormat.gray] is the BT.601 luma.
  /// Going to a format with alpha from a picture without it gives opaque
  /// pixels.
  ///
  /// Throws [ArgumentError] for [PixelFormat.cmyk].
  Uint8List toBytes({PixelFormat? format}) {
    _checkAlive();
    final to = format ?? _format;
    if (to == PixelFormat.cmyk) {
      throw ArgumentError.value(to, 'format', 'CMYK pixels are not supported');
    }
    final len = _width * _height * to.bytesPerPixel;
    final out = allocOutput(len);
    _check(
      opsConvert(
        _pixels,
        _width,
        _height,
        0,
        _format.value,
        out,
        0,
        to.value,
        0,
        0,
      ),
      'convert',
      out,
    );
    return adoptOutput(out, len);
  }

  /// A second picture with the same pixels. The two are independent: each
  /// has its own memory and needs its own [dispose].
  NativeImage clone() {
    _checkAlive();
    final out = allocOutput(_byteLength);
    out
        .asTypedList(_byteLength)
        .setRange(0, _byteLength, _pixels.asTypedList(_byteLength));
    return NativeImage._(out, _width, _height, _format, _orientation);
  }

  /// Frees the pixels. Calling it again does nothing; anything else on a
  /// disposed picture throws [StateError].
  void dispose() {
    if (_pixels == ffi.nullptr) return;
    _release();
  }

  @override
  String toString() => isDisposed
      ? 'NativeImage(disposed)'
      : 'NativeImage($_width×$_height ${_format.name})';
}
