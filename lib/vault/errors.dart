import 'dart:io';

import 'package:asset_vault/epic/epic.dart';
import 'package:http/http.dart' as http;

import 'install.dart';

/// Whether [e] means Epic no longer accepts the account's stored login.
bool isLoginExpired(Object e) {
  if (e is! EpicApiException) return false;
  final code = e.errorCode ?? '';
  return code.contains('invalid_refresh_token') ||
      code.contains('invalid_grant') ||
      e.statusCode == 401;
}

/// A short message for an error from Epic, Fab or the file system, for the
/// user: never includes request URLs (signed CDN URLs carry tokens).
String describeError(Object e) {
  if (e is EpicApiException) {
    final code = e.errorCode ?? '';
    if (isLoginExpired(e)) {
      return 'Login expired - log in again (adding the account again '
          'replaces its tokens).';
    }
    if (e.continuationUrl != null) {
      return 'Epic needs you to act on the web: '
          '${e.errorMessage ?? code}';
    }
    if (code.contains(missingPermission)) {
      return 'Epic no longer offers this download.';
    }
    if (code.contains('download_info_not_found')) {
      return 'Epic has no download of this build for this platform.';
    }
    // Epic answers 403 when throttling, not for missing rights.
    if (e.statusCode == 403 || e.statusCode == 429) {
      return 'Fab is rate limiting, try again in a minute.';
    }
    return 'Epic error ${e.statusCode}: ${e.errorMessage ?? code}';
  }
  if (e is SocketException) return 'Network error: ${e.message}';
  if (e is HttpException) return 'Network error: ${e.message}';
  if (e is http.ClientException) return 'Network error: ${e.message}';
  if (e is InstallException) return e.message;
  if (e is FileSystemException) {
    final os = e.osError?.message;
    return 'Disk error: ${e.message}${os == null ? '' : ' ($os)'} - ${e.path}';
  }
  if (e is FormatException) return e.message;
  if (e is StateError) return e.message;
  return '$e';
}
