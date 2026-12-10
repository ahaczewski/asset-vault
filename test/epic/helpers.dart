import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:asset_vault/epic/manifest.dart';

/// Local HTTP server answering with [handler]; the response is closed after
/// the handler returns.
Future<HttpServer> serve(FutureOr<void> Function(HttpRequest) handler) async {
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  s.listen((r) async {
    try {
      await handler(r);
    } catch (e, st) {
      // Surface handler bugs instead of hanging the client.
      r.response.statusCode = 599;
      r.response.write('$e\n$st');
    }
    await r.response.close();
  });
  return s;
}

Uri urlOf(HttpServer s, [String path = '']) =>
    Uri.parse('http://127.0.0.1:${s.port}$path');

void json(HttpRequest r, Object body, {int status = 200}) {
  r.response.statusCode = status;
  r.response.headers.contentType = ContentType.json;
  r.response.write(jsonEncode(body));
}

String blob(int value, int bytes) => [
  for (var i = 0; i < bytes; i++)
    ((value >> (8 * i)) & 0xff).toString().padLeft(3, '0'),
].join();

String blobBytes(List<int> b) =>
    b.map((x) => x.toString().padLeft(3, '0')).join();

/// Builds a chunk file as served by the CDN.
Uint8List chunkFile(
  String guid,
  Uint8List data, {
  bool compress = true,
  int storedAs = -1,
}) {
  final payload = compress ? ZLibEncoder().convert(data) : data;
  const headerSize = 66;
  final b = BytesBuilder();
  final h = ByteData(headerSize);
  h.setUint32(0, 0xB1FE3AA2, Endian.little);
  h.setUint32(4, 3, Endian.little);
  h.setUint32(8, headerSize, Endian.little);
  h.setUint32(12, payload.length, Endian.little);
  final g = guidBytes(guid);
  for (var i = 0; i < 16; i++) {
    h.setUint8(16 + i, g[i]);
  }
  h.setUint8(40, storedAs >= 0 ? storedAs : (compress ? 1 : 0));
  h.setUint32(62, data.length, Endian.little);
  b.add(h.buffer.asUint8List());
  b.add(payload);
  return b.toBytes();
}

/// A synthetic build: [files] are concatenated and cut into chunks of
/// [chunkSize] bytes, so files span chunks and chunks are shared by files.
class TestBuild {
  /// With [compress] false, chunk files are stored uncompressed.
  TestBuild(
    this.files, {
    int chunkSize = 100,
    int seed = 1,
    this.compress = true,
  }) {
    final rnd = Random(seed);
    final all = BytesBuilder();
    final spans = <String, (int, int)>{};
    for (final e in files.entries) {
      spans[e.key] = (all.length, e.value.length);
      all.add(e.value);
    }
    final data = all.toBytes();
    final guids = <String>[];
    for (var off = 0; off < data.length; off += chunkSize) {
      final guid = [
        for (var i = 0; i < 4; i++)
          rnd.nextInt(1 << 32).toRadixString(16).toUpperCase().padLeft(8, '0'),
      ].join();
      guids.add(guid);
      chunkData[guid] = data.sublist(off, min(off + chunkSize, data.length));
      hashes[guid] = rnd.nextInt(1 << 32);
    }
    final fileList = [];
    for (final e in files.entries) {
      final (start, len) = spans[e.key]!;
      final parts = [];
      for (var pos = start; pos < start + len;) {
        final ci = pos ~/ chunkSize;
        final off = pos - ci * chunkSize;
        final size = min(chunkSize - off, start + len - pos);
        parts.add({
          'Guid': guids[ci],
          'Offset': blob(off, 4),
          'Size': blob(size, 4),
        });
        pos += size;
      }
      fileList.add({
        'Filename': e.key,
        'FileHash': blobBytes(sha1.convert(e.value).bytes),
        'FileChunkParts': parts,
      });
    }
    manifestJson = {
      'ManifestFileVersion': blob(13, 4),
      'AppNameString': 'Test',
      'BuildVersionString': '1.0',
      'FileManifestList': fileList,
      'ChunkHashList': {for (final g in guids) g: blob(hashes[g]!, 8)},
      'ChunkShaList': {
        for (final g in guids) g: sha1.convert(chunkData[g]!).toString(),
      },
      'DataGroupList': {for (final g in guids) g: blob(rnd.nextInt(100), 1)},
      'ChunkFilesizeList': {
        for (final g in guids)
          g: blob(chunkFile(g, chunkData[g]!, compress: compress).length, 8),
      },
    };
  }

  final Map<String, Uint8List> files;
  final bool compress;
  final chunkData = <String, Uint8List>{};
  final hashes = <String, int>{};
  late final Map<String, Object?> manifestJson;

  Manifest get manifest =>
      Manifest.parse(Uint8List.fromList(utf8.encode(jsonEncode(manifestJson))));

  /// Chunk files by path relative to a chunk base.
  Map<String, Uint8List> chunkFiles() {
    final m = manifest;
    return {
      for (final c in m.chunks.values)
        chunkPath(c, m.featureLevel): chunkFile(
          c.guid,
          chunkData[c.guid]!,
          compress: compress,
        ),
    };
  }
}

Uint8List randomBytes(int n, int seed) {
  final r = Random(seed);
  return Uint8List.fromList([for (var i = 0; i < n; i++) r.nextInt(256)]);
}
