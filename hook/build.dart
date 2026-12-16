import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';

import '../helpers/builders/avif_build.dart';
import '../helpers/builders/gif_build.dart';
import '../helpers/builders/glue_build.dart';
import '../helpers/builders/jxl_build.dart';
import '../helpers/builders/lib_builder.dart';
import '../helpers/builders/png_build.dart';
import '../helpers/builders/tiff_build.dart';
import '../helpers/builders/turbo_jpeg_build.dart';
import '../helpers/builders/webp_build.dart';
import '../helpers/prebuilt.dart';

Future<void> main(List<String> args) => build(args, (input, output) async {
  hierarchicalLoggingEnabled = true;
  final log = Logger('build');

  log.onRecord.listen((r) => print(r.message));

  final os = input.config.code.targetOS;

  // Third-party libraries behind our glue code, built with CMake.
  final thirdParty = <LibBuilder>[
    TurboJpegBuild(input, output), // libjpeg-turbo
    PngBuild(input, output), // libpng
    WebpBuild(input, output), // libwebp
    GifBuild(input, output), // giflib, compiled into the glue library
    TiffBuild(input, output), // libtiff (+ zlib)
    AvifBuild(input, output), // libavif (+ libaom)
    JxlBuild(input, output), // libjxl (+ highway, brotli, lcms2)
  ].where((lib) => lib.defines.isEnabledForOs(os)).toList();

  final ownCode = [
    // Codecs that are only our own C code.
    for (final codec in [
      GlueBuild(
        input,
        output,
        key: 'bmp',
        assetName: 'src/bmp/bmp.dart',
        sources: ['native/bmp/ik_bmp.c'],
        headers: ['native/bmp/ik_bmp.h', 'native/common/ik_pixel.h'],
      ),
      GlueBuild(
        input,
        output,
        key: 'qoi',
        assetName: 'src/qoi/qoi.dart',
        sources: ['native/qoi/ik_qoi.c'],
        headers: [
          'native/qoi/ik_qoi.h',
          'native/qoi/third_party/qoi.h',
          'native/common/ik_pixel.h',
        ],
      ),
    ])
      if (codec.isEnabledFor(os)) codec,
    // Pixel operations: rotate, flip, crop, resize. Always there, whatever
    // user_defines say: `transform` of every codec but JPEG goes through it.
    GlueBuild(
      input,
      output,
      key: 'ops',
      assetName: 'src/ops/ops.dart',
      sources: ['native/ops/ik_ops.c', 'native/ops/ik_orientation.c'],
      headers: [
        'native/ops/ik_ops.h',
        'native/ops/third_party/stb_image_resize2.h',
        'native/common/ik_pixel.h',
        'native/common/ik_geometry.h',
      ],
      flags: [
        // The resizer gives the same pixels on every platform only when a
        // multiply and an add are not fused into one instruction. MSVC does
        // not fuse them by default.
        if (os != OS.windows) '-ffp-contract=off',
      ],
      libraries: [if (os == OS.android || os == OS.linux) 'm'],
    ),
  ];

  // Ready-made libraries first: with them an app builds without CMake,
  // Ninja or a C compiler. The downloads run side by side; what has no
  // ready-made library, or is asked for in another version, is built from
  // source below.
  final prebuilt = Prebuilt(input, output, logger: log);
  final ready = await Future.wait([
    for (final lib in thirdParty)
      prebuilt.fetch(lib.assetName, stock: lib.defines.isStock),
    for (final glue in ownCode) prebuilt.fetch(glue.assetName),
  ]);

  var at = 0;
  for (final lib in thirdParty) {
    final file = ready[at++];
    if (file != null) {
      prebuilt.bundle(lib.assetName, file);
      continue;
    }
    lib.whySource = prebuilt.reasons[lib.assetName];
    await lib.runBuild();
    log.info('${lib.assetName} built');
  }
  for (final glue in ownCode) {
    final file = ready[at++];
    if (file != null) {
      prebuilt.bundle(glue.assetName, file);
      continue;
    }
    await glue.runBuild();
    log.info('${glue.key} built');
  }
});
