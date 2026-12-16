## 0.3.0

* **Feature:** Installs without compiling. The build hook downloads ready-made libraries for Android (arm64, armeabi-v7a, x86_64; API 24+), iOS 13+ (device and both simulators), macOS 10.15+ (arm64, x86_64), Linux (x86_64, arm64; glibc 2.34+) and Windows x64, and checks each against the SHA-256 recorded in the package. An app no longer needs CMake, Ninja or a C compiler, and the first build takes seconds instead of minutes per target. Only enabled codecs are downloaded. A file with another checksum stops the build. Without a network, for other targets, and for a library configured with its own `version`, `source`, `tarball_uri`, `sha256` or `android.api_level`, the library is built from source as before; `prebuilt: false` in `user_defines` builds everything from source, `prebuilt_url` names a mirror. See "Installation" in the README.
* **Fix (Android):** PNG and JPEG XL did not load on Android (seen on an API 36 arm64 emulator): `dlopen failed: cannot locate symbol "frexp"` (libpng, not linked with libm) and `"__android_log_write"` (highway in libjxl, not linked with liblog). Every Android library is now linked with `--no-undefined`, so a missing symbol fails the build instead of the app. Found by the first run on an Android emulator.
* **Fix:** The hook built in the package's own directory, which in an app is the pub cache: shared by every app, read-only on some machines, and on Windows reached through a path the build could not create (#10). Build trees now go to the app's `.dart_tool/hooks_runner/shared/imagekit_ffi/build/nb`, or to `build_dir` in `user_defines`.
* **Fix:** Without CMake or Ninja the build stopped with a `ProcessException`. It now says which tool is missing, why the library is built from source, and the command that installs it.
* **Fix (Linux):** A source build on Fedora, RHEL or openSUSE failed with `cannot find -lturbojpeg`: CMake installed the libraries to `lib64`.
* **Fix (AVIF):** A source build for the x86_64 iOS simulator on a machine with `nasm` failed to link: libaom wrote its assembly as ELF objects. The simulator gets libaom's C code.
* **Perf:** The ready-made libraries have SIMD everywhere: libjpeg-turbo on Windows x64 (a source build there gets it when `nasm` is on `PATH`; it was always off) and libaom on x86_64. A source build of libaom for Android x86_64 uses the NDK's own assembler.
* **Build:** Every Android library is checked to be aligned for 16 KB pages.
* **Tooling:** CI builds an app against a read-only copy of the package, without CMake and Ninja and from source, and with the ready-made libraries on Linux, macOS, Windows, an Android emulator and an iOS simulator, where every codec encodes and decodes once. `tool/prebuilt_build.dart`, `tool/prebuilt_manifest.dart`, `tool/native_digest.dart` and `tool/consumer_check.dart` build, record, guard and check the ready-made libraries.

## 0.2.0

* **Fix (memory safety, since 0.1.0):** A result returned from `Isolate.run` or Flutter's `compute` could point at freed memory. In 0.1.0 `decode`, `encode`, `transform` and the animation calls returned lists that were views of native memory, freed by a finalizer. `Isolate.run` and `compute` hand their result over without copying it, and the finalizers of an isolate run when it exits, so the caller was left with a list over freed memory: wrong bytes, or a crash. A result sent through a `SendPort`, or used in the isolate that made it, was not affected. Results are ordinary Dart lists again, copied out of native memory once. The copy takes about 3 ms for 12 MP of RGBA; on an 11.8 MP picture JPEG decode goes from 426 to 387 MP/s, QOI from 239 to 215, BMP from 569 to 491, JPEG XL from 344 to 289, BMP encode from 833 to 677, and PNG, WebP, TIFF and AVIF change by less than 3 %. If you use 0.1.0 with isolates, upgrade.
* **Feature:** `NativeImage`, a decoded picture in native memory. Decode, turn, crop, resize and encode work on one native buffer, and the pixels never become a Dart list on the way. `NativeImage.decode` reads any of the nine formats (a JPEG as RGB, the others as RGBA) and `NativeImage.fromPixels` takes a list in any pixel format. `transform`, `rotate90` / `rotate180` / `rotate270`, `flipHorizontal`, `flipVertical`, `crop`, `resize`, `toGray` and `flatten` change the picture and return it, so they chain; `clone` keeps an original. `encode(ImageFormat)`, `encodeWith(codec)` and `toBytes` give the result. `dispose` frees the memory; a picture that was not disposed is freed by a finalizer that also tells the garbage collector its size. A picture belongs to its isolate: for background work, run the whole chain inside `Isolate.run` and return the encoded bytes. See "Manipulations" in the README.
* **Feature:** `NativeImage.resize({width, height, fit, filter})`, on stb_image_resize2. One side given keeps the proportions; with both, `ResizeFit` is `fill` (stretch), `contain` (fit inside) or `cover` (fill, and cut what sticks out equally on both sides). `ResizeFilter`: `auto` (Mitchell when shrinking, Catmull-Rom when enlarging), `nearest`, `box`, `bilinear`, `bicubic`, `mitchell`. Colours are weighted by alpha, so the colour under transparent pixels does not show at edges. With `auto`, a side that shrinks to a quarter or less is averaged down by a whole factor first and filtered from there, and a fully opaque picture is resized without alpha weights. 11.8 MP RGBA to 512×410 on an Apple M4, one thread: 9.2 ms opaque and 18.4 ms with transparency (one Mitchell pass: 20.2 and 36.2 ms; `package:image` `copyResize`: 43.9 ms). Values are filtered as stored, without converting to linear light.
* **Feature:** `NativeImage.decode` sets a picture upright. It reads the EXIF orientation of a JPEG, a PNG (`eXIf` chunk) and a WebP (`EXIF` chunk) and turns the picture after decoding; a damaged tag means "upright". `autoOrient: false` leaves the pixels as stored and keeps the tag in `orientation` for a later `autoOrient()`. The codecs' own `decode` is unchanged and returns the pixels as stored. JPEG XL was and is turned by libjxl. A TIFF is mirrored or turned upside down by libtiff as its tag says, but not turned by a quarter, and the `irot` / `imir` properties of an AVIF are not applied: both as in 0.1.0.
* **Feature (JPEG):** `NativeImage.decode(bytes, minWidth: …, minHeight: …)` decodes a JPEG at 1/2, 1/4 or 1/8 of its size, the smallest that is still that large, so a thumbnail never builds the full picture. An 11.8 MP JPEG to a 512 px wide JPEG: 23.4 ms, against 34.4 ms decoded at full size and 251 ms with `package:image`.
* **Perf:** `transformRgba` runs in native code. It was a Dart loop over every pixel. 11.8 MP RGBA: `rot90` 86.4 → 11.1 ms, `hflip` 51.8 → 7.8 ms, `rot180` 58.8 → 6.7 ms. Same signature and same result. `transform` of BMP, QOI, GIF, TIFF, AVIF and JPEG XL, which ran that loop, now turns the picture in native memory between decoding and encoding.
* **Breaking:** `transformRgba` throws `ArgumentError` for a width or height that is not positive and for more than 2^28 pixels. It used to return an empty list.
* **Breaking:** `ImageCodecs` is removed, as announced in 0.1.0. Use `ImageFormat.detect(bytes)?.codec()`.
* **Change (PNG):** `XformOptions.gray` in `PngKit.transform` computes the luma as every other gray conversion of the package does, `(77 R + 150 G + 29 B + 128) >> 8`. It was `(299 R + 587 G + 114 B) / 1000`: one level away for half of all colours, never more.
* **Fix (WebP):** `transform` released its pixels with `free()` or `WebPFree()` depending on the path taken. It now always uses the function that matches the allocator.
* **Build:** A tenth native library, `imagekit_ffi_ops`, holds the pixel operations and the resizer. It is always built: `user_defines` cannot turn it off, because `transformRgba`, `transform` of six codecs and `NativeImage` need it.
* **Deps:** stb_image_resize2 2.51 is vendored, pinned by commit and SHA-256. `meta` ^1.16.0 is a new dependency.
* **Tooling:** CI builds every library for Android (arm64, arm, x64) and iOS (device and both simulators); nothing is run on those targets yet. The pixel operations and the EXIF parser run on Linux under AddressSanitizer and UBSan, against per-pixel reference loops and on damaged files. `benchmark/codec_benchmark.dart` takes section names (`codecs`, `jpeg-scale`, `operations`, `transform`, `thumbnail`).

## 0.1.0

* **New formats** (tested on macOS, Linux and Windows; they build for Android and iOS, where they have not been run on a device yet):
  * **AVIF** — `AvifCodec` (libavif 1.4.2 + libaom 3.15.3): decode, encode (`quality` 100 = lossless, 4:4:4/4:2:2/4:2:0, gray, `speed`, `threads`), image sequences.
  * **JPEG XL** — `JxlCodec` (libjxl 0.13.0 with highway, brotli, lcms2): decode, encode (`quality` 100 = lossless, `effort`, `threads`), animation, and lossless JPEG recompression with `fromJpeg` / `toJpeg`.
  * **TIFF** — `TiffCodec` (libtiff 4.7.2 + zlib): first page of any common layout, encode gray/RGB/RGBA with `TiffCompression.none/lzw/deflate/packBits`, `pageCount`.
  * **GIF** — `GifCodec` (giflib 5.2.2): decode and encode, including animation.
  * **BMP** — `BmpCodec`: 1–32-bit, RLE4/RLE8, bitfields; writes 24/32-bit or 8-bit gray.
  * **QOI** — `QoiCodec` (reference `qoi.h`).
  * **Animated WebP** — `WebpKit.decodeAnimation` / `encodeAnimation`.
  * Animated codecs share `AnimatedCodec`, `ImageAnimation` and `AnimationFrame`; `loopCount` is total plays (0 = forever).
* **Feature (JPEG):** `TurboJpeg.decodeScaled` decodes a JPEG straight to 1/2, 1/4 or 1/8 of its width and height (`JpegScale`) and returns the pixels with their size. The full-size picture is never built, so a thumbnail of a 12 MP photo needs 0.75 MB at 1/8 instead of 48 MB, and decoding takes 10–40 % less time (reading the compressed data, most of the work, is the same at any scale). `JpegScale.atLeast` picks the strongest reduction that still leaves a wanted size.
* **Feature (WebP):** `WebpKit` takes encoder settings in its constructor, for `encode`, `encodeAnimation` and the re-encode in `transform`. `method` (0–6, default 4 as before): on photographs 2 takes half the time for about 7 % larger files at equal quality, 0 a third of the time for about 20 %, 6 twice the time for 1–3 % less. `sharpYuv` (lossy): libwebp's sharp RGB → YUV conversion, which keeps the colour of thin coloured detail at 1.5 times the encoding time. `nearLossless` (lossless, 0–100): 60 gives about 63 % of the exact size with no sample changed by more than 2; below 100 the colour under fully transparent pixels is not kept. `lossless`: `true` or `false` picks the mode whatever `subsampling` says. `transform` used to set the sharp-YUV flag where it had no effect; it and lossy animation frames now follow `sharpYuv`. See "WebP Encode Settings" in the README.
* **Feature:** `ImageFormat.detect(bytes)` recognises every supported format and `ImageFormat.codec()` returns a codec for it. `ImageCodecs.forBytes` (JPEG/PNG only) is deprecated.
* **Fix (PNG):** Encoding BGR(A), ABGR, ARGB and the X formats wrote the bytes as RGB(A) (4-byte X formats were read as 3-byte RGB). Decoding to XRGB/XBGR returned RGBX/BGRX.
* **Fix (WebP):** `decode` of an animated file failed; it now returns the first frame. Encoding XRGB/XBGR was rejected; decoding to ABGR and the X formats returned RGBA order. Gray output is now full-range luma like the other codecs (it was WebP's limited-range Y plane).
* **Fix (JPEG):** Encoding gray pixels failed unless `subsampling` was `gray`; gray input now always writes a grayscale JPEG.
* **Fix (JPEG):** `decodeToYuv420` wrote past the end of its planes unless the JPEG was 4:2:0 with an even width and height: TurboJPEG keeps the file's own subsampling and pads the luma plane to an even size. It now returns tightly packed 4:2:0 planes for any YCbCr or grayscale JPEG (other subsamplings are converted; a grayscale file gets neutral chroma, which used to be left unset) and rejects CMYK and RGB-encoded files. `compressFromYuv420Planes` and `compressFromYuv420PlanesPtr` read past the end of the Y plane when the width or height was odd.
* **Fix (JPEG):** `getHeader` and `decode` threw `RangeError` for a 4:4:1 JPEG. The new `Subsampling.s441` covers it (TurboJPEG reports that value since 3.0) and can be used to encode. An exhaustive `switch` over `Subsampling` needs the new case.
* **Breaking (JPEG):** `TurboJpeg.decode` and `encode` default to `PixelFormat.rgba`, like the `ImageCodec` interface and the other codecs (they defaulted to `rgb`). Pass `pixelFormat: PixelFormat.rgb` to keep the old behaviour.
* **Breaking (PNG):** `quality` no longer sets the zlib level (90 meant level 8, which is very slow). Use the new `compressionLevel` (0–9; left out, it is chosen from the picture) and `filters` (`PngFilters`, default adaptive) instead.
* **Breaking (PNG):** Decoding a PNG with transparency to `rgb` or `gray` keeps each pixel's colour and drops its alpha, as every other pixel format and codec does. The pixels used to be blended onto black. `gray` is now BT.601 luma for PNG too: pure red decodes to 77, where libpng's own conversion gave 126.
* **Fix (PNG):** The encoder passed `0x1F` as "all filters". libpng's `PNG_ALL_FILTERS` is `0xF8`, so adaptive filtering never ran. It now does, which gives smaller files at the same level.
* **Fix (PNG):** A 16-bit PNG with no gAMA or sRGB chunk is read as sRGB, the way browsers and most decoders read it. libpng's default takes such samples as linear light, which brightened the picture: a sample of 0x8000 decoded to 186 instead of 128.
* **Fix (WebP):** Lossless encoding (`subsampling: Subsampling.s444`) was not lossless: pixels were imported as YUV 4:2:0 before the lossless encoder ran. They are now imported as ARGB, with `exact` set so RGB under transparent pixels is kept too. `quality` is ignored in this mode: it used to set libwebp's near-lossless level, and anything under 100 (the default is 90) let the encoder alter pixels, noisy images above all.
* **Fix (WebP):** `transform` used its own op and crop numbering, so `rot90` flipped vertically and `XformOptions.crop` was ignored. It now uses the Dart `TransformOp`/`XformOptions` values, and lossless sources stay lossless instead of being re-encoded at lossy quality 90.
* **Perf:** Decode and encode results wrap native memory with a finalizer instead of being copied into Dart. Decoders read the header from the same native copy of the input instead of copying it twice. Inputs are copied without zero-filling first. On an 850×566 photo: JPEG decode 271 → 776 MP/s, JPEG encode 353 → 517 MP/s, PNG encode (default settings) 0.6 → 2.9 MP/s.
* **Perf (PNG):** With `compressionLevel` and `strategy` left out, `encode` picks both from the picture. It compresses a few rows in several ways first: Huffman-only or RLE coding where that comes out no larger than deflate (photographs), deflate at level 4 elsewhere, and level 6 where level 4 would cost over 12 % (smooth shading, text) or the picture is under 128 pixels on a side. On an 850×566 photo: 2.7 → 24 MP/s at 93 % of the level 6 size. Over 165 pictures, each as RGBA, RGB and gray: 1.7 times faster than level 6 on average (2.5 times on the real pictures among them), files 101 % of the level 6 size and 120 % at most. A file coded with Huffman or RLE decodes 10–20 % slower; `strategy: PngStrategy.deflate` avoids that. An explicit `compressionLevel` is written as before, with nothing sampled. The new `PngStrategy` (`deflate`, `filtered`, `rle`, `huffman`) sets the strategy by hand, and `benchmark/png_settings.dart` compares the settings on your own pictures. See "PNG Encode Settings" in the README.
* **Perf (PNG):** `transform` encodes once, with the same settings chosen from the picture. It used to encode twice at level 6, the first time only to learn the size. 1.8 to 13 times faster: 359 → 27 ms on the photo, 78 → 29 ms on a 1280×800 screenshot.
* **Perf (macOS arm64):** libjpeg-turbo is built with `-falign-functions=64`. The same machine code ran 2–4 % faster or slower depending on where its functions landed within a 64-byte cache line, and that changed with any edit of the glue code linked in front of it. The JPEG library grows by 33 KB.
* **Security (PNG):** libpng 1.6.43 → 1.6.59. The releases in between fix memory-safety bugs in code this library runs on untrusted files: the simplified read and write API (CVE-2025-64720, CVE-2025-65018, CVE-2025-66293, CVE-2026-22801), palette handling, including the ARM Neon palette expansion (CVE-2026-33416, CVE-2026-33636), and compressed ancillary chunks (CVE-2026-46675).
* **Security (JPEG, PNG):** Images of more than 2^28 pixels (268 MP, 1 GiB as RGBA) are refused from the header by `getHeader`, `decode` and `transform`, as the newer codecs already do. A header can declare 65535 × 65535 pixels in a file of a few bytes, and decoding allocated whatever it said. Encoding has the same limit, for WebP too.
* **Security (JPEG, PNG, WebP):** `encode` checks its arguments before the native encoder sees them. A `pitchBytes` shorter than a row made the encoder read past the end of the pixel data; that and a size that is not positive now throw `ArgumentError`, as in the newer codecs.
* **Deps:** libwebp 1.4.0 → 1.6.0. Lossy files are the same size at the same quality and encode 2–5 % faster (12 MP at quality 90: 787 → 770 ms). Lossless files are within 0.03 % at the same speed, except at methods 5 and 6, which now take 1.6 times as long for files 0.5 % smaller.
* **Deps:** `hooks` / `code_assets` ^2.2.0 and `native_toolchain_c` ^0.19.6. The unused `http` dependency is removed.
* **Fix (macOS/iOS):** The CMake deployment target keeps the minor version (for example `10.15`) instead of rounding down to `.0`.
* **Fix (Windows):** `vcvarsall.bat` runs inside the hooks' restricted environment. Its arguments are no longer quoted, and the variables it needs (`COMSPEC`, `PATHEXT`, `ProgramFiles*`) are restored.
* **Removed:** The unused `loadImageKitLib` helper. Libraries are loaded through native assets (`@Native`).
* **Tooling:** CI runs format, analyze, pana and tests on Linux, macOS and Windows. Version tags publish to pub.dev automatically. `benchmark/codec_benchmark.dart` measures encode/decode throughput, with WebP at methods 4, 2 and 0 and JPEG decoding at each scale.

## 0.0.8

* **Fix (Windows):** Native builds now work on Windows. They use MSVC from the Visual Studio developer environment (found through the hook input, vswhere, or known install paths, including VS 2026) and the static CRT (`/MT`) throughout. x64 and ARM64 targets are supported.
* **Fix (Windows):** The WebP glue DLL is built for the *target* OS and architecture (`/MACHINE` follows the target), not the host, so Android builds on a Windows machine no longer produce a Windows DLL.
* **Fix (WebP):** The `ik_webp_encode_from_pixels_ex` prototype now matches its definition (`int32_t quality`), and `IK_EXPORT` was added for Windows symbol export.
* **Fix (WebP):** Restored `-lm` on Android/Linux and the `vendored` source support.
* **Feature (PNG):** zlib 1.3.1 is built from source (GitHub release, SHA-256 pinned) and linked statically, so the PNG library no longer depends on a shared `libz` at runtime.
* **Feature:** Downloaded tarballs are checked against their SHA-256. The default upstream releases are pinned; custom URLs can set `sha256` / `tarball_sha256`. Sources already staged on disk are re-staged when the URL or digest changes.
* **Feature:** New `android.api_level` user-define (21–40). By default, libraries now target the app's `minSdk` (the hook's `targetNdkApi`) instead of a hard-coded 21. Build directories are keyed by API level.
* **Feature (JPEG):** `TurboJpeg.compressFromYuv420PlanesPtr` encodes from native planes with strides (zero-copy). Pointers, dimensions and strides are validated.
* **Fix:** `tarball_uri` is honoured for every library (it was ignored for JPEG and PNG). macOS libraries use the hook's deployment target. Downloads close their HTTP client, and tar extraction rejects paths outside the target directory.
* **Fix:** `enabled` also accepts `enable`, and `png` is accepted as an alias for `libpng` (matching what the README used to document).
* **Docs:** The README now documents integrity checks, `android.api_level`, Windows requirements and the zero-copy YUV API.
* **Tests:** Re-enabled the test suite with codec round-trip and build-configuration tests.
* **Deps:** `hooks` / `code_assets` ^1.0.0, Dart SDK ^3.10.1, `lints` ^6.0.0, `crypto` added.

## 0.0.7

* Feature: Added `skip_platform` user-define flag to skip building specific targets (android/ios/macos/linux/windows).
* Docs: Documented the new flag in README.

## 0.0.6

* REFACTOR: Moved build helpers to a dedicated 'helpers' directory for better project structure.

## 0.0.5

* **BREAKING CHANGE:** Major rewrite to use Flutter's Native Assets feature.
* **BREAKING CHANGE:** Complete API overhaul. The plugin now exposes `ImageCodec` implementations for different formats.
* **Feature:** Added support for PNG (`PngKit`) and WebP (`WebpKit`).
* **Feature:** Added lossless transforms for JPEG (`rotate`, `flip`, `crop`).
* **Improvement:** Simplified project structure and build process.

## 0.0.4

* use jpg instead png

## 0.0.3

* added rotation

## 0.0.2

* **Feature:** Switched all image output formats from JPEG to **PNG**.
  * `convertBgra8888ToJpeg` is replaced by `convertBgraToPngBuffer`.
  * `convertYuv420ToJpeg` is replaced by `convertYuv420ToPngBuffer`.
  * `convertNv21ToJpeg` is replaced by `convertNv21ToPngBuffer`.
* **Feature:** All image conversion methods now return the encoded image data as a `Uint8List` (byte buffer) directly to Dart, instead of writing to a file.
* **Improvement:** Added native C implementations for YUV420 and NV21 to RGBA conversion, facilitating direct PNG encoding from camera stream formats.
* **Documentation:** Updated `README.md` to accurately reflect the new PNG focus, buffer output, and current feature set.
* **Clarification:** Explicitly noted that PNG decoding (`convertPngToRgba`) remains a placeholder and requires a dedicated decoding library.

## 0.0.1

* TODO: Describe initial release.
