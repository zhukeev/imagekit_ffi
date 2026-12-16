import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../tool/native_digest.dart';
import '../tool/prebuilt_build.dart' show neededGlibc;
import '../tool/prebuilt_manifest.dart';

const _assets = [
  'src/avif/avif.dart',
  'src/bmp/bmp.dart',
  'src/gif/gif.dart',
  'src/jpeg/turbo_jpeg.dart',
  'src/jxl/jxl.dart',
  'src/ops/ops.dart',
  'src/png/png_kit.dart',
  'src/qoi/qoi.dart',
  'src/tiff/tiff.dart',
  'src/webp/webp.dart',
];

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('imagekit_tools_test');
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  File write(String path, String text) =>
      File(p.joinAll([tmp.path, ...path.split('/')]))
        ..createSync(recursive: true)
        ..writeAsStringSync(text);

  group('nativeDigest', () {
    setUp(() {
      write('native/png/ik_png.c', 'int png;\n');
      write('native/common/ik_pixel.h', '#pragma once\n');
      write('helpers/builders/png_build.dart', 'void png() {}\n');
      write('helpers/defines/png_defines.dart', "const version = '1.6.0';\n");
      write('hook/build.dart', 'void main() {}\n');
      write('tool/prebuilt_build.dart', 'const prebuiltAndroidApi = 24;\n');
    });

    test('is the same for the same files', () {
      final digest = nativeDigest(tmp);
      expect(digest, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(nativeDigest(tmp), digest);
    });

    test('changes with a C source, a build script, a pinned version, the '
        'hook and the system versions', () {
      final seen = {nativeDigest(tmp)};
      write('native/png/ik_png.c', 'int png = 1;\n');
      expect(seen.add(nativeDigest(tmp)), isTrue);
      write('helpers/builders/png_build.dart', 'void png() { }\n');
      expect(seen.add(nativeDigest(tmp)), isTrue);
      write('helpers/defines/png_defines.dart', "const version = '1.6.1';\n");
      expect(seen.add(nativeDigest(tmp)), isTrue);
      write('hook/build.dart', 'void main() { }\n');
      expect(seen.add(nativeDigest(tmp)), isTrue);
      write('tool/prebuilt_build.dart', 'const prebuiltAndroidApi = 21;\n');
      expect(seen.add(nativeDigest(tmp)), isTrue);
    });

    test('changes when a file is added, renamed or removed', () {
      final seen = {nativeDigest(tmp)};
      final added = write('native/png/extra.c', 'int extra;\n');
      expect(seen.add(nativeDigest(tmp)), isTrue);
      added.renameSync(p.join(tmp.path, 'native', 'png', 'other.c'));
      expect(seen.add(nativeDigest(tmp)), isTrue);
      File(p.join(tmp.path, 'native', 'png', 'other.c')).deleteSync();
      expect(seen.add(nativeDigest(tmp)), isFalse);
    });

    test('does not change with what the libraries are not built from', () {
      final digest = nativeDigest(tmp);
      write('helpers/prebuilt.dart', 'void download() {}\n');
      write('helpers/prebuilt_manifest.g.dart', 'const manifest = 1;\n');
      write('lib/imagekit_ffi.dart', 'void api() {}\n');
      write('README.md', '# readme\n');
      expect(nativeDigest(tmp), digest);
    });

    test('reads Windows line endings as Unix ones', () {
      write('native/png/ik_png.c', 'int a;\nint b;\n');
      final unix = nativeDigest(tmp);
      write('native/png/ik_png.c', 'int a;\r\nint b;\r\n');
      expect(nativeDigest(tmp), unix);
    });

    test('a missing input is an error', () {
      File(p.join(tmp.path, 'hook', 'build.dart')).deleteSync();
      expect(() => nativeDigest(tmp), throwsStateError);
    });
  });

  group('manifestSource', () {
    final digest = 'ab' * 32;

    /// What tool/prebuilt_build.dart leaves for [target].
    void target(
      String target, {
      String? sourcesDigest,
      int androidApi = 24,
      Iterable<String> assets = _assets,
      String extension = 'so',
      List<int>? glibc,
    }) {
      final files = <String, String>{};
      for (final asset in assets) {
        final name = 'lib${p.basenameWithoutExtension(asset)}.$extension';
        files[asset] = name;
        write('${target}__$name', 'bytes of $target $asset');
      }
      write(
        '$target.json',
        jsonEncode({
          'target': target,
          'sourcesDigest': sourcesDigest ?? digest,
          'androidApi': androidApi,
          'iosVersion': [13, 0],
          'macosVersion': [10, 15],
          'glibc': ?glibc,
          'files': files,
        }),
      );
    }

    test('lists every library with its size and checksum', () {
      target('android-arm64');
      target('macos-arm64', extension: 'dylib');
      final source = manifestSource(tmp);

      expect(source, contains("release: 'native-abababababab'"));
      expect(
        source,
        contains(
          "baseUrl: 'https://github.com/zhukeev/imagekit_ffi/releases/"
          "download/native-abababababab/'",
        ),
      );
      expect(source, contains("sourcesDigest: '$digest'"));
      expect(source, contains('androidApi: 24'));
      expect(source, contains('iosVersion: (13, 0)'));
      expect(source, contains('macosVersion: (10, 15)'));
      expect("PrebuiltFile(".allMatches(source), hasLength(20));

      final bytes = utf8.encode('bytes of android-arm64 src/png/png_kit.dart');
      expect(
        source,
        contains(
          "'android-arm64/src/png/png_kit.dart': PrebuiltFile("
          "name: 'libpng_kit.so', sha256: '${sha256.convert(bytes)}', "
          'size: ${bytes.length},)',
        ),
      );
      expect(source, contains("'macos-arm64/src/ops/ops.dart': PrebuiltFile("));
    });

    test('takes another address, with or without the last slash', () {
      target('linux-x64', glibc: [2, 28]);
      for (final url in [
        'http://127.0.0.1:8080/x',
        'http://127.0.0.1:8080/x/',
      ]) {
        expect(
          manifestSource(tmp, baseUrl: url),
          contains("baseUrl: 'http://127.0.0.1:8080/x/'"),
        );
      }
    });

    test('takes the newest glibc a Linux target needs', () {
      target('android-arm64');
      expect(manifestSource(tmp), contains('linuxGlibc: (0, 0)'));
      target('linux-arm64', glibc: [2, 17]);
      target('linux-x64', glibc: [2, 28]);
      expect(manifestSource(tmp), contains('linuxGlibc: (2, 28)'));
    });

    test('refuses a Linux target that does not say its glibc', () {
      target('linux-x64');
      expect(
        () => manifestSource(tmp),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('glibc'),
          ),
        ),
      );
    });

    test('refuses targets built from different sources', () {
      target('android-arm64');
      target('android-x64', sourcesDigest: 'cd' * 32);
      expect(
        () => manifestSource(tmp),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('sourcesDigest'),
          ),
        ),
      );
    });

    test('refuses targets built for different systems', () {
      target('android-arm64');
      target('android-x64', androidApi: 21);
      expect(
        () => manifestSource(tmp),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('androidApi'),
          ),
        ),
      );
    });

    test('refuses a target that lacks a library', () {
      target('android-arm64', assets: _assets.take(9));
      expect(
        () => manifestSource(tmp),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('9 libraries'),
          ),
        ),
      );
    });

    test('refuses an index whose file is not there', () {
      target('android-arm64');
      File(p.join(tmp.path, 'android-arm64__libops.so')).deleteSync();
      expect(
        () => manifestSource(tmp),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('is missing'),
          ),
        ),
      );
    });

    test('refuses an index under the name of another target', () {
      target('android-arm64');
      File(
        p.join(tmp.path, 'android-arm64.json'),
      ).renameSync(p.join(tmp.path, 'android-arm.json'));
      expect(() => manifestSource(tmp), throwsStateError);
    });

    test('refuses a directory without an index', () {
      expect(() => manifestSource(tmp), throwsStateError);
    });

    test('names the release after the sources', () {
      expect(releaseTag('0123456789abcdef' * 4), 'native-0123456789ab');
    });
  });

  test('neededGlibc finds the newest symbol version in a library', () {
    List<int> text(String s) => latin1.encode(s);
    final library = Uint8List.fromList([
      0x7F,
      0x45,
      0x4C,
      0x46,
      0,
      0xFF,
      0x80,
      ...text('memcpy\x00GLIBC_2.14\x00libc.so.6\x00GLIBC_2.2.5\x00'),
      ...text('pthread_create\x00GLIBC_2.34\x00GLIBC_2.4\x00'),
    ]);
    expect(neededGlibc(library), (2, 34));
    expect(neededGlibc(Uint8List.fromList(text('no versions'))), (0, 0));
  });
}
