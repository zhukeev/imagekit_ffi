import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';
import 'package:path/path.dart' as p;

import '../defines/webp_defines.dart';
import 'lib_builder.dart';

const _logTag = 'webp';

final class WebpBuild extends LibBuilder {
  WebpBuild(super.input, super.output)
    : defines = WebpDefines.fromHooks(input),
      super(logTag: _logTag);

  final WebpDefines defines;

  @override
  Future<void> runBuild() async {
    final os = input.config.code.targetOS;
    logger.info('$_logTag: build start → $os');
    logger.info('$_logTag: version ${defines.version}');
    logger.info('$_logTag: downloadUrl ${defines.downloadUrl}');

    final packageRootPath = p.fromUri(input.packageRoot);
    final ws = Directory(
      p.join(packageRootPath, '.dart_tool', 'native_build', 'webp'),
    )..createSync(recursive: true);

    final srcDir = await stageSources(
      ws: ws,
      dirName: 'libwebp-${defines.version}',
      vendoredPath: defines.vendoredPath,
      downloadUrl: defines.downloadUrl,
      sha256: defines.downloadSha256,
    );

    final paths = await buildStaticForTarget(
      srcDir: srcDir,
      ws: ws,
      versionTag: defines.version,
      androidSdkRoot: defines.androidSdkRoot,
      androidNdkRoot: defines.androidNdkRoot,
      androidApiLevel: defines.androidApiLevel,
      extraDefs: const [
        '-DWEBP_BUILD_ANIM_UTILS=OFF',
        '-DWEBP_BUILD_CWEBP=OFF',
        '-DWEBP_BUILD_DWEBP=OFF',
        '-DWEBP_BUILD_GIF2WEBP=OFF',
        '-DWEBP_BUILD_IMG2WEBP=OFF',
        '-DWEBP_BUILD_VWEBP=OFF',
        '-DWEBP_BUILD_WEBPINFO=OFF',
        '-DWEBP_BUILD_WEBPMUX=OFF',
        '-DWEBP_BUILD_EXTRAS=OFF',
      ],
    );

    final includeDir = paths['include']!;
    final libDir = paths['lib']!;
    final nativeSrc = p.join(packageRootPath, 'native', 'webp');

    // Branch on the *target* OS: e.g. Android built on a Windows host must
    // still go through the regular (NDK) CBuilder path.
    if (os == OS.windows) {
      await _buildGlueDllWindows(
        nativeSrc: nativeSrc,
        includeDir: includeDir,
        libDir: libDir,
      );
    } else {
      await _buildGlueCBuilder(
        nativeSrc: nativeSrc,
        includeDir: includeDir,
        libDir: libDir,
      );
    }
    logger.info('$_logTag: native build DONE → $os');
  }

  /// Windows target: build the glue DLL with cl.exe directly inside the VS
  /// developer environment for the target architecture.
  ///
  /// Compiled with `/MT` (static CRT) to match libwebp/libsharpyuv, which are
  /// built with `CMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded`; the CRT libs are
  /// then pulled in via the default-lib directives in the objects.
  Future<void> _buildGlueDllWindows({
    required String nativeSrc,
    required String includeDir,
    required String libDir,
  }) async {
    final env = await getVsEnvironment();

    final outDir = Directory.fromUri(input.outputDirectory)
      ..createSync(recursive: true);
    final dllPath = p.join(outDir.path, '${input.packageName}_webp.dll');
    final srcFile = p.join(nativeSrc, 'ik_webp.c');
    final animFile = p.join(nativeSrc, 'ik_webp_anim.c');

    // libwebp's CMake names its MSVC outputs libwebp.lib/libsharpyuv.lib;
    // accept the plain names too.
    String pickLib(List<String> names) => names.firstWhere(
      (n) => File(p.join(libDir, n)).existsSync(),
      orElse: () =>
          throw StateError('$_logTag: none of $names found in $libDir'),
    );
    final webpLib = pickLib(['libwebp.lib', 'webp.lib']);
    final muxLib = pickLib(['libwebpmux.lib', 'webpmux.lib']);
    final demuxLib = pickLib(['libwebpdemux.lib', 'webpdemux.lib']);
    final sharpyuvLib = pickLib(['libsharpyuv.lib', 'sharpyuv.lib']);

    final args = [
      '/nologo',
      '/O2',
      '/DNDEBUG',
      '/MT',
      '/I$includeDir',
      '/I$nativeSrc',
      '/LD',
      '/Fe:$dllPath',
      '/Fo:${outDir.path}${Platform.pathSeparator}',
      srcFile,
      animFile,
      '/link',
      '/MACHINE:$msvcMachine',
      '/LIBPATH:$libDir',
      muxLib,
      demuxLib,
      webpLib,
      sharpyuvLib,
    ];

    final cl = which('cl.exe', env);
    logger.info('> $cl ${args.join(' ')}');
    final result = await Process.run(
      cl,
      args,
      environment: env,
      includeParentEnvironment: false,
      workingDirectory: outDir.path,
    );
    if (result.exitCode != 0) {
      logger.severe('cl.exe stdout: ${result.stdout}');
      logger.severe('cl.exe stderr: ${result.stderr}');
      throw StateError(
        '$_logTag: failed to compile webp glue DLL (exit code ${result.exitCode})',
      );
    }

    logger.info('Built: $dllPath');

    output.assets.code.add(
      CodeAsset(
        package: input.packageName,
        name: 'src/webp/webp.dart',
        linkMode: DynamicLoadingBundled(),
        file: Uri.file(dllPath),
      ),
    );

    output.dependencies.addAll([
      Uri.file(srcFile),
      Uri.file(animFile),
      Uri.file(p.join(nativeSrc, 'ik_webp.h')),
    ]);
  }

  /// Non-Windows targets: build the glue shared library with CBuilder,
  /// linking the static libwebp/libsharpyuv via `libraries` so they are placed
  /// after the object file on the link line.
  Future<void> _buildGlueCBuilder({
    required String nativeSrc,
    required String includeDir,
    required String libDir,
  }) async {
    final os = input.config.code.targetOS;
    final cb = CBuilder.library(
      name: '${input.packageName}_webp',
      assetName: 'src/webp/webp.dart',
      sources: [
        p.join('native', 'webp', 'ik_webp.c'),
        p.join('native', 'webp', 'ik_webp_anim.c'),
        p.join('native', 'webp', 'ik_webp.h'),
        p.join('native', 'common', 'ik_geometry.h'),
        p.join('native', 'common', 'ik_pixel.h'),
      ],
      includes: [includeDir, nativeSrc],
      libraries: [
        // mux/demux first: they depend on libwebp.
        'webpmux',
        'webpdemux',
        'webp',
        'sharpyuv',
        // pow() lives in libm
        if (os == OS.android || os == OS.linux) 'm',
      ],
      libraryDirectories: [libDir],
      linkModePreference: LinkModePreference.dynamic,
      defines: const {'NDEBUG': null},
    );

    await cb.run(input: input, output: output, logger: Logger(_logTag));
  }
}
