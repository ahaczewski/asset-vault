import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'common.dart';
import 'manifest.dart';

const _partSuffix = '.avpart';

/// Download state passed to the progress callback of [download].
class DownloadProgress {
  DownloadProgress(this.bytesDone, this.bytesTotal, this.currentFile);

  /// Bytes of files verified or written so far (uncompressed).
  final int bytesDone;

  /// [Manifest.totalSize].
  final int bytesTotal;

  /// Manifest path being written, null while checking existing files.
  final String? currentFile;
}

/// Thrown by [download] when its `isCancelled` callback returns true.
class DownloadCancelled implements Exception {
  @override
  String toString() => 'DownloadCancelled';
}

/// What [download] did, by file count.
class DownloadResult {
  DownloadResult(this.skipped, this.fetched, this.deleted);

  /// Already present with the right SHA-1.
  final int skipped;

  /// Downloaded and verified.
  final int fetched;

  /// Removed from the target dir because the manifest does not list them.
  final int deleted;
}

final _windowsForbidden = RegExp(r'[:\\<>"|?*]');

final _windowsReserved = RegExp(
  r'^(con|prn|aux|nul|com\d|lpt\d)(\..*)?$',
  caseSensitive: false,
);

/// Whether [path] (a manifest file name) is safe to write on macOS and
/// Windows: relative, no `..`/`.`/empty segments, none of `:\<>"|?*` or
/// control characters, no Windows device names or trailing dots/spaces, and
/// not ending in the downloader's temp suffix.
bool isSafeRelativePath(String path) =>
    path.isNotEmpty &&
    !path.contains(_windowsForbidden) &&
    !path.codeUnits.any((c) => c < 0x20) &&
    !path.endsWith(_partSuffix) &&
    path
        .split('/')
        .every(
          (s) =>
              s.isNotEmpty &&
              s != '.' &&
              s != '..' &&
              !s.endsWith('.') &&
              !s.endsWith(' ') &&
              !_windowsReserved.hasMatch(s),
        );

/// Makes [targetDir] hold exactly the files of [manifest].
///
/// - Files already present with the manifest's SHA-1 are kept (resume and
///   upgrade); every other file under [targetDir] is DELETED, so pass a
///   directory owned by this build only.
/// - Chunks come from [chunkBases] (from [FetchedManifest.chunkBases]); on
///   errors the next base is tried, with [retryDelays] backoff between
///   rounds. Up to [parallel] requests run at once and only a bounded number
///   of chunks is held in memory.
/// - Each file is written as `<name>.avpart`, verified, then renamed, so an
///   interrupted run never leaves a file that looks complete. A `.avpart`
///   left by a cancelled or failed run is continued from its last complete
///   chunk part; if the finished file then fails its SHA-1 (the partial came
///   from another build), that file is downloaded once more from scratch.
/// - [onProgress] is called often; [isCancelled] is polled and makes the
///   call throw [DownloadCancelled].
///
/// Throws [FormatException] for unsafe or case-insensitively duplicate paths
/// (before touching the disk), [ArgumentError] when [targetDir] is a link,
/// and [StateError] when a chunk cannot be fetched or a file fails
/// verification. [client] is closed only if this call created it.
Future<DownloadResult> download(
  Manifest manifest,
  List<Uri> chunkBases,
  String targetDir, {
  http.Client? client,
  void Function(DownloadProgress)? onProgress,
  bool Function()? isCancelled,
  int parallel = 8,
  List<Duration> retryDelays = defaultRetryDelays,
}) async {
  final lower = <String>{};
  for (final f in manifest.files) {
    if (!isSafeRelativePath(f.path)) {
      throw FormatException('unsafe path in manifest: ${f.path}');
    }
    if (!lower.add(f.path.toLowerCase())) {
      throw FormatException('duplicate path in manifest: ${f.path}');
    }
  }
  if (await FileSystemEntity.isLink(targetDir)) {
    throw ArgumentError.value(targetDir, 'targetDir', 'is a link');
  }
  if (chunkBases.isEmpty && manifest.files.any((f) => f.parts.isNotEmpty)) {
    throw ArgumentError('no chunk bases');
  }
  // Set when this call ends, so prefetches still queued stop hitting CDNs.
  var finished = false;
  void checkCancel() {
    if (finished || (isCancelled?.call() ?? false)) throw DownloadCancelled();
  }

  String local(String rel) => p.joinAll([targetDir, ...rel.split('/')]);
  final total = manifest.totalSize;
  var done = 0;
  void report(String? file) =>
      onProgress?.call(DownloadProgress(done, total, file));

  await Directory(targetDir).create(recursive: true);
  // APFS and NTFS fold case: a manifest spelling one folder two ways gets
  // one folder on disk, listed in one spelling only.
  final fold = Platform.isMacOS || Platform.isWindows;
  String key(String rel) => fold ? rel.toLowerCase() : rel;
  final wanted = {for (final f in manifest.files) key(f.path)};
  var deleted = 0;
  // Links are deleted as entries, never followed out of targetDir.
  await for (final e in Directory(
    targetDir,
  ).list(recursive: true, followLinks: false)) {
    final rel = key(p.split(p.relative(e.path, from: targetDir)).join('/'));
    final resumable =
        e is File &&
        rel.endsWith(_partSuffix) &&
        wanted.contains(rel.substring(0, rel.length - _partSuffix.length));
    if (e is! Directory && !wanted.contains(rel) && !resumable) {
      await e.delete();
      deleted++;
    }
  }

  final toFetch = <FileEntry>[];
  for (final f in manifest.files) {
    checkCancel();
    final file = File(local(f.path));
    if (await file.exists() &&
        await file.length() == f.size &&
        await sha1.bind(file.openRead()).first == Digest(f.sha1)) {
      done += f.size;
      report(null);
      final stale = File('${file.path}$_partSuffix');
      if (await stale.exists()) {
        await stale.delete();
        deleted++;
      }
    } else {
      toFetch.add(f);
    }
  }

  final httpClient = client ?? http.Client();
  final fetcher = _ChunkFetcher(
    manifest,
    chunkBases,
    httpClient,
    parallel,
    retryDelays,
    checkCancel,
  );
  try {
    for (var pending = toFetch; ;) {
      try {
        await _assemble(pending, fetcher, parallel, local, checkCancel, (n, f) {
          done += n;
          report(f);
        });
        break;
      } on _Restart catch (r) {
        // The partial is gone, so the next round starts that file at zero.
        done -= r.counted;
        pending = pending.sublist(r.index);
      }
    }
  } finally {
    finished = true;
    if (client == null) httpClient.close();
  }
  return DownloadResult(
    manifest.files.length - toFetch.length,
    toFetch.length,
    deleted,
  );
}

Future<void> _assemble(
  List<FileEntry> toFetch,
  _ChunkFetcher fetcher,
  int parallel,
  String Function(String) local,
  void Function() checkCancel,
  void Function(int bytes, String file) progress,
) async {
  final skip = [
    for (final f in toFetch)
      await _resumePoint(File('${local(f.path)}$_partSuffix'), f),
  ];
  final parts = [
    for (var i = 0; i < toFetch.length; i++) ...toFetch[i].parts.skip(skip[i]),
  ];
  final window = parallel * 2;
  final inWindow = <String, int>{};
  var ahead = 0;

  for (var i = 0; i < toFetch.length; i++) {
    final f = toFetch[i];
    final path = local(f.path);
    await Directory(p.dirname(path)).create(recursive: true);
    final tmp = File('$path$_partSuffix');
    final resumed = skip[i] > 0;
    final raf = await tmp.open(
      mode: resumed ? FileMode.append : FileMode.write,
    );
    var open = true;
    var counted = 0;
    final digest = _DigestSink();
    final hasher = sha1.startChunkedConversion(digest);
    try {
      if (resumed) {
        await tmp.openRead().forEach(hasher.add);
        counted = await raf.length();
        progress(counted, f.path);
      }
      for (final part in f.parts.skip(skip[i])) {
        checkCancel();
        while (ahead < parts.length &&
            (inWindow.length < window ||
                inWindow.containsKey(parts[ahead].guid))) {
          final g = parts[ahead++].guid;
          inWindow[g] = (inWindow[g] ?? 0) + 1;
          fetcher.get(g);
        }
        final data = await fetcher.get(part.guid);
        final left = inWindow[part.guid]! - 1;
        left == 0 ? inWindow.remove(part.guid) : inWindow[part.guid] = left;
        if (part.offset + part.size > data.length) {
          throw StateError(
            'chunk ${part.guid} is shorter than ${f.path} needs',
          );
        }
        final slice = Uint8List.sublistView(
          data,
          part.offset,
          part.offset + part.size,
        );
        hasher.add(slice);
        // The whole backing list with offsets: writeFrom copies a partial
        // view.
        final start = data.offsetInBytes + part.offset;
        await raf.writeFrom(
          data.buffer.asUint8List(),
          start,
          start + part.size,
        );
        progress(part.size, f.path);
        counted += part.size;
      }
      hasher.close();
      open = false;
      await raf.close();
      if (digest.value != Digest(f.sha1)) {
        await tmp.delete();
        if (resumed) throw _Restart(i, counted);
        throw StateError('SHA-1 mismatch for ${f.path}');
      }
      await tmp.rename(path);
      if (f.executable && !Platform.isWindows) {
        await Process.run('chmod', ['+x', path]);
      }
    } finally {
      // A cancelled or failed file keeps its .avpart for the next run.
      if (open) await raf.close();
    }
  }
}

/// How many leading parts of [f] the partial file [tmp] already holds; cuts
/// [tmp] back to the end of the last complete one (0 parts: no reuse).
Future<int> _resumePoint(File tmp, FileEntry f) async {
  if (!await tmp.exists()) return 0;
  final length = await tmp.length();
  var k = 0, end = 0;
  while (k < f.parts.length && end + f.parts[k].size <= length) {
    end += f.parts[k++].size;
  }
  if (end != length) {
    final raf = await tmp.open(mode: FileMode.append);
    try {
      await raf.truncate(end);
    } finally {
      await raf.close();
    }
  }
  return end == 0 ? 0 : k;
}

/// File [index] of a round was resumed from a partial that turned out wrong;
/// the partial is deleted and [counted] bytes of progress are void.
class _Restart implements Exception {
  _Restart(this.index, this.counted);

  final int index;
  final int counted;
}

class _ChunkFetcher {
  _ChunkFetcher(
    this.manifest,
    List<Uri> bases,
    this.client,
    this.parallel,
    this.retryDelays,
    this.checkCancel,
  ) : bases = [...bases],
      capacity = parallel * 4 + 1;

  final Manifest manifest;
  final List<Uri> bases;
  final http.Client client;
  final int parallel;
  final List<Duration> retryDelays;
  final void Function() checkCancel;

  /// Decoded chunks, least recently used first. Holds more than the
  /// downloader's look-ahead window so needed chunks are not evicted;
  /// an evicted chunk is simply fetched again.
  final cache = <String, Future<Uint8List>>{};
  final int capacity;
  int _running = 0;
  final _waiting = Queue<Completer<void>>();

  // Chunk-sized lists land in the old generation, whose collections pause
  // every isolate of the group, the UI one included. Reusing the download
  // and inflate buffers keeps a download from churning it.
  late final _bufferSize = manifest.chunks.values.fold(
    0,
    (m, c) => max(m, max(c.windowSize, c.fileSize)),
  );
  final _spare = <Uint8List>[];

  Uint8List _take() =>
      _spare.isNotEmpty ? _spare.removeLast() : Uint8List(_bufferSize);

  void _give(Uint8List view) {
    final whole = view.buffer.asUint8List();
    if (whole.length == _bufferSize) _spare.add(whole);
  }

  /// The decoded data of chunk [guid], a view of a pooled buffer: valid
  /// until a later [get] evicts it, which [_assemble] never does to the
  /// chunk it is writing (it calls [get] only between parts).
  Future<Uint8List> get(String guid) {
    var f = cache.remove(guid);
    f ??= _fetch(manifest.chunks[guid]!)..ignore();
    cache[guid] = f;
    while (cache.length > capacity) {
      cache.remove(cache.keys.first)!.then(_give, onError: (Object _) {});
    }
    return f;
  }

  Future<Uint8List> _fetch(ChunkInfo chunk) async {
    while (_running >= parallel) {
      final c = Completer<void>();
      _waiting.add(c);
      await c.future;
    }
    _running++;
    try {
      return await _fetchWithFailover(chunk);
    } finally {
      _running--;
      if (_waiting.isNotEmpty) _waiting.removeFirst().complete();
    }
  }

  Future<Uint8List> _fetchWithFailover(ChunkInfo chunk) async {
    final path = chunkPath(chunk, manifest.featureLevel);
    final errors = <String>[];
    for (var round = 0; ; round++) {
      for (var i = 0; i < bases.length; i++) {
        checkCancel();
        final base = bases.first;
        final buffer = _take(), out = _take();
        try {
          final body = await _get(
            client,
            base.replace(path: '${base.path}/$path'),
            chunk.fileSize,
            buffer,
          );
          final data = decodeChunk(
            body,
            expectGuid: chunk.guid,
            maxSize: chunk.windowSize,
            into: out,
          );
          final want = chunk.sha1;
          if (want != null && sha1.convert(data) != Digest(want)) {
            throw const FormatException('chunk SHA-1 mismatch');
          }
          _give(data.buffer == buffer.buffer ? out : buffer);
          return data;
        } on DownloadCancelled {
          rethrow;
        } catch (e) {
          _give(buffer);
          _give(out);
          errors.add('${base.host}: ${describeHttpError(e)}');
          // Demote the failing CDN for all later chunks.
          if (bases.first == base) bases.add(bases.removeAt(0));
        }
      }
      if (round >= retryDelays.length) {
        throw StateError('chunk ${chunk.guid} failed: ${errors.join('; ')}');
      }
      await Future<void>.delayed(retryDelays[round]);
    }
  }
}

/// GETs [url] into [buffer] when the response has the expected [size] and
/// fits; returns a view of it, or a new list otherwise.
Future<Uint8List> _get(
  http.Client client,
  Uri url,
  int size,
  Uint8List buffer,
) async {
  final r = await client.send(
    http.Request('GET', url)..headers['User-Agent'] = launcherUserAgent,
  );
  if (r.statusCode != 200) {
    await r.stream.drain<void>();
    throw StateError('HTTP ${r.statusCode}');
  }
  if (size <= 0 || size > buffer.length || r.contentLength != size) {
    return r.stream.toBytes();
  }
  final out = Uint8List.sublistView(buffer, 0, size);
  var n = 0;
  await for (final piece in r.stream) {
    if (n + piece.length > size) throw StateError('chunk longer than listed');
    out.setRange(n, n + piece.length, piece);
    n += piece.length;
  }
  if (n != size) throw StateError('chunk truncated');
  return out;
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
