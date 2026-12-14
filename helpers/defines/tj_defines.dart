import 'package:hooks/hooks.dart';

import 'defines.dart';

const _kDefaultTJVersion = '3.1.2';

/// SHA-256 of libjpeg-turbo-3.1.2.tar.gz (upstream release artifact).
const _kPinnedTJSha256 =
    '8f0012234b464ce50890c490f18194f913a7b1f4e6a03d6644179fa0f867d0cf';

String _tjUrl(String v) =>
    'https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/$v/libjpeg-turbo-$v.tar.gz';

class TJDefines extends LibDefines {
  TJDefines._({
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

  factory TJDefines.fromHooks(BuildInput input) {
    const key = 'turbo_jpeg';
    final (:block, :scoped) = LibDefines.resolveCodecBlockScoped(input, key);
    final root = block;

    final verRaw = (root['version'] as String?)?.trim();
    final version = (verRaw != null && verRaw.isNotEmpty)
        ? verRaw
        : _kDefaultTJVersion;

    final tarballUriRaw = (root['tarball_uri'] as String?)?.trim();
    final tarballUri = (tarballUriRaw != null && tarballUriRaw.isNotEmpty)
        ? tarballUriRaw
        : null;

    final source = LibDefines.sourceFrom(
      root,
      ctxKey: key,
      tarballUri: tarballUri,
      defaultUrl: _tjUrl(version),
    );

    final android = LibDefines.stringKeyMap(root['android']);
    final sdkRoot = (android['sdk_root'] as String?)?.trim();
    final ndkRoot = (android['ndk_root'] as String?)?.trim();
    final apiLevel = LibDefines.parseAndroidApiLevel(android, ctxKey: key);

    final enabled = LibDefines.parseEnabled(root);

    final skipPlatforms = LibDefines.parseSkipPlatforms(root);

    return TJDefines._(
      version: version,
      source: source,
      defaultUrlBuilder: _tjUrl,
      androidSdkRoot: (sdkRoot?.isEmpty ?? true) ? null : sdkRoot,
      androidNdkRoot: (ndkRoot?.isEmpty ?? true) ? null : ndkRoot,
      androidApiLevel: apiLevel,
      tarballUri: tarballUri,
      tarballSha256: LibDefines.parseTarballSha256(root, scoped: scoped),
      // Pin the known digest only for the default upstream release URL; an
      // explicit user_defines sha256 always wins.
      pinnedSha256: version == _kDefaultTJVersion ? _kPinnedTJSha256 : null,
      enabled: enabled,
      skipPlatforms: skipPlatforms,
    );
  }
}
