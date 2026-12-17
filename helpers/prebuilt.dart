import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import 'download.dart';
import 'prebuilt_manifest.g.dart';

/// One ready-made library of a release.
final class PrebuiltFile {
  const PrebuiltFile({
    required this.name,
    required this.sha256,
    required this.size,
  });

  /// The file name the library is bundled under, such as
  /// `libimagekit_ffi_png.so`. In the release it is called
  /// `<target>__<name>`.
  final String name;

  /// SHA-256 of the file, lowercase hex.
  final String sha256;

  /// Size in bytes.
  final int size;
}

/// The ready-made libraries of one release, as `tool/prebuilt_manifest.dart`
/// writes them down.
///
/// It is part of the published package, so the checksums are fixed by the
/// package's own checksum on pub.dev.
final class PrebuiltManifest {
  const PrebuiltManifest({
    required this.release,
    required this.baseUrl,
    required this.sourcesDigest,
    required this.androidApi,
    required this.iosVersion,
    required this.macosVersion,
    required this.linuxGlibc,
    required this.files,
  });

  /// No release: every library is built from source.
  static const none = PrebuiltManifest(
    release: '',
    baseUrl: '',
    sourcesDigest: '',
    androidApi: 0,
    iosVersion: (0, 0),
    macosVersion: (0, 0),
    linuxGlibc: (0, 0),
    files: {},
  );

  /// The tag of the GitHub release the files belong to.
  final String release;

  /// Where the files are, ending in a slash.
  final String baseUrl;

  /// Digest of the native sources and build scripts the files were built
  /// from, as `tool/native_digest.dart` computes it.
  final String sourcesDigest;

  /// The Android API level the libraries were built for. They load on that
  /// level and every later one.
  final int androidApi;

  /// The oldest iOS, as (major, minor), the libraries run on.
  final (int, int) iosVersion;

  /// The oldest macOS, as (major, minor), the libraries run on.
  final (int, int) macosVersion;

  /// The oldest glibc, as (major, minor), the Linux libraries load with.
  final (int, int) linuxGlibc;

  /// By `<target>/<asset name>`, such as
  /// `android-arm64/src/png/png_kit.dart`.
  final Map<String, PrebuiltFile> files;
}

/// The name the ready-made libraries for [code]'s target are filed under,
/// such as `android-arm64` or `ios-arm64-sim`. Null for a target that none
/// are made for.
String? prebuiltTarget(CodeConfig code) {
  final arch = switch (code.targetArchitecture) {
    Architecture.arm64 => 'arm64',
    Architecture.x64 => 'x64',
    Architecture.arm => 'arm',
    _ => null,
  };
  if (arch == null) return null;
  final wide = arch != 'arm';
  return switch (code.targetOS) {
    OS.android => 'android-$arch',
    OS.iOS when code.iOS.targetSdk == IOSSdk.iPhoneSimulator && wide =>
      'ios-$arch-sim',
    OS.iOS when arch == 'arm64' => 'ios-arm64',
    OS.macOS when wide => 'macos-$arch',
    OS.linux when wide => 'linux-$arch',
    OS.windows when arch == 'x64' => 'windows-x64',
    _ => null,
  };
}

/// Fetches the ready-made native libraries, so that an app builds without a
/// C toolchain, CMake or Ninja.
final class Prebuilt {
  Prebuilt(
    this.input,
    this.output, {
    this.manifest = prebuiltManifest,
    Logger? logger,
    this.attempts = 3,
    this.retryDelay = const Duration(seconds: 2),
    this.hostGlibc = glibcOfThisSystem,
  }) : _logger = logger ?? Logger('prebuilt');

  final BuildInput input;
  final BuildOutputBuilder output;
  final PrebuiltManifest manifest;
  final Logger _logger;

  /// How often a download is tried, and how long to wait in between.
  final int attempts;
  final Duration retryDelay;

  /// The glibc of the machine the build runs on, which for Linux is taken
  /// to be the one the app runs with. Null when it has another C library.
  final (int, int)? Function() hostGlibc;

  /// Why there is no ready-made library for an asset name [fetch] returned
  /// null for, in a few words. The source build repeats it when it fails
  /// for lack of tools.
  final Map<String, String> reasons = {};

  /// Why the last [fetch] or [provide] that found nothing did so.
  String? whyNot;

  /// Fetches the ready-made library for [assetName] and adds it to the
  /// build output. Returns false, with the reason in [whyNot], when there
  /// is none to use: the caller then builds from source.
  Future<bool> provide(String assetName, {bool stock = true}) async {
    final file = await fetch(assetName, stock: stock);
    if (file == null) return false;
    bundle(assetName, file);
    return true;
  }

  /// Adds [file], which [fetch] returned for [assetName], to the build
  /// output.
  void bundle(String assetName, File file) {
    output.assets.code.add(
      CodeAsset(
        package: input.packageName,
        name: assetName,
        linkMode: DynamicLoadingBundled(),
        file: file.uri,
      ),
    );
  }

  /// The ready-made library for [assetName], downloaded and verified, or
  /// null with the reason in [reasons] when there is none to use. Calls for
  /// different libraries can run side by side.
  ///
  /// [stock] is whether the library is built from the sources this package
  /// pins; any other choice in user_defines needs a source build.
  ///
  /// Throws [BuildError] when the downloaded file does not have the
  /// checksum in the manifest. That is never answered with a source build:
  /// a wrong file means the release or the mirror was tampered with or is
  /// broken, and the person building should hear of it.
  Future<File?> fetch(String assetName, {bool stock = true}) async {
    final code = input.config.code;
    final target = prebuiltTarget(code);
    final entry = target == null ? null : manifest.files['$target/$assetName'];
    final reason = _unusable(code, target, entry, stock: stock);
    if (reason != null) {
      _logger.info('$assetName: built from source ($reason)');
      return _none(assetName, reason);
    }

    final dir = Directory(
      p.join(
        p.fromUri(input.outputDirectoryShared),
        'prebuilt',
        manifest.release,
        target,
      ),
    );
    final file = File(p.join(dir.path, entry!.name));
    if (!file.existsSync() || sha256OfFile(file) != entry.sha256) {
      final url = Uri.parse('$_baseUrl${target}__${entry.name}');
      try {
        await downloadFile(
          url,
          file,
          expectedSha256: entry.sha256,
          attempts: attempts,
          retryDelay: retryDelay,
          log: _logger.info,
        );
      } on DigestMismatch catch (e) {
        throw BuildError(
          message:
              'The ready-made library ${entry.name} for $target does not '
              'have the checksum this version of ${input.packageName} was '
              'published with. Nothing was installed.\n'
              '  url:      ${e.url}\n'
              '  expected: ${e.expected}\n'
              '  actual:   ${e.actual}\n'
              'With `prebuilt_url` set, the mirror serves other files. To '
              'build from source instead, set `prebuilt: false` under '
              'hooks.user_defines.${input.packageName}.',
        );
      } on DownloadFailed catch (e) {
        final reason = 'the ready-made library could not be downloaded: $e';
        _logger.warning('$assetName: $reason');
        return _none(assetName, reason);
      }
      _logger.info('$assetName: downloaded ${entry.name} for $target');
    }
    return file;
  }

  Null _none(String assetName, String reason) {
    reasons[assetName] = reason;
    whyNot = reason;
    return null;
  }

  /// `prebuilt_url` in user_defines names a mirror of the release.
  String get _baseUrl {
    final mirror = input.userDefines['prebuilt_url'];
    final base = mirror is String && mirror.trim().isNotEmpty
        ? mirror.trim()
        : manifest.baseUrl;
    return base.endsWith('/') ? base : '$base/';
  }

  /// Why the ready-made library cannot be used, or null when it can.
  String? _unusable(
    CodeConfig code,
    String? target,
    PrebuiltFile? entry, {
    required bool stock,
  }) {
    if (manifest.files.isEmpty) {
      return 'this version has no ready-made libraries';
    }
    final wanted = input.userDefines['prebuilt'];
    if (wanted == false || wanted == 'false') {
      return '`prebuilt: false` is set';
    }
    if (!stock) return 'user_defines name other sources for it';
    if (entry == null) {
      return 'there is none for ${code.targetOS} ${code.targetArchitecture}';
    }
    switch (code.targetOS) {
      case OS.android:
        final api = code.android.targetNdkApi;
        if (api < manifest.androidApi) {
          return 'they need Android API ${manifest.androidApi}, '
              'the app is built for $api';
        }
      case OS.iOS:
        final v = code.iOS.deploymentVersion;
        if (_older((v.major, v.minor), manifest.iosVersion)) {
          return 'they need iOS ${_dotted(manifest.iosVersion)}, '
              'the app is built for ${v.major}.${v.minor}';
        }
      case OS.macOS:
        final v = code.macOS.deploymentVersion;
        if (_older((v.major, v.minor), manifest.macosVersion)) {
          return 'they need macOS ${_dotted(manifest.macosVersion)}, '
              'the app is built for ${v.major}.${v.minor}';
        }
      case OS.linux:
        // A library built against a newer glibc than the system has does
        // not fail here but when the app loads it.
        final glibc = hostGlibc();
        if (glibc == null) {
          return 'they need glibc, and this system has another C library '
              'or does not tell its version';
        }
        if (_older(glibc, manifest.linuxGlibc)) {
          return 'they need glibc ${_dotted(manifest.linuxGlibc)}, '
              'this system has ${_dotted(glibc)}';
        }
    }
    return null;
  }

  static bool _older((int, int) a, (int, int) b) =>
      a.$1 < b.$1 || (a.$1 == b.$1 && a.$2 < b.$2);

  static String _dotted((int, int) v) => '${v.$1}.${v.$2}';
}

/// The version of the GNU C library of this machine, as (major, minor), or
/// null when it has another one (musl) or `getconf` does not tell.
(int, int)? glibcOfThisSystem() {
  if (!Platform.isLinux) return null;
  try {
    final r = Process.runSync('getconf', ['GNU_LIBC_VERSION']);
    if (r.exitCode != 0) return null;
    return parseGlibcVersion('${r.stdout}');
  } on ProcessException {
    return null;
  }
}

/// Reads `glibc 2.35`, as `getconf GNU_LIBC_VERSION` prints it.
(int, int)? parseGlibcVersion(String text) {
  final match = RegExp(r'^glibc (\d+)\.(\d+)').firstMatch(text.trim());
  if (match == null) return null;
  return (int.parse(match.group(1)!), int.parse(match.group(2)!));
}
