import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// The bytes a URL returned are not the ones that were expected.
final class DigestMismatch implements Exception {
  DigestMismatch(this.url, {required this.expected, required this.actual});

  final Uri url;
  final String expected;
  final String actual;

  @override
  String toString() =>
      'SHA-256 mismatch for $url\n  expected: $expected\n  actual:   $actual';
}

/// A URL could not be fetched: no connection, or an HTTP status other
/// than 200.
final class DownloadFailed implements Exception {
  DownloadFailed(this.url, this.reason);

  final Uri url;
  final String reason;

  @override
  String toString() => 'Failed to download $url ($reason).';
}

/// The SHA-256 of [file], in lowercase hex.
String sha256OfFile(File file) =>
    sha256.convert(file.readAsBytesSync()).toString();

/// Downloads [url] into [dst] and returns [dst].
///
/// The bytes go to a temporary file next to [dst] and are renamed only when
/// they are complete and, with [expectedSha256], verified: a file called
/// [dst] is never half written and never unverified.
///
/// Throws [DigestMismatch] when the digest differs, without a second try: a
/// wrong file is not a network fault. Throws [DownloadFailed] when the
/// server cannot be reached or answers with another status than 200, after
/// [attempts] tries for the faults that can pass (no connection, a 5xx or
/// 429 answer).
Future<File> downloadFile(
  Uri url,
  File dst, {
  String? expectedSha256,
  int attempts = 3,
  Duration retryDelay = const Duration(seconds: 2),
  void Function(String message)? log,
}) async {
  dst.parent.createSync(recursive: true);
  final part = File('${dst.path}.part');
  try {
    for (var attempt = 1; ; attempt++) {
      try {
        await _fetch(url, part);
        break;
      } on _Transient catch (e) {
        if (attempt >= attempts) throw DownloadFailed(url, e.reason);
        log?.call('Download of $url failed (${e.reason}), trying again');
        await Future<void>.delayed(retryDelay * attempt);
      }
    }
    if (expectedSha256 != null && expectedSha256.isNotEmpty) {
      final actual = sha256OfFile(part);
      if (actual != expectedSha256.toLowerCase()) {
        throw DigestMismatch(url, expected: expectedSha256, actual: actual);
      }
    }
    if (dst.existsSync()) dst.deleteSync();
    part.renameSync(dst.path);
    return dst;
  } finally {
    if (part.existsSync()) part.deleteSync();
  }
}

/// A fault that another try can get past.
final class _Transient implements Exception {
  _Transient(this.reason);
  final String reason;
}

Future<void> _fetch(Uri url, File into) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 30)
    ..idleTimeout = const Duration(seconds: 30);
  try {
    final HttpClientResponse response;
    try {
      final request = await client.getUrl(url);
      response = await request.close();
    } on SocketException catch (e) {
      throw _Transient(e.message);
    } on HandshakeException catch (e) {
      throw _Transient(e.message);
    } on HttpException catch (e) {
      throw _Transient(e.message);
    }
    final status = response.statusCode;
    if (status != HttpStatus.ok) {
      // Drain so the connection is released before the client closes.
      await response.drain<void>();
      if (status >= 500 || status == HttpStatus.tooManyRequests) {
        throw _Transient('HTTP $status');
      }
      throw DownloadFailed(url, 'HTTP $status');
    }
    try {
      await response.pipe(into.openWrite());
    } on SocketException catch (e) {
      throw _Transient(e.message);
    } on HttpException catch (e) {
      throw _Transient(e.message);
    }
  } finally {
    client.close(force: true);
  }
}
