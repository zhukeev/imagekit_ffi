import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

/// Generic source descriptor shared by all libraries.
sealed class LibSource {
  const LibSource();
  factory LibSource.download({required String url, String? sha256}) =
      _LibDownload;
  factory LibSource.vendored({required String path}) = _LibVendored;
  const factory LibSource.system() = _LibSystem;
}

class _LibDownload extends LibSource {
  final String url;

  /// Expected SHA-256 of the downloaded tarball (hex, lowercase). Verified
  /// after download when non-null.
  final String? sha256;
  const _LibDownload({required this.url, this.sha256});
}

class _LibVendored extends LibSource {
  final String path;
  const _LibVendored({required this.path});
}

class _LibSystem extends LibSource {
  const _LibSystem();
}

/// Common defines holder for native libs. Concrete libs (TJ/libpng/etc.)
/// should extend this class and provide their codecKey + defaultUrlBuilder.
class LibDefines {
  LibDefines({
    required this.version,
    required this.source,
    required this.defaultUrlBuilder,
    required this.enabled,
    Set<String>? skipPlatforms,
    this.androidSdkRoot,
    this.androidNdkRoot,
    this.androidApiLevel,
    this.tarballUri,
    this.tarballSha256,
    this.pinnedSha256,
  }) : skipPlatforms = skipPlatforms ?? const {};

  /// Library version string (e.g. "3.1.2").
  final String version;

  /// Where to obtain sources (download / vendored / system).
  final LibSource source;

  /// Optional Android SDK/NDK roots for cross builds.
  final String? androidSdkRoot;
  final String? androidNdkRoot;

  /// Optional explicit tarball URI override from user_defines.
  final String? tarballUri;

  /// Optional user-supplied SHA-256 (hex) for the downloaded tarball. Used
  /// when the source doesn't carry its own digest.
  final String? tarballSha256;

  /// Built-in SHA-256 of the default upstream release tarball. Only applied
  /// when the effective download URL is exactly the default upstream URL, so
  /// mirrors / patched tarballs are not rejected.
  final String? pinnedSha256;

  /// Optional Android API level for cross builds. When null, the hook's
  /// `targetNdkApi` (the app's minSdk) is used.
  final int? androidApiLevel;

  /// Optional explicit enable/disable override from user_defines.
  final bool enabled;

  /// Platforms where this lib should be skipped (android/ios/macos/linux/windows).
  final Set<String> skipPlatforms;

  /// Default URL builder used when no explicit url is provided.
  /// Signature: (version) => url
  final String Function(String version) defaultUrlBuilder;

  /// Vendored path (if any).
  String? get vendoredPath =>
      source is _LibVendored ? (source as _LibVendored).path : null;

  /// Whether to use system-provided library.
  bool get useSystem => source is _LibSystem;

  /// Final effective URL to download (resolves source/tarball/default).
  String get downloadUrl => switch (source) {
    _LibDownload d => d.url,
    _ => tarballUri ?? defaultUrlBuilder(version),
  };

  /// Expected SHA-256 for the effective download, or null to skip verification.
  ///
  /// Precedence: `source.download.sha256` → `tarball_sha256` → built-in pin
  /// (only when downloading the default upstream URL).
  String? get downloadSha256 {
    final src = source;
    if (src is _LibDownload && src.sha256 != null) return src.sha256;
    if (tarballSha256 != null) return tarballSha256;
    if (pinnedSha256 != null && downloadUrl == defaultUrlBuilder(version)) {
      return pinnedSha256;
    }
    return null;
  }

  /// Whether the library is built from exactly what this package pins: the
  /// default version, from the default URL, with the built-in digest, for
  /// the Android API level of the app.
  ///
  /// Only then is a ready-made library the same thing as a source build. A
  /// `version`, `source`, `tarball_uri`, `sha256` or `android.api_level` in
  /// user_defines asks for something else, and gets a source build.
  bool get isStock =>
      source is _LibDownload &&
      pinnedSha256 != null &&
      downloadUrl == defaultUrlBuilder(version) &&
      downloadSha256?.toLowerCase() == pinnedSha256 &&
      androidApiLevel == null;

  /// Builds the default source: a download of [tarballUri] or the default
  /// upstream URL, unless a `source` map is provided.
  static LibSource sourceFrom(
    Map<String, dynamic> codecBlock, {
    required String ctxKey,
    required String? tarballUri,
    required String defaultUrl,
  }) {
    final srcMap = stringKeyMap(codecBlock['source']);
    if (srcMap.isNotEmpty) return parseSource(srcMap, ctxKey: ctxKey);
    return LibSource.download(url: tarballUri ?? defaultUrl);
  }

  bool isEnabledForOs(OS targetOs) {
    if (!enabled) return false;
    final key = _targetOsKey(targetOs);
    if (skipPlatforms.contains(key)) return false;
    return true;
  }

  static String _targetOsKey(OS os) {
    switch (os) {
      case OS.android:
        return 'android';
      case OS.iOS:
        return 'ios';
      case OS.macOS:
        return 'macos';
      case OS.linux:
        return 'linux';
      case OS.windows:
        return 'windows';
      default:
        return 'other';
    }
  }

  // ======== user_defines helpers (kept private to this module) ========

  static Map<String, dynamic> stringKeyMap(Object? v) {
    if (v is Map) return v.map((k, v) => MapEntry(k.toString(), v));
    return const {};
  }

  static Map<String, dynamic>? _tryWorkspaceDefines(BuildInput input) {
    final ju = input.json['user_defines'];

    if (ju is Map) {
      final wsp = ju['workspace_pubspec'];

      if (wsp is Map) {
        final defs = wsp['defines'];

        if (defs is Map) return stringKeyMap(defs);
      }
    }
    return null;
  }

  static Map<String, dynamic> _unwrapHookUserDefines(Object? ud) {
    if (ud is Map) return stringKeyMap(ud);
    try {
      final dyn = ud as dynamic;
      final j = dyn.json;
      if (j is Map) return stringKeyMap(j);
    } catch (_) {}
    try {
      final dyn = ud as dynamic;
      final j = dyn.toJson();
      if (j is Map) return stringKeyMap(j);
    } catch (_) {}
    return const {};
  }

  /// Resolve the root user_defines map we should read fields from.
  static Map<String, dynamic> resolveDefinesRoot(BuildInput input) {
    final ws = _tryWorkspaceDefines(input);
    if (ws != null) return ws;

    final raw = _unwrapHookUserDefines(input.userDefines);

    for (final key in [
      input.packageName,
      'turbo_jpeg',
      'turbo_jpeg_native_assets',
      'imagekit_ffi',
    ]) {
      final v = raw[key];
      if (v is Map) return stringKeyMap(v);
    }
    return stringKeyMap(raw);
  }

  /// Return codec-scoped block: user_defines.<codecKey.
  /// codecKey is the Key under `user_defines` (e.g. "turbo_jpeg", "libpng").
  static Map<String, dynamic> resolveCodecBlock(
    BuildInput input,
    String codecKey,
  ) {
    return resolveCodecBlockScoped(input, codecKey).block;
  }

  /// Like [resolveCodecBlock], but also reports whether the block is really
  /// scoped to [codecKey] (`scoped == false` means the flat, shared root map
  /// was returned for backward compatibility).
  ///
  /// [aliases] are alternative keys accepted for the same codec.
  static ({Map<String, dynamic> block, bool scoped}) resolveCodecBlockScoped(
    BuildInput input,
    String codecKey, {
    List<String> aliases = const [],
  }) {
    final root = resolveDefinesRoot(input);
    for (final key in [codecKey, ...aliases]) {
      final v = root[key];
      if (v is Map) return (block: stringKeyMap(v), scoped: true);
    }
    // Support flat maps for backward compatibility.
    return (block: root, scoped: false);
  }

  /// Parse a LibSource from a `source` map (download/vendored/system).
  static LibSource parseSource(Map<String, dynamic> srcMap, {String? ctxKey}) {
    if (srcMap.isEmpty) return const LibSource.system();
    if (srcMap['system'] == true) return const LibSource.system();

    if (srcMap.containsKey('vendored')) {
      final vend = stringKeyMap(srcMap['vendored']);
      final path = (vend['path'] as String?)?.trim();
      if (path == null || path.isEmpty) {
        throw StateError(
          'user_defines.$ctxKey.source.vendored.path must be a directory.',
        );
      }
      return LibSource.vendored(path: path);
    }

    if (srcMap.containsKey('download')) {
      final dl = stringKeyMap(srcMap['download']);
      final url = (dl['url'] as String?)?.trim();
      if (url == null || url.isEmpty) {
        throw StateError(
          'user_defines.$ctxKey.source.download.url is required.',
        );
      }
      final sha = (dl['sha256'] as String?)?.trim();
      return LibSource.download(
        url: url,
        sha256: (sha == null || sha.isEmpty) ? null : sha,
      );
    }

    // Default to system if structure is unknown.
    return const LibSource.system();
  }

  /// Parse an optional expected tarball digest from a codec block. Accepts
  /// `sha256` or `tarball_sha256`.
  ///
  /// Only read from a codec-scoped block ([scoped] == true): in the flat
  /// backward-compatible layout a single digest would otherwise be applied
  /// to every codec.
  static String? parseTarballSha256(
    Map<String, dynamic> codecBlock, {
    required bool scoped,
  }) {
    if (!scoped) return null;
    for (final key in ['sha256', 'tarball_sha256']) {
      final v = (codecBlock[key] as String?)?.trim();
      if (v != null && v.isNotEmpty) return v;
    }
    return null;
  }

  /// Lowest Android API level supported by current NDKs.
  static const minAndroidApiLevel = 21;

  /// Highest Android API level accepted for `api_level` (sanity bound).
  static const maxAndroidApiLevel = 40;

  /// Parse an optional `api_level` from a codec's `android` block.
  static int? parseAndroidApiLevel(
    Map<String, dynamic> androidBlock, {
    required String ctxKey,
  }) {
    final v = androidBlock['api_level'];
    if (v == null) return null;
    final level = switch (v) {
      int i => i,
      String s when s.trim().isEmpty => null,
      String s =>
        int.tryParse(s.trim()) ??
            (throw StateError(
              'user_defines.$ctxKey.android.api_level must be an integer, got "$s".',
            )),
      _ => throw StateError(
        'user_defines.$ctxKey.android.api_level must be an integer, got $v.',
      ),
    };
    if (level == null) return null;
    if (level < minAndroidApiLevel || level > maxAndroidApiLevel) {
      throw StateError(
        'user_defines.$ctxKey.android.api_level must be between '
        '$minAndroidApiLevel and $maxAndroidApiLevel, got $level.',
      );
    }
    return level;
  }

  /// `enabled` flag (also accepts `enable`, as documented in older READMEs).
  static bool parseEnabled(Map<String, dynamic> codecBlock) {
    final v = codecBlock['enabled'] ?? codecBlock['enable'];
    return v is bool ? v : true;
  }

  static Set<String> parseSkipPlatforms(Map<String, dynamic> codecBlock) {
    final result = <String>{};
    final raw = codecBlock['skip_platform'];

    if (raw is String) {
      final v = raw.trim().toLowerCase();
      if (v.isNotEmpty) result.add(v);
    } else if (raw is List) {
      for (final item in raw) {
        final v = item.toString().trim().toLowerCase();
        if (v.isNotEmpty) result.add(v);
      }
    }

    return result;
  }
}
