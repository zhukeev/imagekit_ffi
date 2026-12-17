// Builds and runs a small app that depends on this package the way an app
// of a user does: from a copy outside the checkout that cannot be written
// to, as the pub cache can be. Every codec then encodes and decodes a
// picture in the built app.
//
//   dart run tool/consumer_check.dart [options]
//
//   --prebuilt-dir <dir>  use the ready-made libraries tool/prebuilt_build.dart
//                         wrote to <dir>: the copy gets their manifest, and a
//                         web server on this machine stands in for the release
//   --source              the app sets `prebuilt: false`
//   --no-tools            hide cmake and ninja from the build
//   --expect <what>       what the build has to do, when it is not what the
//                         options above imply:
//                           prebuilt  download every library
//                           source    build every library
//                           error     fail, and say that cmake and ninja are
//                                     missing
//   --flutter <target>    also build a Flutter app: apk, ios (simulator),
//                         macos, linux or windows. Can be given more than once
//   --device <id>         run the integration test of the Android or iOS app
//                         on a device, emulator or simulator
//   --work <dir>          where the copy and the apps go; kept afterwards.
//                         Default: a temporary directory, deleted at the end
import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import 'prebuilt_manifest.dart' show manifestSource;

const _package = 'imagekit_ffi';

/// The suffixes of the ten libraries, `libimagekit_ffi_<suffix>`.
const _libraries = {
  'turbo_jpeg',
  'png',
  'webp',
  'gif',
  'tiff',
  'avif',
  'jxl',
  'bmp',
  'qoi',
  'ops',
};

const _passed = 'all 9 codecs ok';

/// Encodes a small picture with every codec, decodes it back and halves it.
const _smokeSource = r'''
import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';

/// One line per codec; a line that starts with "FAILED" is a failure.
List<String> smoke() {
  const w = 64, h = 48;
  final rgba = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    rgba[i * 4] = i % 251;
    rgba[i * 4 + 1] = (i * 7) % 253;
    rgba[i * 4 + 2] = (i * 13) % 255;
    rgba[i * 4 + 3] = 255;
  }
  return [
    for (final format in ImageFormat.values)
      () {
        try {
          final source = NativeImage.fromPixels(rgba, w, h);
          final bytes = source.encode(format);
          source.dispose();
          final back = NativeImage.decode(bytes)..resize(width: 32);
          final ok = back.width == 32 && back.height == 24;
          back.dispose();
          return ok
              ? '${format.name}: ${bytes.length} bytes'
              : 'FAILED ${format.name}: wrong size';
        } catch (e) {
          return 'FAILED ${format.name}: $e';
        }
      }(),
  ];
}
''';

const _cliMainSource = r'''
import 'dart:io';

import 'package:consumer_cli/smoke.dart';

void main() {
  final lines = smoke();
  lines.forEach(print);
  final failed = lines.where((l) => l.startsWith('FAILED')).length;
  if (failed > 0) {
    stderr.writeln('$failed codecs failed');
    exit(1);
  }
  print('all ${lines.length} codecs ok');
}
''';

const _flutterMainSource = r'''
import 'package:flutter/widgets.dart';

import 'smoke.dart';

void main() {
  final lines = smoke();
  for (final line in lines) {
    debugPrint('imagekit smoke: $line');
  }
  runApp(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: Text(lines.join('\n'))),
    ),
  );
}
''';

const _flutterTestSource = r'''
import 'package:consumer_flutter/smoke.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('every codec encodes and decodes on this device', (tester) async {
    final lines = smoke();
    for (final line in lines) {
      // ignore: avoid_print
      print('imagekit smoke: $line');
    }
    expect(lines, hasLength(9));
    expect(lines.where((l) => l.startsWith('FAILED')), isEmpty);
  });
}
''';

enum _Expect { prebuilt, source, error }

Never _fail(String message) {
  stderr.writeln('consumer check FAILED: $message');
  exit(1);
}

Never _usage(String message) {
  stderr.writeln('$message\nsee the top of tool/consumer_check.dart');
  exit(64);
}

Future<void> main(List<String> args) async {
  String? prebuiltDir, workDir, device;
  var source = false, noTools = false;
  _Expect? expect;
  final flutterTargets = <String>[];
  for (var i = 0; i < args.length; i++) {
    String value() =>
        ++i < args.length ? args[i] : _usage('${args[i - 1]} needs a value');
    switch (args[i]) {
      case '--prebuilt-dir':
        prebuiltDir = value();
      case '--work':
        workDir = value();
      case '--device':
        device = value();
      case '--source':
        source = true;
      case '--no-tools':
        noTools = true;
      case '--expect':
        final name = value();
        expect =
            _Expect.values.asNameMap()[name] ??
            _usage('--expect $name: prebuilt, source or error');
      case '--flutter':
        final target = value();
        if (!const [
          'apk',
          'ios',
          'macos',
          'linux',
          'windows',
        ].contains(target)) {
          _usage('--flutter $target: apk, ios, macos, linux or windows');
        }
        flutterTargets.add(target);
      default:
        _usage('unknown option ${args[i]}');
    }
  }
  if (device != null && flutterTargets.isEmpty) {
    _usage('--device needs --flutter');
  }

  final work = workDir != null
      ? (Directory(workDir)..createSync(recursive: true))
      : Directory.systemTemp.createTempSync('imagekit_consumer');
  final check = _Check(
    // Symbolic links resolved: macOS keeps its temporary files behind one.
    work: Directory(work.resolveSymbolicLinksSync()),
    source: source,
    noTools: noTools,
    expect: expect,
  );
  var ok = false;
  try {
    await check.copyPackage(
      prebuiltDir == null ? null : Directory(prebuiltDir),
    );
    await check.dartCli();
    for (final target in flutterTargets) {
      await check.flutterApp(target, device: device);
    }
    check.packageUntouched();
    ok = true;
  } finally {
    await check.close();
    if (workDir == null) {
      check.makeWritable();
      work.deleteSync(recursive: true);
    } else if (!ok) {
      stderr.writeln('the apps are kept in ${work.path}');
    }
  }
  stdout.writeln('consumer check ok');
}

final class _Check {
  _Check({
    required this.work,
    required this.source,
    required this.noTools,
    required _Expect? expect,
  }) : _wanted = expect;

  final Directory work;
  final bool source;
  final bool noTools;
  final _Expect? _wanted;

  late final Directory _pkg = Directory(p.join(work.path, 'pkg'));
  late final Set<String> _packageFiles;
  late final String _manifest;
  HttpServer? _server;
  final _served = <String>[];

  /// Copies the files of the package that git knows about, as `dart pub
  /// publish` takes them, and takes the write permission away.
  Future<void> copyPackage(Directory? prebuilt) async {
    if (_pkg.existsSync()) {
      makeWritable();
      _pkg.deleteSync(recursive: true);
    }
    final listed = await Process.run('git', [
      'ls-files',
      '-z',
      '--cached',
      '--others',
      '--exclude-standard',
    ]);
    if (listed.exitCode != 0) _fail('git ls-files: ${listed.stderr}');
    // The ready-made libraries may lie inside the checkout; they are served,
    // not part of the package.
    final skip = prebuilt == null
        ? null
        : p.relative(prebuilt.absolute.path, from: Directory.current.path);
    for (final name in '${listed.stdout}'.split('\x00')) {
      if (name.isEmpty) continue;
      if (skip != null &&
          !skip.startsWith('..') &&
          p.isWithin(skip, p.joinAll(name.split('/')))) {
        continue;
      }
      final from = File(name);
      // Deleted in the working tree, still in the index.
      if (!from.existsSync()) continue;
      final to = File(p.joinAll([_pkg.path, ...name.split('/')]));
      to.parent.createSync(recursive: true);
      from.copySync(to.path);
    }

    final manifest = File(
      p.join(_pkg.path, 'helpers', 'prebuilt_manifest.g.dart'),
    );
    if (prebuilt != null) {
      manifest.writeAsStringSync(manifestSource(prebuilt));
      await _serve(prebuilt);
    }
    _manifest = manifest.readAsStringSync();

    _setReadOnly(true);
    _packageFiles = _listing(_pkg);
    stdout.writeln(
      'package copied to ${_pkg.path}, ${_packageFiles.length} files, '
      'read-only',
    );
  }

  /// A web server on this machine with the files of [dir], in place of the
  /// GitHub release. The apps name it with `prebuilt_url`.
  Future<void> _serve(Directory dir) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen((request) async {
      final name = request.uri.pathSegments.isEmpty
          ? ''
          : request.uri.pathSegments.last;
      final file = File(p.join(dir.path, name));
      if (name.isEmpty || name.contains('..') || !file.existsSync()) {
        request.response.statusCode = HttpStatus.notFound;
      } else {
        _served.add(name);
        await request.response.addStream(file.openRead());
      }
      await request.response.close();
    });
  }

  Future<void> close() async => _server?.close(force: true);

  void _setReadOnly(bool readOnly) {
    final r = Platform.isWindows
        ? Process.runSync('attrib', [
            readOnly ? '+R' : '-R',
            p.join(_pkg.path, '*'),
            '/S',
            '/D',
          ])
        : Process.runSync('chmod', ['-R', readOnly ? 'a-w' : 'u+w', _pkg.path]);
    if (r.exitCode != 0) _fail('cannot change permissions: ${r.stderr}');
  }

  void makeWritable() {
    if (_pkg.existsSync()) _setReadOnly(false);
  }

  static Set<String> _listing(Directory dir) => {
    for (final entity in dir.listSync(recursive: true, followLinks: false))
      p.relative(entity.path, from: dir.path),
  };

  /// The build may not leave anything in the package: in an app it is the
  /// pub cache.
  void packageUntouched() {
    final added = _listing(_pkg).difference(_packageFiles);
    if (added.isNotEmpty) {
      _fail('the build wrote into the package: ${added.take(10).join(', ')}');
    }
    stdout.writeln('the package directory was not written to');
  }

  /* ------------------------------ expectations ----------------------------- */

  bool _inManifest(String target) => _manifest.contains("'$target/");

  /// What a build for [targets] has to do.
  _Expect _expected(List<String> targets) {
    if (_wanted != null) return _wanted;
    if (source) return noTools ? _Expect.error : _Expect.source;
    if (targets.every(_inManifest)) return _Expect.prebuilt;
    return noTools ? _Expect.error : _Expect.source;
  }

  static String get _hostTarget {
    final abi = Abi.current();
    final target = {
      Abi.macosArm64: 'macos-arm64',
      Abi.macosX64: 'macos-x64',
      Abi.linuxArm64: 'linux-arm64',
      Abi.linuxX64: 'linux-x64',
      Abi.windowsX64: 'windows-x64',
      Abi.windowsArm64: 'windows-arm64',
    }[abi];
    return target ?? _fail('no check for $abi');
  }

  String _userDefines() {
    final lines = [
      if (source) '      prebuilt: false',
      if (_server != null)
        '      prebuilt_url: http://127.0.0.1:${_server!.port}/',
    ];
    if (lines.isEmpty) return '';
    return 'hooks:\n  user_defines:\n    $_package:\n${lines.join('\n')}\n';
  }

  /// Checks what the hook left in [app] against [expected].
  void _checkHookTrace(Directory app, _Expect expected, String what) {
    final shared = p.join(
      app.path,
      '.dart_tool',
      'hooks_runner',
      'shared',
      _package,
      'build',
    );
    final built = Directory(p.join(shared, 'nb')).existsSync();
    final downloaded = Directory(p.join(shared, 'prebuilt')).existsSync();
    switch (expected) {
      case _Expect.prebuilt:
        if (built || !downloaded) {
          _fail('$what: libraries were built from source, not downloaded');
        }
        stdout.writeln('$what: every library was downloaded ready-made');
      case _Expect.source:
        if (downloaded || !built) {
          _fail('$what: libraries were downloaded, not built from source');
        }
        stdout.writeln('$what: every library was built from source');
      case _Expect.error:
        break;
    }
  }

  /* --------------------------------- tools --------------------------------- */

  late final Map<String, String> _env = noTools
      ? _withoutTools(const ['cmake', 'ninja'])
      : Map.of(Platform.environment);

  static String get _pathKey => Platform.environment.keys.firstWhere(
    (k) => k.toUpperCase() == 'PATH',
    orElse: () => 'PATH',
  );

  static List<String> _exeNames(String tool) => Platform.isWindows
      ? ['$tool.exe', '$tool.cmd', '$tool.bat', tool]
      : [tool];

  static String? _which(String tool, Map<String, String> env) {
    for (final dir in (env[_pathKey] ?? '').split(
      Platform.isWindows ? ';' : ':',
    )) {
      if (dir.isEmpty) continue;
      for (final name in _exeNames(tool)) {
        final candidate = p.join(dir, name);
        if (FileSystemEntity.typeSync(candidate) !=
            FileSystemEntityType.notFound) {
          return candidate;
        }
      }
    }
    return null;
  }

  /// The environment with [tools] taken off PATH. A directory that holds
  /// one is replaced by a directory of links to everything else in it; on
  /// Windows, where links need a privilege, it is dropped.
  Map<String, String> _withoutTools(List<String> tools) {
    final env = Map.of(Platform.environment);
    final separator = Platform.isWindows ? ';' : ':';
    final hidden = {for (final tool in tools) ..._exeNames(tool)};
    final dirs = <String>[];
    var shadows = 0;
    for (final dir in (env[_pathKey] ?? '').split(separator).toSet()) {
      if (dir.isEmpty || !Directory(dir).existsSync()) continue;
      final holdsOne = hidden.any(
        (name) =>
            FileSystemEntity.typeSync(p.join(dir, name)) !=
            FileSystemEntityType.notFound,
      );
      if (!holdsOne) {
        dirs.add(dir);
        continue;
      }
      if (Platform.isWindows) {
        stdout.writeln('hidden from the build: $dir');
        continue;
      }
      final shadow = Directory(p.join(work.path, 'path', '${shadows++}'))
        ..createSync(recursive: true);
      for (final entity in Directory(dir).listSync(followLinks: false)) {
        final name = p.basename(entity.path);
        if (hidden.contains(name)) continue;
        final link = Link(p.join(shadow.path, name));
        if (!link.existsSync()) link.createSync(entity.path);
      }
      stdout.writeln('hidden from the build: ${tools.join(', ')} in $dir');
      dirs.add(shadow.path);
    }
    env[_pathKey] = dirs.join(separator);
    for (final tool in tools) {
      final still = _which(tool, env);
      if (still != null) _fail('could not hide $tool: $still');
    }
    return env;
  }

  Future<({int exitCode, String output, Duration time})> _run(
    String exe,
    List<String> args, {
    required Directory cwd,
  }) async {
    stdout.writeln('> $exe ${args.join(' ')}');
    final watch = Stopwatch()..start();
    final process = await Process.start(
      exe,
      args,
      workingDirectory: cwd.path,
      environment: _env,
      includeParentEnvironment: false,
      runInShell: Platform.isWindows,
    );
    final output = StringBuffer();
    Future<void> pump(Stream<List<int>> stream, IOSink sink) =>
        stream.transform(systemEncoding.decoder).forEach((text) {
          output.write(text);
          sink.write(text);
        });
    await Future.wait([
      pump(process.stdout, stdout),
      pump(process.stderr, stderr),
    ]);
    final exitCode = await process.exitCode;
    return (exitCode: exitCode, output: '$output', time: watch.elapsed);
  }

  static String _seconds(Duration d) =>
      '${(d.inMilliseconds / 1000).toStringAsFixed(1)} s';

  /* -------------------------------- Dart CLI ------------------------------- */

  Future<void> dartCli() async {
    final app = Directory(p.join(work.path, 'cli'));
    if (app.existsSync()) app.deleteSync(recursive: true);
    File(p.join(app.path, 'pubspec.yaml'))
      ..createSync(recursive: true)
      ..writeAsStringSync('''
name: consumer_cli
publish_to: none
environment:
  sdk: ^3.10.1
dependencies:
  $_package:
    path: ../pkg
${_userDefines()}''');
    File(p.join(app.path, 'lib', 'smoke.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(_smokeSource);
    File(p.join(app.path, 'bin', 'consumer_cli.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(_cliMainSource);

    final dart = Platform.resolvedExecutable;
    final expected = _expected([_hostTarget]);
    final get = await _run(dart, ['pub', 'get'], cwd: app);
    if (get.exitCode != 0) _fail('dart pub get');

    final first = await _run(dart, ['run', 'bin/consumer_cli.dart'], cwd: app);
    if (expected == _Expect.error) {
      final said =
          first.output.contains('did not find') &&
          first.output.contains('cmake') &&
          first.output.contains('To install:');
      if (first.exitCode == 0 || !said) {
        _fail(
          'dart run: expected the build to stop and name the missing tools',
        );
      }
      stdout.writeln('dart run: the build stopped and named the missing tools');
      return;
    }
    if (first.exitCode != 0 || !first.output.contains(_passed)) {
      _fail('dart run: exit code ${first.exitCode}');
    }
    _checkHookTrace(app, expected, 'dart run');
    stdout.writeln('dart run, first build: ${_seconds(first.time)}');

    final second = await _run(dart, ['run', 'bin/consumer_cli.dart'], cwd: app);
    if (second.exitCode != 0 || !second.output.contains(_passed)) {
      _fail('dart run, second time: exit code ${second.exitCode}');
    }
    stdout.writeln('dart run, second build: ${_seconds(second.time)}');

    // `dart compile exe` does not run build hooks; `dart build cli` does,
    // and puts the libraries next to the executable.
    final build = await _run(dart, ['build', 'cli'], cwd: app);
    if (build.exitCode != 0) _fail('dart build cli');
    final bundle = Directory(p.join(app.path, 'build', 'cli'))
        .listSync(recursive: true)
        .whereType<File>()
        .where(
          (f) =>
              p.basename(p.dirname(f.path)) == 'bin' &&
              p.basenameWithoutExtension(f.path) == 'consumer_cli',
        )
        .toList();
    if (bundle.length != 1) {
      _fail('dart build cli: ${bundle.length} executables in build/cli');
    }
    final built = await _run(bundle.single.path, const [], cwd: app);
    if (built.exitCode != 0 || !built.output.contains(_passed)) {
      _fail('the executable of dart build cli: exit code ${built.exitCode}');
    }
    _checkBundled(Directory(p.dirname(p.dirname(bundle.single.path))), 'cli');
  }

  /// Every one of the ten libraries is somewhere under [dir].
  void _checkBundled(Directory dir, String what, {int copies = 1}) {
    final found = <String, int>{};
    final pattern = RegExp('${_package}_([a-z_]+)');
    for (final entity in dir.listSync(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      // The file itself: `libimagekit_ffi_png.so`, `imagekit_ffi_png.dll`,
      // or `imagekit_ffi_png` inside a framework.
      final match = pattern.firstMatch(p.basenameWithoutExtension(name));
      if (match == null) continue;
      if (const [
        '.plist',
        '.json',
        '.d',
        '.stamp',
      ].contains(p.extension(name))) {
        continue;
      }
      found.update(match.group(1)!, (n) => n + 1, ifAbsent: () => 1);
    }
    final missing = _libraries.difference(found.keys.toSet());
    if (missing.isNotEmpty) {
      _fail('$what: no library for ${missing.join(', ')} in ${dir.path}');
    }
    final few = [
      for (final name in _libraries)
        if (found[name]! < copies) name,
    ];
    if (few.isNotEmpty) {
      _fail('$what: fewer than $copies copies of ${few.join(', ')}');
    }
    stdout.writeln('$what: all ${_libraries.length} libraries are bundled');
  }

  /* --------------------------------- Flutter -------------------------------- */

  String get _flutter {
    final onPath = _which('flutter', Platform.environment);
    if (onPath != null) return onPath;
    // A Dart SDK inside a Flutter SDK: <flutter>/bin/cache/dart-sdk/bin/dart.
    final dart = File(Platform.resolvedExecutable);
    final bin = dart.parent.parent.parent.parent;
    for (final name in _exeNames('flutter')) {
      final candidate = File(p.join(bin.path, name));
      if (candidate.existsSync()) return candidate.path;
    }
    _fail('flutter is not on PATH');
  }

  Future<void> flutterApp(String target, {String? device}) async {
    final app = Directory(p.join(work.path, 'flutter_$target'));
    if (app.existsSync()) app.deleteSync(recursive: true);
    final platform = target == 'apk' ? 'android' : target;
    final create = await _run(_flutter, [
      'create',
      '--empty',
      '--platforms=$platform',
      '--project-name=consumer_flutter',
      '--org=dev.imagekit.check',
      app.path,
    ], cwd: work);
    if (create.exitCode != 0) _fail('flutter create');

    final pubspec = File(p.join(app.path, 'pubspec.yaml'));
    // Windows line endings, on Windows.
    var text = pubspec.readAsStringSync().replaceAll('\r\n', '\n');
    if (!text.contains('\ndependencies:\n') ||
        !text.contains('\ndev_dependencies:\n')) {
      _fail('the pubspec of flutter create has another shape than expected');
    }
    text = text
        .replaceFirst(
          '\ndependencies:\n',
          '\ndependencies:\n  $_package:\n    path: ../pkg\n',
        )
        .replaceFirst(
          '\ndev_dependencies:\n',
          '\ndev_dependencies:\n  integration_test:\n    sdk: flutter\n',
        );
    pubspec.writeAsStringSync('$text\n${_userDefines()}');
    File(p.join(app.path, 'lib', 'smoke.dart')).writeAsStringSync(_smokeSource);
    File(
      p.join(app.path, 'lib', 'main.dart'),
    ).writeAsStringSync(_flutterMainSource);
    File(p.join(app.path, 'integration_test', 'smoke_test.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(_flutterTestSource);

    final get = await _run(_flutter, ['pub', 'get'], cwd: app);
    if (get.exitCode != 0) _fail('flutter pub get');

    final host = _hostTarget.split('-').last;
    final targets = switch (target) {
      'apk' => ['android-arm64', 'android-arm', 'android-x64'],
      // A simulator build is for both processors.
      'ios' => ['ios-arm64-sim', 'ios-x64-sim'],
      _ => ['$target-$host'],
    };
    final expected = _expected(targets);
    final build = await _run(_flutter, [
      'build',
      target,
      '--debug',
      if (target == 'ios') '--simulator',
    ], cwd: app);
    final what = 'flutter build $target';
    if (expected == _Expect.error) {
      final said =
          build.output.contains('did not find') &&
          build.output.contains('cmake');
      if (build.exitCode == 0 || !said) {
        _fail('$what: expected the build to stop and name the missing tools');
      }
      stdout.writeln('$what: the build stopped and named the missing tools');
      return;
    }
    if (build.exitCode != 0) _fail('$what: exit code ${build.exitCode}');
    _checkHookTrace(app, expected, what);
    stdout.writeln('$what, first build: ${_seconds(build.time)}');

    if (target == 'apk') {
      _checkApk(
        File(
          p.join(
            app.path,
            'build',
            'app',
            'outputs',
            'flutter-apk',
            'app-debug.apk',
          ),
        ),
      );
    } else {
      _checkBundled(Directory(p.join(app.path, 'build')), what);
    }

    // The device is a phone, an emulator or a simulator: only the mobile
    // apps run on it.
    if (device != null && (target == 'apk' || target == 'ios')) {
      final test = await _run(_flutter, [
        'test',
        'integration_test',
        '-d',
        device,
      ], cwd: app);
      if (test.exitCode != 0) {
        _fail('the integration test on $device: exit code ${test.exitCode}');
      }
      stdout.writeln('$what: every codec works on $device');
    }
  }

  /// The APK holds the ten libraries for each of the three ABIs.
  void _checkApk(File apk) {
    if (!apk.existsSync()) _fail('${apk.path} was not built');
    final input = InputFileStream(apk.path);
    final byAbi = <String, Set<String>>{};
    try {
      final pattern = RegExp('^lib/([^/]+)/lib${_package}_([a-z_]+)\\.so\$');
      for (final entry in ZipDecoder().decodeStream(input)) {
        final match = pattern.firstMatch(entry.name);
        if (match == null) continue;
        byAbi.putIfAbsent(match.group(1)!, () => {}).add(match.group(2)!);
      }
    } finally {
      input.closeSync();
    }
    for (final abi in const ['arm64-v8a', 'armeabi-v7a', 'x86_64']) {
      final missing = _libraries.difference(byAbi[abi] ?? const {});
      if (missing.isNotEmpty) {
        _fail('the APK has no $abi library for ${missing.join(', ')}');
      }
    }
    stdout.writeln(
      'flutter build apk: all ${_libraries.length} libraries are in the APK '
      'for ${byAbi.keys.join(', ')}',
    );
  }
}
