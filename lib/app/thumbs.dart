import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

/// A pending interest in one thumbnail; [cancel] when it is no longer shown.
class ThumbRequest {
  ThumbRequest._(this._job, this._onDone);

  final _Job _job;
  final void Function(File? file) _onDone;

  void cancel() => _job.cancel(this);
}

class _Job {
  _Job(this.url, this.name, this.cache);

  final String url;
  final String name;
  final ThumbCache cache;
  final requests = <ThumbRequest>[];
  bool started = false;

  void cancel(ThumbRequest r) {
    requests.remove(r);
    if (requests.isEmpty && !started) cache._drop(this);
  }
}

/// Thumbnail disk cache at `<dir>/<sha1(url)>`. Each URL is downloaded
/// once; a failed one is retried by a request after [retryAfter]. At most
/// [maxConcurrent] downloads run; the newest request is served first, and
/// requests cancelled before their download starts cost nothing, so a fast
/// scroll does not queue up downloads for cards that are gone.
class ThumbCache {
  ThumbCache(
    this.dir, {
    http.Client? client,
    this.maxConcurrent = 6,
    this.retryAfter = const Duration(minutes: 2),
  }) : _client = client ?? http.Client();

  final String dir;
  final int maxConcurrent;
  final Duration retryAfter;
  final http.Client _client;
  final _onDisk = <String>{};

  /// When each failed download failed.
  final _failed = <String, DateTime>{};
  final _jobs = <String, _Job>{};
  final _queue = <_Job>[];
  int _running = 0;

  /// Number of downloads started, for tests and diagnostics.
  int downloads = 0;

  /// Lists the cache directory once so lookups need no file system access.
  Future<void> init() async {
    final d = Directory(dir);
    if (!await d.exists()) return;
    await for (final f in d.list()) {
      final name = p.basename(f.path);
      if (f is File && !name.contains('.')) _onDisk.add(name);
    }
  }

  static String nameOf(String url) => sha1.convert(utf8.encode(url)).toString();

  /// The cached file of [url], or null when it is not downloaded yet.
  File? cached(String url) {
    final name = nameOf(url);
    return _onDisk.contains(name) ? File(p.join(dir, name)) : null;
  }

  /// Downloads [url] unless cached; [onDone] gets the file, or null when the
  /// download failed. [onDone] is never called after the request is
  /// cancelled, and never synchronously.
  ThumbRequest request(String url, void Function(File? file) onDone) {
    final name = nameOf(url);
    final job = _jobs[name] ??= _Job(url, name, this);
    final r = ThumbRequest._(job, onDone);
    job.requests.add(r);
    final failed = _failed[name];
    if (failed != null && DateTime.now().difference(failed) >= retryAfter) {
      _failed.remove(name);
    }
    if (_failed.containsKey(name) || _onDisk.contains(name)) {
      _finish(job, _onDisk.contains(name) ? File(p.join(dir, name)) : null);
    } else if (!job.started) {
      _queue
        ..remove(job)
        ..add(job);
      _pump();
    }
    return r;
  }

  void _drop(_Job job) {
    _queue.remove(job);
    _jobs.remove(job.name);
  }

  void _pump() {
    while (_running < maxConcurrent && _queue.isNotEmpty) {
      final job = _queue.removeLast()..started = true;
      _running++;
      downloads++;
      _download(job).then((file) {
        _running--;
        _finish(job, file);
        _pump();
      });
    }
  }

  void _finish(_Job job, File? file) {
    // Async so callers never get a callback while still in request().
    Future.microtask(() {
      _jobs.remove(job.name);
      for (final r in [...job.requests]) {
        r._onDone(file);
      }
      job.requests.clear();
    });
  }

  Future<File?> _download(_Job job) async {
    final file = File(p.join(dir, job.name));
    try {
      final r = await _client.get(Uri.parse(job.url));
      if (r.statusCode != 200 || r.bodyBytes.isEmpty) {
        throw HttpException('HTTP ${r.statusCode}', uri: Uri.parse(job.url));
      }
      await Directory(dir).create(recursive: true);
      final tmp = File('${file.path}.$pid.tmp');
      await tmp.writeAsBytes(r.bodyBytes, flush: true);
      await tmp.rename(file.path);
      _onDisk.add(job.name);
      return file;
    } on Object {
      _failed[job.name] = DateTime.now();
      return null;
    }
  }
}
