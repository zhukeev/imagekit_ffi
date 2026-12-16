import 'package:hooks/hooks.dart';

import 'defines.dart';

const _kDefaultWebpVersion = '1.6.0';

/// SHA-256 of libwebp-1.6.0.tar.gz (upstream release artifact).
const _kPinnedWebpSha256 =
    'e4ab7009bf0629fd11982d4c2aa83964cf244cffba7347ecd39019a9e38c4564';

String _webpUrl(String v) =>
    'https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-$v.tar.gz';

final class WebpDefines extends LibDefines {
  WebpDefines._({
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

  factory WebpDefines.fromHooks(BuildInput input) {
    const key = 'webp';
    final (:block, :scoped) = LibDefines.resolveCodecBlockScoped(input, key);
    final root = block;

    final verRaw = (root['version'] as String?)?.trim();
    final version = (verRaw == null || verRaw.isEmpty)
        ? _kDefaultWebpVersion
        : verRaw;

    final tarballUriRaw = (root['tarball_uri'] as String?)?.trim();
    final tarballUri = (tarballUriRaw != null && tarballUriRaw.isNotEmpty)
        ? tarballUriRaw
        : null;

    final source = LibDefines.sourceFrom(
      root,
      ctxKey: key,
      tarballUri: tarballUri,
      defaultUrl: _webpUrl(version),
    );

    final android = LibDefines.stringKeyMap(root['android']);
    final sdkRoot = (android['sdk_root'] as String?)?.trim();
    final ndkRoot = (android['ndk_root'] as String?)?.trim();
    final apiLevel = LibDefines.parseAndroidApiLevel(android, ctxKey: key);
    final enabled = LibDefines.parseEnabled(root);

    final skipPlatforms = LibDefines.parseSkipPlatforms(root);

    return WebpDefines._(
      version: version,
      source: source,
      defaultUrlBuilder: _webpUrl,
      androidSdkRoot: (sdkRoot?.isEmpty ?? true) ? null : sdkRoot,
      androidNdkRoot: (ndkRoot?.isEmpty ?? true) ? null : ndkRoot,
      androidApiLevel: apiLevel,
      tarballUri: tarballUri,
      tarballSha256: LibDefines.parseTarballSha256(root, scoped: scoped),
      pinnedSha256: version == _kDefaultWebpVersion ? _kPinnedWebpSha256 : null,
      enabled: enabled,
      skipPlatforms: skipPlatforms,
    );
  }
}
