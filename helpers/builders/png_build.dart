import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';
import 'package:path/path.dart' as p;

import '../defines/png_defines.dart';
import 'lib_builder.dart';

const _logTag = 'libpng';
const _zlibVersion = '1.3.1';

/// GitHub release asset (zlib.net only keeps the latest release at its root).
const _zlibUrl =
    'https://github.com/madler/zlib/releases/download/v$_zlibVersion/zlib-$_zlibVersion.tar.gz';

/// SHA-256 of zlib-1.3.1.tar.gz (upstream release artifact).
const _zlibSha256 =
    '9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23';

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
    final zlib = await _buildZlib(ws);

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
        '-DPNG_TESTS=OFF',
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
      sources: [p.join('native', 'png', 'ik_png.c')],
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

  /// Builds zlib (static) for the current target and returns its paths.
  ///
  /// CMake is re-run every time (incremental), and the install dir returned
  /// by the build helper is used as-is, so different targets/arches never
  /// pick up each other's zlib.
  Future<({String root, String include, String lib, String libDir})> _buildZlib(
    Directory ws,
  ) async {
    logger.info('$_logTag: building zlib $_zlibVersion');

    final zlibWs = Directory(p.join(ws.path, 'zlib'))
      ..createSync(recursive: true);
    final zlibSrcDir = await stageSources(
      ws: zlibWs,
      dirName: 'zlib-$_zlibVersion',
      downloadUrl: _zlibUrl,
      sha256: _zlibSha256,
    );

    final os = input.config.code.targetOS;
    final paths = await buildStaticForTarget(
      srcDir: zlibSrcDir,
      ws: zlibWs,
      versionTag: _zlibVersion,
      androidSdkRoot: defines.androidSdkRoot,
      androidNdkRoot: defines.androidNdkRoot,
      androidApiLevel: defines.androidApiLevel,
      extraDefs: const ['-DZLIB_BUILD_EXAMPLES=OFF'],
    );

    final libDir = paths['lib']!;
    final String libPath;
    if (os == OS.windows) {
      final candidates = [
        'zlibstatic.lib',
        'zlib.lib',
      ].map((n) => p.join(libDir, n));
      libPath = candidates.firstWhere(
        (c) => File(c).existsSync(),
        orElse: () => throw StateError(
          '$_logTag: zlib library not found in $libDir (tried zlibstatic.lib, zlib.lib).',
        ),
      );
    } else {
      libPath = p.join(libDir, 'libz.a');
      if (!File(libPath).existsSync()) {
        throw StateError(
          '$_logTag: zlib static library not found at $libPath.',
        );
      }
      // zlib's CMake always installs a shared libz next to libz.a. Remove it
      // so `-lz` resolves to the static archive instead of a dylib/so that
      // points into .dart_tool and would not be bundled with the app.
      for (final e in Directory(libDir).listSync(followLinks: false)) {
        final name = p.basename(e.path);
        if (name.startsWith('libz.so') ||
            (name.startsWith('libz.') && name.endsWith('.dylib'))) {
          e.deleteSync();
        }
      }
    }

    logger.info('$_logTag: zlib built at ${paths['root']}');
    return (
      root: paths['root']!,
      include: paths['include']!,
      lib: libPath,
      libDir: libDir,
    );
  }
}
