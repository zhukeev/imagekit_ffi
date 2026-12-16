// Writes helpers/prebuilt_manifest.g.dart from the files of a release of
// ready-made libraries: for every library its name, size and SHA-256.
//
//   gh release download native-0123456789ab --dir build/release
//   dart run tool/prebuilt_manifest.dart --dir build/release
//
// The directory holds what tool/prebuilt_build.dart wrote for each target:
// `<target>.json` and the files `<target>__<file name>`.
//
//   --base-url <url>   where the files are served from, when it is not the
//                      GitHub release called `native-<first 12 digits of the
//                      sources digest>`
//   --none             writes the manifest of a version without libraries
//   --out <file>       the file to write, when it is not the one of this
//                      checkout
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

const _output = 'helpers/prebuilt_manifest.g.dart';
const _repository = 'https://github.com/zhukeev/imagekit_ffi';

/// Libraries of one target.
const _expectedLibraries = 10;

const _header = '''
// Written by tool/prebuilt_manifest.dart. Do not edit by hand.
import 'prebuilt.dart';

/// The ready-made libraries this version of the package downloads.
''';

/// The tag of the release for the sources with [digest].
String releaseTag(String digest) => 'native-${digest.substring(0, 12)}';

/// The Dart source of the manifest for the release files in [dir].
///
/// Throws [StateError] when a target has another number of libraries than
/// [_expectedLibraries], a file an index names is missing, or the targets
/// were not all built from the same sources and for the same systems.
String manifestSource(Directory dir, {String? baseUrl}) {
  final indexes =
      dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.json'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  if (indexes.isEmpty) throw StateError('no <target>.json in ${dir.path}');

  Map<String, Object?>? first;
  // The newest glibc any Linux library asks for.
  var glibc = (0, 0);
  final entries = StringBuffer();
  for (final file in indexes) {
    final index = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    final target = index['target'] as String;
    if (p.basenameWithoutExtension(file.path) != target) {
      throw StateError('${file.path} describes $target');
    }
    for (final key in const [
      'sourcesDigest',
      'androidApi',
      'iosVersion',
      'macosVersion',
    ]) {
      if (first != null && jsonEncode(first[key]) != jsonEncode(index[key])) {
        throw StateError(
          '$target has $key ${index[key]}, '
          '${first['target']} has ${first[key]}',
        );
      }
    }
    first ??= index;
    if (index['glibc'] case [final int major, final int minor]) {
      if (major > glibc.$1 || (major == glibc.$1 && minor > glibc.$2)) {
        glibc = (major, minor);
      }
    } else if (target.startsWith('linux-')) {
      throw StateError('$target does not say which glibc it needs');
    }

    final files = (index['files'] as Map<String, Object?>)
        .cast<String, String>();
    if (files.length != _expectedLibraries) {
      throw StateError(
        '$target has ${files.length} libraries, expected $_expectedLibraries',
      );
    }
    for (final assetName in files.keys.toList()..sort()) {
      final name = files[assetName]!;
      final library = File(p.join(dir.path, '${target}__$name'));
      if (!library.existsSync()) {
        throw StateError('${library.path} is missing');
      }
      final bytes = library.readAsBytesSync();
      entries.writeln(
        "'$target/$assetName': PrebuiltFile(name: '$name', "
        "sha256: '${sha256.convert(bytes)}', size: ${bytes.length},),",
      );
    }
  }

  final digest = first!['sourcesDigest'] as String;
  final release = releaseTag(digest);
  final ios = (first['iosVersion'] as List).cast<int>();
  final macos = (first['macosVersion'] as List).cast<int>();
  final base = baseUrl ?? '$_repository/releases/download/$release/';
  return '''
${_header}const prebuiltManifest = PrebuiltManifest(
  release: '$release',
  baseUrl: '${base.endsWith('/') ? base : '$base/'}',
  sourcesDigest: '$digest',
  androidApi: ${first['androidApi']},
  iosVersion: (${ios[0]}, ${ios[1]}),
  macosVersion: (${macos[0]}, ${macos[1]}),
  linuxGlibc: (${glibc.$1}, ${glibc.$2}),
  files: {
$entries  },
);
''';
}

void main(List<String> args) {
  String? option(String name) {
    final at = args.indexOf(name);
    return at >= 0 && at + 1 < args.length ? args[at + 1] : null;
  }

  final String source;
  if (args.contains('--none')) {
    source = '${_header}const prebuiltManifest = PrebuiltManifest.none;\n';
  } else {
    final dir = option('--dir');
    if (dir == null) {
      stderr.writeln(
        'usage: dart run tool/prebuilt_manifest.dart --dir <release files> '
        '[--base-url <url>] [--out <file>] | --none [--out <file>]',
      );
      exit(64);
    }
    source = manifestSource(Directory(dir), baseUrl: option('--base-url'));
  }
  final output = option('--out') ?? _output;
  File(output).writeAsStringSync(source);
  final format = Process.runSync(Platform.resolvedExecutable, [
    'format',
    output,
  ]);
  if (format.exitCode != 0) {
    stderr.writeln(format.stderr);
    exit(format.exitCode);
  }
  stdout.writeln('wrote $output');
}
