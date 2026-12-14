import 'package:hooks/hooks.dart';

import 'defines.dart';

const _kDefaultJxlVersion = '0.13.0';

/// SHA-256 of the GitHub archive of the v0.13.0 tag (no submodules; the
/// dependencies are fetched separately, see jxl_build.dart).
const _kPinnedJxlSha256 =
    '24d18c9af2d1f5a17730b3f8d3f70a5c16e5ac303f5d9d5fe9dc00cf7ca82af2';

String _jxlUrl(String v) =>
    'https://github.com/libjxl/libjxl/archive/refs/tags/v$v.tar.gz';

final class JxlDefines extends LibDefines {
  JxlDefines._({
    required super.version,
    required super.source,
    required super.defaultUrlBuilder,
    required super.enabled,
    required super.skipPlatforms,
    super.androidSdkRoot,
    super.androidNdkRoot,
    super.androidApiLevel,
    super.tarballUri,
    super.tarballSha256,
    super.pinnedSha256,
  }) : super();

  factory JxlDefines.fromHooks(BuildInput input) {
    const key = 'jxl';
    final (:block, :scoped) = LibDefines.resolveCodecBlockScoped(input, key);
    final root = block;

    final verRaw = (root['version'] as String?)?.trim();
    final version = (verRaw == null || verRaw.isEmpty)
        ? _kDefaultJxlVersion
        : verRaw;

    final tarballUriRaw = (root['tarball_uri'] as String?)?.trim();
    final tarballUri = (tarballUriRaw != null && tarballUriRaw.isNotEmpty)
        ? tarballUriRaw
        : null;

    final source = LibDefines.sourceFrom(
      root,
      ctxKey: key,
      tarballUri: tarballUri,
      defaultUrl: _jxlUrl(version),
    );

    final android = LibDefines.stringKeyMap(root['android']);
    final sdkRoot = (android['sdk_root'] as String?)?.trim();
    final ndkRoot = (android['ndk_root'] as String?)?.trim();
    final apiLevel = LibDefines.parseAndroidApiLevel(android, ctxKey: key);
    final enabled = LibDefines.parseEnabled(root);

    final skipPlatforms = LibDefines.parseSkipPlatforms(root);

    return JxlDefines._(
      version: version,
      source: source,
      defaultUrlBuilder: _jxlUrl,
      androidSdkRoot: (sdkRoot?.isEmpty ?? true) ? null : sdkRoot,
      androidNdkRoot: (ndkRoot?.isEmpty ?? true) ? null : ndkRoot,
      androidApiLevel: apiLevel,
      tarballUri: tarballUri,
      tarballSha256: LibDefines.parseTarballSha256(root, scoped: scoped),
      pinnedSha256: version == _kDefaultJxlVersion ? _kPinnedJxlSha256 : null,
      enabled: enabled,
      skipPlatforms: skipPlatforms,
    );
  }
}
