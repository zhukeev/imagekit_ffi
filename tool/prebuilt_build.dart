// Builds every native library from source for one target and collects the
// files as a release carries them: `<out>/<target>__<file name>`, with an
// index `<out>/<target>.json` that says which library each file is.
//
//   dart run tool/prebuilt_build.dart android arm64 --out build/prebuilt
//   dart run tool/prebuilt_build.dart ios arm64 sim --out build/prebuilt
//   dart run tool/prebuilt_build.dart macos x64 --out build/prebuilt
//
// Targets: android arm64|arm|x64, ios arm64 [sim], ios x64 sim,
// macos arm64|x64, linux arm64|x64, windows x64.
//
// A library that is slower than it should be is not let through: the JPEG
// library must carry its SIMD code on every target, and the AV1 codec of
// AVIF on x64, where it needs the nasm assembler to be installed.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:path/path.dart' as p;

import '../helpers/prebuilt.dart';
import '../hook/build.dart' as hook;
import 'cross_build.dart' show minLoadAlignment;
import 'native_digest.dart' show nativeDigest;

/// Libraries the hook builds when nothing is disabled in `user_defines`.
const _expectedLibraries = 10;

/// What the ready-made libraries are built for. An app for an older system
/// builds from source.
const prebuiltAndroidApi = 24;
const prebuiltIosVersion = (13, 0);
const prebuiltMacosVersion = (10, 15);

const _androidPageSize = 16384;

/// Its own directory: the trees of tool/cross_build.dart and of the tests
/// are configured for other system versions.
const _buildDir = '.dart_tool/prebuilt_build';

Future<void> main(List<String> args) async {
  final outAt = args.indexOf('--out');
  if (outAt < 0 || outAt + 1 >= args.length) _usage();
  final out = Directory(args[outAt + 1])..createSync(recursive: true);
  final rest = [...args.sublist(0, outAt), ...args.sublist(outAt + 2)];
  if (rest.length < 2 || rest.length > 3) _usage();

  final os = switch (rest[0]) {
    'android' => OS.android,
    'ios' => OS.iOS,
    'macos' => OS.macOS,
    'linux' => OS.linux,
    'windows' => OS.windows,
    _ => _usage(),
  };
  final arch = switch (rest[1]) {
    'arm64' => Architecture.arm64,
    'arm' => Architecture.arm,
    'x64' => Architecture.x64,
    _ => _usage(),
  };
  final simulator = rest.length == 3 && rest[2] == 'sim';
  if (rest.length == 3 && !simulator) _usage();

  final watch = Stopwatch()..start();
  final files = <String, String>{};
  // The newest glibc a Linux library asks for.
  var glibc = (0, 0);
  late String target;
  await testCodeBuildHook(
    mainMethod: hook.main,
    targetOS: os,
    targetArchitecture: arch,
    targetAndroidNdkApi: os == OS.android ? prebuiltAndroidApi : null,
    targetIOSSdk: os == OS.iOS
        ? (simulator ? IOSSdk.iPhoneSimulator : IOSSdk.iPhoneOS)
        : null,
    iOSDeploymentVersion: os == OS.iOS
        ? AppleVersion(prebuiltIosVersion.$1, minor: prebuiltIosVersion.$2)
        : null,
    macOSDeploymentVersion: os == OS.macOS
        ? AppleVersion(prebuiltMacosVersion.$1, minor: prebuiltMacosVersion.$2)
        : null,
    userDefines: PackageUserDefines(
      workspacePubspec: PackageUserDefinesSource(
        // From source, whatever the manifest of this checkout offers.
        defines: {'prebuilt': false, 'build_dir': _buildDir},
        basePath: Directory.current.uri,
      ),
    ),
    check: (input, output) {
      final name = prebuiltTarget(input.config.code);
      if (name == null) {
        throw StateError('no ready-made libraries are made for this target');
      }
      target = name;
      for (final asset in output.assets.code) {
        final built = File.fromUri(asset.file!);
        if (!built.existsSync() || built.lengthSync() == 0) {
          throw StateError('${asset.id}: ${built.path} is missing or empty');
        }
        final assetName = asset.id.substring(
          'package:${input.packageName}/'.length,
        );
        final fileName = p.basename(built.path);
        final copy = built.copySync(p.join(out.path, '${target}__$fileName'));
        if (os == OS.android || os == OS.linux) _strip(copy, os);
        _checkLibrary(copy, assetName, os, arch, simulator: simulator);
        if (os == OS.linux) {
          final needs = neededGlibc(copy.readAsBytesSync());
          if (_newer(needs, glibc)) glibc = needs;
        }
        files[assetName] = fileName;
        stdout.writeln('$assetName  $fileName  ${copy.lengthSync()} bytes');
      }
    },
  );
  if (files.length != _expectedLibraries) {
    stderr.writeln(
      'expected $_expectedLibraries libraries, the hook built ${files.length}',
    );
    exit(1);
  }
  final index = {
    'target': target,
    // What the files were built from and for: the manifest repeats it.
    'sourcesDigest': nativeDigest(Directory.current),
    'androidApi': prebuiltAndroidApi,
    'iosVersion': [prebuiltIosVersion.$1, prebuiltIosVersion.$2],
    'macosVersion': [prebuiltMacosVersion.$1, prebuiltMacosVersion.$2],
    if (os == OS.linux) 'glibc': [glibc.$1, glibc.$2],
    'files': files,
  };
  File(
    p.join(out.path, '$target.json'),
  ).writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(index)}\n');
  stdout.writeln(
    'prebuilt ok: $target, ${files.length} libraries, '
    '${watch.elapsed.inSeconds} s',
  );
}

Never _usage() {
  stderr.writeln(
    'usage: dart run tool/prebuilt_build.dart '
    '<android|ios|macos|linux|windows> <arm64|arm|x64> [sim] --out <dir>',
  );
  exit(64);
}

/// Removes the symbols nothing needs at run time. Only for ELF files: on
/// Apple platforms `strip` also removes the code signature, and a library
/// without one does not load on Apple silicon.
///
/// Not optional for Android: the NDK compiles with debug information, and
/// an unstripped library is up to ten times the size.
void _strip(File file, OS os) {
  final tool = os == OS.android ? _ndkTool('llvm-strip') : 'strip';
  if (tool == null) {
    throw StateError(
      'llvm-strip not found: set ANDROID_NDK_HOME, or ANDROID_HOME with an '
      'NDK installed',
    );
  }
  final r = Process.runSync(tool, ['--strip-unneeded', file.path]);
  if (r.exitCode != 0) {
    throw StateError('$tool failed on ${file.path}:\n${r.stderr}');
  }
}

/// The path of an LLVM tool of an installed Android NDK, or null.
String? _ndkTool(String name) {
  final env = Platform.environment;
  final roots = <String>[
    for (final key in const ['ANDROID_NDK_HOME', 'ANDROID_NDK_ROOT'])
      if (env[key] case final root? when root.isNotEmpty) root,
  ];
  for (final key in const ['ANDROID_HOME', 'ANDROID_SDK_ROOT']) {
    final sdk = env[key];
    if (sdk == null || sdk.isEmpty) continue;
    final ndks = Directory(p.join(sdk, 'ndk'));
    if (!ndks.existsSync()) continue;
    final versions = [
      for (final dir in ndks.listSync().whereType<Directory>()) dir.path,
    ]..sort();
    roots.addAll(versions.reversed);
  }
  for (final root in roots) {
    final prebuilt = Directory(p.join(root, 'toolchains', 'llvm', 'prebuilt'));
    if (!prebuilt.existsSync()) continue;
    for (final host in prebuilt.listSync().whereType<Directory>()) {
      for (final exe in [name, '$name.exe']) {
        final tool = File(p.join(host.path, 'bin', exe));
        if (tool.existsSync()) return tool.path;
      }
    }
  }
  return null;
}

/// The oldest system the Mach-O library [file] says it runs on, with the
/// platform it is for, as `vtool` prints them.
({String platform, (int, int) minOs}) _appleBuildVersion(File file) {
  final r = Process.runSync('xcrun', ['vtool', '-show-build', file.path]);
  if (r.exitCode != 0) {
    throw StateError('vtool failed on ${file.path}:\n${r.stderr}');
  }
  final text = '${r.stdout}';
  final platform = RegExp(
    r'^\s*platform\s+(\S+)',
    multiLine: true,
  ).firstMatch(text)?.group(1);
  final minOs = RegExp(
    r'^\s*minos\s+(\d+)\.(\d+)',
    multiLine: true,
  ).firstMatch(text);
  if (platform == null || minOs == null) {
    throw StateError('no build version in ${file.path}:\n$text');
  }
  return (
    platform: platform,
    minOs: (int.parse(minOs.group(1)!), int.parse(minOs.group(2)!)),
  );
}

void _checkLibrary(
  File file,
  String assetName,
  OS os,
  Architecture arch, {
  required bool simulator,
}) {
  final bytes = file.readAsBytesSync();
  if (os == OS.iOS || os == OS.macOS) {
    // A library that asks for a newer system than the manifest promises
    // would fail to load in an app the hook gave it to.
    final built = _appleBuildVersion(file);
    var wanted = os == OS.macOS ? prebuiltMacosVersion : prebuiltIosVersion;
    // Apple silicon starts later: the first macOS for it is 11.0, the first
    // iOS simulator 14.0. The linker raises an older version to these.
    if (arch == Architecture.arm64) {
      final first = os == OS.macOS ? (11, 0) : (simulator ? (14, 0) : wanted);
      if (wanted.$1 < first.$1) wanted = first;
    }
    final platform = os == OS.macOS
        ? 'MACOS'
        : (simulator ? 'IOSSIMULATOR' : 'IOS');
    if (built.platform != platform || built.minOs != wanted) {
      throw StateError(
        '$assetName: built for ${built.platform} ${built.minOs.$1}.'
        '${built.minOs.$2}, wanted $platform ${wanted.$1}.${wanted.$2}',
      );
    }
  }
  if (os == OS.android) {
    final align = minLoadAlignment(bytes);
    if (align < _androidPageSize) {
      throw StateError(
        '$assetName: a loadable segment is aligned to $align bytes, '
        'Android needs $_androidPageSize (16 KB pages)',
      );
    }
  }
  // Names of environment variables that only the SIMD code reads.
  if (assetName == 'src/jpeg/turbo_jpeg.dart' &&
      !_contains(bytes, 'JSIMD_FORCE')) {
    throw StateError('$assetName: libjpeg-turbo was built without SIMD');
  }
  if (assetName == 'src/avif/avif.dart' &&
      arch == Architecture.x64 &&
      // The x64 iOS simulator gets plain C: see AvifBuild._aomTargetCpu.
      os != OS.iOS &&
      !(os == OS.windows
          ? _aomConfiguredWithAvx2()
          : _contains(bytes, 'AOM_SIMD_CAPS'))) {
    throw StateError(
      '$assetName: libaom was built without SIMD. Is nasm installed?',
    );
  }
}

bool _newer((int, int) a, (int, int) b) =>
    a.$1 > b.$1 || (a.$1 == b.$1 && a.$2 > b.$2);

/// The newest glibc the ELF library in [bytes] asks for: the highest of the
/// symbol versions `GLIBC_<major>.<minor>` it names. (0, 0) when it names
/// none.
(int, int) neededGlibc(Uint8List bytes) {
  var newest = (0, 0);
  final text = latin1.decode(bytes);
  for (final match in RegExp(r'GLIBC_(\d+)\.(\d+)').allMatches(text)) {
    final version = (int.parse(match.group(1)!), int.parse(match.group(2)!));
    if (_newer(version, newest)) newest = version;
  }
  return newest;
}

bool _contains(Uint8List bytes, String text) {
  final needle = ascii.encode(text);
  outer:
  for (var i = 0; i + needle.length <= bytes.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (bytes[i + j] != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}

/// Whether libaom was configured for x86-64 with AVX2. For Windows, where
/// the DLL that MSVC links does not show the name the check looks for.
bool _aomConfiguredWithAvx2() {
  final builds = Directory(p.join(_buildDir, 'avif', 'aom', 'build'));
  if (!builds.existsSync()) return false;
  for (final dir in builds.listSync().whereType<Directory>()) {
    if (!p.basename(dir.path).startsWith('windows-x64-')) continue;
    final config = File(p.join(dir.path, 'config', 'aom_config.h'));
    if (config.existsSync() &&
        RegExp(r'#define HAVE_AVX2 1\b').hasMatch(config.readAsStringSync())) {
      return true;
    }
  }
  return false;
}
