// Prints the digest of everything the native libraries are built from: the C
// sources and the build scripts, with the versions and checksums they pin.
// A set of ready-made libraries belongs to exactly one digest.
//
//   dart run tool/native_digest.dart           prints the digest
//   dart run tool/native_digest.dart --check   fails when the manifest in
//                                              helpers/prebuilt_manifest.g.dart
//                                              was made from other sources
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../helpers/prebuilt_manifest.g.dart';

/// What a ready-made library depends on, relative to the package root: the
/// C sources, the scripts that build them, and the tool that sets what they
/// are built for. The code that downloads ready-made libraries is not part
/// of it: changing how a file is fetched does not change the file.
const nativeInputs = [
  'native',
  'helpers/builders',
  'helpers/defines',
  'hook/build.dart',
  'tool/prebuilt_build.dart',
];

/// The digest of the files under [nativeInputs] in [root]: SHA-256 over
/// every path and the SHA-256 of its content, in path order. Line endings
/// are read as LF, so a Windows checkout gives the same digest.
String nativeDigest(Directory root) {
  final files = <String, File>{};
  for (final input in nativeInputs) {
    final path = p.join(root.path, input);
    if (FileSystemEntity.isDirectorySync(path)) {
      for (final file in Directory(
        path,
      ).listSync(recursive: true).whereType<File>()) {
        files[p.posix.joinAll(
              p.split(p.relative(file.path, from: root.path)),
            )] =
            file;
      }
    } else if (FileSystemEntity.isFileSync(path)) {
      files[input] = File(path);
    } else {
      throw StateError('$input is missing from ${root.path}');
    }
  }
  final lines = StringBuffer();
  for (final name in files.keys.toList()..sort()) {
    lines.writeln(
      '$name ${sha256.convert(_lf(files[name]!.readAsBytesSync()))}',
    );
  }
  return sha256.convert(utf8.encode(lines.toString())).toString();
}

List<int> _lf(List<int> bytes) {
  if (!bytes.contains(0x0D)) return bytes;
  final out = <int>[];
  for (var i = 0; i < bytes.length; i++) {
    if (bytes[i] == 0x0D && i + 1 < bytes.length && bytes[i + 1] == 0x0A) {
      continue;
    }
    out.add(bytes[i]);
  }
  return out;
}

void main(List<String> args) {
  final digest = nativeDigest(Directory.current);
  if (!args.contains('--check')) {
    stdout.writeln(digest);
    return;
  }
  if (prebuiltManifest.files.isEmpty) {
    stdout.writeln('no ready-made libraries in the manifest, nothing to check');
    return;
  }
  if (prebuiltManifest.sourcesDigest != digest) {
    stderr.writeln(
      'The ready-made libraries of ${prebuiltManifest.release} were built '
      'from other sources:\n'
      '  manifest: ${prebuiltManifest.sourcesDigest}\n'
      '  sources:  $digest\n'
      'Build them again (the "Prebuilt libraries" workflow) and write the '
      'manifest with tool/prebuilt_manifest.dart.',
    );
    exit(1);
  }
  stdout.writeln('the manifest matches the sources ($digest)');
}
