import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';
import 'package:path/path.dart' as p;

import '../defines/jxl_defines.dart';
import 'lib_builder.dart';

const _logTag = 'jxl';

typedef _Dep = ({String name, String dir, String url, String sha256});

/// libjxl's release archive has no submodules; these are the dependencies
/// it needs, pinned like every other download. They are copied into
/// libjxl's `third_party/` so its own CMake builds them (lcms2 has no CMake
/// build of its own; libjxl compiles it from a file list).
const List<_Dep> _deps = [
  (
    name: 'highway',
    dir: 'highway-1.4.0',
    url:
        'https://github.com/google/highway/releases/download/1.4.0/highway-1.4.0.tar.gz',
    sha256: '36f672ab48ddb3c8555e9e89e16fe400cd7d16c6eb455a1a3d0c146a63ababdc',
  ),
  (
    name: 'brotli',
    dir: 'brotli-1.2.1',
    url: 'https://github.com/google/brotli/archive/refs/tags/v1.2.1.tar.gz',
    sha256: '98d35d11a78dc453aebb7d10c3748f3f73ff78c8267c0dc697b8631f67bf7e8f',
  ),
  (
    name: 'lcms',
    dir: 'lcms2-2.20',
    url:
        'https://github.com/mm2/Little-CMS/releases/download/lcms2.20/lcms2-2.20.tar.gz',
    sha256: '18ff5504fa9cc8a2b1f3591180d90ead16c8a2ea78e530523b46eab70e1ca6b9',
  ),
];

/// libjxl (static, C++) with highway, brotli and lcms2, plus the ik_jxl
/// glue. Tools, viewers, plugins, JNI, sjpeg, OpenEXR and tests are off.
final class JxlBuild extends LibBuilder {
  JxlBuild(super.input, super.output)
    : defines = JxlDefines.fromHooks(input),
      super(logTag: _logTag);

  @override
  final JxlDefines defines;

  @override
  String get assetName => 'src/jxl/jxl.dart';

  @override
  Future<void> runBuild() async {
    final os = input.config.code.targetOS;
    logger.info('$_logTag: libjxl ${defines.version} → $os');
    final root = p.fromUri(input.packageRoot);
    final ws = workspace('jxl');

    final srcDir = await stageSources(
      ws: ws,
      dirName: 'libjxl-${defines.version}',
      vendoredPath: defines.vendoredPath,
      downloadUrl: defines.downloadUrl,
      sha256: defines.downloadSha256,
    );
    await _stageDeps(ws, srcDir);

    final built = await buildStaticForTarget(
      srcDir: srcDir,
      ws: ws,
      versionTag: defines.version,
      androidSdkRoot: defines.androidSdkRoot,
      androidNdkRoot: defines.androidNdkRoot,
      androidApiLevel: defines.androidApiLevel,
      extraDefs: [
        // 32-bit Android builds as Thumb by default, and clang then fails on
        // lcms2's cmsps2.c with "out of range pc-relative fixup value" (NDK
        // r29). ARM mode compiles it.
        if (os == OS.android &&
            input.config.code.targetArchitecture == Architecture.arm)
          '-DANDROID_ARM_MODE=arm',
        '-DBUILD_TESTING=OFF',
        '-DJPEGXL_ENABLE_TOOLS=OFF',
        '-DJPEGXL_ENABLE_DEVTOOLS=OFF',
        '-DJPEGXL_ENABLE_FUZZERS=OFF',
        '-DJPEGXL_ENABLE_DOXYGEN=OFF',
        '-DJPEGXL_ENABLE_MANPAGES=OFF',
        '-DJPEGXL_ENABLE_BENCHMARK=OFF',
        '-DJPEGXL_ENABLE_EXAMPLES=OFF',
        '-DJPEGXL_ENABLE_JNI=OFF',
        '-DJPEGXL_ENABLE_SJPEG=OFF',
        '-DJPEGXL_ENABLE_OPENEXR=OFF',
        '-DJPEGXL_ENABLE_VIEWERS=OFF',
        '-DJPEGXL_ENABLE_PLUGINS=OFF',
        '-DJPEGXL_ENABLE_JPEGLI=OFF',
        '-DJPEGXL_ENABLE_TCMALLOC=OFF',
        '-DJPEGXL_ENABLE_SKCMS=OFF',
        '-DJPEGXL_BUNDLE_LIBPNG=OFF',
        '-DJPEGXL_FORCE_SYSTEM_HWY=OFF',
        '-DJPEGXL_FORCE_SYSTEM_BROTLI=OFF',
        '-DJPEGXL_FORCE_SYSTEM_LCMS2=OFF',
        '-DCMAKE_DISABLE_FIND_PACKAGE_GIF=ON',
        '-DCMAKE_DISABLE_FIND_PACKAGE_JPEG=ON',
        '-DCMAKE_DISABLE_FIND_PACKAGE_PNG=ON',
        '-DCMAKE_DISABLE_FIND_PACKAGE_ZLIB=ON',
        '-DCMAKE_DISABLE_FIND_PACKAGE_OpenEXR=ON',
        '-DCMAKE_DISABLE_FIND_PACKAGE_GTest=ON',
        '-DCMAKE_DISABLE_FIND_PACKAGE_Doxygen=ON',
      ],
    );

    // lcms2 is an internal (not installed) static library of libjxl's build.
    final libDir = built['lib']!;
    final buildDir = p.join(
      p.dirname(p.dirname(built['root']!)),
      'build',
      p.basename(built['root']!),
    );
    final lcmsName = os == OS.windows ? 'lcms2.lib' : 'liblcms2.a';
    final lcms = Directory(buildDir)
        .listSync(recursive: true)
        .whereType<File>()
        .firstWhere(
          (f) => p.basename(f.path) == lcmsName,
          orElse: () =>
              throw StateError('$_logTag: $lcmsName not in $buildDir'),
        );
    await lcms.copy(p.join(libDir, lcmsName));

    final cxx = switch (os) {
      OS.macOS || OS.iOS => ['c++'],
      OS.android => ['c++_static', 'c++abi'],
      OS.linux => ['stdc++'],
      _ => <String>[],
    };
    await CBuilder.library(
      name: '${input.packageName}_jxl',
      assetName: assetName,
      sources: [
        p.join('native', 'jxl', 'ik_jxl.c'),
        p.join('native', 'jxl', 'ik_jxl.h'),
        p.join('native', 'common', 'ik_pixel.h'),
      ],
      includes: [built['include']!, p.join(root, 'native')],
      // Static archives: dependants first for single-pass linkers.
      libraries: [
        'jxl_threads',
        'jxl',
        'jxl_cms',
        'lcms2',
        'hwy',
        'brotlienc',
        'brotlidec',
        'brotlicommon',
        ...cxx,
        if (os == OS.android || os == OS.linux) 'm',
        // highway reports a failed check to the Android log.
        if (os == OS.android) 'log',
        // On Android pthreads are part of libc: there is no libpthread.
        if (os == OS.linux) 'pthread',
      ],
      libraryDirectories: [libDir],
      flags: linkFlags,
      linkModePreference: LinkModePreference.dynamic,
      defines: const {
        'NDEBUG': null,
        'JXL_STATIC_DEFINE': null,
        'JXL_THREADS_STATIC_DEFINE': null,
        'JXL_CMS_STATIC_DEFINE': null,
      },
      optimizationLevel: OptimizationLevel.o3,
    ).run(input: input, output: output, logger: Logger(_logTag));
    logger.info('$_logTag: native build DONE → $os');
  }

  /// Copies the pinned dependencies into `third_party/` once per version
  /// set (copying every time would touch mtimes and rebuild them).
  Future<void> _stageDeps(Directory ws, String srcDir) async {
    final stamp = File(p.join(srcDir, 'third_party', '.ik_deps'));
    final want = _deps.map((d) => '${d.dir}@${d.sha256}').join('\n');
    if (stamp.existsSync() && stamp.readAsStringSync() == want) return;

    for (final d in _deps) {
      final depWs = Directory(p.join(ws.path, 'deps', d.name))
        ..createSync(recursive: true);
      final depSrc = await stageSources(
        ws: depWs,
        dirName: d.dir,
        downloadUrl: d.url,
        sha256: d.sha256,
      );
      final dst = Directory(p.join(srcDir, 'third_party', d.name));
      if (dst.existsSync()) dst.deleteSync(recursive: true);
      dst.createSync(recursive: true);
      await copyTree(Directory(depSrc), dst);
    }
    // libjxl only builds its bundled lcms2 when it looks like a submodule.
    Directory(p.join(srcDir, 'third_party', 'lcms', '.git')).createSync();
    stamp.writeAsStringSync(want);
  }
}
