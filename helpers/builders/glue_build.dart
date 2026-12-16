import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';
import 'package:path/path.dart' as p;

import '../defines/defines.dart';
import 'lib_builder.dart' show noUndefinedFlags;

/// Builds a codec that is only our own C code (no third-party library), such
/// as BMP or QOI. `user_defines` only control whether it is built:
///
/// ```yaml
/// imagekit_ffi:
///   bmp:
///     enabled: true          # default
///     skip_platform: [ios]   # optional
/// ```
final class GlueBuild {
  GlueBuild(
    this.input,
    this.output, {
    required this.key,
    required this.assetName,
    required this.sources,
    this.headers = const [],
    this.flags = const [],
    this.libraries = const [],
  });

  final BuildInput input;
  final BuildOutputBuilder output;

  /// Codec key in user_defines, also used for the library name.
  final String key;

  /// Dart library holding the `@Native` bindings, e.g. `src/bmp/bmp.dart`.
  final String assetName;

  /// C sources relative to the package root.
  final List<String> sources;

  /// Headers relative to the package root, tracked for rebuilds.
  final List<String> headers;

  /// Extra compiler flags.
  final List<String> flags;

  /// System libraries to link, without the `lib` prefix (`m` for libm).
  final List<String> libraries;

  bool isEnabledFor(OS os) {
    final block = LibDefines.resolveCodecBlock(input, key);
    if (!LibDefines.parseEnabled(block)) return false;
    final skip = LibDefines.parseSkipPlatforms(block);
    return !skip.contains(os.name.toLowerCase());
  }

  Future<void> runBuild() async {
    final root = p.fromUri(input.packageRoot);
    await CBuilder.library(
      name: '${input.packageName}_$key',
      assetName: assetName,
      sources: [...sources, ...headers],
      includes: [p.join(root, 'native')],
      flags: [...flags, ...noUndefinedFlags(input.config.code.targetOS)],
      libraries: libraries,
      linkModePreference: LinkModePreference.dynamic,
      defines: const {'NDEBUG': null},
      optimizationLevel: OptimizationLevel.o3,
    ).run(input: input, output: output, logger: Logger(key));
  }
}
