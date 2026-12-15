import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';
import 'package:path/path.dart' as p;

import '../defines/gif_defines.dart';
import 'lib_builder.dart';

const _logTag = 'gif';

/// giflib's library sources (its tools and tests are not built). giflib has
/// no CMake build, and these few files compile anywhere, so they go straight
/// into the glue library with CBuilder.
///
/// `gif_font.c` (text drawing, which nothing here calls) is left out: it uses
/// `strtok_r`, which MSVC's C library does not have.
const _giflibSources = [
  'dgif_lib.c',
  'egif_lib.c',
  'gifalloc.c',
  'gif_err.c',
  'gif_hash.c',
  'openbsd-reallocarray.c',
  'quantize.c',
];

final class GifBuild extends LibBuilder {
  GifBuild(super.input, super.output)
    : defines = GifDefines.fromHooks(input),
      super(logTag: _logTag);

  final GifDefines defines;

  @override
  Future<void> runBuild() async {
    logger.info('$_logTag: giflib ${defines.version} → ${defines.downloadUrl}');
    final root = p.fromUri(input.packageRoot);
    final ws = Directory(p.join(root, '.dart_tool', 'native_build', 'gif'))
      ..createSync(recursive: true);

    final srcDir = await stageSources(
      ws: ws,
      dirName: 'giflib-${defines.version}',
      vendoredPath: defines.vendoredPath,
      downloadUrl: defines.downloadUrl,
      sha256: defines.downloadSha256,
    );

    await CBuilder.library(
      name: '${input.packageName}_gif',
      assetName: 'src/gif/gif.dart',
      sources: [
        p.join('native', 'gif', 'ik_gif.c'),
        p.join('native', 'gif', 'ik_gif.h'),
        p.join('native', 'common', 'ik_pixel.h'),
        for (final f in _giflibSources) p.join(srcDir, f),
      ],
      includes: [srcDir, p.join(root, 'native')],
      linkModePreference: LinkModePreference.dynamic,
      defines: const {'NDEBUG': null},
      optimizationLevel: OptimizationLevel.o3,
    ).run(input: input, output: output, logger: Logger(_logTag));
    logger.info('$_logTag: native build DONE');
  }
}
