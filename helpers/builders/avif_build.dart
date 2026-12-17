import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';
import 'package:path/path.dart' as p;

import '../defines/avif_defines.dart';
import 'lib_builder.dart';

const _logTag = 'avif';

const _aomVersion = '3.15.3';

/// Official release tarball (aomedia.org links to this bucket).
const _aomUrl =
    'https://storage.googleapis.com/aom-releases/libaom-$_aomVersion.tar.gz';

/// SHA-256 of libaom-3.15.3.tar.gz.
const _aomSha256 =
    '12c01dc731ed7b5a999e28120b45bf58a002ba3435a4ba2cfbc1e084a27c9c04';

/// libavif (static) with libaom for both encoding and decoding, plus the
/// ik_avif glue. Every optional dependency is off so nothing from the system
/// or Homebrew ends up linked.
final class AvifBuild extends LibBuilder {
  AvifBuild(super.input, super.output)
    : defines = AvifDefines.fromHooks(input),
      super(logTag: _logTag);

  @override
  final AvifDefines defines;

  @override
  String get assetName => 'src/avif/avif.dart';

  @override
  Future<void> runBuild() async {
    final os = input.config.code.targetOS;
    logger.info('$_logTag: libavif ${defines.version} → $os');
    final root = p.fromUri(input.packageRoot);
    final ws = workspace('avif');

    final aom = await _buildAom(ws);

    final avifWs = Directory(p.join(ws.path, 'libavif'))
      ..createSync(recursive: true);
    final srcDir = await stageSources(
      ws: avifWs,
      dirName: 'libavif-${defines.version}',
      vendoredPath: defines.vendoredPath,
      downloadUrl: defines.downloadUrl,
      sha256: defines.downloadSha256,
    );
    final built = await buildStaticForTarget(
      srcDir: srcDir,
      ws: avifWs,
      versionTag: defines.version,
      androidSdkRoot: defines.androidSdkRoot,
      androidNdkRoot: defines.androidNdkRoot,
      androidApiLevel: defines.androidApiLevel,
      extraDefs: [
        '-DAVIF_CODEC_AOM=SYSTEM',
        '-DAVIF_CODEC_AOM_ENCODE=ON',
        '-DAVIF_CODEC_AOM_DECODE=ON',
        '-DAOM_INCLUDE_DIR=${aom.include}',
        '-DAOM_LIBRARY=${aom.lib}',
        '-DAVIF_LIBYUV=OFF',
        '-DAVIF_LIBSHARPYUV=OFF',
        '-DAVIF_LIBXML2=OFF',
        '-DAVIF_JPEG=OFF',
        '-DAVIF_ZLIBPNG=OFF',
        '-DAVIF_BUILD_APPS=OFF',
        '-DAVIF_BUILD_TESTS=OFF',
        '-DAVIF_BUILD_EXAMPLES=OFF',
        '-DAVIF_BUILD_MAN_PAGES=OFF',
        // Keep pkg-config from finding a system aom's static deps.
        '-DCMAKE_DISABLE_FIND_PACKAGE_PkgConfig=ON',
      ],
    );

    final isWindows = os == OS.windows;
    await CBuilder.library(
      name: '${input.packageName}_avif',
      assetName: assetName,
      sources: [
        p.join('native', 'avif', 'ik_avif.c'),
        p.join('native', 'avif', 'ik_avif.h'),
        p.join('native', 'common', 'ik_pixel.h'),
      ],
      includes: [built['include']!, p.join(root, 'native')],
      libraries: [
        'avif',
        isWindows ? p.basenameWithoutExtension(aom.lib) : 'aom',
        if (os == OS.android || os == OS.linux) 'm',
        // On Android pthreads are part of libc: there is no libpthread.
        if (os == OS.linux) 'pthread',
      ],
      libraryDirectories: [built['lib']!, aom.libDir],
      flags: linkFlags,
      linkModePreference: LinkModePreference.dynamic,
      defines: const {'NDEBUG': null},
      optimizationLevel: OptimizationLevel.o3,
    ).run(input: input, output: output, logger: Logger(_logTag));
    logger.info('$_logTag: native build DONE → $os');
  }

  /// The assembler libaom's x86 code is built with: nasm or yasm from PATH,
  /// or for Android the yasm every NDK ships. Null when there is none.
  ({String path, bool onPath})? _x86Assembler() {
    for (final name in const ['nasm', 'yasm']) {
      final found = which(name, Platform.environment);
      if (found != name) return (path: found, onPath: true);
    }
    if (input.config.code.targetOS != OS.android) return null;
    final ndk = androidNdk(
      sdkRoot: defines.androidSdkRoot,
      ndkRoot: defines.androidNdkRoot,
    );
    final yasm = ndk == null ? null : androidNdkTool(ndk, 'yasm');
    return yasm == null ? null : (path: yasm, onPath: false);
  }

  /// libaom's CPU-specific code is picked from the *host* processor unless
  /// told otherwise, which breaks cross builds (x86_64 on Apple silicon,
  /// Android). x86 SIMD needs an assembler; without one, use plain C.
  ///
  /// Not for the x64 iOS simulator: libaom names the object format of its
  /// assembly after the system, knows `Darwin` but not `iOS`, and writes ELF
  /// objects that do not link.
  String _aomTargetCpu() {
    final hasAsm =
        input.config.code.targetOS != OS.iOS && _x86Assembler() != null;
    return switch (input.config.code.targetArchitecture) {
      Architecture.arm64 => 'arm64',
      Architecture.x64 when hasAsm => 'x86_64',
      Architecture.ia32 when hasAsm => 'x86',
      _ => 'generic',
    };
  }

  Future<({String include, String lib, String libDir})> _buildAom(
    Directory ws,
  ) async {
    final aomWs = Directory(p.join(ws.path, 'aom'))
      ..createSync(recursive: true);
    final srcDir = await stageSources(
      ws: aomWs,
      dirName: 'libaom-$_aomVersion',
      downloadUrl: _aomUrl,
      sha256: _aomSha256,
    );
    final cpu = _aomTargetCpu();
    logger.info('$_logTag: libaom $_aomVersion (AOM_TARGET_CPU=$cpu)');
    final built = await buildStaticForTarget(
      srcDir: srcDir,
      ws: aomWs,
      versionTag: _aomVersion,
      androidSdkRoot: defines.androidSdkRoot,
      androidNdkRoot: defines.androidNdkRoot,
      androidApiLevel: defines.androidApiLevel,
      extraDefs: [
        '-DAOM_TARGET_CPU=$cpu',
        if (which('nasm', Platform.environment) != 'nasm') '-DENABLE_NASM=1',
        // libaom looks for an assembler on PATH only; the NDK's is not there.
        if (cpu.startsWith('x86'))
          if (_x86Assembler() case (:final path, onPath: false))
            '-DCMAKE_ASM_NASM_COMPILER=$path',
        '-DENABLE_DOCS=0',
        '-DENABLE_EXAMPLES=0',
        '-DENABLE_TESTS=0',
        '-DENABLE_TESTDATA=0',
        '-DENABLE_TOOLS=0',
        '-DENABLE_APPS=0',
        '-DCONFIG_PIC=1',
        '-DCONFIG_WEBM_IO=0',
        '-DCONFIG_LIBYUV=0',
      ],
    );
    final libDir = built['lib']!;
    final lib = input.config.code.targetOS == OS.windows
        ? p.join(libDir, 'aom.lib')
        : p.join(libDir, 'libaom.a');
    if (!File(lib).existsSync()) {
      throw StateError('$_logTag: libaom not found at $lib');
    }
    return (include: built['include']!, lib: lib, libDir: libDir);
  }
}
