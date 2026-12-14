import 'package:hooks/hooks.dart';

import 'defines.dart';

const _kDefaultAvifVersion = '1.4.2';

/// SHA-256 of the GitHub archive of the v1.4.2 tag.
const _kPinnedAvifSha256 =
    '2b645287340ba5a631d268b551dc2d72bd73ac33335962dd36dcdb6d8366921d';

String _avifUrl(String v) =>
    'https://github.com/AOMediaCodec/libavif/archive/refs/tags/v$v.tar.gz';

final class AvifDefines extends LibDefines {
  AvifDefines._({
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

  factory AvifDefines.fromHooks(BuildInput input) {
    const key = 'avif';
    final (:block, :scoped) = LibDefines.resolveCodecBlockScoped(input, key);
    final root = block;

    final verRaw = (root['version'] as String?)?.trim();
    final version = (verRaw == null || verRaw.isEmpty)
        ? _kDefaultAvifVersion
        : verRaw;

    final tarballUriRaw = (root['tarball_uri'] as String?)?.trim();
    final tarballUri = (tarballUriRaw != null && tarballUriRaw.isNotEmpty)
        ? tarballUriRaw
        : null;

    final source = LibDefines.sourceFrom(
      root,
      ctxKey: key,
      tarballUri: tarballUri,
      defaultUrl: _avifUrl(version),
    );

    final android = LibDefines.stringKeyMap(root['android']);
    final sdkRoot = (android['sdk_root'] as String?)?.trim();
    final ndkRoot = (android['ndk_root'] as String?)?.trim();
    final apiLevel = LibDefines.parseAndroidApiLevel(android, ctxKey: key);
    final enabled = LibDefines.parseEnabled(root);

    final skipPlatforms = LibDefines.parseSkipPlatforms(root);

    return AvifDefines._(
      version: version,
      source: source,
      defaultUrlBuilder: _avifUrl,
      androidSdkRoot: (sdkRoot?.isEmpty ?? true) ? null : sdkRoot,
      androidNdkRoot: (ndkRoot?.isEmpty ?? true) ? null : ndkRoot,
      androidApiLevel: apiLevel,
      tarballUri: tarballUri,
      tarballSha256: LibDefines.parseTarballSha256(root, scoped: scoped),
      pinnedSha256: version == _kDefaultAvifVersion ? _kPinnedAvifSha256 : null,
      enabled: enabled,
      skipPlatforms: skipPlatforms,
    );
  }
}
