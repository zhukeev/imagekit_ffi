import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';

import '../helpers/builders/turbo_jpeg_build.dart';
import '../helpers/builders/png_build.dart';
import '../helpers/builders/webp_build.dart';
import '../helpers/builders/glue_build.dart';
import '../helpers/builders/gif_build.dart';
import '../helpers/builders/tiff_build.dart';
import '../helpers/builders/avif_build.dart';
import '../helpers/builders/jxl_build.dart';

Future<void> main(List<String> args) => build(args, (input, output) async {
  hierarchicalLoggingEnabled = true;
  final log = Logger('build');

  log.onRecord.listen((r) => print(r.message));

  final os = input.config.code.targetOS;

  // 1) libjpeg-turbo glue
  final tj = TurboJpegBuild(input, output);

  if (tj.defines.isEnabledForOs(os)) {
    await tj.runBuild();
    log.info('TurboJPEG glue built');
  }

  // 2) libpng glue
  final png = PngBuild(input, output);
  if (png.defines.isEnabledForOs(os)) {
    await png.runBuild();
    log.info('libpng glue built');
  }

  // 3) webp glue
  final webp = WebpBuild(input, output);
  if (webp.defines.isEnabledForOs(os)) {
    await webp.runBuild();
    log.info('webp glue built');
  }

  // 4) giflib (compiled into the glue library)
  final gif = GifBuild(input, output);
  if (gif.defines.isEnabledForOs(os)) {
    await gif.runBuild();
    log.info('gif glue built');
  }

  // 5) libtiff (+ zlib)
  final tiff = TiffBuild(input, output);
  if (tiff.defines.isEnabledForOs(os)) {
    await tiff.runBuild();
    log.info('tiff glue built');
  }

  // 6) libavif (+ libaom)
  final avif = AvifBuild(input, output);
  if (avif.defines.isEnabledForOs(os)) {
    await avif.runBuild();
    log.info('avif glue built');
  }

  // 7) libjxl (+ highway, brotli, lcms2)
  final jxl = JxlBuild(input, output);
  if (jxl.defines.isEnabledForOs(os)) {
    await jxl.runBuild();
    log.info('jxl glue built');
  }

  // 8) codecs that are only our own C code
  for (final glue in [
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
  ]) {
    if (glue.isEnabledFor(os)) {
      await glue.runBuild();
      log.info('${glue.key} glue built');
    }
  }

  // 9) pixel operations: rotate, flip, crop, resize. Always built, whatever
  // user_defines say: `transform` of every codec but JPEG goes through it.
  await GlueBuild(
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
  ).runBuild();
  log.info('ops built');
});
