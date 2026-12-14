import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:path/path.dart' as p;

import 'lib_builder.dart';

const _zlibVersion = '1.3.1';

/// GitHub release asset (zlib.net only keeps the latest release at its root).
const _zlibUrl =
    'https://github.com/madler/zlib/releases/download/v$_zlibVersion/zlib-$_zlibVersion.tar.gz';

/// SHA-256 of zlib-1.3.1.tar.gz (upstream release artifact).
const _zlibSha256 =
    '9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23';

typedef ZlibPaths = ({String root, String include, String lib, String libDir});

/// Static zlib, shared by the libraries that need it (libpng, libtiff).
/// Each caller builds it in its own workspace, so every glue library links
/// its own copy and nothing depends on a system zlib.
extension ZlibBuild on LibBuilder {
  /// Builds zlib (static) for the current target and returns its paths.
  ///
  /// CMake is re-run every time (incremental), and the install dir returned
  /// by the build helper is used as-is, so different targets/arches never
  /// pick up each other's zlib.
  Future<ZlibPaths> buildZlib(
    Directory ws, {
    String? androidSdkRoot,
    String? androidNdkRoot,
    int? androidApiLevel,
  }) async {
    logger.info('zlib: building zlib $_zlibVersion');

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
      androidSdkRoot: androidSdkRoot,
      androidNdkRoot: androidNdkRoot,
      androidApiLevel: androidApiLevel,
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
          'zlib: zlib library not found in $libDir (tried zlibstatic.lib, zlib.lib).',
        ),
      );
    } else {
      libPath = p.join(libDir, 'libz.a');
      if (!File(libPath).existsSync()) {
        throw StateError('zlib: zlib static library not found at $libPath.');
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

    logger.info('zlib: zlib built at ${paths['root']}');
    return (
      root: paths['root']!,
      include: paths['include']!,
      lib: libPath,
      libDir: libDir,
    );
  }
}
