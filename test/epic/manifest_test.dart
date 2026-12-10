import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:asset_vault/epic/manifest.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

Uint8List fixture(String name) => File('test/fixtures/$name').readAsBytesSync();

int u64(String hex) => BigInt.parse(hex, radix: 16).toSigned(64).toInt();

void main() {
  group('real manifests', () {
    test('binary code plugin', () {
      final m = Manifest.parse(fixture('plugin_fl21_binary.manifest'));
      expect(m.featureLevel, 21);
      expect(m.appName, 'CustomizableInteractionPlugin_5.4');
      expect(m.buildVersion, '5.4.0-41446086+++UE5+Dev-Marketplace-Windows');
      expect(m.files, hasLength(177));
      expect(m.chunks, hasLength(330));
      expect(m.totalSize, 345919962);
      expect(m.files.every((f) => f.sha1.length == 20), isTrue);
      expect(m.chunks.values.every((c) => c.sha1?.length == 20), isTrue);
      expect(contentKind(m.files.map((f) => f.path)), ContentKind.plugin);
      expect(
        chunkPath(m.chunks.values.first, m.featureLevel),
        matches(RegExp(r'^ChunksV4/\d\d/[0-9A-F]{16}_[0-9A-F]{32}\.chunk$')),
      );
    });

    test('binary complete project', () {
      final m = Manifest.parse(fixture('project_fl21_binary.manifest'));
      expect(m.files, hasLength(145));
      expect(
        contentKind(m.files.map((f) => f.path)),
        ContentKind.completeProject,
      );
    });

    test('JSON asset pack (feature level 13)', () {
      final m = Manifest.parse(fixture('assetpack_fl13_json.manifest'));
      expect(m.featureLevel, 13);
      expect(m.files, hasLength(191));
      expect(m.chunks.values.every((c) => c.sha1?.length == 20), isTrue);
      expect(contentKind(m.files.map((f) => f.path)), ContentKind.assetPack);
      expect(
        chunkPath(m.chunks.values.first, m.featureLevel),
        startsWith('ChunksV3/'),
      );
    });

    test('JSON without chunk SHA-1 and sizes (feature level 7)', () {
      final m = Manifest.parse(fixture('project_fl7_json.manifest'));
      expect(m.featureLevel, 7);
      expect(m.files, hasLength(349));
      expect(m.totalSize, 1053839534);
      expect(m.chunks.values.every((c) => c.sha1 == null), isTrue);
      final c = m.chunks['0494EA1547DBDF097FE414833CA0FAE3']!;
      expect(
        chunkPath(c, 7),
        'ChunksV3/72/A22BF4D10838D7C5_0494EA1547DBDF097FE414833CA0FAE3.chunk',
      );
    });
  });

  group('broken manifests', () {
    final good = fixture('plugin_fl21_binary.manifest');

    test('truncated binary', () {
      for (final n in [0, 3, 20, 41, good.length - 1]) {
        expect(
          () => Manifest.parse(Uint8List.sublistView(good, 0, n)),
          throwsFormatException,
          reason: 'length $n',
        );
      }
    });

    test('corrupt compressed body', () {
      final bad = Uint8List.fromList(good);
      bad[bad.length - 100] ^= 0xff;
      expect(() => Manifest.parse(bad), throwsFormatException);
    });

    test('encrypted flag', () {
      final bad = Uint8List.fromList(good);
      bad[36] |= 2;
      expect(
        () => Manifest.parse(bad),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('encrypted'),
          ),
        ),
      );
    });

    test('JSON garbage and wrong shapes', () {
      for (final s in ['', 'nope', '[]', '{}', '{"FileManifestList": [1]}']) {
        expect(
          () => Manifest.parse(Uint8List.fromList(utf8.encode(s))),
          throwsFormatException,
          reason: s,
        );
      }
    });

    test('part pointing at an unknown chunk', () {
      final b = TestBuild({'a': randomBytes(10, 1)});
      final j = b.manifestJson;
      (j['ChunkHashList'] as Map).clear();
      expect(
        () => Manifest.parse(Uint8List.fromList(utf8.encode(jsonEncode(j)))),
        throwsFormatException,
      );
    });
  });

  test('negative part sizes are rejected', () {
    final b = TestBuild({'a': randomBytes(10, 1)});
    final part =
        ((b.manifestJson['FileManifestList'] as List).single
                as Map)['FileChunkParts'][0]
            as Map;
    part['Size'] = blob(-1, 8);
    expect(
      () => Manifest.parse(
        Uint8List.fromList(utf8.encode(jsonEncode(b.manifestJson))),
      ),
      throwsFormatException,
    );
  });

  test('JSON manifest: zero files, BOM, group fallback by CRC32', () {
    final empty = Manifest.parse(
      Uint8List.fromList(utf8.encode('﻿{"FileManifestList": []}')),
    );
    expect(empty.files, isEmpty);
    expect(empty.featureLevel, 13);

    const guid = 'ACBE9DB02D394A01A1001B4832998900';
    final m = Manifest.parse(
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'ManifestFileVersion': blob(17, 4),
            'FileManifestList': [],
            'ChunkHashList': {guid: blob(u64('C9696E33277B9DC3'), 8)},
          }),
        ),
      ),
    );
    expect(
      chunkPath(m.chunks[guid]!, m.featureLevel),
      'ChunksV4/89/C9696E33277B9DC3_ACBE9DB02D394A01A1001B4832998900.chunk',
    );
  });

  test('chunk paths for every feature level', () {
    final c = ChunkInfo(
      'ACBE9DB02D394A01A1001B4832998900',
      u64('C9696E33277B9DC3'),
      null,
      7,
      1 << 20,
      0,
    );
    const tail = '07/C9696E33277B9DC3_ACBE9DB02D394A01A1001B4832998900.chunk';
    expect(chunkPath(c, 2), 'Chunks/$tail');
    expect(chunkPath(c, 3), 'ChunksV2/$tail');
    expect(chunkPath(c, 14), 'ChunksV3/$tail');
    expect(chunkPath(c, 15), 'ChunksV4/$tail');
    expect(chunkPath(c, 21), 'ChunksV4/$tail');
    expect(
      chunkPath(c, 22),
      'ChunksV5/plain/07/w517JzNuack_sJ2-rAFKOS1IGwChAImZMg.chunk',
    );
    final secret = ChunkInfo(
      c.guid,
      c.rollingHash,
      null,
      7,
      1 << 20,
      0,
      Uint8List.fromList(List.generate(16, (i) => i + 1)),
    );
    expect(
      chunkPath(secret, 22),
      'ChunksV5/AQIDBAUGBwgJCgsMDQ4PEA/07/w517JzNuack_sJ2-rAFKOS1IGwChAImZMg.chunk',
    );
  });

  group('decodeChunk', () {
    const guid = '0123456789ABCDEF0123456789ABCDEF';
    final data = randomBytes(5000, 3);

    test('compressed and stored', () {
      expect(decodeChunk(chunkFile(guid, data), expectGuid: guid), data);
      expect(decodeChunk(chunkFile(guid, data, compress: false)), data);
      expect(
        sha1.convert(decodeChunk(chunkFile(guid, Uint8List(0)))).bytes,
        sha1.convert([]).bytes,
      );
    });

    test('rejects wrong GUID, encryption, truncation, bad magic', () {
      final f = chunkFile(guid, data);
      expect(() => decodeChunk(f, expectGuid: '0' * 32), throwsFormatException);
      expect(
        () => decodeChunk(chunkFile(guid, data, storedAs: 3)),
        throwsFormatException,
      );
      expect(
        () => decodeChunk(Uint8List.sublistView(f, 0, f.length - 1)),
        throwsFormatException,
      );
      expect(
        () => decodeChunk(Uint8List.sublistView(f, 0, 10)),
        throwsFormatException,
      );
      expect(() => decodeChunk(Uint8List(100)), throwsFormatException);
      expect(
        () => decodeChunk(f, maxSize: data.length - 1),
        throwsFormatException,
      );
      expect(decodeChunk(f, maxSize: data.length), data);
    });

    test('into a buffer: a view of it; limits and stored chunks', () {
      final into = Uint8List(6000);
      // Decoding from a view inside a larger list, as the downloader does.
      final padded = Uint8List(9000)..setAll(100, chunkFile(guid, data));
      final file = Uint8List.sublistView(
        padded,
        100,
        100 + chunkFile(guid, data).length,
      );
      final out = decodeChunk(file, into: into);
      expect(out, data);
      expect(out.buffer == into.buffer, isTrue);
      expect(
        () => decodeChunk(file, into: Uint8List(4999)),
        throwsFormatException,
      );
      expect(
        () => decodeChunk(file, into: into, maxSize: 4999),
        throwsFormatException,
      );
      final stored = chunkFile(guid, data, compress: false);
      expect(decodeChunk(stored, into: into).buffer == stored.buffer, isTrue);
      expect(
        () => decodeChunk(
          chunkFile(guid, randomBytes(50, 1)).sublist(0, 80),
          into: into,
        ),
        throwsFormatException,
      );
    });
  });

  test('contentKind', () {
    expect(contentKind([]), ContentKind.unknown);
    expect(contentKind(['Readme.txt']), ContentKind.unknown);
    expect(contentKind(['Content/A.uasset']), ContentKind.assetPack);
    expect(
      contentKind(['P.uproject', 'Content/A.uasset']),
      ContentKind.completeProject,
    );
    expect(contentKind(['Sub/P.uproject']), ContentKind.unknown);
    expect(
      contentKind(['Engine/Plugins/Marketplace/X/X.uplugin']),
      ContentKind.plugin,
    );
  });
}
