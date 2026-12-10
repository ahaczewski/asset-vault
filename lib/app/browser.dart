import 'dart:io';

/// Opens an http(s) [url] in the system browser. Throws [ArgumentError] for
/// other schemes and [ProcessException] when the opener fails.
Future<void> openInBrowser(String url) async {
  final uri = Uri.parse(url);
  if (uri.scheme != 'https' && uri.scheme != 'http') {
    throw ArgumentError.value(url, 'url', 'not an http(s) URL');
  }
  // rundll32 instead of `cmd /c start`: cmd would split the URL at `&`.
  final r = Platform.isWindows
      ? await Process.run('rundll32', ['url.dll,FileProtocolHandler', url])
      : await Process.run(Platform.isMacOS ? 'open' : 'xdg-open', [url]);
  if (r.exitCode != 0) {
    throw ProcessException('open', [url], '${r.stderr}', r.exitCode);
  }
}

/// Shows [path] selected in Finder or Explorer.
Future<void> revealInFileManager(String path) async {
  // Explorer exits with 1 even on success.
  if (Platform.isWindows) {
    await Process.run('explorer', ['/select,', path]);
    return;
  }
  final r = await Process.run('open', ['-R', path]);
  if (r.exitCode != 0) {
    throw ProcessException('open', ['-R', path], '${r.stderr}', r.exitCode);
  }
}
