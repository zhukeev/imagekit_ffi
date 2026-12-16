# imagekit_ffi

High-performance image codecs and manipulations for Flutter/Dart via Native Assets + FFI.  
Encode and decode **JPEG**, **PNG**, **WebP**, **GIF**, **AVIF**, **JPEG XL**, **TIFF**, **BMP** and **QOI**, with animation for WebP, GIF, AVIF and JPEG XL. Resize, rotate, flip and crop a picture in native memory with `NativeImage`. All native libraries are built from pinned sources and installed ready-made, without a C toolchain. Works on Android, iOS, macOS, Windows, and Linux.

> SDK constraint: `>=3.10.1 <4.0.0`

---

## Highlights

- **Manipulations (`NativeImage`):**
  - Decode, resize, rotate, flip, crop and encode without the pixels leaving native memory
  - An 11.8 MP JPEG to a 512 px wide JPEG in 23 ms (251 ms with `package:image`): see [the measurements](#measured)
  - Photos come out upright: the EXIF orientation of a JPEG, PNG or WebP is applied on decode

- **JPEG (libjpeg-turbo):**
  - Read header (size, subsampling, colorspace)
  - Decode → RGB/BGR/RGBA/BGRA/ARGB/ABGR/GRAY
  - Decode straight to 1/2, 1/4 or 1/8 size (`decodeScaled`): a thumbnail without the full-size picture in memory
  - Encode from interleaved RGB(A) with quality + subsampling control
  - YUV420 planar helpers (decode to planes / encode from planes)
  - **Lossless transforms** (rotate/flip/transpose/transverse, crop) in JPEG domain

- **PNG (libpng):**
  - Read header
  - Decode/encode interleaved RGB(A), BGR(A), GRAY
  - Encoder picks the zlib level and strategy from the picture: about 2.5× faster than zlib's default level on real pictures, up to 9× on photographs, at about the same file size

- **WebP (libwebp + sharpyuv):**
  - Read header
  - Decode → RGB(A)/BGR(A)/GRAY
  - Encode lossy (4:2:0) or lossless (`Subsampling.s444`)
  - Encoder settings: `method` (speed against file size), `sharpYuv`, `nearLossless`
  - Pixel-domain transforms (rotate/flip/crop) with re-encode

- **GIF (giflib):** decode (disposal and transparency composited) and encode, including animation. Exact palette for ≤ 256 colours, median-cut quantisation otherwise.

- **AVIF (libavif + libaom):**
  - Decode (8-bit output; 10/12-bit scaled), straight alpha
  - Encode at `quality` 0–100 (100 = lossless), 4:4:4 / 4:2:2 / 4:2:0, gray, `speed`
  - Image sequences (animation)

- **JPEG XL (libjxl):**
  - Decode (orientation applied, lossy images as sRGB) and encode at `quality` 0–100 (100 = lossless), `effort`
  - Animation
  - **Lossless JPEG recompression** (`fromJpeg`) and bit-exact rebuild of the original JPEG (`toJpeg`)

- **TIFF (libtiff + zlib):** decode the first page (8-bit gray/RGB(A) exactly; palette, 1/4/16-bit, CMYK, YCbCr, tiled via libtiff's RGBA reader), encode gray/RGB/RGBA with no compression, LZW, Deflate or PackBits, `pageCount`.

- **BMP** (1–32-bit, RLE4/RLE8, bitfields; writes 24/32-bit or 8-bit gray) and **QOI** (reference `qoi.h`): no third-party library beyond a single header.

- **Format detection:** `ImageFormat.detect(bytes)` and `ImageFormat.codec()`.

- **Fast & small:** Native C bindings with minimal glue.  
- **Native Assets:** Artifacts are auto-packaged by Flutter; no manual CMake in your app.

---

## Installation

```yaml
dependencies:
  imagekit_ffi: ^<latest>
```

Nothing else is required for typical apps. On the first build the package's build hook downloads ready-made native libraries for your targets and Flutter or Dart bundles them with the app: no C compiler, CMake or Ninja is needed.

### What is downloaded

- Ten libraries per target (one per codec plus the pixel operations) from the GitHub release named in the package (`native-<digest>`), each checked against the SHA-256 recorded in the published package before it is used. A file with another checksum stops the build; it is never used and never replaced by a source build.
- Only the codecs you enable are downloaded. Files are kept in your app's `.dart_tool`, so the next build does not download them again.
- Targets: Android arm64, armeabi-v7a and x86_64 (API 24+, aligned for 16 KB pages), iOS 13+ device and simulator (arm64 and x86_64), macOS 10.15+ (arm64 and x86_64; 11.0 on Apple silicon), Linux x86_64 and arm64 (glibc 2.28+), Windows x64.
- Size of all ten libraries, uncompressed, per target: Android arm64 14.1 MB, armeabi-v7a 9.8 MB, x86_64 19.2 MB; iOS device 12.6 MB; macOS arm64 12.9 MB, x86_64 19.0 MB. AVIF (libaom, encoder and decoder) is about half of it and JPEG XL a third; JPEG, PNG, WebP and the pixel operations together are 1.3–2.4 MB. Leave out a codec you do not use (see [Configure Native Builds](#configure-native-builds-enabledisable--sources)): it is then neither downloaded nor bundled.

The libraries are built from the same pinned sources by the "Prebuilt libraries" workflow of this repository, with SIMD on (the build fails otherwise), and the release carries `SHA256SUMS` and a GitHub provenance attestation (`gh attestation verify <file> --repo zhukeev/imagekit_ffi`).

### Building from source instead

Every library is built from source, as before 0.3.0, when:

- you set `prebuilt: false`, or a library has its own `version`, `source`, `tarball_uri`, `sha256` or `android.api_level` (see [Configure Native Builds](#configure-native-builds-enabledisable--sources));
- there is no ready-made library for the target: Windows arm64, Linux on musl or with a glibc older than 2.28, an Android `minSdk` below 24, iOS below 13 or macOS below 10.15;
- the release cannot be reached (no network): the build says so and goes on from source.

```yaml
hooks:
  user_defines:
    imagekit_ffi:
      prebuilt: false          # build everything from source
      # prebuilt_url: https://mirror.example.com/imagekit/   # or download from a mirror of the release
```

A source build needs CMake and Ninja on `PATH` (`brew install cmake ninja`, `sudo apt-get install cmake ninja-build`, `winget install Kitware.CMake Ninja-build.Ninja`), a C/C++ toolchain (Xcode, the Android NDK, Visual Studio with the C++ workload, or clang on Linux) and, for SIMD in AVIF on x86 and in JPEG on Windows, `nasm`. Without CMake or Ninja the build stops and says what to install. The first source build takes minutes per target; the build trees go to `.dart_tool/hooks_runner/shared/imagekit_ffi/build/nb` in your app (`build_dir` in `user_defines` names another directory).

### Command-line apps

`dart run` and `dart test` run the build hook. `dart compile exe` does not, and the executable it makes cannot find the libraries: use `dart build cli`, which puts the executable and the libraries in `build/cli/<os>_<arch>/bundle`.

---

## Quick Start

```dart
import 'dart:typed_data';
import 'package:imagekit_ffi/imagekit_ffi.dart';

// JPEG header only:
final tj = TurboJpeg();
final header = tj.getHeader(jpegBytes);
print('${header.width}×${header.height}, subsampling=${header.subsampling}');

// JPEG → RGBA:
final rgba = tj.decode(jpegBytes, pixelFormat: PixelFormat.rgba);

// JPEG → RGBA at 1/8 of the width and height, for a thumbnail. The full-size
// picture is never built: a 12 MP photo takes 0.75 MB instead of 48 MB.
final small = tj.decodeScaled(jpegBytes, scale: JpegScale.eighth);
print('${small.width}×${small.height}, ${small.pixels.length} bytes');

// The strongest reduction that still leaves at least 320×240 to resize from:
final scale = JpegScale.atLeast(
  header.width, header.height,
  minWidth: 320, minHeight: 240,
);

// RGBA → JPEG (quality 90, 4:2:0):
final jpg = tj.encode(
  rgba, header.width, header.height,
  pixelFormat: PixelFormat.rgba,
  subsampling: Subsampling.y420,
  quality: 90,
);

// Lossless rotate 90° (JPEG domain):
final jpgRot = tj.rotate90(jpg, perfect: false);

// PNG round-trip:
final png = PngKit();
final pngRgba = png.decode(pngBytes, pixelFormat: PixelFormat.rgba);
final pngOut = png.encode(pngRgba, width, height, pixelFormat: PixelFormat.rgba);

// PNG is lossless, so `quality` is ignored. The zlib level and strategy are
// chosen from the picture; set them to trade speed for size yourself:
final smallPng = png.encode(
  pngRgba, width, height,
  compressionLevel: 9, // zlib 0..9
  strategy: PngStrategy.deflate,
  filters: PngFilters.adaptive, // the default
);

// WebP header + encode:
final webp = WebpKit();
final wHeader = webp.getHeader(webpBytes);
final webpOut = webp.encode(
  rgba, width, height,
  pixelFormat: PixelFormat.rgba,
  subsampling: Subsampling.y420, // lossy 4:2:0; Subsampling.s444 is lossless and ignores quality
  quality: 90,
);

// WebP encoder settings are set on the codec:
final fastWebp = WebpKit(method: 2); // half the encoding time, files about 7 % larger
final nearWebp = WebpKit(lossless: true, nearLossless: 60); // ~63 % of the lossless size
```

More formats:

```dart
// Any supported format → RGBA, picked from the bytes:
final codec = ImageFormat.detect(bytes)?.codec();

// AVIF and JPEG XL (100 = lossless):
final avif = AvifCodec(speed: 6).encode(rgba, width, height, quality: 75);
final jxl = JxlCodec(effort: 7).encode(rgba, width, height, quality: 90);

// Shrink an existing JPEG by ~20 % without touching its pixels, and get the
// exact original bytes back later:
final smaller = JxlCodec().fromJpeg(jpegBytes);
final original = JxlCodec().toJpeg(smaller);

// Animation (WebP, GIF, AVIF, JPEG XL): loopCount is total plays, 0 = forever.
final anim = GifCodec().decodeAnimation(gifBytes);
final webpAnim = WebpKit().encodeAnimation(anim, quality: 80);

// TIFF with a chosen compression:
final tif = TiffCodec().encode(rgba, width, height,
    compression: TiffCompression.lzw);
```

### Convert file format (codec → codec)

```dart
// Any supported format to any other, in native memory:
final image = NativeImage.decode(bytes);
final avifOut = image.encode(ImageFormat.avif, quality: 75);
image.dispose();

// The same with two codecs and a Dart list in between:
void convert(ImageCodec fromCodec, ImageCodec toCodec, List<int> bytes, String outPath) {
  final header = fromCodec.getHeader(bytes as Uint8List);
  final rgb = fromCodec.decode(bytes as Uint8List, pixelFormat: PixelFormat.rgba);
  final out = toCodec.encode(rgb, header.width, header.height, pixelFormat: PixelFormat.rgba);
  File(outPath).writeAsBytesSync(out);
}
```

---

## Manipulations (`NativeImage`)

A `NativeImage` is a decoded picture in native memory. Decoding, turning, cropping, resizing and encoding all work on that buffer, so the pixels never become a Dart list on the way:

```dart
final image = NativeImage.decode(bytes); // any of the nine formats, set upright
try {
  image.resize(width: 512); // changes the picture and returns it
  final webp = image.encode(ImageFormat.webp, quality: 80);
} finally {
  image.dispose(); // a 12 MP picture holds 48 MB outside the Dart heap
}
```

The operations change the picture itself and return it, so they can be chained. To keep the original, work on a copy: `final thumb = image.clone()..resize(width: 128);`. A picture that was never disposed is freed when it is garbage collected; after `dispose()` every call throws `StateError`.

| | |
|---|---|
| Create | `NativeImage.decode(bytes, {format, autoOrient, minWidth, minHeight})`, `NativeImage.fromPixels(pixels, width, height, {format, pitchBytes})` |
| Turn and flip | `rotate90()`, `rotate180()`, `rotate270()`, `flipHorizontal()`, `flipVertical()`, `transform(TransformOp)`, `autoOrient()` |
| Cut and scale | `crop(x, y, width, height)`, `resize({width, height, fit, filter})` |
| Colour | `toGray()` (BT.601 luma), `flatten({background})` (puts transparency on a colour) |
| Output | `encode(ImageFormat, {quality, subsampling})`, `encodeWith(codec, {quality, subsampling})`, `toBytes({format})` |
| Lifetime | `clone()`, `dispose()`, `isDisposed` |

Inside, a picture is `rgb` (decoded from a JPEG), `rgba` (from any other format) or `gray`. `toBytes(format: PixelFormat.bgra)` gives any other channel order. `encodeWith` takes a codec with its own settings, such as `WebpKit(method: 2)`; settings that a codec takes per call (PNG `compressionLevel`, TIFF `compression`) are at their defaults there.

### Resize

```dart
image.resize(width: 512);                                    // 4000×3000 → 512×384
image.resize(width: 256, height: 256);                       // stretched to a square
image.resize(width: 256, height: 256, fit: ResizeFit.cover); // cut to a square, centred
image.resize(width: 256, height: 256, fit: ResizeFit.contain); // fits inside: 256×192
```

- `filter`: `ResizeFilter.auto` (the default: Mitchell when shrinking, Catmull-Rom when enlarging), `nearest`, `box`, `bilinear`, `bicubic`, `mitchell`. With `auto`, a side that shrinks to a quarter or less is first averaged down by a whole factor and filtered from there: about half the time of one pass for nearly the same picture (on the test picture, 51 dB against one pass at 1/7.5 of the width and 41 dB at 1/60). A named filter is always one pass.
- Colours are weighted by their alpha, so the colour under transparent pixels does not show at the edges of what is visible.
- Values are filtered as stored, without converting to linear light, as most libraries do by default. One thread.
- For a JPEG, tell `decode` how small is enough and it decodes at 1/2, 1/4 or 1/8 of the size, never building the full picture: `NativeImage.decode(jpeg, minWidth: 512)..resize(width: 512)`.

The resizer is [stb_image_resize2](https://github.com/nothings/stb_image_resize), built with NEON on ARM and SSE2 on x86-64.

### Orientation

A camera stores a photo as the sensor saw it and adds an EXIF tag that says how to turn it. `NativeImage.decode` reads the tag from a JPEG, a PNG (`eXIf` chunk) and a WebP (`EXIF` chunk) and turns the picture upright; `width` and `height` are those of the upright picture. `autoOrient: false` leaves the pixels as stored and keeps the tag in `orientation` (1–8) for a later `autoOrient()`.

What the other formats do, here and in the codecs' own `decode`:

- **JPEG XL:** libjxl applies the orientation itself, always.
- **TIFF:** libtiff applies a mirrored or upside-down orientation (2–4). A quarter turn (5–8) is not applied: such a picture is mirrored as for 1–4 and stays on its side.
- **AVIF:** the `irot` and `imir` properties are not applied.
- The codecs' own `decode` of a JPEG, PNG or WebP returns the pixels as stored.

`encode` writes no EXIF and no ICC profile: metadata is not carried over, and pixel values are not converted between colour spaces.

### In the background

A `NativeImage` belongs to the isolate that made it. To keep the UI thread free, run the whole chain in another isolate and return the encoded bytes:

```dart
final webp = await Isolate.run(() {
  final image = NativeImage.decode(bytes, minWidth: 512);
  try {
    return image.resize(width: 512).encode(ImageFormat.webp, quality: 80);
  } finally {
    image.dispose();
  }
});
```

### Measured

A 3840×3072 picture (11.8 MP) on an Apple M4, one thread, with `package:image` 4.13 (pure Dart) as the reference. Run it on your own picture with `dart run benchmark/codec_benchmark.dart path/to/image.png operations thumbnail`.

| RGBA pixels, 11.8 MP | native | `package:image` |
|---|---:|---:|
| Rotate 90° | 6.9 ms | 71.3 ms |
| Flip horizontally | 2.3 ms | 46.6 ms |
| Resize to 512×410, opaque | 9.2 ms | 43.9 ms |
| Resize to 512×410, with transparency | 18.4 ms | |

| File to a 512 px wide file | `NativeImage` | `package:image` |
|---|---:|---:|
| JPEG → JPEG, `minWidth: 512` | 23.4 ms | |
| JPEG → JPEG | 34.4 ms | 251.1 ms |
| JPEG → WebP | 50.1 ms | |
| PNG → PNG | 221.3 ms | 390.8 ms |
| PNG → WebP | 227.8 ms | |

Empty cells were not measured. Decoding takes most of the time in the lower table: the PNG rows are almost all inflate. These numbers are from arm64; x86-64 has not been measured yet.

---

## Pixel Formats

- `rgb`, `bgr` (3 bytes/pixel)  
- `rgba`, `bgra`, `argb`, `abgr` (4 bytes/pixel)  
- `rgbx`, `bgrx`, `xrgb`, `xbgr` (4 bytes/pixel; X is ignored on encode and 255 on decode)  
- `gray` (1 byte/pixel; BT.601 luma when decoding colour images)

Pitch/stride defaults to “tight”; pass custom pitch to encoders if needed.

---

## JPEG YUV420 Helpers

```dart
// Decode JPEG → planar Y, U, V: tightly packed 4:2:0, whatever subsampling
// the JPEG itself uses (grayscale gets neutral chroma).
final planes = tj.decodeToYuv420(jpegBytes);

// Encode JPEG from YUV420 planes
final jpg = tj.compressFromYuv420Planes(
  planes.y, planes.u, planes.v, width, height, quality: 90,
);

// Zero-copy: encode straight from native (e.g. camera) buffers with strides.
// Strides must be 0 (tight) or >= plane width (width for Y, (width+1)~/2 for U/V).
final jpg2 = tj.compressFromYuv420PlanesPtr(
  yPtr, yStride, uPtr, uStride, vPtr, vStride, width, height, quality: 90,
);
```

---

## PNG Encode Settings

PNG is lossless: its settings only trade encoding time against file size. With `compressionLevel` and `strategy` left out, `PngKit.encode` picks both from the picture. It compresses a few rows in several ways first, and the sizes decide:

- **Strategy.** On photographs, Huffman codes alone (or with run lengths) are several times faster than deflate and give a smaller file. On graphics deflate is far smaller. The encoder takes `PngStrategy.huffman` or `PngStrategy.rle` only where the samples are no larger than with deflate. Where deflate has a lot to find and a row is under 1 KB (a gray picture under 1023 pixels wide, an RGBA one under 256), it does not try them: zlib then reaches dozens of rows back, and samples of a few rows say too little.
- **Level.** zlib level 4 is two to four times faster than 6 and usually within 10 % of its size, but on smooth shading and text it can double the file. The encoder uses 4, and 6 where the samples show that 4 would cost over 12 %.

Measured on an Apple M-series laptop, RGBA input, against zlib's default, level 6, as libpng writes it:

| Picture | Level 6 | Default | File size | Chosen |
|---|---:|---:|---:|---|
| Photograph, 850×566 | 2.7 MP/s | 24.0 MP/s | 93 % | Huffman |
| Photograph cut out on transparency, 850×566 | 5.2 MP/s | 16.7 MP/s | 110 % | deflate, level 4 |
| Application icon, 512×512 | 4.9 MP/s | 22.9 MP/s | 100 % | RLE |
| Another application icon, 512×512 | 7.6 MP/s | 20.3 MP/s | 109 % | deflate, level 4 |
| Photograph and graphics on one page, 1280×800 | 8.9 MP/s | 25.4 MP/s | 109 % | deflate, level 4 |
| Screenshot of an interface, 1280×800 | 27.9 MP/s | 42.4 MP/s | 105 % | deflate, level 4 |
| Page of text, 1200×1600 | 42.3 MP/s | 53.1 MP/s | 77 % | deflate, level 4 |
| Logo in flat colours, 512×512 | 12.8 MP/s | 12.0 MP/s | 100 % | deflate, level 6 |
| Smooth gradient, 768×512 | 59.0 MP/s | 58.2 MP/s | 100 % | deflate, level 6 |

Over 165 pictures (photographs, icons, screenshots, text, gradients and synthetic worst cases, from 128 to 1600 pixels on a side), each as RGBA, RGB and gray, the default encodes 1.7 times faster on average and the files come to 101 % of the level 6 size. On the 31 real pictures among them it is 2.5 times faster at 103 %. The largest file is 120 % of its level 6 size; 7 of the 495 are over 115 %.

What to expect, and how to change it:

- A picture that ends up at level 6 is the level 6 file, encoded up to 15 % slower: the samples cost time and changed nothing. The worst case measured is synthetic, rows of noise that repeat a few rows down: 25 % slower. A picture under 128 pixels on a side is not sampled at all and gets level 6.
- Files coded with Huffman or RLE decode 10–20 % slower than deflate ones. For a file that is written once and read many times, pass `strategy: PngStrategy.deflate`; the level is still chosen for you.
- For the smallest file, pass `compressionLevel: 9`. For zlib's default, pass `compressionLevel: 6`. An explicit level is written exactly as libpng writes it, with nothing sampled.
- Measure on your own pictures with `dart run benchmark/png_settings.dart path/to/image.png`.

---

## WebP Encode Settings

`WebpKit` takes the encoder settings that `quality` does not cover in its constructor. They apply to `encode`, `encodeAnimation` and the re-encode in `transform`.

- **`method`**, 0 to 6, default 4 (libwebp's own). Lower is faster and gives a larger file for the same quality. Measured with libwebp 1.6.0 on the 24 Kodak photographs (768×512) at qualities 40 to 95, on an Apple M-series laptop, against method 4:

  | `method` | Encoding time | File size at equal PSNR | File size at equal SSIM | Speed at quality 90 |
  |---:|---:|---:|---:|---:|
  | 0 | ×0.30 | +18 % | +24 % | 40 MP/s |
  | 1 | ×0.37 | +11 % | +17 % | 31 MP/s |
  | 2 | ×0.49 | +7 % | +7 % | 29 MP/s |
  | 3 | ×1.00 | 0 % | 0 % | 15 MP/s |
  | 4 (default) | ×1.00 | 0 % | 0 % | 15 MP/s |
  | 5 | ×1.11 | 0 % | +2 % | 13 MP/s |
  | 6 | ×2.02 | −3 % | −1 % | 6.6 MP/s |

  For speed, take `method: 2`: half the time for about 7 % more bytes. A 12 MP picture at quality 90 takes 0.77 s at method 4, 0.42 s at method 2 and 0.31 s at method 0. Method 3 is the same as 4, and 5 costs time for nothing. The default stays at 4 because the faster methods pay in file size, which is what a lossy format is chosen for.

  For lossless files, method 0 is six times faster (17 against 2.6 MP/s) for 9 % more bytes; 1 and 2 take 62 % and 76 % of the time for 2 % and 1 % more.
- **`sharpYuv`**, lossy only, default off. Converts RGB to YUV 4:2:0 with libwebp's sharp filter in place of plain averaging, so thin coloured lines and the edges between saturated colours keep their colour. On the photographs: 1.5 times the encoding time, files 2 % larger, PSNR 0.2 dB higher. It earns its cost on coloured text and line art, not on photographs.
- **`nearLossless`**, lossless only, 0 to 100, default 100 (exact). Lower values let the encoder change a sample by a small amount where that helps compression. On the photographs, against the exact file:

  | `nearLossless` | File size | Largest change of a sample |
  |---:|---:|---:|
  | 100 | 100 % | 0 |
  | 80 | 75 % | 1 |
  | 60 | 63 % | 2 |
  | 40 | 58 % | 4 |
  | 20 | 56 % | 8 |
  | 0 | 56 % | 16 |

  It is meant for photographs: on flat graphics the file can come out larger than the exact one. Below 100 the colour under fully transparent pixels is not kept. It does not apply to animation.
- **`lossless`**: `true` or `false` picks the mode whatever `subsampling` says. Left out, `Subsampling.s444` means lossless and anything else lossy, as before.

---

## Configure Native Builds (Enable/Disable & Sources)

You can fully control **which codecs are included** and **where their third-party libraries come from** using **Native Assets hook user-defines** in your app’s `pubspec.yaml`.

### Enable/disable codecs (slim builds)

```yaml
hooks:
  user_defines:
    imagekit_ffi:
      # JPEG (libjpeg-turbo)
      turbo_jpeg:
        enabled: true
        version: "3.1.2"
        # Shortcut for pinned download:
        tarball_uri: "https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/3.1.2/libjpeg-turbo-3.1.2.tar.gz"

      # PNG (libpng)
      libpng:
        enabled: true
        # Or pick a source map (see below)

      # WebP (libwebp + sharpyuv)
      webp:
        enabled: true
        # Or pick a source map (see below)

      gif:  { enabled: true }   # giflib
      tiff: { enabled: true }   # libtiff (+ zlib)
      avif: { enabled: true }   # libavif + libaom (largest: ~7 MB per ABI)
      jxl:  { enabled: true }   # libjxl + highway, brotli, lcms2 (~3.6 MB)
      bmp:  { enabled: true }   # own code, ~50 KB
      qoi:  { enabled: true }   # own code, ~50 KB
```

Sizes are for one macOS arm64 library. AVIF bundles the libaom encoder; turn AVIF or JPEG XL off if you don't need them.

- Setting `enabled: false` **excludes** that codec’s native binary from the build → smaller app.
- Turn off PNG/WebP if you only need JPEG, etc.
- The pixel operations library (`imagekit_ffi_ops`, about 220 KB) is always built and has no switch: `NativeImage`, `transformRgba` and `transform` of the codecs without a native transform of their own run on it.

### Skip specific platforms (`skip_platform`)

Keep a codec enabled globally but skip building it on certain targets (works for every codec key above).
Accepts a string or list with any of: `android`, `ios`, `macos`, `linux`, `windows`.

```yaml
hooks:
  user_defines:
    imagekit_ffi:
      turbo_jpeg:
        enabled: true
        skip_platform: [ios, macos] # e.g. rely on system JPEG on Apple, still build elsewhere
```

### Choosing library source: **download** / **vendored** / **system**

Each library (`turbo_jpeg`, `libpng`, `webp`) accepts a `source` map:

- **Download (recommended for reproducible builds)**
  ```yaml
  hooks:
    user_defines:
      imagekit_ffi:
        webp:
          enabled: true
          source:
            download:
              url: "https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.6.0.tar.gz"
  ```

- **Vendored (use a local checkout in your repo)**
  ```yaml
  hooks:
    user_defines:
      imagekit_ffi:
        libpng:
          enabled: true
          source:
            vendored:
              path: third_party/libpng-1.6.59
  ```

- **System (use headers/libs preinstalled on the build machine)**
  ```yaml
  hooks:
    user_defines:
      imagekit_ffi:
        libpng:
          enabled: true
          source:
            system: true
  ```

Internally, the plugin parses the `source` map as follows:

- empty or `system: true` → **System**
- `vendored.path` (required) → **Vendored**
- `download.url` (required) → **Download**

As a shortcut, every library also accepts `version` + `tarball_uri` (used when no `source` map is given).

#### Minimal JPEG-only example

```yaml
hooks:
  user_defines:
    imagekit_ffi:
      turbo_jpeg:
        enabled: true
        version: "3.1.2"
        tarball_uri: "https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/3.1.2/libjpeg-turbo-3.1.2.tar.gz"
      libpng:
        enabled: false
      webp:
        enabled: false
```

> **Note:** On some platforms `libsharpyuv` is separately linked; when building WebP, the plugin links it automatically if needed.

### Source integrity (SHA-256)

Downloaded tarballs are verified before they are built:

- The **default upstream release** of each library (and the zlib used by libpng) is pinned to a known SHA-256.
- If you point to a **different URL** (mirror, patched tarball) the built-in pin is *not* applied — provide your own digest:

```yaml
hooks:
  user_defines:
    imagekit_ffi:
      webp:
        source:
          download:
            url: "https://mirror.example.com/libwebp-1.6.0.tar.gz"
            sha256: "e4ab7009bf0629fd11982d4c2aa83964cf244cffba7347ecd39019a9e38c4564"
      turbo_jpeg:
        version: "3.1.1"
        tarball_uri: "https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/3.1.1/libjpeg-turbo-3.1.1.tar.gz"
        tarball_sha256: "<sha256 of that tarball>"
```

Precedence: `source.download.sha256` → `tarball_sha256` / `sha256` (codec block) → built-in pin.
Staged sources are re-verified (re-staged) whenever the URL or expected digest changes.

### Android API level

By default libraries are built for your app's `minSdk` (the NDK API level Flutter passes to the build hook).
You can override it per library (valid range 21–40):

```yaml
hooks:
  user_defines:
    imagekit_ffi:
      turbo_jpeg:
        android:
          api_level: 24
```

---

## Platform Notes

- **Android:** Native Assets place `.so` files automatically per ABI.  
  **Do not** also copy your own duplicates into `android/app/src/main/jniLibs`, or you’ll hit
  “Duplicate resources” at `:app:mergeDebugJniLibFolders`.

- **“cannot locate symbol: pow” on Android:**  
  If you vendor/build your own libwebp and see a runtime `pow` resolution error, ensure it’s linked with the C math library (`-lm`). The plugin’s default build wires this in for Android/Linux when needed.

- **Windows:** x64 uses the ready-made libraries. ARM64, and a source build on x64, need Visual Studio (2019/2022/2026) with the C++ workload, plus CMake and Ninja on `PATH`.
  Libraries are built with MSVC and the static CRT (`/MT`).

- **iOS/macOS:** Native Assets bundle the libraries; no extra steps. If you ever see a `*.dylib not found` error, clean the build and reinstall the app to refresh the Native Assets bundle.

---

## Troubleshooting

- **`did not find cmake and ninja on PATH`**
  - The libraries are being built from source; the message says why (for example `prebuilt: false`, or a target without ready-made libraries). Install the tools it names, or remove what asks for a source build.

- **`does not have the checksum this version of imagekit_ffi was published with`**
  - The downloaded file is not the one the package was published with. With `prebuilt_url`, the mirror serves other files. Without it, report it at the issue tracker; `prebuilt: false` builds from source meanwhile.

- **`dlopen failed: library "<name>.so" not found`**
  - Ensure you’re running a device/ABI you built for.
  - Clean/rebuild the app to refresh Native Assets.
  - Don’t manually strip `.so` files from the final APK/AAB.

- **`Duplicate resources` during `:app:mergeDebugJniLibFolders`**
  - Remove any manual copies of `.so` under `android/app/src/main/jniLibs`. Native Assets already places them there.

- **`Image too large`**
  - Every codec refuses images of more than 2^28 pixels (268 MP, which is 1 GiB as RGBA). The check runs on the header, before any memory is allocated: a file of a few bytes can declare 65535 × 65535 pixels.

---

## Performance Tips

- For more than one step on a picture (decode, resize, encode), use [`NativeImage`](#manipulations-nativeimage): a chain of `decode`, `transformRgba` and `encode` copies the pixels into and out of a Dart list at every step.
- `decode` and `encode` return ordinary Dart lists, copied out of native memory once. They are safe to return from `Isolate.run` and from Flutter's `compute`.
- PNG picks its zlib level and strategy from the picture: see [PNG Encode Settings](#png-encode-settings). Avoid `compressionLevel: 9` unless size matters most: it is many times slower for a few percent.
- Measure on your own images with `dart run benchmark/codec_benchmark.dart path/to/image.png`.
- WebP `method: 2` halves the encoding time for about 7 % larger files: see [WebP Encode Settings](#webp-encode-settings).
- For a thumbnail of a JPEG, use `NativeImage.decode(jpeg, minWidth: …)` or `decodeScaled` instead of decoding at full size: the result is 4, 16 or 64 times smaller in memory and comes 10–40 % sooner. Reading the compressed data takes most of the time and is the same at any scale, so the gain is in memory first.
- Prefer JPEG YUV420 planar APIs for camera pipelines.
- Tune JPEG `flags` (`fastDct`/`accurateDct`) to match your quality/speed needs.

---

## Roadmap

- Run the full test suite on Android and iOS. CI runs every codec once, encode and decode, in an app on an Android x86_64 emulator and an iOS simulator; the tests run on macOS, Linux and Windows; nothing has been run on a physical phone yet. A codec you do not need can be left out of the build: see [Configure Native Builds](#configure-native-builds-enabledisable--sources).
- HEIC is not planned: the HEVC patents and the GPL x265 encoder make it a poor fit for an MIT package.

---

## License

MIT License — see [LICENSE](https://github.com/zhukeev/imagekit_ffi/blob/main/LICENSE)

---

## Acknowledgements

- [libjpeg-turbo](https://github.com/libjpeg-turbo/libjpeg-turbo)
- [libpng](https://www.libpng.org/)
- [libwebp & sharpyuv](https://chromium.googlesource.com/webm/libwebp/)
- [giflib](https://giflib.sourceforge.net/) (MIT)
- [libtiff](https://libtiff.gitlab.io/libtiff/) (libtiff licence) and [zlib](https://zlib.net/)
- [libavif](https://github.com/AOMediaCodec/libavif) (BSD-2) and [libaom](https://aomedia.googlesource.com/aom/) (BSD-2 with the AOMedia patent licence)
- [libjxl](https://github.com/libjxl/libjxl) (BSD-3), [highway](https://github.com/google/highway) (Apache-2.0 / BSD-3), [brotli](https://github.com/google/brotli) (MIT), [Little CMS](https://github.com/mm2/Little-CMS) (MIT)
- [qoi.h](https://github.com/phoboslab/qoi) (MIT)
- [stb_image_resize2](https://github.com/nothings/stb_image_resize) (MIT or public domain)
