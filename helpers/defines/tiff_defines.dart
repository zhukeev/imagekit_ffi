import 'package:hooks/hooks.dart';

import 'defines.dart';

const _kDefaultTiffVersion = '4.7.2';

/// SHA-256 of tiff-4.7.2.tar.gz (upstream release artifact).
const _kPinnedTiffSha256 =
    '672bd7d10aee4606171afb864f3570b83340f6a33e2c186dc0512f7145ffdf6a';

String _tiffUrl(String v) =>
    'https://download.osgeo.org/libtiff/tiff-$v.tar.gz';

final class TiffDefines extends LibDefines {
  TiffDefines._({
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

  factory TiffDefines.fromHooks(BuildInput input) {
    const key = 'tiff';
    final (:block, :scoped) = LibDefines.resolveCodecBlockScoped(input, key);
    final root = block;

    final verRaw = (root['version'] as String?)?.trim();
    final version = (verRaw == null || verRaw.isEmpty)
        ? _kDefaultTiffVersion
        : verRaw;

    final tarballUriRaw = (root['tarball_uri'] as String?)?.trim();
    final tarballUri = (tarballUriRaw != null && tarballUriRaw.isNotEmpty)
        ? tarballUriRaw
        : null;

    final source = LibDefines.sourceFrom(
      root,
      ctxKey: key,
      tarballUri: tarballUri,
      defaultUrl: _tiffUrl(version),
    );

    final android = LibDefines.stringKeyMap(root['android']);
    final sdkRoot = (android['sdk_root'] as String?)?.trim();
    final ndkRoot = (android['ndk_root'] as String?)?.trim();
    final apiLevel = LibDefines.parseAndroidApiLevel(android, ctxKey: key);
    final enabled = LibDefines.parseEnabled(root);

    final skipPlatforms = LibDefines.parseSkipPlatforms(root);

    return TiffDefines._(
      version: version,
      source: source,
      defaultUrlBuilder: _tiffUrl,
      androidSdkRoot: (sdkRoot?.isEmpty ?? true) ? null : sdkRoot,
      androidNdkRoot: (ndkRoot?.isEmpty ?? true) ? null : ndkRoot,
      androidApiLevel: apiLevel,
      tarballUri: tarballUri,
      tarballSha256: LibDefines.parseTarballSha256(root, scoped: scoped),
      pinnedSha256: version == _kDefaultTiffVersion ? _kPinnedTiffSha256 : null,
      enabled: enabled,
      skipPlatforms: skipPlatforms,
    );
  }
}
