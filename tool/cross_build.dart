// Runs the package's build hook for another target, to check that every
// native library cross-compiles and links. Nothing is run on the target.
//
//   dart run tool/cross_build.dart android arm64
//   dart run tool/cross_build.dart android arm
//   dart run tool/cross_build.dart android x64
//   dart run tool/cross_build.dart ios arm64
//   dart run tool/cross_build.dart ios arm64 sim
//   dart run tool/cross_build.dart ios x64 sim
//
// Android needs the NDK (found through ANDROID_HOME or ANDROID_NDK_HOME),
// iOS needs Xcode.
//
// The third-party build trees are kept in .dart_tool/native_build, so a
// second run only rebuilds what changed.
import 'dart:io';
import 'dart:typed_data';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

import '../hook/build.dart' as hook;

/// Libraries the hook builds when nothing is disabled in `user_defines`.
const _expectedLibraries = 10;

/// Android 15 devices can run with 16 KB memory pages, and Google Play asks
/// for libraries that load on them: every loadable segment must be aligned
/// to at least this.
const _androidPageSize = 16384;

Future<void> main(List<String> args) async {
  if (args.length < 2 || args.length > 3) {
    stderr.writeln(
      'usage: dart run tool/cross_build.dart <android|ios> '
      '<arm64|arm|x64> [sim]',
    );
    exit(64);
  }
  final os = switch (args[0]) {
    'android' => OS.android,
    'ios' => OS.iOS,
    _ => throw ArgumentError.value(args[0], 'os', 'android or ios'),
  };
  final arch = switch (args[1]) {
    'arm64' => Architecture.arm64,
    'arm' => Architecture.arm,
    'x64' => Architecture.x64,
    _ => throw ArgumentError.value(args[1], 'arch', 'arm64, arm or x64'),
  };
  final simulator = args.length == 3 && args[2] == 'sim';
  if (args.length == 3 && !simulator) {
    throw ArgumentError.value(args[2], 'sdk', 'sim or nothing');
  }

  final watch = Stopwatch()..start();
  var built = 0;
  await testCodeBuildHook(
    mainMethod: hook.main,
    targetOS: os,
    targetArchitecture: arch,
    targetAndroidNdkApi: os == OS.android ? 24 : null,
    targetIOSSdk: os == OS.iOS
        ? (simulator ? IOSSdk.iPhoneSimulator : IOSSdk.iPhoneOS)
        : null,
    // The hook's own directory is a temporary one here and is deleted at the
    // end; `build_dir` keeps the third-party builds for the next run.
    userDefines: PackageUserDefines(
      workspacePubspec: PackageUserDefinesSource(
        defines: {'build_dir': '.dart_tool/native_build'},
        basePath: Directory.current.uri,
      ),
    ),
    check: (input, output) {
      for (final asset in output.assets.code) {
        final file = File.fromUri(asset.file!);
        if (!file.existsSync() || file.lengthSync() == 0) {
          throw StateError('${asset.id}: ${file.path} is missing or empty');
        }
        var note = '';
        if (os == OS.android) {
          final align = minLoadAlignment(file.readAsBytesSync());
          if (align < _androidPageSize) {
            throw StateError(
              '${asset.id}: a loadable segment is aligned to $align bytes, '
              'Android needs $_androidPageSize (16 KB pages)',
            );
          }
          note = ', segments aligned to $align';
        }
        built++;
        stdout.writeln('${asset.id}  ${file.lengthSync()} bytes$note');
      }
    },
  );
  if (built != _expectedLibraries) {
    stderr.writeln(
      'expected $_expectedLibraries libraries, the hook built $built',
    );
    exit(1);
  }
  stdout.writeln(
    'cross build ok: ${args.join(' ')}, $built libraries, '
    '${watch.elapsed.inSeconds} s',
  );
}

/// The smallest alignment of the loadable segments (`PT_LOAD`) of the ELF
/// file in [elf]: the page size the library can be mapped with.
///
/// Throws [FormatException] if [elf] is not a little-endian ELF file or has
/// no loadable segment.
int minLoadAlignment(Uint8List elf) {
  if (elf.length < 64 ||
      elf[0] != 0x7F ||
      elf[1] != 0x45 ||
      elf[2] != 0x4C ||
      elf[3] != 0x46) {
    throw const FormatException('not an ELF file');
  }
  if (elf[5] != 1) throw const FormatException('not little-endian');
  final is64 = elf[4] == 2;
  final data = ByteData.sublistView(elf);
  final phoff = is64
      ? data.getUint64(0x20, Endian.little)
      : data.getUint32(0x1C, Endian.little);
  final phentsize = data.getUint16(is64 ? 0x36 : 0x2A, Endian.little);
  final phnum = data.getUint16(is64 ? 0x38 : 0x2C, Endian.little);
  int? smallest;
  for (var i = 0; i < phnum; i++) {
    final at = phoff + i * phentsize;
    if (at + phentsize > elf.length) {
      throw const FormatException('program header outside the file');
    }
    const ptLoad = 1;
    if (data.getUint32(at, Endian.little) != ptLoad) continue;
    final align = is64
        ? data.getUint64(at + 0x30, Endian.little)
        : data.getUint32(at + 0x1C, Endian.little);
    if (smallest == null || align < smallest) smallest = align;
  }
  if (smallest == null) throw const FormatException('no loadable segment');
  return smallest;
}
