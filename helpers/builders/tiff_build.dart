import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';
import 'package:path/path.dart' as p;

import '../defines/tiff_defines.dart';
import 'lib_builder.dart';
import 'zlib.dart';

const _logTag = 'tiff';

/// libtiff (static) with Deflate (our zlib), LZW and PackBits, plus the
/// ik_tiff glue. Optional codecs are switched off explicitly so CMake never
/// picks up a system/Homebrew library that would not ship with the app.
final class TiffBuild extends LibBuilder {
  TiffBuild(super.input, super.output)
    : defines = TiffDefines.fromHooks(input),
      super(logTag: _logTag);

  final TiffDefines defines;

  @override
  Future<void> runBuild() async {
    final os = input.config.code.targetOS;
    logger.info('$_logTag: libtiff ${defines.version} → $os');
    final root = p.fromUri(input.packageRoot);
    final ws = Directory(p.join(root, '.dart_tool', 'native_build', 'tiff'))
      ..createSync(recursive: true);

    final zlib = await buildZlib(
      ws,
      androidSdkRoot: defines.androidSdkRoot,
      androidNdkRoot: defines.androidNdkRoot,
      androidApiLevel: defines.androidApiLevel,
    );

    final srcDir = await stageSources(
      ws: ws,
      dirName: 'tiff-${defines.version}',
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
        '-Dtiff-tools=OFF',
        '-Dtiff-tests=OFF',
        '-Dtiff-contrib=OFF',
        '-Dtiff-docs=OFF',
        // On iOS libtiff builds tiff.framework by default; -ltiff needs the
        // plain archive.
        '-Dtiff-framework=OFF',
        '-Dtiff-cxx=OFF',
        '-Dzlib=ON',
        '-Dpixarlog=ON',
        '-Dlibdeflate=OFF',
        '-Djpeg=OFF',
        '-Dold-jpeg=OFF',
        '-Djbig=OFF',
        '-Dlerc=OFF',
        '-Dlzma=OFF',
        '-Dzstd=OFF',
        '-Dwebp=OFF',
        '-DCMAKE_DISABLE_FIND_PACKAGE_JPEG=ON',
        '-DCMAKE_DISABLE_FIND_PACKAGE_WebP=ON',
        '-DCMAKE_DISABLE_FIND_PACKAGE_ZSTD=ON',
        '-DCMAKE_DISABLE_FIND_PACKAGE_LibLZMA=ON',
        '-DCMAKE_DISABLE_FIND_PACKAGE_Deflate=ON',
        '-DCMAKE_DISABLE_FIND_PACKAGE_JBIG=ON',
        '-DCMAKE_DISABLE_FIND_PACKAGE_LERC=ON',
        '-DZLIB_ROOT=${zlib.root}',
        '-DZLIB_INCLUDE_DIR=${zlib.include}',
        '-DZLIB_LIBRARY=${zlib.lib}',
      ],
    );

    final libDir = built['lib']!;
    final isWindows = os == OS.windows;
    await CBuilder.library(
      name: '${input.packageName}_tiff',
      assetName: 'src/tiff/tiff.dart',
      sources: [
        p.join('native', 'tiff', 'ik_tiff.c'),
        p.join('native', 'tiff', 'ik_tiff.h'),
        p.join('native', 'common', 'ik_pixel.h'),
      ],
      includes: [built['include']!, zlib.include, p.join(root, 'native')],
      libraries: [
        'tiff',
        isWindows ? p.basenameWithoutExtension(zlib.lib) : 'z',
        if (os == OS.android || os == OS.linux) 'm',
      ],
      libraryDirectories: [libDir, zlib.libDir],
      linkModePreference: LinkModePreference.dynamic,
      defines: const {'NDEBUG': null},
      optimizationLevel: OptimizationLevel.o3,
    ).run(input: input, output: output, logger: Logger(_logTag));
    logger.info('$_logTag: native build DONE → $os');
  }
}
