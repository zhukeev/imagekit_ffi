import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';
import 'package:path/path.dart' as p;

import '../defines/tj_defines.dart';
import 'lib_builder.dart';

const _logTag = 'turbo_jpeg';

final class TurboJpegBuild extends LibBuilder {
  TurboJpegBuild(super.input, super.output)
    : defines = TJDefines.fromHooks(input),
      super(logTag: _logTag);

  @override
  final TJDefines defines;

  @override
  String get assetName => 'src/jpeg/turbo_jpeg.dart';

  @override
  Future<void> runBuild() async {
    logger.info('$_logTag: build start → ${input.config.code.targetOS}');
    logger.info('$_logTag: version ${defines.version}');
    logger.info('$_logTag: downloadUrl ${defines.downloadUrl}');

    final packageRootPath = p.fromUri(input.packageRoot);
    final ws = workspace('turbo_jpeg');

    final srcDir = await stageSources(
      ws: ws,
      dirName: 'libjpeg-turbo-${defines.version}',
      vendoredPath: defines.vendoredPath,
      downloadUrl: defines.downloadUrl,
      sha256: defines.downloadSha256,
    );

    // On Apple silicon the same libjpeg-turbo machine code runs 2-4 % faster
    // or slower depending on where its functions start within a 64-byte cache
    // line. Unaligned, that moves whenever the glue linked in front of the
    // library changes size.
    final alignFunctions =
        input.config.code.targetOS == OS.macOS &&
        input.config.code.targetArchitecture == Architecture.arm64;

    final built = await buildStaticForTarget(
      srcDir: srcDir,
      ws: ws,
      versionTag: defines.version,
      extraDefs: [if (alignFunctions) '-DCMAKE_C_FLAGS=-falign-functions=64'],
      androidSdkRoot: defines.androidSdkRoot,
      androidNdkRoot: defines.androidNdkRoot,
      androidApiLevel: defines.androidApiLevel,
      // On Windows x64 the SIMD code is assembled by nasm, which a Windows
      // machine seldom has: without it, plain C. The ready-made libraries
      // are built with nasm and are checked to carry the SIMD code.
      windowsExtraDefs: [
        if (input.config.code.targetArchitecture != Architecture.x64 ||
            which('nasm', Platform.environment) == 'nasm')
          '-DWITH_SIMD=OFF',
      ],
    );

    final includePaths = <String>[built['include']!];
    final localIncDir = Directory(p.join(packageRootPath, 'native', 'jpeg'));
    if (localIncDir.existsSync()) includePaths.add(localIncDir.path);

    final libraryDirs = <String>[built['lib']!];

    // On Windows with MSVC-like compilers, libjpeg-turbo names the static library 'turbojpeg-static'
    final libName = input.config.code.targetOS == OS.windows
        ? 'turbojpeg-static'
        : 'turbojpeg';

    // On Windows, we need to use static CRT (/MT) to match the static libs
    final windowsFlags = <String>['/MT'];
    final windowsLibs = <String>[libName, 'libucrt', 'libvcruntime'];

    final cb = CBuilder.library(
      name: '${input.packageName}_turbo_jpeg',
      assetName: assetName,
      sources: [
        p.join('native', 'jpeg', 'turbo_jpeg.c'),
        p.join('native', 'jpeg', 'turbo_jpeg.h'),
        p.join('native', 'common', 'ik_pixel.h'),
      ],
      includes: includePaths,
      libraries: input.config.code.targetOS == OS.windows
          ? windowsLibs
          : [libName],
      libraryDirectories: libraryDirs,
      linkModePreference: LinkModePreference.dynamic,
      flags: input.config.code.targetOS == OS.windows
          ? windowsFlags
          : linkFlags,
    );

    await cb.run(input: input, output: output, logger: Logger(_logTag));
    logger.info('$_logTag: native build DONE → ${input.config.code.targetOS}');
  }
}
