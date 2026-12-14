import 'package:hooks/hooks.dart';

import 'defines.dart';

const _kDefaultGifVersion = '5.2.2';

/// SHA-256 of giflib-5.2.2.tar.gz (upstream release artifact).
const _kPinnedGifSha256 =
    'be7ffbd057cadebe2aa144542fd90c6838c6a083b5e8a9048b8ee3b66b29d5fb';

String _gifUrl(String v) =>
    'https://downloads.sourceforge.net/giflib/giflib-$v.tar.gz';

final class GifDefines extends LibDefines {
  GifDefines._({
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

  factory GifDefines.fromHooks(BuildInput input) {
    const key = 'gif';
    final (:block, :scoped) = LibDefines.resolveCodecBlockScoped(input, key);
    final root = block;

    final verRaw = (root['version'] as String?)?.trim();
    final version = (verRaw == null || verRaw.isEmpty)
        ? _kDefaultGifVersion
        : verRaw;

    final tarballUriRaw = (root['tarball_uri'] as String?)?.trim();
    final tarballUri = (tarballUriRaw != null && tarballUriRaw.isNotEmpty)
        ? tarballUriRaw
        : null;

    final source = LibDefines.sourceFrom(
      root,
      ctxKey: key,
      tarballUri: tarballUri,
      defaultUrl: _gifUrl(version),
    );

    final android = LibDefines.stringKeyMap(root['android']);
    final sdkRoot = (android['sdk_root'] as String?)?.trim();
    final ndkRoot = (android['ndk_root'] as String?)?.trim();
    final apiLevel = LibDefines.parseAndroidApiLevel(android, ctxKey: key);
    final enabled = LibDefines.parseEnabled(root);

    final skipPlatforms = LibDefines.parseSkipPlatforms(root);

    return GifDefines._(
      version: version,
      source: source,
      defaultUrlBuilder: _gifUrl,
      androidSdkRoot: (sdkRoot?.isEmpty ?? true) ? null : sdkRoot,
      androidNdkRoot: (ndkRoot?.isEmpty ?? true) ? null : ndkRoot,
      androidApiLevel: apiLevel,
      tarballUri: tarballUri,
      tarballSha256: LibDefines.parseTarballSha256(root, scoped: scoped),
      pinnedSha256: version == _kDefaultGifVersion ? _kPinnedGifSha256 : null,
      enabled: enabled,
      skipPlatforms: skipPlatforms,
    );
  }
}
