import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';
import 'package:path/path.dart' as p;

import '../defines/png_defines.dart';
import 'lib_builder.dart';
import 'zlib.dart';

const _logTag = 'libpng';

final class PngBuild extends LibBuilder {
  PngBuild(super.input, super.output)
    : defines = PngDefines.fromHooks(input),
      super(logTag: _logTag);

  final PngDefines defines;

  @override
  Future<void> runBuild() async {
    final os = input.config.code.targetOS;
    logger.info('$_logTag: build start → $os');
    logger.info('$_logTag: version ${defines.version}');
    logger.info('$_logTag: downloadUrl ${defines.downloadUrl}');

    final packageRootPath = p.fromUri(input.packageRoot);
    final ws = Directory(
      p.join(packageRootPath, '.dart_tool', 'native_build', 'libpng'),
    )..createSync(recursive: true);

    // Build zlib first (required dependency for libpng)
    final zlib = await buildZlib(
      ws,
      androidSdkRoot: defines.androidSdkRoot,
      androidNdkRoot: defines.androidNdkRoot,
      androidApiLevel: defines.androidApiLevel,
    );

    final srcDir = await stageSources(
      ws: ws,
      dirName: 'libpng-${defines.version}',
      vendoredPath: defines.vendoredPath,
      downloadUrl: defines.downloadUrl,
      sha256: defines.downloadSha256,
    );

    final built = await buildStaticForTarget(
      srcDir: srcDir,
      ws: ws,
      versionTag: defines.version,
      androidSdkRoot: defines.androidSdkRoot,
      androidNdkRoot: defines.androidNdkRoot,
      androidApiLevel: defines.androidApiLevel,
      extraDefs: [
        '-DPNG_SHARED=OFF',
        '-DPNG_STATIC=ON',
        // Only the static library is used. Left on, the framework is a
        // second full build of libpng on Apple platforms.
        '-DPNG_FRAMEWORK=OFF',
        '-DPNG_TESTS=OFF',
        '-DPNG_TOOLS=OFF',
        // Point to our built (static) zlib
        '-DZLIB_ROOT=${zlib.root}',
        '-DZLIB_INCLUDE_DIR=${zlib.include}',
        '-DZLIB_LIBRARY=${zlib.lib}',
      ],
    );

    final includePaths = <String>[built['include']!, zlib.include];
    final localIncDir = Directory(p.join(packageRootPath, 'native', 'png'));
    if (localIncDir.existsSync()) includePaths.add(localIncDir.path);

    final libraryDirs = <String>[built['lib']!, zlib.libDir];

    // MSVC: libpng static is 'libpng16_static', zlib static is 'zlibstatic'.
    final isWindows = os == OS.windows;
    final pngName = isWindows ? 'libpng16_static' : 'png';
    final zlibName = isWindows ? 'zlibstatic' : 'z';

    // On Windows, use the static CRT (/MT) to match the static libs.
    final cb = CBuilder.library(
      name: '${input.packageName}_png',
      assetName: 'src/png/png_kit.dart',
      sources: [
        p.join('native', 'png', 'ik_png.c'),
        p.join('native', 'png', 'ik_png.h'),
        p.join('native', 'common', 'ik_geometry.h'),
        p.join('native', 'common', 'ik_pixel.h'),
      ],
      includes: includePaths,
      libraries: isWindows
          ? [pngName, zlibName, 'libucrt', 'libvcruntime']
          : [pngName, zlibName],
      libraryDirectories: libraryDirs,
      linkModePreference: LinkModePreference.dynamic,
      flags: isWindows ? ['/MT'] : [],
    );

    await cb.run(input: input, output: output, logger: Logger(_logTag));
    logger.info('$_logTag: native build DONE → $os');
  }
}
