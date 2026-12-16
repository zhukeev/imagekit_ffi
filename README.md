# imagekit_ffi

High-performance image codecs for Flutter/Dart via Native Assets + FFI.  
Encode and decode **JPEG**, **PNG**, **WebP**, **GIF**, **AVIF**, **JPEG XL**, **TIFF**, **BMP** and **QOI**, with animation for WebP, GIF, AVIF and JPEG XL. All native libraries are built from pinned sources. Works on Android, iOS, macOS, Windows, and Linux.

> SDK constraint: `>=3.9.0 <4.0.0`

---

## Highlights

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

Nothing else is required for typical apps. The plugin builds and bundles the native libraries for your targets using Flutter’s Native Assets.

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
void convert(ImageCodec fromCodec, ImageCodec toCodec, List<int> bytes, String outPath) {
  final header = fromCodec.getHeader(bytes as Uint8List);
  final rgb = fromCodec.decode(bytes as Uint8List, pixelFormat: PixelFormat.rgba);
  final out = toCodec.encode(rgb, header.width, header.height, pixelFormat: PixelFormat.rgba);
  File(outPath).writeAsBytesSync(out);
}
```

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

- **Windows:** Requires Visual Studio (2019/2022/2026) with the C++ workload, plus CMake and Ninja on `PATH`.
  Libraries are built with MSVC and the static CRT (`/MT`); x64 and ARM64 targets are supported.

- **iOS/macOS:** Native Assets bundle the libraries; no extra steps. If you ever see a `*.dylib not found` error, clean the build and reinstall the app to refresh the Native Assets bundle.

---

## Troubleshooting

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

- `decode` and `encode` return ordinary Dart lists, copied out of native memory once. They are safe to return from `Isolate.run` and from Flutter's `compute`.
- PNG picks its zlib level and strategy from the picture: see [PNG Encode Settings](#png-encode-settings). Avoid `compressionLevel: 9` unless size matters most: it is many times slower for a few percent.
- Measure on your own images with `dart run benchmark/codec_benchmark.dart path/to/image.png`.
- WebP `method: 2` halves the encoding time for about 7 % larger files: see [WebP Encode Settings](#webp-encode-settings).
- For a thumbnail of a JPEG, use `decodeScaled` instead of decoding at full size: the result is 4, 16 or 64 times smaller in memory and comes 10–40 % sooner. Reading the compressed data takes most of the time and is the same at any scale, so the gain is in memory first.
- Prefer JPEG YUV420 planar APIs for camera pipelines.
- Tune JPEG `flags` (`fastDct`/`accurateDct`) to match your quality/speed needs.

---

## Roadmap

- Run the test suite on Android and iOS. Every library builds for both (arm64, armeabi-v7a and x86_64 on Android; device and simulator on iOS), and the tests run on macOS, Linux and Windows; GIF, TIFF, AVIF, JPEG XL, BMP and QOI have not been run on a phone yet. A codec you do not need can be left out of the build: see [Configure Native Builds](#configure-native-builds-enabledisable--sources).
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
