import 'package:test/test.dart';

import '../helpers/defines/defines.dart';

String _defaultUrl(String v) => 'https://upstream.example/lib-$v.tar.gz';

LibDefines _defines({
  required LibSource source,
  String? userSha,
  String? pinned = 'pinned',
  String? tarballUri,
  String version = '1.0.0',
  int? androidApiLevel,
}) => LibDefines(
  version: version,
  source: source,
  defaultUrlBuilder: _defaultUrl,
  enabled: true,
  tarballUri: tarballUri,
  tarballSha256: userSha,
  pinnedSha256: pinned,
  androidApiLevel: androidApiLevel,
);

void main() {
  group('downloadSha256', () {
    test('pinned digest applies to the default upstream URL', () {
      final d = _defines(source: LibSource.download(url: _defaultUrl('1.0.0')));
      expect(d.downloadSha256, 'pinned');
    });

    test('pinned digest is NOT applied to a custom URL', () {
      final d = _defines(
        source: LibSource.download(
          url: 'https://mirror.example/patched.tar.gz',
        ),
      );
      expect(d.downloadSha256, isNull);
    });

    test('user digest wins over pin, source digest wins over both', () {
      expect(
        _defines(
          source: LibSource.download(url: _defaultUrl('1.0.0')),
          userSha: 'user',
        ).downloadSha256,
        'user',
      );
      expect(
        _defines(
          source: LibSource.download(url: _defaultUrl('1.0.0'), sha256: 'src'),
          userSha: 'user',
        ).downloadSha256,
        'src',
      );
    });

    test('user digest applies to a custom URL', () {
      final d = _defines(
        source: LibSource.download(url: 'https://mirror.example/x.tar.gz'),
        userSha: 'user',
      );
      expect(d.downloadSha256, 'user');
    });
  });

  group('isStock', () {
    final stockSource = LibSource.download(url: _defaultUrl('1.0.0'));

    test('the pinned version from the default URL is stock', () {
      expect(_defines(source: stockSource).isStock, isTrue);
    });

    test('repeating the pinned digest changes nothing', () {
      expect(_defines(source: stockSource, userSha: 'PINNED').isStock, isTrue);
      expect(
        _defines(
          source: LibSource.download(
            url: _defaultUrl('1.0.0'),
            sha256: 'pinned',
          ),
        ).isStock,
        isTrue,
      );
    });

    test('another digest is another library', () {
      expect(_defines(source: stockSource, userSha: 'user').isStock, isFalse);
    });

    test('another version has no pin and is not stock', () {
      final d = _defines(
        source: LibSource.download(url: _defaultUrl('2.0.0')),
        version: '2.0.0',
        pinned: null,
      );
      expect(d.isStock, isFalse);
    });

    test('a mirror, a local tree and the system library are not stock', () {
      expect(
        _defines(
          source: LibSource.download(url: 'https://mirror.example/x.tar.gz'),
        ).isStock,
        isFalse,
      );
      expect(
        _defines(
          source: LibSource.download(
            url: 'https://mirror.example/x.tar.gz',
            sha256: 'pinned',
          ),
        ).isStock,
        isFalse,
      );
      expect(
        _defines(source: LibSource.vendored(path: 'third_party/x')).isStock,
        isFalse,
      );
      expect(_defines(source: const LibSource.system()).isStock, isFalse);
    });

    test('an Android API level of its own is not stock', () {
      expect(
        _defines(source: stockSource, androidApiLevel: 21).isStock,
        isFalse,
      );
    });
  });

  group('sourceFrom', () {
    test('tarball_uri is used when no source map is given', () {
      final s = LibDefines.sourceFrom(
        const {},
        ctxKey: 'x',
        tarballUri: 'https://mirror.example/x.tar.gz',
        defaultUrl: _defaultUrl('1.0.0'),
      );
      expect(
        _defines(source: s).downloadUrl,
        'https://mirror.example/x.tar.gz',
      );
    });

    test('falls back to the default URL', () {
      final s = LibDefines.sourceFrom(
        const {},
        ctxKey: 'x',
        tarballUri: null,
        defaultUrl: _defaultUrl('1.0.0'),
      );
      expect(_defines(source: s).downloadUrl, _defaultUrl('1.0.0'));
    });
  });

  group('parseTarballSha256', () {
    test('reads sha256 / tarball_sha256 from a codec-scoped block', () {
      expect(LibDefines.parseTarballSha256({'sha256': 'a'}, scoped: true), 'a');
      expect(
        LibDefines.parseTarballSha256({'tarball_sha256': 'b'}, scoped: true),
        'b',
      );
    });

    test('ignores digests from the flat (shared) layout', () {
      expect(
        LibDefines.parseTarballSha256({'sha256': 'a'}, scoped: false),
        isNull,
      );
    });
  });

  group('parseAndroidApiLevel', () {
    test('accepts ints and numeric strings', () {
      expect(
        LibDefines.parseAndroidApiLevel({'api_level': 24}, ctxKey: 'x'),
        24,
      );
      expect(
        LibDefines.parseAndroidApiLevel({'api_level': ' 26 '}, ctxKey: 'x'),
        26,
      );
      expect(LibDefines.parseAndroidApiLevel({}, ctxKey: 'x'), isNull);
    });

    test('rejects out-of-range or non-numeric values', () {
      expect(
        () => LibDefines.parseAndroidApiLevel({'api_level': 0}, ctxKey: 'x'),
        throwsStateError,
      );
      expect(
        () => LibDefines.parseAndroidApiLevel({'api_level': -1}, ctxKey: 'x'),
        throwsStateError,
      );
      expect(
        () => LibDefines.parseAndroidApiLevel({'api_level': 99}, ctxKey: 'x'),
        throwsStateError,
      );
      expect(
        () =>
            LibDefines.parseAndroidApiLevel({'api_level': 'abc'}, ctxKey: 'x'),
        throwsStateError,
      );
    });
  });

  test('parseEnabled accepts enabled / enable and defaults to true', () {
    expect(LibDefines.parseEnabled({}), isTrue);
    expect(LibDefines.parseEnabled({'enabled': false}), isFalse);
    expect(LibDefines.parseEnabled({'enable': false}), isFalse);
  });
}
