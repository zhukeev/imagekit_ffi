import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import '../defines/defines.dart';
import '../download.dart';

/// Paths of a CMake install produced by the `build*Static` helpers.
///
/// Keys: `root` (install prefix), `include`, `lib`.
typedef InstallPaths = Map<String, String>;

/// Base class for native library builders.
/// Shares: download, tar.gz extraction, CMake build for macOS/iOS/Android,
/// NDK/SKD auto-detection, process execution, simple fs helpers.
abstract class LibBuilder {
  LibBuilder(this.input, this.output, {required String logTag})
    : logger = Logger(logTag)
        ..onRecord.listen((r) {
          stdout.writeln(r.message);
        });

  final BuildInput input;
  final BuildOutputBuilder output;
  final Logger logger;

  /// What user_defines say about this library.
  LibDefines get defines;

  /// The Dart library holding the `@Native` bindings the built library is
  /// bundled for, such as `src/png/png_kit.dart`.
  String get assetName;

  /// Why this library is built from source and not downloaded ready-made,
  /// in a few words. Repeated in the error when the tools are missing.
  String? whySource;

  /// Entry point to perform the build. Subclasses implement details.
  Future<void> runBuild();

  /// Linker flags every glue library gets: see [noUndefinedFlags].
  List<String> get linkFlags => noUndefinedFlags(input.config.code.targetOS);

  /// The directory for [key]'s third-party sources, CMake build trees and
  /// installs.
  ///
  /// It belongs to this hook and sits inside the app that is being built
  /// ([HookInput.outputDirectoryShared]), so `flutter clean` empties it. The
  /// package root is never written to: in an app it is the pub cache, which
  /// every app on the machine shares and which is read-only on some.
  ///
  /// `build_dir` in the package's user_defines names another directory, for
  /// builds that should outlive `flutter clean` or be shared between apps.
  Directory workspace(String key) {
    final custom = input.userDefines.path('build_dir');
    final root = custom != null
        ? p.fromUri(custom)
        // A short name: CMake trees are deep, and Windows stops at 260
        // characters.
        : p.join(p.fromUri(input.outputDirectoryShared), 'nb');
    return Directory(p.join(root, key))..createSync(recursive: true);
  }

  /* ------------------------------ FS helpers ------------------------------ */

  Future<void> copyTree(Directory from, Directory to) async {
    for (final ent in from.listSync(recursive: true)) {
      final rel = p.relative(ent.path, from: from.path);
      final dst = p.join(to.path, rel);
      if (ent is Directory) {
        Directory(dst).createSync(recursive: true);
      } else if (ent is File) {
        File(dst).parent.createSync(recursive: true);
        await ent.copy(dst);
      }
    }
  }

  /* ---------------------------- Networking/IO ----------------------------- */

  static String _sha256Of(File f) => sha256OfFile(f);

  /// Downloads [url] into [dst]. With [expectedSha256] the file is verified,
  /// and nothing is left at [dst] when the digest differs.
  Future<File> downloadTo(File dst, Uri url, {String? expectedSha256}) async {
    logger.info('Downloading $url → ${dst.path}');
    try {
      await downloadFile(
        url,
        dst,
        expectedSha256: expectedSha256,
        log: logger.info,
      );
    } on DigestMismatch catch (e) {
      throw BuildError(message: '$e');
    } on DownloadFailed catch (e) {
      throw InfraError(message: '$e');
    }
    if (expectedSha256 != null && expectedSha256.isNotEmpty) {
      logger.info('SHA-256 verified for ${dst.path}');
    }
    return dst;
  }

  /// Extracts a `.tar.gz` file into [outDir]. Entries escaping [outDir]
  /// (absolute paths or `..`) are rejected.
  Future<void> extractTarGz(File tarGz, Directory outDir) async {
    logger.info('Extracting ${tarGz.path} → ${outDir.path}');
    final gzBytes = await tarGz.readAsBytes();
    final tarBytes = GZipDecoder().decodeBytes(gzBytes);
    final archive = TarDecoder().decodeBytes(tarBytes);
    final root = p.normalize(p.absolute(outDir.path));
    for (final file in archive) {
      final outPath = p.normalize(p.join(root, file.name));
      if (!p.isWithin(root, outPath) && outPath != root) {
        throw StateError(
          'Refusing to extract "${file.name}" outside ${outDir.path}',
        );
      }
      if (file.isFile) {
        final f = File(outPath)..parent.createSync(recursive: true);
        await f.writeAsBytes(file.content as List<int>);
      } else {
        Directory(outPath).createSync(recursive: true);
      }
    }
  }

  /// Stages library sources into `<ws>/src/<dirName>` and returns that path.
  ///
  /// - [vendoredPath]: copy sources from a local directory.
  /// - otherwise download [downloadUrl] (verified against [sha256] if given)
  ///   and extract it; the single top-level directory of the archive is
  ///   renamed to [dirName] whatever it is called.
  ///
  /// A stamp file records how the tree was produced (source + digest). If an
  /// existing tree has no stamp or a different one (e.g. sources staged by an
  /// older version without verification, or the pinned digest changed), it is
  /// discarded and re-staged.
  Future<String> stageSources({
    required Directory ws,
    required String dirName,
    String? vendoredPath,
    required String downloadUrl,
    String? sha256,
  }) async {
    final srcRoot = Directory(p.join(ws.path, 'src'))
      ..createSync(recursive: true);
    final dst = Directory(p.join(srcRoot.path, dirName));
    final stampFile = File(p.join(srcRoot.path, '.$dirName.stamp'));
    final expectedStamp = vendoredPath != null
        ? 'vendored:${p.normalize(p.absolute(vendoredPath))}'
        : 'download:$downloadUrl#sha256=${sha256?.toLowerCase() ?? '-'}';

    if (dst.existsSync()) {
      final stamp = stampFile.existsSync()
          ? stampFile.readAsStringSync().trim()
          : null;
      if (stamp == expectedStamp) return dst.path;
      logger.info(
        'Re-staging $dirName (stamp ${stamp ?? 'missing'} != $expectedStamp)',
      );
      dst.deleteSync(recursive: true);
    }
    if (stampFile.existsSync()) stampFile.deleteSync();

    if (vendoredPath != null) {
      final from = Directory(vendoredPath);
      if (!from.existsSync()) {
        throw StateError('Vendored path not found: ${from.path}');
      }
      logger.info('Using vendored sources at ${from.path}');
      await copyTree(from, dst);
    } else {
      final cache = Directory(p.join(ws.path, 'cache'))
        ..createSync(recursive: true);
      final tar = File(p.join(cache.path, '$dirName.tar.gz'));
      // Reuse a cached tarball only if it can be verified.
      final cachedOk =
          tar.existsSync() &&
          sha256 != null &&
          _sha256Of(tar).toLowerCase() == sha256.toLowerCase();
      if (!cachedOk) {
        await downloadTo(tar, Uri.parse(downloadUrl), expectedSha256: sha256);
      }

      final tmp = Directory(p.join(srcRoot.path, '.extract-$dirName'));
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      tmp.createSync(recursive: true);
      await extractTarGz(tar, tmp);

      final entries = tmp
          .listSync()
          .where((e) => !p.basename(e.path).startsWith('.'))
          .toList();
      final Directory top;
      if (entries.length == 1 && entries.single is Directory) {
        top = entries.single as Directory;
      } else {
        // Archive without a single top-level folder: use the extract dir itself.
        top = tmp;
      }
      await top.rename(dst.path);
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    }

    stampFile.writeAsStringSync(expectedStamp);
    logger.info('Sources staged → ${dst.path}');
    return dst.path;
  }

  /* --------------------------------- CMake -------------------------------- */

  /// Runs cmake. When [env] is provided it is used as the *complete*
  /// environment (it is expected to come from [getVsEnvironment] or
  /// [Platform.environment]), avoiding duplicate `Path`/`PATH` keys on Windows.
  Future<void> cmake(List<String> args, {Map<String, String>? env}) async {
    requireBuildTools(env ?? Platform.environment);
    logger.info('> cmake ${args.join(' ')}');

    final r = await Process.run(
      'cmake',
      args,
      environment: env,
      includeParentEnvironment: env == null,
    );
    if (r.exitCode != 0) {
      stderr.write(r.stdout);
      stderr.write(r.stderr);
      throw ProcessException(
        'cmake',
        args,
        "Exit code: '${r.exitCode}'. See logs above.",
        r.exitCode,
      );
    }
    final out = (r.stdout ?? '').toString().trim();
    if (out.isNotEmpty) logger.info(out);
    final err = (r.stderr ?? '').toString().trim();
    if (err.isNotEmpty) logger.info(err);
  }

  /* ------------------------------ MSVC / vcvars ----------------------------- */

  static final Map<String, Map<String, String>> _vsEnvCache = {};

  bool get _hostIsArm64 {
    final env = Platform.environment;
    final arch =
        env['PROCESSOR_ARCHITEW6432'] ?? env['PROCESSOR_ARCHITECTURE'] ?? '';
    return arch.toUpperCase() == 'ARM64';
  }

  /// `vcvarsall.bat` argument for host → [target].
  String _vcvarsallArg(Architecture target) {
    final host = _hostIsArm64 ? 'arm64' : 'x64';
    final tgt = switch (target) {
      Architecture.arm64 => 'arm64',
      Architecture.ia32 => 'x86',
      _ => 'x64',
    };
    return host == tgt ? tgt : '${host}_$tgt';
  }

  /// `/MACHINE:` value for the target architecture.
  String get msvcMachine => switch (input.config.code.targetArchitecture) {
    Architecture.arm64 => 'ARM64',
    Architecture.ia32 => 'X86',
    _ => 'X64',
  };

  /// Locate a Visual Studio installation directory via vswhere or common paths.
  List<String> _vsInstallDirs() {
    final dirs = <String>[];
    final pf86 =
        Platform.environment['ProgramFiles(x86)'] ?? r'C:\Program Files (x86)';
    final pf = Platform.environment['ProgramFiles'] ?? r'C:\Program Files';
    final vswhere = p.join(
      pf86,
      'Microsoft Visual Studio',
      'Installer',
      'vswhere.exe',
    );
    if (File(vswhere).existsSync()) {
      try {
        final r = Process.runSync(vswhere, [
          '-latest',
          '-products',
          '*',
          '-property',
          'installationPath',
        ]);
        if (r.exitCode == 0) {
          dirs.addAll(
            const LineSplitter()
                .convert(r.stdout as String)
                .map((l) => l.trim())
                .where((l) => l.isNotEmpty),
          );
        }
      } catch (e) {
        logger.fine('vswhere failed: $e');
      }
    }
    // Fallback: well-known locations ("18" is Visual Studio 2026).
    for (final base in [pf, pf86]) {
      for (final ver in ['18', '2022', '2019']) {
        for (final ed in [
          'Community',
          'Professional',
          'Enterprise',
          'BuildTools',
        ]) {
          dirs.add(p.join(base, 'Microsoft Visual Studio', ver, ed));
        }
      }
    }
    return dirs;
  }

  /// The developer prompt script + arguments to set up MSVC for the target.
  ///
  /// Prefers the one provided by the hook input (which is specific to the
  /// target architecture), then falls back to `vcvarsall.bat <host_target>`.
  ({String script, List<String> args})? _vcvarsInvocation() {
    final cc = input.config.code.cCompiler;
    if (cc != null && input.config.code.targetOS == OS.windows) {
      final prompt = cc.windows.developerCommandPrompt;
      if (prompt != null) {
        final script = p.fromUri(prompt.script);
        if (File(script).existsSync()) {
          return (script: script, args: prompt.arguments);
        }
      }
    }

    final arg = _vcvarsallArg(input.config.code.targetArchitecture);
    for (final dir in _vsInstallDirs()) {
      final script = p.join(dir, 'VC', 'Auxiliary', 'Build', 'vcvarsall.bat');
      if (File(script).existsSync()) return (script: script, args: [arg]);
    }
    return null;
  }

  /// Environment for MSVC builds targeting the current target architecture.
  /// On non-Windows hosts returns [Platform.environment].
  Future<Map<String, String>> getVsEnvironment() async {
    if (!Platform.isWindows) return Platform.environment;

    final inv = _vcvarsInvocation();
    if (inv == null) {
      logger.warning(
        'Visual Studio developer prompt not found, using current environment',
      );
      return Platform.environment;
    }

    final cacheKey = '${inv.script}|${inv.args.join(' ')}';
    final cached = _vsEnvCache[cacheKey];
    if (cached != null) return cached;

    logger.info('Running vcvars: ${inv.script} ${inv.args.join(' ')}');

    final batchFile = File(
      p.join(
        Directory.systemTemp.path,
        'imagekit_vcvars_${pid}_${DateTime.now().microsecondsSinceEpoch}.bat',
      ),
    );
    const marker = '=====IMAGEKIT_VCVARS_ENV=====';
    try {
      // vcvarsall copies %* into a `for /F ("...")` loop, so quoting a plain
      // argument such as "x64" breaks its parsing. Quote only if needed.
      final quotedArgs = inv.args
          .map((a) => a.contains(' ') ? '"$a"' : a)
          .join(' ');
      await batchFile.writeAsString(
        '@echo off\r\n'
        'call "${inv.script}" $quotedArgs\r\n'
        'if errorlevel 1 exit /b 1\r\n'
        'echo $marker\r\n'
        'set\r\n',
      );

      final baseEnv = _windowsShellEnvironment();
      final result = await Process.run(
        baseEnv['COMSPEC']!,
        ['/d', '/c', batchFile.path],
        environment: baseEnv,
        includeParentEnvironment: false,
      );
      final stdout = result.stdout as String;
      final markerAt = stdout.indexOf(marker);
      if (result.exitCode != 0 || markerAt < 0) {
        logger.warning(
          'Failed to run vcvars (exit ${result.exitCode}).\n'
          'stdout: ${stdout.trim()}\n'
          'stderr: ${(result.stderr as String).trim()}',
        );
        return Platform.environment;
      }

      final env = <String, String>{};
      for (final line in const LineSplitter().convert(
        stdout.substring(markerAt + marker.length),
      )) {
        final idx = line.indexOf('=');
        if (idx <= 0) continue;
        var key = line.substring(0, idx);
        // Windows env keys are case-insensitive; normalise PATH so callers
        // can rely on env['PATH'].
        if (key.toUpperCase() == 'PATH') key = 'PATH';
        env[key] = line.substring(idx + 1);
      }

      final lib = env['LIB'];
      if (lib == null || lib.isEmpty) {
        logger.warning(
          'LIB not set after vcvars, environment may be incomplete',
        );
        return Platform.environment;
      }

      logger.info(
        'VS environment loaded (LIB: ${lib.length > 80 ? '${lib.substring(0, 80)}...' : lib})',
      );
      return _vsEnvCache[cacheKey] = env;
    } finally {
      try {
        if (batchFile.existsSync()) batchFile.deleteSync();
      } catch (e) {
        logger.fine('Failed to delete ${batchFile.path}: $e');
      }
    }
  }

  /// Environment for running `vcvarsall.bat`.
  ///
  /// Hooks run in a semi-hermetic environment that passes only a few
  /// variables through (PATH, SYSTEMROOT, WINDIR, PROGRAMDATA, TEMP, ...).
  /// vcvarsall also needs COMSPEC, PATHEXT and the ProgramFiles variables, so
  /// they are restored here with their standard values when missing.
  Map<String, String> _windowsShellEnvironment() {
    final env = <String, String>{};
    final upper = <String>{};
    void put(String key, String value) {
      if (upper.add(key.toUpperCase())) env[key] = value;
    }

    Platform.environment.forEach(put);

    final systemRoot =
        env.entries
            .where((e) => e.key.toUpperCase() == 'SYSTEMROOT')
            .map((e) => e.value)
            .firstOrNull ??
        r'C:\Windows';
    final drive = p.windows.rootPrefix(systemRoot).replaceAll(r'\', '');
    final system32 = p.windows.join(systemRoot, 'System32');

    put('COMSPEC', p.windows.join(system32, 'cmd.exe'));
    put('PATHEXT', '.COM;.EXE;.BAT;.CMD;.VBS;.JS;.WS;.MSC');
    put('ProgramFiles', '$drive\\Program Files');
    put('ProgramFiles(x86)', '$drive\\Program Files (x86)');
    put('ProgramW6432', '$drive\\Program Files');
    put('CommonProgramFiles', '$drive\\Program Files\\Common Files');
    put('CommonProgramFiles(x86)', '$drive\\Program Files (x86)\\Common Files');
    put('PROCESSOR_ARCHITECTURE', _hostProcessorArchitecture());
    // Skip VS telemetry: it is slow and irrelevant inside a build hook.
    env['VSCMD_SKIP_SENDTELEMETRY'] = '1';

    // vcvarsall calls reg.exe, where.exe and powershell from System32.
    final pathKey = env.keys.firstWhere(
      (k) => k.toUpperCase() == 'PATH',
      orElse: () => 'PATH',
    );
    final path = env[pathKey] ?? '';
    final dirs = path.split(';').map((d) => d.toLowerCase()).toSet();
    final extra = [
      system32,
      systemRoot,
      p.windows.join(system32, 'Wbem'),
      p.windows.join(system32, 'WindowsPowerShell', 'v1.0'),
    ].where((d) => !dirs.contains(d.toLowerCase()));
    env[pathKey] = [path, ...extra].where((s) => s.isNotEmpty).join(';');
    return env;
  }

  /// Host CPU as `PROCESSOR_ARCHITECTURE` spells it (vcvarsall reads it).
  static String _hostProcessorArchitecture() {
    final v = Platform.version.toLowerCase();
    if (v.contains('arm64')) return 'ARM64';
    if (v.contains('ia32')) return 'x86';
    return 'AMD64';
  }

  /// Resolve [exe] against the `PATH` of [env] (Process.run on Windows only
  /// searches the parent process PATH).
  ///
  /// Returns [exe] unchanged when it is not found. On Windows a name without
  /// an extension also matches `.exe`, `.cmd` and `.bat`.
  String which(String exe, Map<String, String> env) {
    final pathKey = env.keys.firstWhere(
      (k) => k.toUpperCase() == 'PATH',
      orElse: () => 'PATH',
    );
    final path = env[pathKey] ?? '';
    final names = Platform.isWindows && p.extension(exe).isEmpty
        ? ['$exe.exe', '$exe.cmd', '$exe.bat', exe]
        : [exe];
    for (final dir in path.split(Platform.isWindows ? ';' : ':')) {
      if (dir.isEmpty) continue;
      for (final name in names) {
        final candidate = p.join(dir, name);
        if (File(candidate).existsSync()) return candidate;
      }
    }
    return exe;
  }

  static bool _buildToolsFound = false;

  /// Throws a [BuildError] that says what to install when `cmake` or `ninja`
  /// is not on the `PATH` of [env]. Every third-party library is configured
  /// by CMake and built by Ninja, on every platform; without this check the
  /// failure is a `ProcessException` that names neither tool's remedy.
  void requireBuildTools(Map<String, String> env) {
    if (_buildToolsFound) return;
    final missing = [
      for (final tool in const ['cmake', 'ninja'])
        if (which(tool, env) == tool) tool,
    ];
    if (missing.isEmpty) {
      _buildToolsFound = true;
      return;
    }
    final install = switch (Platform.operatingSystem) {
      'macos' => 'brew install ${missing.join(' ')}',
      'linux' =>
        'sudo apt-get install '
            '${missing.map((t) => t == 'ninja' ? 'ninja-build' : t).join(' ')}',
      'windows' =>
        'winget install '
            '${missing.map((t) => t == 'cmake' ? 'Kitware.CMake' : 'Ninja-build.Ninja').join(' ')}',
      _ => 'install ${missing.join(' and ')}',
    };
    final why = whySource == null ? '' : ' ($whySource)';
    throw BuildError(
      message:
          '${input.packageName} builds this native library from source$why '
          'and did not find ${missing.join(' and ')} on PATH.\n'
          '  To install: $install\n'
          'Then run the build again.',
    );
  }

  Future<String> runAndRead(
    String exe,
    List<String> args, {
    String? cwd,
    Map<String, String>? env,
  }) async {
    logger.info('> $exe ${args.join(' ')}');
    final r = await Process.run(
      exe,
      args,
      workingDirectory: cwd,
      environment: env,
    );
    if (r.exitCode != 0) {
      final msg = StringBuffer()
        ..writeln('Process failed: $exe ${args.join(' ')}')
        ..writeln('Exit code: ${r.exitCode}')
        ..writeln('stdout:\n${r.stdout}')
        ..writeln('stderr:\n${r.stderr}');
      throw StateError(msg.toString());
    }
    final out = (r.stdout as String?)?.trim() ?? '';
    final err = (r.stderr as String?)?.trim() ?? '';
    if (out.isNotEmpty) return out;
    if (err.isNotEmpty) return err;
    return '';
  }

  InstallPaths _installPaths(Directory install) => {
    'root': install.path,
    'include': p.join(install.path, 'include'),
    'lib': p.join(install.path, 'lib'),
  };

  /// Builds a static library for [input]'s target OS using the matching
  /// `build*Static` helper. [androidApiLevel] null → hook's `targetNdkApi`.
  Future<InstallPaths> buildStaticForTarget({
    required String srcDir,
    required Directory ws,
    required String versionTag,
    String? androidSdkRoot,
    String? androidNdkRoot,
    int? androidApiLevel,
    List<String> extraDefs = const [],
    List<String> windowsExtraDefs = const [],
  }) {
    final os = input.config.code.targetOS;
    return switch (os) {
      OS.macOS => buildMacStatic(
        srcDir: srcDir,
        ws: ws,
        versionTag: versionTag,
        extraDefs: extraDefs,
      ),
      OS.linux => buildLinuxStatic(
        srcDir: srcDir,
        ws: ws,
        versionTag: versionTag,
        extraDefs: extraDefs,
      ),
      OS.windows => buildWindowsStatic(
        srcDir: srcDir,
        ws: ws,
        versionTag: versionTag,
        extraDefs: [...extraDefs, ...windowsExtraDefs],
      ),
      OS.iOS => buildIOSStatic(
        srcDir: srcDir,
        ws: ws,
        versionTag: versionTag,
        extraDefs: extraDefs,
      ),
      OS.android => buildAndroidStatic(
        srcDir: srcDir,
        ws: ws,
        versionTag: versionTag,
        androidSdkRoot: androidSdkRoot,
        androidNdkRoot: androidNdkRoot,
        apiLevel: androidApiLevel,
        extraDefs: extraDefs,
      ),
      _ => throw UnsupportedError('Unsupported OS: $os'),
    };
  }

  /* --------------------------- Windows toolchains --------------------------- */
  Future<InstallPaths> buildWindowsStatic({
    required String srcDir,
    required Directory ws,
    required String versionTag,
    List<String> extraDefs = const [],
  }) async {
    final arch = switch (input.config.code.targetArchitecture) {
      Architecture.x64 => 'x64',
      Architecture.arm64 => 'ARM64',
      Architecture.ia32 => 'x86',
      _ => throw UnsupportedError(
        'Unsupported Windows arch: ${input.config.code.targetArchitecture}',
      ),
    };

    // CMake processor name for proper CPU detection
    final processor = switch (input.config.code.targetArchitecture) {
      Architecture.arm64 => 'ARM64',
      Architecture.ia32 => 'X86',
      _ => 'AMD64',
    };

    final build = Directory(
      p.join(ws.path, 'build', 'windows-$arch-$versionTag'),
    )..createSync(recursive: true);
    final install = Directory(
      p.join(ws.path, 'install', 'windows-$arch-$versionTag'),
    )..createSync(recursive: true);

    // VS environment (LIB/INCLUDE/PATH) for the target architecture.
    var vsEnv = await getVsEnvironment();

    // Put MSVC's bin dirs first so nothing else on PATH shadows cl/link.
    final pathParts = (vsEnv['PATH'] ?? '').split(';');
    final msvcBins = pathParts.where((d) {
      final l = d.toLowerCase();
      return l.contains('msvc') && l.contains('bin');
    }).toList();
    if (msvcBins.isNotEmpty) {
      vsEnv = Map<String, String>.from(vsEnv)
        ..['PATH'] = [
          ...msvcBins,
          ...pathParts.where((d) => !msvcBins.contains(d)),
        ].join(';');
    }

    await cmake([
      '-S',
      srcDir,
      '-B',
      build.path,
      '-G',
      'Ninja',
      // Force MSVC even if clang/LLVM is on PATH (e.g. from Flutter tooling).
      '-DCMAKE_C_COMPILER=cl',
      '-DCMAKE_CXX_COMPILER=cl',
      '-DCMAKE_SYSTEM_NAME=Windows',
      '-DCMAKE_SYSTEM_PROCESSOR=$processor',
      '-DCMAKE_BUILD_TYPE=Release',
      '-DBUILD_SHARED_LIBS=OFF',
      '-DENABLE_SHARED=OFF',
      '-DENABLE_STATIC=ON',
      '-DCMAKE_POSITION_INDEPENDENT_CODE=ON',
      '-DCMAKE_INSTALL_PREFIX=${install.path}',
      // Force static CRT (/MT) - both via CMake policy and explicit flags
      '-DCMAKE_POLICY_DEFAULT_CMP0091=NEW',
      '-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded',
      '-DCMAKE_C_FLAGS_RELEASE=/MT /O2 /Ob2 /DNDEBUG',
      '-DCMAKE_CXX_FLAGS_RELEASE=/MT /O2 /Ob2 /DNDEBUG',
      ...extraDefs,
    ], env: vsEnv);

    await cmake([
      '--build',
      build.path,
      '--target',
      'install',
      '--config',
      'Release',
    ], env: vsEnv);

    return _installPaths(install);
  }

  /* --------------------------- Linux toolchains --------------------------- */
  Future<InstallPaths> buildLinuxStatic({
    required String srcDir,
    required Directory ws,
    required String versionTag,
    List<String> extraDefs = const [],
  }) async {
    final arch = switch (input.config.code.targetArchitecture) {
      Architecture.x64 => 'x86_64',
      Architecture.arm64 => 'aarch64',
      Architecture.arm => 'armv7',
      _ => 'x86_64',
    };

    final build = Directory(p.join(ws.path, 'build', 'linux-$arch-$versionTag'))
      ..createSync(recursive: true);

    final install = Directory(
      p.join(ws.path, 'install', 'linux-$arch-$versionTag'),
    )..createSync(recursive: true);

    await cmake([
      '-S',
      srcDir,
      '-B',
      build.path,
      '-G',
      'Ninja',
      '-DCMAKE_BUILD_TYPE=Release',
      '-DBUILD_SHARED_LIBS=OFF',
      '-DENABLE_SHARED=OFF',
      '-DENABLE_STATIC=ON',
      '-DCMAKE_POSITION_INDEPENDENT_CODE=ON',
      '-DCMAKE_INSTALL_PREFIX=${install.path}',
      // Fedora, RHEL and openSUSE install to lib64 by default.
      '-DCMAKE_INSTALL_LIBDIR=lib',
      '-DCMAKE_C_FLAGS=-fPIC',
      '-DCMAKE_CXX_FLAGS=-fPIC',
      ...extraDefs,
    ]);

    await cmake(['--build', build.path, '--target', 'install', '-j']);

    return _installPaths(install);
  }

  /* --------------------------- Apple toolchains --------------------------- */

  Future<InstallPaths> buildMacStatic({
    required String srcDir,
    required Directory ws,
    required String versionTag,
    List<String> extraDefs = const [],
  }) async {
    final arch = input.config.code.targetArchitecture == Architecture.x64
        ? 'x86_64'
        : 'arm64';
    // Arch in the dir name so arm64/x86_64 builds don't share a CMake cache.
    final build = Directory(p.join(ws.path, 'build', 'macos-$arch-$versionTag'))
      ..createSync(recursive: true);
    final install = Directory(
      p.join(ws.path, 'install', 'macos-$arch-$versionTag'),
    )..createSync(recursive: true);

    // Match the deployment target the hook links the glue library with.
    final minMacOs = _appleVersion(input.config.code.macOS.deploymentVersion);

    await cmake([
      '-S',
      srcDir,
      '-B',
      build.path,
      '-G',
      'Ninja',
      '-DCMAKE_BUILD_TYPE=Release',
      '-DBUILD_SHARED_LIBS=OFF',
      '-DENABLE_SHARED=OFF',
      '-DENABLE_STATIC=ON',
      '-DCMAKE_POSITION_INDEPENDENT_CODE=ON',
      '-DCMAKE_OSX_DEPLOYMENT_TARGET=$minMacOs',
      '-DCMAKE_OSX_ARCHITECTURES=$arch',
      '-DCMAKE_INSTALL_PREFIX=${install.path}',
      ...extraDefs,
    ]);
    await cmake(['--build', build.path, '--target', 'install', '-j']);
    return _installPaths(install);
  }

  Future<InstallPaths> buildIOSStatic({
    required String srcDir,
    required Directory ws,
    required String versionTag,
    List<String> extraDefs = const [],
  }) async {
    final iosCfg = input.config.code.iOS;
    final sdkType = iosCfg.targetSdk.type; // iphoneos | iphonesimulator
    final arch = switch (input.config.code.targetArchitecture) {
      Architecture.arm64 => 'arm64',
      Architecture.x64 => 'x86_64',
      _ => 'arm64',
    };
    final sdkPath = await runAndRead('xcrun', [
      '--sdk',
      sdkType,
      '--show-sdk-path',
    ]);
    final minOs = _appleVersion(iosCfg.deploymentVersion);
    final tag = '$sdkType-$arch-$versionTag';

    final build = Directory(p.join(ws.path, 'build', 'ios-$tag'))
      ..createSync(recursive: true);
    final install = Directory(p.join(ws.path, 'install', 'ios-$tag'))
      ..createSync(recursive: true);

    await cmake([
      '-S',
      srcDir,
      '-B',
      build.path,
      '-G',
      'Ninja',
      '-DCMAKE_SYSTEM_NAME=iOS',
      '-DCMAKE_OSX_SYSROOT=$sdkPath',
      '-DCMAKE_OSX_ARCHITECTURES=$arch',
      '-DCMAKE_SYSTEM_PROCESSOR=$arch',
      '-DCMAKE_OSX_DEPLOYMENT_TARGET=$minOs',
      '-DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY',
      '-DBUILD_SHARED_LIBS=OFF',
      '-DENABLE_SHARED=OFF',
      '-DENABLE_STATIC=ON',
      '-DCMAKE_POSITION_INDEPENDENT_CODE=ON',
      '-DCMAKE_BUILD_TYPE=Release',
      '-DCMAKE_INSTALL_PREFIX=${install.path}',
      ...extraDefs,
    ]);
    await cmake([
      '--build',
      build.path,
      '--target',
      'install',
      '--config',
      'Release',
    ]);
    return _installPaths(install);
  }

  /* ---------------------------- Android toolchain --------------------------- */

  String? autoFindAndroidNdk(String? sdkRoot) {
    final env = Platform.environment;
    final byEnv = env['ANDROID_NDK_HOME'] ?? env['ANDROID_NDK_ROOT'];
    if (byEnv != null && Directory(byEnv).existsSync()) return byEnv;

    final sdk = sdkRoot ?? env['ANDROID_SDK_ROOT'] ?? env['ANDROID_HOME'];
    if (sdk != null) {
      final sideBySide = Directory(p.join(sdk, 'ndk'));
      if (sideBySide.existsSync()) {
        final versions =
            sideBySide
                .listSync()
                .whereType<Directory>()
                .map((d) => d.path)
                .toList()
              ..sort();
        if (versions.isNotEmpty) return versions.last;
      }
    }
    return null;
  }

  String abiForAndroid(Architecture arch) {
    return switch (arch) {
      Architecture.arm64 => 'arm64-v8a',
      Architecture.arm => 'armeabi-v7a',
      Architecture.x64 => 'x86_64',
      Architecture.ia32 => 'x86',
      _ => throw UnsupportedError('Unsupported Android arch: $arch'),
    };
  }

  /// The root of the Android NDK the third-party libraries are built with,
  /// or null when none is found. [sdkRoot] and [ndkRoot] are what
  /// user_defines say, if anything.
  String? androidNdk({String? sdkRoot, String? ndkRoot}) {
    final cc = input.config.code.cCompiler;
    return resolveAndroidPaths(
      definesSdkRoot: sdkRoot,
      definesNdkRoot: ndkRoot,
      androidProjectDir: Directory(
        p.join(p.fromUri(input.packageRoot), 'android'),
      ),
      ccPath: cc == null ? null : p.fromUri(cc.compiler),
      arPath: cc == null ? null : p.fromUri(cc.archiver),
      ldPath: cc == null ? null : p.fromUri(cc.linker),
    ).ndkRoot;
  }

  /// A program of the NDK's LLVM toolchain, such as `yasm`, or null when
  /// the NDK at [ndk] does not have it.
  String? androidNdkTool(String ndk, String name) {
    final hosts = Directory(p.join(ndk, 'toolchains', 'llvm', 'prebuilt'));
    if (!hosts.existsSync()) return null;
    for (final host in hosts.listSync().whereType<Directory>()) {
      for (final exe in [name, '$name.exe']) {
        final tool = File(p.join(host.path, 'bin', exe));
        if (tool.existsSync()) return tool.path;
      }
    }
    return null;
  }

  /// [apiLevel] null → the hook's `targetNdkApi` (the app's minSdk).
  Future<InstallPaths> buildAndroidStatic({
    required String srcDir,
    required Directory ws,
    required String versionTag,
    required String? androidSdkRoot,
    required String? androidNdkRoot,
    int? apiLevel,
    List<String> extraDefs = const [],
  }) async {
    final ndk = androidNdk(sdkRoot: androidSdkRoot, ndkRoot: androidNdkRoot);
    if (ndk == null) {
      throw StateError(
        'Android NDK not found. Set hooks.user_defines.<lib>.android.ndk_root '
        'or export ANDROID_NDK_HOME / ANDROID_NDK_ROOT, or install side-by-side '
        'NDK under ANDROID_SDK_ROOT/ndk/.',
      );
    }

    final abi = abiForAndroid(input.config.code.targetArchitecture);
    final api = apiLevel ?? input.config.code.android.targetNdkApi;
    // API level is part of the tag: a different ANDROID_PLATFORM must not
    // reuse a CMake cache configured for another level.
    final tag = '$abi-api$api-$versionTag';
    final build = Directory(p.join(ws.path, 'build', 'android-$tag'))
      ..createSync(recursive: true);
    final install = Directory(p.join(ws.path, 'install', 'android-$tag'))
      ..createSync(recursive: true);

    await cmake([
      '-S',
      srcDir,
      '-B',
      build.path,
      '-G',
      'Ninja',
      '-DCMAKE_TOOLCHAIN_FILE=${p.join(ndk, 'build', 'cmake', 'android.toolchain.cmake')}',
      '-DANDROID_ABI=$abi',
      '-DANDROID_PLATFORM=android-$api',
      '-DANDROID_STL=c++_static',
      '-DBUILD_SHARED_LIBS=OFF',
      '-DENABLE_SHARED=OFF',
      '-DENABLE_STATIC=ON',
      '-DCMAKE_POSITION_INDEPENDENT_CODE=ON',
      '-DCMAKE_BUILD_TYPE=Release',
      '-DCMAKE_INSTALL_PREFIX=${install.path}',
      ...extraDefs,
    ]);

    await cmake(['--build', build.path, '--target', 'install', '-j']);
    return _installPaths(install);
  }
}

class AndroidPaths {
  final String? sdkRoot;
  final String? ndkRoot;
  AndroidPaths({this.sdkRoot, this.ndkRoot});
}

String? _ndkRootFromCompiler(String? compilerPath) {
  if (compilerPath == null || compilerPath.isEmpty) return null;
  final p = compilerPath.replaceAll('\\', '/');
  final idx = p.indexOf('/toolchains/llvm/prebuilt/');
  if (idx <= 0) return null;
  return p.substring(0, idx);
}

String? _sdkRootFromNdk(String? ndkRoot) {
  if (ndkRoot == null) return null;
  final norm = ndkRoot.replaceAll('\\', '/');
  final idx = norm.lastIndexOf('/ndk/');
  if (idx <= 0) return null;
  return norm.substring(0, idx);
}

/// Minimal .properties reader (key=value)
Map<String, String> _readProperties(File file) {
  final result = <String, String>{};
  for (final raw in file.readAsLinesSync()) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    result[line.substring(0, eq).trim()] = line.substring(eq + 1).trim();
  }
  return result;
}

String? _firstNonEmpty(List<String?> vals) {
  for (final v in vals) {
    if (v != null && v.trim().isNotEmpty) return v.trim();
  }
  return null;
}

String? _normDir(String? p) {
  if (p == null) return null;
  final s = p.trim();
  if (s.isEmpty) return null;
  return s.replaceAll(r'\\', '/');
}

String _versionKey(String v) =>
    v.split('.').map((p) => p.padLeft(10, '0')).join('.');

String? _pickHighestNdkUnderSdk(String sdkRoot) {
  final ndkParent = Directory('$sdkRoot/ndk');
  if (!ndkParent.existsSync()) return null;
  final dirs = ndkParent
      .listSync()
      .whereType<Directory>()
      .map((d) => d.path.replaceAll('\\', '/'))
      .toList();
  if (dirs.isEmpty) return null;
  dirs.sort((a, b) {
    final va = a.split('/').last;
    final vb = b.split('/').last;
    return _versionKey(vb).compareTo(_versionKey(va));
  });
  return dirs.first;
}

/// Unified resolver with extra fallback from compiler tool paths.
AndroidPaths resolveAndroidPaths({
  // user_defines.<lib>.android.*
  String? definesSdkRoot,
  String? definesNdkRoot,

  // read android/local.properties
  Directory? androidProjectDir,

  // NEW: tool paths from hooks input.config.extensions.code_assets.c_compiler
  String? ccPath,
  String? arPath,
  String? ldPath,
}) {
  String? sdkRoot = _normDir(definesSdkRoot);
  String? ndkRoot = _normDir(definesNdkRoot);

  // 1) env
  final env = Platform.environment;
  ndkRoot ??= _normDir(
    _firstNonEmpty([
      env['ANDROID_NDK_HOME'],
      env['ANDROID_NDK_ROOT'],
      env['NDK_HOME'],
    ]),
  );
  sdkRoot ??= _normDir(
    _firstNonEmpty([env['ANDROID_SDK_ROOT'], env['ANDROID_HOME']]),
  );

  // 2) local.properties
  if (androidProjectDir != null && androidProjectDir.existsSync()) {
    final lp = File('${androidProjectDir.path}/local.properties');
    if (lp.existsSync()) {
      final props = _readProperties(lp);
      sdkRoot ??= _normDir(props['sdk.dir']);
      ndkRoot ??= _normDir(props['ndk.dir']);
      final ndkVersion = _firstNonEmpty([
        props['ndkVersion'],
        props['ndk.version'],
      ]);
      if ((ndkRoot == null || ndkRoot.isEmpty) &&
          sdkRoot != null &&
          ndkVersion != null) {
        final candidate = Directory('$sdkRoot/ndk/$ndkVersion');
        if (candidate.existsSync()) ndkRoot = candidate.path;
      }
    }
  }

  // 3) NEW: derive from compiler paths (provided by hooks toolchain)
  ndkRoot ??=
      _ndkRootFromCompiler(ccPath) ??
      _ndkRootFromCompiler(arPath) ??
      _ndkRootFromCompiler(ldPath);

  // If we got NDK, derive SDK (if missing)
  sdkRoot ??= _sdkRootFromNdk(ndkRoot);

  // 4) Side-by-side fallback under <sdk>/ndk (pick highest)
  if ((ndkRoot == null || ndkRoot.isEmpty) && sdkRoot != null) {
    ndkRoot = _pickHighestNdkUnderSdk(sdkRoot);
  }

  return AndroidPaths(sdkRoot: sdkRoot, ndkRoot: ndkRoot);
}

/// `major.minor[.patch]` for CMake's `CMAKE_OSX_DEPLOYMENT_TARGET`.
String _appleVersion(AppleVersion v) =>
    v.patch == 0 ? '${v.major}.${v.minor}' : '${v.major}.${v.minor}.${v.patch}';

/// On Android a symbol that no library the glue names provides is not an
/// error at link time: `dlopen` fails on the device ("cannot locate
/// symbol"). `--no-undefined` makes the link fail instead.
List<String> noUndefinedFlags(OS os) =>
    os == OS.android ? const ['-Wl,--no-undefined'] : const [];
