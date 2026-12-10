import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:asset_vault/epic/epic.dart';
import 'package:asset_vault/vault/vault.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../epic/helpers.dart';
import 'vault_helpers.dart';

const account = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const ns = '89efe5924d3d467c839449ab6ab52e7f';

LibraryItem libraryItem(Map<String, String> builds) => LibraryItem.fromJson({
  'assetId': 'asset1',
  'assetNamespace': ns,
  'title': 'Pack One',
  'distributionMethod': 'ASSET_PACK',
  'projectVersions': [
    {
      'artifactId': 'Pack1',
      'engineVersions': ['UE_5.3', 'UE_5.4'],
      'targetPlatforms': ['Windows'],
      'buildVersions': [
        for (final e in builds.entries)
          {'platform': e.key, 'buildVersion': e.value},
      ],
    },
  ],
});

void main() {
  late Directory tmp;
  late Vault vault;
  late HttpServer server;
  late FabClient fab;
  late TestBuild build;
  late String buildVersion;
  late List<String> chunkRequests;
  late Set<String> missingChunks;

  final v1 = TestBuild({
    'Content/Pack/A.uasset': randomBytes(500, 1),
    'Content/Pack/B.uasset': randomBytes(300, 2),
    'Content/Pack/Old.uasset': randomBytes(50, 3),
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('asset_vault');
    vault = Vault(p.join(tmp.path, 'vault'));
    final accounts = Directory(p.join(tmp.path, 'accounts'))..createSync();
    File(p.join(accounts.path, '$account.json')).writeAsStringSync(
      jsonEncode({
        'access_token': 'tok',
        'refresh_token': 'r',
        'expires_at': DateTime.now()
            .add(const Duration(hours: 8))
            .toIso8601String(),
      }),
    );
    build = v1;
    buildVersion = '1.0';
    chunkRequests = [];
    missingChunks = {};
    server = await serve((r) async {
      final bytes = utf8.encode(jsonEncode(build.manifestJson));
      if (r.uri.path.startsWith('/e/artifacts/')) {
        return json(r, {
          'downloadInfo': [
            {
              'artifactId': 'Pack1',
              'buildVersion': buildVersion,
              'manifestHash': sha1.convert(bytes).toString(),
              'distributionPoints': [
                {'manifestUrl': '${urlOf(server)}/cdn/CloudDir/b.manifest'},
              ],
            },
          ],
        });
      }
      if (r.uri.path.endsWith('.manifest')) return r.response.add(bytes);
      final path = r.uri.pathSegments.skip(2).join('/');
      chunkRequests.add(path);
      final c = missingChunks.contains(path) ? null : build.chunkFiles()[path];
      if (c == null) {
        r.response.statusCode = 404;
      } else {
        r.response.add(c);
      }
    });
    fab = FabClient(
      AccountStore(accounts.path),
      base: urlOf(server),
      retryDelays: const [],
    );
  });
  tearDown(() async {
    await server.close(force: true);
    await tmp.delete(recursive: true);
  });

  Future<VaultEntry> get({bool Function()? isCancelled}) {
    final item = libraryItem({'Windows': buildVersion});
    return vault.downloadToVault(
      fab,
      account,
      item,
      item.projectVersions.single,
      platform: 'Windows',
      isCancelled: isCancelled,
    );
  }

  test('download a new entry', () async {
    expect(await vault.list(), isEmpty, reason: 'missing root');
    final e = await get();
    expect(e.complete, isTrue);
    expect(e.artifactId, 'Pack1');
    expect(e.accountId, account);
    expect(e.assetNamespace, ns);
    expect(e.assetId, 'asset1');
    expect(e.title, 'Pack One');
    expect(e.buildVersion, '1.0');
    expect(e.platform, 'Windows');
    expect(e.engineVersions, ['UE_5.3', 'UE_5.4']);
    expect(e.kind, ContentKind.assetPack);
    expect(e.size, 850);
    expect(e.json['assetId'], 'Pack1', reason: 'EGL field');
    expect(tree(e.dataDir), v1.files.keys.toSet());
    expect(
      File(e.manifestPath).readAsStringSync(),
      jsonEncode(v1.manifestJson),
    );
    expect(await vault.diskSize(e), greaterThan(850));
    expect((await vault.list()).single.artifactId, 'Pack1');
  });

  test('an interrupted download has no marker and resumes', () async {
    var polls = 0;
    await expectLater(
      get(isCancelled: () => ++polls > 2),
      throwsA(isA<DownloadCancelled>()),
    );
    final broken = (await vault.lookup('Pack1'))!;
    expect(broken.complete, isFalse);
    expect(File(broken.manifestPath).existsSync(), isFalse);
    final e = await get();
    expect(e.complete, isTrue);
    expect(tree(e.dataDir), v1.files.keys.toSet());
  });

  test('upgrade in place fetches changes and drops removed files', () async {
    await get();
    final item = libraryItem({'Windows': '2.0'});
    expect(updateAvailable((await vault.lookup('Pack1'))!, item), isTrue);

    final files = {...v1.files}..remove('Content/Pack/Old.uasset');
    files['Content/Pack/New.uasset'] = randomBytes(10, 9);
    build = TestBuild(files, seed: 7);
    buildVersion = '2.0';
    chunkRequests.clear();
    final e = await get();
    expect(e.buildVersion, '2.0');
    expect(tree(e.dataDir), files.keys.toSet());
    expect(updateAvailable(e, item), isFalse);
    expect(chunkRequests, hasLength(1), reason: 'only the new file chunk');
  });

  group('update of a complete entry', () {
    late Map<String, Uint8List> v2;
    setUp(() async {
      await get();
      v2 = {...v1.files}..remove('Content/Pack/Old.uasset');
      v2['Content/Pack/A.uasset'] = randomBytes(500, 11);
      v2['Content/Pack/New.uasset'] = randomBytes(400, 12);
      build = TestBuild(v2, seed: 7);
      buildVersion = '2.0';
    });

    Future<void> expectV1(VaultEntry e) async {
      expect(e.complete, isTrue);
      expect(e.buildVersion, '1.0');
      expect(tree(e.dataDir), v1.files.keys.toSet());
      for (final f in v1.files.entries) {
        expect(
          File(p.joinAll([e.dataDir, ...f.key.split('/')])).readAsBytesSync(),
          f.value,
        );
      }
      expect((await e.readManifest()).buildVersion, '1.0');
    }

    test('a cancelled update keeps the old build complete and usable; the '
        'next run resumes in the staging folder', () async {
      var polls = 0;
      await expectLater(
        get(isCancelled: () => ++polls > 6),
        throwsA(isA<DownloadCancelled>()),
      );
      final old = (await vault.lookup('Pack1'))!;
      await expectV1(old);
      final staged = p.join(old.dir, 'data.new');
      expect(Directory(staged).existsSync(), isTrue);
      expect(
        File(p.join(staged, 'Content', 'Pack', 'B.uasset')).existsSync(),
        isTrue,
        reason: 'unchanged file reused, not fetched',
      );

      chunkRequests.clear();
      final e = await get();
      expect(e.buildVersion, '2.0');
      expect(tree(e.dataDir), v2.keys.toSet());
      expect(tree(e.dir), {
        'vault.json',
        'manifest',
        for (final k in v2.keys) 'data/$k',
      });
      expect(chunkRequests.length, lessThan(9), reason: 'resumed');
    });

    test('a failed update keeps the old build', () async {
      missingChunks.add(build.chunkFiles().keys.first);
      await expectLater(get(), throwsStateError);
      await expectV1((await vault.lookup('Pack1'))!);
    });

    test('a switch of platform is staged the same way', () async {
      final item = libraryItem({'Windows': buildVersion});
      await expectLater(
        vault.downloadToVault(
          fab,
          account,
          item,
          item.projectVersions.single,
          platform: 'Mac',
          isCancelled: () => true,
        ),
        throwsA(isA<DownloadCancelled>()),
      );
      final old = (await vault.lookup('Pack1'))!;
      await expectV1(old);
      expect(old.platform, 'Windows');
    });

    test('a data.old left by an earlier update does not block the next one '
        'or recovery', () async {
      final dir = p.join(vault.root, 'Pack1');
      File(p.join(dir, 'data.old', 'x'))
        ..createSync(recursive: true)
        ..writeAsStringSync('stale');
      var e = await get();
      expect(e.buildVersion, '2.0');
      expect(tree(dir), {
        'vault.json',
        'manifest',
        for (final k in v2.keys) 'data/$k',
      });

      // Crash with data moved aside and the staged build not yet in place.
      Directory(p.join(dir, 'data')).renameSync(p.join(dir, 'data.new'));
      File(p.join(dir, 'data.old', 'y'))
        ..createSync(recursive: true)
        ..writeAsStringSync('old');
      File(p.join(dir, 'manifest')).deleteSync();
      chunkRequests.clear();
      e = await get();
      expect(e.complete, isTrue);
      expect(chunkRequests, isEmpty);
      expect(tree(dir), {
        'vault.json',
        'manifest',
        for (final k in v2.keys) 'data/$k',
      });
    });

    test('a crash after the staged build was verified finishes the swap on '
        'the next run', () async {
      final dir = p.join(vault.root, 'Pack1');
      await get();
      // As left between dropping the marker and swapping the folders.
      Directory(p.join(dir, 'data')).renameSync(p.join(dir, 'data.new'));
      for (final f in v1.files.entries) {
        File(p.joinAll([dir, 'data', ...f.key.split('/')]))
          ..createSync(recursive: true)
          ..writeAsBytesSync(f.value);
      }
      File(p.join(dir, 'manifest')).deleteSync();
      chunkRequests.clear();
      final e = await get();
      expect(e.complete, isTrue);
      expect(tree(e.dataDir), v2.keys.toSet());
      expect(chunkRequests, isEmpty);
      expect(tree(dir), {
        'vault.json',
        'manifest',
        for (final k in v2.keys) 'data/$k',
      });
    });
  });

  test('the same artifact cannot download twice at once', () async {
    final first = get();
    await expectLater(get(), throwsStateError);
    await first;
  });

  test('unsafe artifact ids are rejected', () async {
    for (final bad in ['', '..', '.hidden', 'a/b', r'a\b', 'C:', 'x/../y']) {
      expect(() => vault.lookup(bad), throwsArgumentError, reason: bad);
      expect(() => vault.delete(bad), throwsArgumentError, reason: bad);
    }
    final item = LibraryItem.fromJson({
      'assetId': 'x',
      'assetNamespace': ns,
      'projectVersions': [
        {'artifactId': '../escape'},
      ],
    });
    await expectLater(
      vault.downloadToVault(
        fab,
        account,
        item,
        item.projectVersions.single,
        platform: 'Windows',
      ),
      throwsArgumentError,
    );
    expect(Directory(p.join(tmp.path, 'escape')).existsSync(), isFalse);
  });

  test('list tolerates foreign and broken entries', () async {
    final root = Directory(vault.root)..createSync();
    // EGL entry: its own vault.json, no assetVault block.
    final egl = Directory(p.join(root.path, 'EglThing'))..createSync();
    File(p.join(egl.path, 'vault.json')).writeAsStringSync(
      jsonEncode({'assetId': 'EglThing', 'title': 'From EGL', 'build': 'b1'}),
    );
    File(p.join(egl.path, 'manifest')).writeAsBytesSync(Uint8List(4));
    // Broken: garbage vault.json; assetVault of the wrong type.
    File(p.join(root.path, 'Broken', 'vault.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync('{not json');
    File(p.join(root.path, 'Odd', 'vault.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync('{"assetVault": 3}');
    Directory(p.join(root.path, 'Empty')).createSync();
    Directory(p.join(root.path, '.hidden')).createSync();
    File(p.join(root.path, 'stray.txt')).writeAsStringSync('x');

    final list = await vault.list();
    expect(list.map((e) => e.artifactId), [
      'Broken',
      'EglThing',
      'Empty',
      'Odd',
    ]);
    final eglEntry = list[1];
    expect(eglEntry.complete, isTrue);
    expect(eglEntry.ours, isNull);
    expect(eglEntry.title, 'From EGL');
    expect(eglEntry.buildVersion, 'b1');
    expect(eglEntry.accountId, isNull);
    expect(list.first.complete, isFalse);
    expect(list.first.title, 'Broken');
    expect(list.last.ours, isNull);
    expect(updateAvailable(eglEntry, libraryItem({'Windows': '2'})), isFalse);

    await vault.delete('Broken');
    await vault.delete('Missing');
    expect(await vault.lookup('Broken'), isNull);
  });

  test('updateAvailable', () async {
    final e = await makeEntry(vault, 'Pack1', {
      'Content/a': bytes('a'),
    }, platform: 'Windows');
    expect(updateAvailable(e, libraryItem({'Windows': '1.0'})), isFalse);
    expect(updateAvailable(e, libraryItem({'Windows': '1.1'})), isTrue);
    expect(
      updateAvailable(e, libraryItem({'Mac': '1.1'})),
      isTrue,
      reason: 'Windows not listed: compared with the Mac build',
    );
    expect(updateAvailable(e, libraryItem({'Mac': '1.0'})), isFalse);
    expect(updateAvailable(e, libraryItem({})), isFalse);
    final mac = await makeEntry(vault, 'Pack1', {
      'Content/a': bytes('a'),
    }, build: '5.4.0-27+++UE5+Dev-Marketplace-Mac');
    expect(
      updateAvailable(
        mac,
        libraryItem({'Windows': '5.4.0-27+++UE5+Dev-Marketplace-Windows'}),
      ),
      isFalse,
      reason: 'same release, only the platform suffix differs',
    );
    expect(
      updateAvailable(
        mac,
        libraryItem({'Windows': '5.4.0-28+++UE5+Dev-Marketplace-Windows'}),
      ),
      isTrue,
    );
    expect(
      updateAvailable(
        mac,
        libraryItem({
          'Windows': '5.4.0-28+++UE5+Dev-Marketplace-Windows',
          'Mac': '5.4.0-27+++UE5+Dev-Marketplace-Mac',
        }),
      ),
      isFalse,
      reason: 'a listed Mac build wins',
    );
    final other = await makeEntry(vault, 'Other', {'Content/a': bytes('a')});
    expect(updateAvailable(other, libraryItem({'Windows': '9'})), isFalse);

    // The launcher lists legacy builds for Windows only, and their Mac build
    // numbers differ: not comparable.
    final legacy = LibraryItem.fromJson({
      'projectVersions': [
        {
          'artifactId': 'Pack1',
          'source': 'legacy',
          'buildVersions': [
            {'platform': 'Windows', 'buildVersion': '4.27.0-200+++UE4-Windows'},
          ],
        },
      ],
    });
    final legacyMac = await makeEntry(vault, 'Pack1', {
      'Content/a': bytes('a'),
    }, build: '4.27.0-199+++UE4-Mac');
    expect(updateAvailable(legacyMac, legacy), isFalse);
    final legacyWin = await makeEntry(
      vault,
      'Pack1',
      {'Content/a': bytes('a')},
      build: '4.27.0-150+++UE4-Windows',
      platform: 'Windows',
    );
    expect(updateAvailable(legacyWin, legacy), isTrue);
  });
}
