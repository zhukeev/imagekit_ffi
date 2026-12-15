# imagekit_ffi

High-performance image codecs for Flutter/Dart via Native Assets + FFI.  
Encode and decode **JPEG**, **PNG**, **WebP**, **GIF**, **AVIF**, **JPEG XL**, **TIFF**, **BMP** and **QOI**, with animation for WebP, GIF, AVIF and JPEG XL. All native libraries are built from pinned sources. Works on Android, iOS, macOS, Windows, and Linux.

> SDK constraint: `>=3.9.0 <4.0.0`

---

## Highlights

- **JPEG (libjpeg-turbo):**
  - Read header (size, subsampling, colorspace)
  - Decode → RGB/BGR/RGBA/BGRA/ARGB/ABGR/GRAY
  - Encode from interleaved RGB(A) with quality + subsampling control
  - YUV420 planar helpers (decode to planes / encode from planes)
  - **Lossless transforms** (rotate/flip/transpose/transverse, crop) in JPEG domain

- **PNG (libpng):**
  - Read header
  - Decode/encode interleaved RGB(A), BGR(A), GRAY

- **WebP (libwebp + sharpyuv):**
  - Read header
  - Decode → RGB(A)/BGR(A)/GRAY
  - Encode lossy/lossless; optional “near-lossless” when approximating 4:4:4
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

// PNG is lossless, so `quality` is ignored. Trade speed for size instead:
final fastPng = png.encode(
  pngRgba, width, height,
  compressionLevel: 1, // zlib 0..9, default 6
  filters: PngFilters.sub, // default PngFilters.adaptive
);

// WebP header + encode:
final webp = WebpKit();
final wHeader = webp.getHeader(webpBytes);
final webpOut = webp.encode(
  rgba, width, height,
  pixelFormat: PixelFormat.rgba,
  subsampling: Subsampling.y420, // treated as 4:2:0 (lossy) or 4:4:4 via lossless/near-lossless
  quality: 90,
);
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
              url: "https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.4.0.tar.gz"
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
            url: "https://mirror.example.com/libwebp-1.4.0.tar.gz"
            sha256: "61f873ec69e3be1b99535634340d5bde750b2e4447caa1db9f61be3fd49ab1e5"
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

- Decode and encode results are returned without copying: they wrap native memory that is freed when the list is garbage collected.
- For PNG, `compressionLevel: 1`–`3` encodes several times faster than the default 6 for files about 10–20 % larger. Avoid 9 unless size matters most: it is many times slower for a few percent.
- Measure on your own images with `dart run benchmark/codec_benchmark.dart path/to/image.png`.
- Prefer JPEG YUV420 planar APIs for camera pipelines.
- Tune JPEG `flags` (`fastDct`/`accurateDct`) to match your quality/speed needs.
- For WebP, `use_sharp_yuv` is enabled in the plugin for better chroma quality.

---

## Roadmap

- Native builds of the new formats on Windows, Linux, Android and iOS (developed and tested on macOS first).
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
