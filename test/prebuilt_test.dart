import 'dart:io';
import 'dart:typed_data';

import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:hooks/hooks.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../helpers/download.dart';
import '../helpers/prebuilt.dart';

const _asset = 'src/ops/ops.dart';
const _fileName = 'libimagekit_ffi_ops.so';

/// A local web server that answers each path with the statuses queued for
/// it, one per request, and then with its bytes.
final class _Server {
  _Server._(this._server);

  static Future<_Server> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final self = _Server._(server);
    server.listen((request) async {
      final path = request.uri.path;
      self.requests.add(path);
      final queued = self.statuses[path];
      final status = queued != null && queued.isNotEmpty
          ? queued.removeAt(0)
          : (self.files.containsKey(path) ? 200 : 404);
      request.response.statusCode = status;
      if (status == 200) request.response.add(self.files[path]!);
      await request.response.close();
    });
    return self;
  }

  final HttpServer _server;
  final files = <String, List<int>>{};
  final statuses = <String, List<int>>{};
  final requests = <String>[];

  Uri url(String path) => Uri.parse('http://127.0.0.1:${_server.port}$path');
  String get base => 'http://127.0.0.1:${_server.port}/';

  Future<void> close() => _server.close(force: true);
}

String _hex(List<int> bytes) => sha256.convert(bytes).toString();

/// Runs [body] with the input and output of a real build hook invocation.
Future<void> _inHook(
  Future<void> Function(BuildInput input, BuildOutputBuilder output) body, {
  OS? os,
  Architecture? arch,
  int? androidApi,
  IOSSdk? iosSdk,
  AppleVersion? ios,
  AppleVersion? macos,
  Map<String, Object?> defines = const {},
  void Function(BuildInput input, BuildOutput output)? check,
}) => testCodeBuildHook(
  mainMethod: (args) => build(args, body),
  check: check ?? (_, _) {},
  targetOS: os,
  targetArchitecture: arch,
  targetAndroidNdkApi: androidApi ?? 30,
  targetIOSSdk: iosSdk ?? IOSSdk.iPhoneOS,
  iOSDeploymentVersion: ios,
  macOSDeploymentVersion: macos,
  userDefines: PackageUserDefines(
    workspacePubspec: PackageUserDefinesSource(
      defines: defines,
      basePath: Directory.current.uri,
    ),
  ),
);

PrebuiltManifest _manifest(
  String base,
  Map<String, PrebuiltFile> files, {
  int androidApi = 24,
  (int, int) ios = (13, 0),
  (int, int) macos = (10, 15),
  (int, int) glibc = (2, 28),
}) => PrebuiltManifest(
  release: 'native-test',
  baseUrl: base,
  sourcesDigest: 'digest',
  androidApi: androidApi,
  iosVersion: ios,
  macosVersion: macos,
  linuxGlibc: glibc,
  files: files,
);

void main() {
  late _Server server;
  late Directory tmp;
  final library = Uint8List.fromList(List.generate(5000, (i) => i * 7 % 256));

  setUp(() async {
    server = await _Server.start();
    tmp = Directory.systemTemp.createTempSync('imagekit_prebuilt_test');
  });

  tearDown(() async {
    await server.close();
    tmp.deleteSync(recursive: true);
  });

  group('downloadFile', () {
    test('writes the bytes and leaves no temporary file', () async {
      server.files['/a.bin'] = library;
      final dst = File(p.join(tmp.path, 'sub', 'a.bin'));
      await downloadFile(
        server.url('/a.bin'),
        dst,
        expectedSha256: _hex(library),
      );
      expect(dst.readAsBytesSync(), library);
      expect(tmp.listSync(recursive: true).whereType<File>(), hasLength(1));
    });

    test('accepts a checksum in upper case', () async {
      server.files['/a.bin'] = library;
      final dst = File(p.join(tmp.path, 'a.bin'));
      await downloadFile(
        server.url('/a.bin'),
        dst,
        expectedSha256: _hex(library).toUpperCase(),
      );
      expect(dst.existsSync(), isTrue);
    });

    test('a wrong checksum leaves nothing behind and is not retried', () async {
      server.files['/a.bin'] = library;
      final dst = File(p.join(tmp.path, 'a.bin'));
      await expectLater(
        downloadFile(
          server.url('/a.bin'),
          dst,
          expectedSha256: _hex([1, 2, 3]),
          retryDelay: Duration.zero,
        ),
        throwsA(
          isA<DigestMismatch>()
              .having((e) => e.expected, 'expected', _hex([1, 2, 3]))
              .having((e) => e.actual, 'actual', _hex(library)),
        ),
      );
      expect(tmp.listSync(), isEmpty);
      expect(server.requests, hasLength(1));
    });

    test('a wrong checksum keeps the file that was there', () async {
      server.files['/a.bin'] = library;
      final dst = File(p.join(tmp.path, 'a.bin'))..writeAsBytesSync([9, 9]);
      await expectLater(
        downloadFile(server.url('/a.bin'), dst, expectedSha256: _hex([1])),
        throwsA(isA<DigestMismatch>()),
      );
      expect(dst.readAsBytesSync(), [9, 9]);
    });

    test('replaces a file that was there', () async {
      server.files['/a.bin'] = library;
      final dst = File(p.join(tmp.path, 'a.bin'))..writeAsBytesSync([9, 9]);
      await downloadFile(server.url('/a.bin'), dst);
      expect(dst.readAsBytesSync(), library);
    });

    test('tries again after a server error', () async {
      server.files['/a.bin'] = library;
      server.statuses['/a.bin'] = [503, 429];
      final dst = File(p.join(tmp.path, 'a.bin'));
      final log = <String>[];
      await downloadFile(
        server.url('/a.bin'),
        dst,
        retryDelay: Duration.zero,
        log: log.add,
      );
      expect(dst.readAsBytesSync(), library);
      expect(server.requests, hasLength(3));
      expect(log, hasLength(2));
    });

    test('gives up after the last try', () async {
      server.files['/a.bin'] = library;
      server.statuses['/a.bin'] = [500, 500, 500];
      final dst = File(p.join(tmp.path, 'a.bin'));
      await expectLater(
        downloadFile(
          server.url('/a.bin'),
          dst,
          attempts: 3,
          retryDelay: Duration.zero,
        ),
        throwsA(isA<DownloadFailed>()),
      );
      expect(server.requests, hasLength(3));
      expect(tmp.listSync(), isEmpty);
    });

    test('a missing file is not retried', () async {
      final dst = File(p.join(tmp.path, 'a.bin'));
      await expectLater(
        downloadFile(server.url('/nope'), dst, retryDelay: Duration.zero),
        throwsA(
          isA<DownloadFailed>().having(
            (e) => e.reason,
            'reason',
            contains('404'),
          ),
        ),
      );
      expect(server.requests, hasLength(1));
    });

    test('no server is a failed download', () async {
      final url = server.url('/a.bin');
      await server.close();
      final dst = File(p.join(tmp.path, 'a.bin'));
      await expectLater(
        downloadFile(url, dst, attempts: 2, retryDelay: Duration.zero),
        throwsA(isA<DownloadFailed>()),
      );
      expect(tmp.listSync(), isEmpty);
    });
  });

  group('prebuiltTarget', () {
    Future<String?> targetOf(OS os, Architecture arch, {IOSSdk? iosSdk}) async {
      String? target;
      await _inHook(
        (input, output) async => target = prebuiltTarget(input.config.code),
        os: os,
        arch: arch,
        iosSdk: iosSdk,
      );
      return target;
    }

    test('names every target libraries are made for', () async {
      expect(await targetOf(OS.android, Architecture.arm64), 'android-arm64');
      expect(await targetOf(OS.android, Architecture.arm), 'android-arm');
      expect(await targetOf(OS.android, Architecture.x64), 'android-x64');
      expect(await targetOf(OS.iOS, Architecture.arm64), 'ios-arm64');
      expect(
        await targetOf(
          OS.iOS,
          Architecture.arm64,
          iosSdk: IOSSdk.iPhoneSimulator,
        ),
        'ios-arm64-sim',
      );
      expect(
        await targetOf(
          OS.iOS,
          Architecture.x64,
          iosSdk: IOSSdk.iPhoneSimulator,
        ),
        'ios-x64-sim',
      );
      expect(await targetOf(OS.macOS, Architecture.arm64), 'macos-arm64');
      expect(await targetOf(OS.macOS, Architecture.x64), 'macos-x64');
      expect(await targetOf(OS.linux, Architecture.x64), 'linux-x64');
      expect(await targetOf(OS.linux, Architecture.arm64), 'linux-arm64');
      expect(await targetOf(OS.windows, Architecture.x64), 'windows-x64');
    });

    test('has no name for the others', () async {
      expect(await targetOf(OS.windows, Architecture.arm64), isNull);
      expect(await targetOf(OS.android, Architecture.ia32), isNull);
      expect(await targetOf(OS.android, Architecture.riscv64), isNull);
      expect(await targetOf(OS.linux, Architecture.arm), isNull);
      expect(await targetOf(OS.iOS, Architecture.x64), isNull);
    });
  });

  test('parseGlibcVersion reads what getconf prints', () {
    expect(parseGlibcVersion('glibc 2.35\n'), (2, 35));
    expect(parseGlibcVersion('glibc 2.4'), (2, 4));
    expect(parseGlibcVersion(''), isNull);
    expect(parseGlibcVersion('musl 1.2.5'), isNull);
  });

  group('Prebuilt.provide', () {
    /// A manifest with the one library, for [target].
    PrebuiltManifest one(
      String target, {
      List<int>? bytes,
      int androidApi = 24,
      (int, int) ios = (13, 0),
      (int, int) macos = (10, 15),
    }) => _manifest(
      server.base,
      {
        '$target/$_asset': PrebuiltFile(
          name: _fileName,
          sha256: _hex(bytes ?? library),
          size: (bytes ?? library).length,
        ),
      },
      androidApi: androidApi,
      ios: ios,
      macos: macos,
    );

    test('downloads the library and adds it to the output', () async {
      server.files['/android-arm64__$_fileName'] = library;
      late Uri bundled;
      await _inHook(
        (input, output) async {
          final prebuilt = Prebuilt(
            input,
            output,
            manifest: one('android-arm64'),
          );
          expect(await prebuilt.provide(_asset), isTrue);
          expect(prebuilt.whyNot, isNull);
        },
        os: OS.android,
        arch: Architecture.arm64,
        check: (input, output) {
          final asset = output.assets.code.single;
          expect(asset.id, 'package:imagekit_ffi/$_asset');
          expect(asset.linkMode, isA<DynamicLoadingBundled>());
          bundled = asset.file!;
          expect(p.basename(bundled.path), _fileName);
          expect(File.fromUri(bundled).readAsBytesSync(), library);
          expect(
            p.isWithin(
              p.fromUri(input.outputDirectoryShared),
              p.fromUri(bundled),
            ),
            isTrue,
          );
        },
      );
      expect(server.requests, ['/android-arm64__$_fileName']);
    });

    test('uses the downloaded file again without asking the server', () async {
      server.files['/android-arm64__$_fileName'] = library;
      await _inHook(
        (input, output) async {
          final manifest = one('android-arm64');
          expect(
            await Prebuilt(input, output, manifest: manifest).provide(_asset),
            isTrue,
          );
          expect(
            await Prebuilt(input, output, manifest: manifest).provide(_asset),
            isTrue,
          );
        },
        os: OS.android,
        arch: Architecture.arm64,
      );
      expect(server.requests, hasLength(1));
    });

    test('fetches again when the kept file was changed', () async {
      server.files['/android-arm64__$_fileName'] = library;
      await _inHook(
        (input, output) async {
          final manifest = one('android-arm64');
          await Prebuilt(input, output, manifest: manifest).provide(_asset);
          final kept = File(
            p.join(
              p.fromUri(input.outputDirectoryShared),
              'prebuilt',
              'native-test',
              'android-arm64',
              _fileName,
            ),
          );
          expect(kept.existsSync(), isTrue);
          kept.writeAsBytesSync([0, 1, 2]);
          await Prebuilt(input, output, manifest: manifest).provide(_asset);
          expect(kept.readAsBytesSync(), library);
        },
        os: OS.android,
        arch: Architecture.arm64,
      );
      expect(server.requests, hasLength(2));
    });

    test('a wrong checksum fails the build and installs nothing', () async {
      server.files['/android-arm64__$_fileName'] = [...library]..[10] ^= 1;
      await _inHook(
        (input, output) async {
          final prebuilt = Prebuilt(
            input,
            output,
            manifest: one('android-arm64'),
            retryDelay: Duration.zero,
          );
          await expectLater(
            prebuilt.provide(_asset),
            throwsA(
              isA<BuildError>().having(
                (e) => e.message,
                'message',
                allOf(
                  contains(_hex(library)),
                  contains('Nothing was installed'),
                  contains('prebuilt: false'),
                ),
              ),
            ),
          );
          final dir = Directory(
            p.join(p.fromUri(input.outputDirectoryShared), 'prebuilt'),
          );
          expect(dir.listSync(recursive: true).whereType<File>(), isEmpty);
        },
        os: OS.android,
        arch: Architecture.arm64,
        check: (input, output) => expect(output.assets.code, isEmpty),
      );
      expect(server.requests, hasLength(1));
    });

    test('no server means a source build, with the reason', () async {
      final manifest = one('android-arm64');
      await server.close();
      await _inHook(
        (input, output) async {
          final prebuilt = Prebuilt(
            input,
            output,
            manifest: manifest,
            attempts: 2,
            retryDelay: Duration.zero,
          );
          expect(await prebuilt.provide(_asset), isFalse);
          expect(prebuilt.whyNot, contains('could not be downloaded'));
        },
        os: OS.android,
        arch: Architecture.arm64,
        check: (input, output) => expect(output.assets.code, isEmpty),
      );
    });

    test('`prebuilt_url` names a mirror', () async {
      server.files['/mirror/android-arm64__$_fileName'] = library;
      await _inHook(
        (input, output) async {
          final manifest = _manifest('http://127.0.0.1:1/', {
            'android-arm64/$_asset': PrebuiltFile(
              name: _fileName,
              sha256: _hex(library),
              size: library.length,
            ),
          });
          expect(
            await Prebuilt(input, output, manifest: manifest).provide(_asset),
            isTrue,
          );
        },
        os: OS.android,
        arch: Architecture.arm64,
        // Without the trailing slash, which is added.
        defines: {'prebuilt_url': '${server.base}mirror'},
      );
      expect(server.requests, ['/mirror/android-arm64__$_fileName']);
    });

    /// Expects a source build for [reason], without a request to the server.
    Future<void> expectSourceBuild(
      Pattern reason, {
      required PrebuiltManifest Function() manifest,
      OS os = OS.android,
      Architecture arch = Architecture.arm64,
      int? androidApi,
      AppleVersion? ios,
      AppleVersion? macos,
      Map<String, Object?> defines = const {},
      bool stock = true,
    }) async {
      await _inHook(
        (input, output) async {
          final prebuilt = Prebuilt(input, output, manifest: manifest());
          expect(await prebuilt.provide(_asset, stock: stock), isFalse);
          expect(prebuilt.whyNot, contains(reason));
        },
        os: os,
        arch: arch,
        androidApi: androidApi,
        ios: ios,
        macos: macos,
        defines: defines,
        check: (input, output) => expect(output.assets.code, isEmpty),
      );
      expect(server.requests, isEmpty);
    }

    test('`prebuilt: false` turns it off', () async {
      await expectSourceBuild(
        'prebuilt: false',
        manifest: () => one('android-arm64'),
        defines: {'prebuilt': false},
      );
    });

    test('a library with other sources is built from them', () async {
      await expectSourceBuild(
        'other sources',
        manifest: () => one('android-arm64'),
        stock: false,
      );
    });

    test('a target without a library is built from source', () async {
      await expectSourceBuild(
        'there is none for',
        manifest: () => one('android-arm64'),
        arch: Architecture.x64,
      );
      await expectSourceBuild(
        'there is none for',
        manifest: () => one('android-arm64'),
        arch: Architecture.riscv64,
      );
    });

    test('a release without files is built from source', () async {
      await expectSourceBuild(
        'no ready-made libraries',
        manifest: () => PrebuiltManifest.none,
      );
    });

    test('an app for an older Android is built from source', () async {
      await expectSourceBuild(
        'Android API 24',
        manifest: () => one('android-arm64'),
        androidApi: 23,
      );
    });

    test('an app for the same Android gets the library', () async {
      server.files['/android-arm64__$_fileName'] = library;
      await _inHook(
        (input, output) async {
          final prebuilt = Prebuilt(
            input,
            output,
            manifest: one('android-arm64'),
          );
          expect(await prebuilt.provide(_asset), isTrue);
        },
        os: OS.android,
        arch: Architecture.arm64,
        androidApi: 24,
      );
    });

    test('an app for an older iOS or macOS is built from source', () async {
      await expectSourceBuild(
        'iOS 13.0',
        manifest: () => one('ios-arm64'),
        os: OS.iOS,
        ios: AppleVersion(12, minor: 4),
      );
      await expectSourceBuild(
        'macOS 10.15',
        manifest: () => one('macos-arm64'),
        os: OS.macOS,
        macos: AppleVersion(10, minor: 14),
      );
    });

    test('Linux: the glibc of the system decides', () async {
      server.files['/linux-x64__$_fileName'] = library;
      Future<void> onLinux(
        (int, int)? system, {
        required bool provided,
        String? reason,
      }) => _inHook(
        (input, output) async {
          final prebuilt = Prebuilt(
            input,
            output,
            manifest: one('linux-x64'),
            hostGlibc: () => system,
          );
          expect(await prebuilt.provide(_asset), provided);
          if (reason != null) expect(prebuilt.whyNot, contains(reason));
        },
        os: OS.linux,
        arch: Architecture.x64,
      );

      await onLinux((2, 28), provided: true);
      await onLinux((2, 41), provided: true);
      await onLinux((3, 0), provided: true);
      await onLinux(
        (2, 27),
        provided: false,
        reason: 'they need glibc 2.28, this system has 2.27',
      );
      // musl, or a system that does not say.
      await onLinux(null, provided: false, reason: 'another C library');
    });

    test('an app for the same iOS or macOS gets the library', () async {
      server.files['/ios-arm64__$_fileName'] = library;
      server.files['/macos-arm64__$_fileName'] = library;
      await _inHook(
        (input, output) async {
          final prebuilt = Prebuilt(input, output, manifest: one('ios-arm64'));
          expect(await prebuilt.provide(_asset), isTrue);
        },
        os: OS.iOS,
        arch: Architecture.arm64,
        ios: AppleVersion(13),
      );
      await _inHook(
        (input, output) async {
          final prebuilt = Prebuilt(
            input,
            output,
            manifest: one('macos-arm64'),
          );
          expect(await prebuilt.provide(_asset), isTrue);
        },
        os: OS.macOS,
        arch: Architecture.arm64,
        macos: AppleVersion(10, minor: 15),
      );
    });
  });
}
