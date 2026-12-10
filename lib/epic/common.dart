import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

/// Launcher User-Agent sent on every Epic and Fab request; some endpoints
/// answer 403 to unknown agents.
const launcherUserAgent =
    'UELauncher/17.0.1-37584233+++Portal+Release-Live Windows/10.0.19043.1.0.64bit';

/// Default retry delays for throttled or failing requests (403/429/5xx).
const defaultRetryDelays = [
  Duration(seconds: 2),
  Duration(seconds: 5),
  Duration(seconds: 15),
];

/// An Epic or Fab HTTP call failed.
///
/// [errorCode] and [errorMessage] come from Epic's error JSON when the body
/// had one (e.g. `errors.com.epicgames.account.auth_token.invalid_refresh_token`).
/// [continuationUrl] is set when Epic wants the user to act on the web.
class EpicApiException implements Exception {
  EpicApiException(
    this.statusCode,
    this.errorCode,
    this.errorMessage, {
    this.continuationUrl,
  });

  /// Builds the exception from a non-2xx response, reading Epic's error JSON
  /// if present.
  factory EpicApiException.fromResponse(http.Response r) {
    try {
      final j = jsonDecode(r.body);
      if (j is Map && (j['errorCode'] != null || j['errorMessage'] != null)) {
        return EpicApiException(
          r.statusCode,
          j['errorCode'] as String?,
          j['errorMessage'] as String?,
          continuationUrl: j['continuationUrl'] as String?,
        );
      }
    } on FormatException {
      // Not JSON; fall through.
    }
    final body = r.body.length > 200
        ? '${r.body.substring(0, 200)}...'
        : r.body;
    return EpicApiException(r.statusCode, null, body);
  }

  final int statusCode;
  final String? errorCode;
  final String? errorMessage;
  final String? continuationUrl;

  @override
  String toString() =>
      'EpicApiException($statusCode${errorCode == null ? '' : ' $errorCode'}): ${errorMessage ?? ''}';
}

/// Epic answers 403 both when throttling and, with this error code, for
/// content it no longer hands out; only the first is worth a retry.
const missingPermission = 'missing_permission';

bool _retryable(http.Response r) =>
    (r.statusCode == 403 && !r.body.contains(missingPermission)) ||
    r.statusCode == 429 ||
    r.statusCode >= 500;

/// Sends the request built by [send] until it returns a non-retryable status
/// (403 `missing_permission` is final) or [delays] run out; returns the last response. Network errors are retried
/// the same way and rethrown at the end.
Future<http.Response> sendWithRetry(
  Future<http.Response> Function() send, {
  List<Duration> delays = defaultRetryDelays,
}) async {
  for (var attempt = 0; ; attempt++) {
    try {
      final r = await send();
      if (!_retryable(r) || attempt >= delays.length) {
        return r;
      }
    } on IOException {
      if (attempt >= delays.length) rethrow;
    } on http.ClientException {
      if (attempt >= delays.length) rethrow;
    }
    await Future<void>.delayed(delays[attempt]);
  }
}

/// The app data directory: `ASSET_VAULT_DATA` if set, else
/// `%APPDATA%\AssetVault` on Windows and
/// `~/Library/Application Support/AssetVault` elsewhere (macOS).
///
/// [environment] defaults to [Platform.environment]. The directory is not
/// created.
String dataDir({Map<String, String>? environment, bool? windows}) {
  final env = environment ?? Platform.environment;
  final override = env['ASSET_VAULT_DATA'];
  if (override != null && override.isNotEmpty) return override;
  if (windows ?? Platform.isWindows) {
    final appData = env['APPDATA'];
    if (appData == null) throw StateError('APPDATA is not set');
    return p.windows.join(appData, 'AssetVault');
  }
  final home = env['HOME'];
  if (home == null) throw StateError('HOME is not set');
  return p.posix.join(home, 'Library', 'Application Support', 'AssetVault');
}

/// [writeBytesAtomic] of [json] encoded as UTF-8.
Future<void> writeJsonAtomic(
  String path,
  Object? json, {
  bool private = false,
}) => writeBytesAtomic(path, utf8.encode(jsonEncode(json)), private: private);

/// Writes [bytes] to [path] so readers see either the old or the new content,
/// never a partial file: writes a sibling temp file, then renames it over
/// [path], retrying the rename a few times. Creates parent directories.
/// With [private], the file gets mode 600 on POSIX before any content is
/// written.
Future<void> writeBytesAtomic(
  String path,
  List<int> bytes, {
  bool private = false,
}) async {
  await Directory(p.dirname(path)).create(recursive: true);
  final tmp = File('$path.$pid.tmp');
  await tmp.writeAsBytes(const []);
  if (private && !Platform.isWindows) {
    final r = await Process.run('chmod', ['600', tmp.path]);
    if (r.exitCode != 0) {
      await tmp.delete();
      throw FileSystemException('chmod 600 failed: ${r.stderr}', tmp.path);
    }
  }
  try {
    await tmp.writeAsBytes(bytes, flush: true);
    // Windows refuses to replace a file another process has open for a
    // moment (virus scanners, indexers).
    for (var i = 0; ; i++) {
      try {
        await tmp.rename(path);
        break;
      } on FileSystemException {
        if (i == 4) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 50 << i));
      }
    }
  } catch (_) {
    if (await tmp.exists()) await tmp.delete();
    rethrow;
  }
}

/// [e] for messages without the request URL: `ClientException.toString()`
/// includes it, and signed CDN URLs carry access tokens in the query.
String describeHttpError(Object e) =>
    e is http.ClientException ? e.message : '$e';
