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
import 'dart:io';

import 'package:code_assets/code_assets.dart';

import '../hook/build.dart' as hook;

/// Libraries the hook builds when nothing is disabled in `user_defines`.
const _expectedLibraries = 10;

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
    check: (input, output) {
      for (final asset in output.assets.code) {
        final file = File.fromUri(asset.file!);
        if (!file.existsSync() || file.lengthSync() == 0) {
          throw StateError('${asset.id}: ${file.path} is missing or empty');
        }
        built++;
        stdout.writeln('${asset.id}  ${file.lengthSync()} bytes');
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
