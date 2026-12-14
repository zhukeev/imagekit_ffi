import 'package:imagekit_ffi/imagekit_ffi.dart';

import 'support/conformance.dart';

/// The shared checks for the codecs that predate them.
void main() {
  codecConformance('png', PngKit.new);
  // Default WebP encode is lossy (Subsampling.y420, quality 90).
  codecConformance('webp', WebpKit.new, lossless: false, tolerance: 6);
  codecConformance('jpeg', TurboJpeg.new, lossless: false, tolerance: 4);
}
