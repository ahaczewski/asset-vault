import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const _manifestMagic = 0x44BEC00C;
const _chunkMagic = 0xB1FE3AA2;

/// A parsed build manifest (binary or JSON format).
class Manifest {
  Manifest._(
    this.featureLevel,
    this.appName,
    this.buildVersion,
    this.chunks,
    this.files,
  );

  /// Parses manifest bytes as downloaded. Throws [FormatException] for
  /// truncated, corrupt or encrypted manifests.
  factory Manifest.parse(Uint8List bytes) {
    if (bytes.length >= 4 &&
        ByteData.sublistView(bytes).getUint32(0, Endian.little) ==
            _manifestMagic) {
      return _parseBinary(bytes);
    }
    try {
      return _parseJson(bytes);
    } on TypeError catch (e) {
      throw FormatException('malformed JSON manifest: $e');
    }
  }

  /// Drives the chunk directory, see [chunkPath].
  final int featureLevel;
  final String appName;
  final String buildVersion;

  /// Chunks by GUID (32 upper-case hex chars).
  final Map<String, ChunkInfo> chunks;

  /// Files in manifest order. Paths use `/` and are NOT validated.
  final List<FileEntry> files;

  /// Sum of all file sizes.
  int get totalSize => files.fold(0, (s, f) => s + f.size);

  /// Sum of compressed chunk file sizes, i.e. bytes to download for a full
  /// install.
  int get downloadSize => chunks.values.fold(0, (s, c) => s + c.fileSize);
}

/// One chunk of a build: [windowSize] bytes of data shared by file parts.
class ChunkInfo {
  ChunkInfo(
    this.guid,
    this.rollingHash,
    this.sha1,
    this.group,
    this.windowSize,
    this.fileSize, [
    this.secretGuid,
  ]);

  /// 32 upper-case hex chars, the 4 GUID u32 values each as 8 digits.
  final String guid;

  /// u64 stored in a Dart int (may be negative); only used in URLs.
  final int rollingHash;

  /// SHA-1 of the uncompressed chunk data; null if the manifest lacks it.
  final Uint8List? sha1;
  final int group;
  final int windowSize;

  /// Size of the chunk file on the CDN.
  final int fileSize;

  /// Feature level >= 22 only; all zero for unencrypted chunks.
  final Uint8List? secretGuid;
}

/// A file of the build, assembled from [parts] in order.
class FileEntry {
  FileEntry(this.path, this.sha1, this.parts, {this.executable = false});

  final String path;
  final Uint8List sha1;
  final List<ChunkPart> parts;
  final bool executable;

  int get size => parts.fold(0, (s, x) => s + x.size);
}

/// [size] bytes at [offset] of the uncompressed data of chunk [guid].
class ChunkPart {
  ChunkPart(this.guid, this.offset, this.size);

  final String guid;
  final int offset;
  final int size;
}

/// What a build contains, decided from its file paths.
enum ContentKind { plugin, completeProject, assetPack, unknown }

/// Kind by path rules: any `Engine/Plugins/` file -> plugin, a top-level
/// `*.uproject` -> complete project, any `Content/` file -> asset pack.
ContentKind contentKind(Iterable<String> paths) {
  final list = paths.toList();
  if (list.any((f) => f.startsWith('Engine/Plugins/'))) {
    return ContentKind.plugin;
  }
  if (list.any(
    (f) => !f.contains('/') && f.toLowerCase().endsWith('.uproject'),
  )) {
    return ContentKind.completeProject;
  }
  if (list.any((f) => f.startsWith('Content/'))) return ContentKind.assetPack;
  return ContentKind.unknown;
}

/// Path of [chunk] relative to a chunk base URL, for a manifest of
/// [featureLevel], e.g. `ChunksV4/89/C9696E33277B9DC3_ACBE...00.chunk`.
String chunkPath(ChunkInfo chunk, int featureLevel) {
  final group = chunk.group.toString().padLeft(2, '0');
  if (featureLevel >= 22) {
    final secret = chunk.secretGuid;
    final dir = secret == null || secret.every((b) => b == 0)
        ? 'plain'
        : _b64(secret);
    final hash = Uint8List(8)
      ..buffer.asByteData().setUint64(0, chunk.rollingHash, Endian.little);
    return 'ChunksV5/$dir/$group/${_b64(hash)}_${_b64(guidBytes(chunk.guid))}.chunk';
  }
  final dir = featureLevel < 3
      ? 'Chunks'
      : featureLevel < 6
      ? 'ChunksV2'
      : featureLevel < 15
      ? 'ChunksV3'
      : 'ChunksV4';
  return '$dir/$group/${_hex64(chunk.rollingHash)}_${chunk.guid}.chunk';
}

/// Decodes a downloaded chunk file and returns its uncompressed data.
/// With [into], compressed data is inflated into it and a view of it is
/// returned; uncompressed data is always a view of [bytes].
/// Throws [FormatException] when the file is truncated, corrupt, encrypted,
/// or (with [expectGuid]) belongs to another chunk, or inflates past
/// [maxSize] bytes (or the length of [into]).
Uint8List decodeChunk(
  Uint8List bytes, {
  String? expectGuid,
  int? maxSize,
  Uint8List? into,
}) {
  final r = _Reader(bytes);
  if (r.u32() != _chunkMagic) throw const FormatException('bad chunk magic');
  r.u32(); // header version
  final headerSize = r.u32();
  final dataSize = r.u32();
  final guid = r.guid();
  r.u64(); // rolling hash
  final storedAs = r.u8();
  if (storedAs & 2 != 0) throw const FormatException('encrypted chunk');
  if (expectGuid != null && guid != expectGuid) {
    throw FormatException('chunk GUID $guid, expected $expectGuid');
  }
  if (headerSize < r.pos || headerSize + dataSize > bytes.length) {
    throw const FormatException('truncated chunk');
  }
  final data = Uint8List.sublistView(bytes, headerSize, headerSize + dataSize);
  if (storedAs & 1 == 0) return data;
  return into == null
      ? _inflate(data, maxSize)
      : _inflateInto(data, into, maxSize);
}

Uint8List _inflateInto(Uint8List data, Uint8List out, int? maxSize) {
  final limit = maxSize == null || maxSize > out.length ? out.length : maxSize;
  final filter = RawZLibFilter.inflateFilter();
  var n = 0;
  void drain({required bool end}) {
    for (
      List<int>? piece;
      (piece = filter.processed(flush: false, end: end)) != null;
    ) {
      if (n + piece!.length > limit) {
        throw const FormatException('chunk inflates past its window size');
      }
      out.setRange(n, n + piece.length, piece);
      n += piece.length;
    }
  }

  try {
    // The whole backing list with offsets: a partial view would be copied.
    filter.process(
      data.buffer.asUint8List(),
      data.offsetInBytes,
      data.offsetInBytes + data.length,
    );
    drain(end: false);
    drain(end: true);
  } on FormatException {
    rethrow;
  } catch (e) {
    throw FormatException('zlib: $e');
  }
  return Uint8List.sublistView(out, 0, n);
}

/// 16 bytes of a GUID string as the 4 u32 values in little-endian order.
Uint8List guidBytes(String guid) {
  final out = Uint8List(16);
  final bd = out.buffer.asByteData();
  for (var i = 0; i < 4; i++) {
    bd.setUint32(
      i * 4,
      int.parse(guid.substring(i * 8, i * 8 + 8), radix: 16),
      Endian.little,
    );
  }
  return out;
}

String _b64(List<int> b) => base64Url.encode(b).replaceAll('=', '');

String _hex32(int v) => v.toRadixString(16).toUpperCase().padLeft(8, '0');

String _hex64(int v) => _hex32(v >>> 32) + _hex32(v & 0xFFFFFFFF);

Uint8List _inflate(List<int> data, [int? maxSize]) {
  final out = _LimitedSink(maxSize);
  try {
    ZLibDecoder().startChunkedConversion(out)
      ..add(data)
      ..close();
    return out.bytes.takeBytes();
  } on FormatException {
    rethrow;
  } catch (e) {
    throw FormatException('zlib: $e');
  }
}

class _Reader {
  _Reader(this.bytes) : bd = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData bd;
  int pos = 0;

  void _need(int n) {
    if (n < 0 || pos + n > bytes.length) {
      throw const FormatException('truncated manifest data');
    }
  }

  int u8() {
    _need(1);
    return bytes[pos++];
  }

  int u32() {
    _need(4);
    final v = bd.getUint32(pos, Endian.little);
    pos += 4;
    return v;
  }

  int i32() => u32().toSigned(32);

  int u64() {
    _need(8);
    final v = bd.getUint64(pos, Endian.little);
    pos += 8;
    return v;
  }

  Uint8List take(int n) {
    _need(n);
    return Uint8List.sublistView(bytes, pos, pos += n);
  }

  String guid() => [u32(), u32(), u32(), u32()].map(_hex32).join();

  String fstring() {
    final len = i32();
    if (len == 0) return '';
    if (len > 0) {
      final b = take(len);
      return latin1.decode(b.sublist(0, len - 1));
    }
    final b = take(-len * 2);
    final units = Uint16List(-len);
    final v = ByteData.sublistView(b);
    for (var i = 0; i < -len; i++) {
      units[i] = v.getUint16(i * 2, Endian.little);
    }
    return String.fromCharCodes(units.sublist(0, -len - 1));
  }

  void seek(int to) {
    if (to < pos || to > bytes.length) {
      throw const FormatException('bad section size');
    }
    pos = to;
  }
}

Manifest _parseBinary(Uint8List bytes) {
  final h = _Reader(bytes);
  h.u32(); // magic
  final headerSize = h.u32();
  final sizeUncompressed = h.u32();
  final sizeCompressed = h.u32();
  final sha = h.take(20);
  final storedAs = h.u8();
  if (storedAs & 2 != 0) throw const FormatException('encrypted manifest');
  if (headerSize < h.pos || headerSize + sizeCompressed > bytes.length) {
    throw const FormatException('truncated manifest');
  }
  var body = Uint8List.sublistView(
    bytes,
    headerSize,
    headerSize + sizeCompressed,
  );
  if (storedAs & 1 != 0) body = _inflate(body, sizeUncompressed);
  if (body.length != sizeUncompressed || sha1.convert(body) != Digest(sha)) {
    throw const FormatException('manifest body hash mismatch');
  }

  final r = _Reader(body);
  // Meta
  var start = r.pos;
  var size = r.u32();
  r.u8(); // data version
  final featureLevel = r.u32();
  r.u8(); // isFileData
  r.u32(); // appId
  final appName = r.fstring();
  final buildVersion = r.fstring();
  r.seek(start + size);

  // Chunk data list, column-major.
  start = r.pos;
  size = r.u32();
  r.u8();
  final n = r.u32();
  final guids = [for (var i = 0; i < n; i++) r.guid()];
  final hashes = [for (var i = 0; i < n; i++) r.u64()];
  final shas = [for (var i = 0; i < n; i++) Uint8List.fromList(r.take(20))];
  final groups = [for (var i = 0; i < n; i++) r.u8()];
  final windows = [for (var i = 0; i < n; i++) r.u32()];
  final fileSizes = [for (var i = 0; i < n; i++) r.u64()];
  final secrets = featureLevel >= 22 && r.pos + n * 16 <= start + size
      ? [for (var i = 0; i < n; i++) Uint8List.fromList(r.take(16))]
      : null;
  r.seek(start + size);
  final chunks = {
    for (var i = 0; i < n; i++)
      guids[i]: ChunkInfo(
        guids[i],
        hashes[i],
        shas[i],
        groups[i],
        windows[i],
        fileSizes[i],
        secrets == null ? null : secrets[i],
      ),
  };

  // File manifest list, column-major.
  start = r.pos;
  size = r.u32();
  r.u8();
  final m = r.u32();
  final names = [for (var i = 0; i < m; i++) r.fstring()];
  final symlinks = [for (var i = 0; i < m; i++) r.fstring()];
  final fileShas = [for (var i = 0; i < m; i++) Uint8List.fromList(r.take(20))];
  final flags = [for (var i = 0; i < m; i++) r.u8()];
  for (var i = 0; i < m; i++) {
    final tags = r.u32();
    for (var j = 0; j < tags; j++) {
      r.fstring();
    }
  }
  final parts = <List<ChunkPart>>[];
  for (var i = 0; i < m; i++) {
    final count = r.u32();
    final list = <ChunkPart>[];
    for (var j = 0; j < count; j++) {
      final partStart = r.pos;
      final partSize = r.u32();
      final guid = r.guid();
      final offset = r.u32();
      final psize = r.u32();
      r.seek(partStart + partSize);
      list.add(ChunkPart(guid, offset, psize));
    }
    parts.add(list);
  }
  r.seek(start + size);

  final files = <FileEntry>[];
  for (var i = 0; i < m; i++) {
    if (symlinks[i].isNotEmpty) {
      throw FormatException('symlinks are not supported: ${names[i]}');
    }
    files.add(
      FileEntry(names[i], fileShas[i], parts[i], executable: flags[i] & 4 != 0),
    );
  }
  _checkParts(files, chunks);
  return Manifest._(featureLevel, appName, buildVersion, chunks, files);
}

Manifest _parseJson(Uint8List bytes) {
  final Object? decoded;
  try {
    var text = utf8.decode(bytes);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    decoded = jsonDecode(text);
  } on FormatException {
    throw const FormatException('not a manifest (neither binary nor JSON)');
  }
  if (decoded is! Map<String, dynamic> ||
      decoded['FileManifestList'] is! List) {
    throw const FormatException('JSON manifest without FileManifestList');
  }
  final j = decoded;
  Map<String, dynamic> map(String k) =>
      (j[k] as Map?)?.cast<String, dynamic>() ?? const {};
  final featureLevel = _blob(
    j['ManifestFileVersion'] as String? ?? '013000000000',
  );
  final sizes = map('ChunkFilesizeList');
  final hashes = map('ChunkHashList');
  final shas = map('ChunkShaList');
  final groups = map('DataGroupList');
  final chunks = <String, ChunkInfo>{};
  for (final e in hashes.entries) {
    final guid = e.key.toUpperCase();
    final sha = shas[e.key] as String?;
    final group = groups[e.key] as String?;
    chunks[guid] = ChunkInfo(
      guid,
      _blob(e.value as String),
      sha == null ? null : _hexBytes(sha),
      group == null ? _crc32(guidBytes(guid)) % 100 : _blob(group),
      1 << 20,
      _blob(sizes[e.key] as String? ?? ''),
    );
  }
  final files = <FileEntry>[];
  for (final f
      in (j['FileManifestList'] as List).cast<Map<String, dynamic>>()) {
    final parts = [
      for (final p
          in ((f['FileChunkParts'] as List?) ?? const [])
              .cast<Map<String, dynamic>>())
        ChunkPart(
          (p['Guid'] as String).toUpperCase(),
          _blob(p['Offset'] as String),
          _blob(p['Size'] as String),
        ),
    ];
    final hash = _blobBytes(f['FileHash'] as String);
    if (hash.length != 20) throw const FormatException('bad FileHash');
    files.add(
      FileEntry(
        f['Filename'] as String,
        hash,
        parts,
        executable: f['bIsUnixExecutable'] == true,
      ),
    );
  }
  _checkParts(files, chunks);
  return Manifest._(
    featureLevel,
    j['AppNameString'] as String? ?? '',
    j['BuildVersionString'] as String? ?? '',
    chunks,
    files,
  );
}

void _checkParts(List<FileEntry> files, Map<String, ChunkInfo> chunks) {
  for (final f in files) {
    for (final p in f.parts) {
      if (p.offset < 0 || p.size < 0) {
        throw FormatException('${f.path} has a negative part');
      }
      final c = chunks[p.guid];
      if (c == null) {
        throw FormatException('${f.path} references unknown chunk ${p.guid}');
      }
      if (p.offset + p.size > c.windowSize) {
        throw FormatException('${f.path} part exceeds chunk ${p.guid}');
      }
    }
  }
}

Uint8List _blobBytes(String s) {
  if (s.length % 3 != 0) throw FormatException('bad blob "$s"');
  return Uint8List.fromList([
    for (var i = 0; i < s.length; i += 3) int.parse(s.substring(i, i + 3)),
  ]);
}

int _blob(String s) {
  final b = _blobBytes(s);
  var v = 0;
  for (var i = 0; i < b.length && i < 8; i++) {
    v |= b[i] << (8 * i);
  }
  return v;
}

Uint8List _hexBytes(String s) => Uint8List.fromList([
  for (var i = 0; i + 1 < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
]);

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final b in data) {
    crc ^= b;
    for (var k = 0; k < 8; k++) {
      crc = crc & 1 != 0 ? (crc >>> 1) ^ 0xEDB88320 : crc >>> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}

class _LimitedSink implements Sink<List<int>> {
  _LimitedSink(this.limit);

  final int? limit;
  final bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> data) {
    bytes.add(data);
    if (limit != null && bytes.length > limit!) {
      throw const FormatException('chunk inflates past its window size');
    }
  }

  @override
  void close() {}
}
