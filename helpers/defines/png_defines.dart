import 'package:hooks/hooks.dart';

import 'defines.dart';

const _kDefaultPngVersion = '1.6.59';

/// SHA-256 of libpng-1.6.59.tar.gz, as published on
/// https://www.libpng.org/pub/png/libpng.html.
const _kPinnedPngSha256 =
    '86a3e4b501f7f50e392c4e456ea158893e9a595b1c63eb88c7bb9f6cf8772dad';

String _pngUrl(String v) =>
    'https://download.sourceforge.net/libpng/libpng-$v.tar.gz';

class PngDefines extends LibDefines {
  PngDefines._({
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

  factory PngDefines.fromHooks(BuildInput input) {
    const key = 'libpng';
    final (:block, :scoped) = LibDefines.resolveCodecBlockScoped(
      input,
      key,
      aliases: const ['png'],
    );
    final root = block;

    final verRaw = (root['version'] as String?)?.trim();
    final version = (verRaw != null && verRaw.isNotEmpty)
        ? verRaw
        : _kDefaultPngVersion;

    final tarballUriRaw = (root['tarball_uri'] as String?)?.trim();
    final tarballUri = (tarballUriRaw != null && tarballUriRaw.isNotEmpty)
        ? tarballUriRaw
        : null;

    final source = LibDefines.sourceFrom(
      root,
      ctxKey: key,
      tarballUri: tarballUri,
      defaultUrl: _pngUrl(version),
    );

    final android = LibDefines.stringKeyMap(root['android']);
    final sdkRoot = (android['sdk_root'] as String?)?.trim();
    final ndkRoot = (android['ndk_root'] as String?)?.trim();
    final apiLevel = LibDefines.parseAndroidApiLevel(android, ctxKey: key);
    final enabled = LibDefines.parseEnabled(root);

    final skipPlatforms = LibDefines.parseSkipPlatforms(root);

    return PngDefines._(
      version: version,
      source: source,
      defaultUrlBuilder: _pngUrl,
      androidSdkRoot: (sdkRoot?.isEmpty ?? true) ? null : sdkRoot,
      androidNdkRoot: (ndkRoot?.isEmpty ?? true) ? null : ndkRoot,
      androidApiLevel: apiLevel,
      tarballUri: tarballUri,
      tarballSha256: LibDefines.parseTarballSha256(root, scoped: scoped),
      pinnedSha256: version == _kDefaultPngVersion ? _kPinnedPngSha256 : null,
      enabled: enabled,
      skipPlatforms: skipPlatforms,
    );
  }
}
