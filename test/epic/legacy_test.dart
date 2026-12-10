import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:asset_vault/epic/epic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'helpers.dart';

const id = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const fabNs = '89efe5924d3d467c839449ab6ab52e7f';

Map<String, dynamic> fabItem(String assetId, List<String> artifacts) => {
  'assetId': assetId,
  'assetNamespace': fabNs,
  'title': 'Fab $assetId',
  'source': 'fab',
  'projectVersions': [
    for (final a in artifacts)
      {
        'artifactId': a,
        'engineVersions': ['UE_5.3'],
      },
  ],
};

Map<String, dynamic> launcher(String catalogItemId, String app) => {
  'appName': app,
  'catalogItemId': catalogItemId,
  'namespace': 'ue',
  'buildVersion': '4.21.0-1+++depot+UE4-UserContent-Windows',
  'labelName': 'Live-Windows',
};

Map<String, dynamic> catalogItem(
  String catalogItemId,
  List<String> apps, {
  List<String> categories = const ['assets', 'assets/megascans'],
}) => {
  'id': catalogItemId,
  'title': 'Old $catalogItemId',
  'description': 'short',
  'longDescription': '<p>long</p>',
  'developer': 'Dev',
  'status': 'SUNSET',
  'categories': [
    for (final c in categories) {'path': c},
  ],
  'keyImages': [
    {'type': 'Thumbnail', 'url': 'https://cdn/t.png', 'width': 284},
    {'type': 'Featured', 'url': 'https://cdn/f.png', 'width': 894},
  ],
  'releaseInfo': [
    for (final a in apps)
      {
        'appId': a,
        'compatibleApps': ['UE_4.26', 'UE_4.27', 'UE_5.0EA', 'bogus'],
        'platform': ['Windows', 'Win32', 'Mac', 'iOS'],
      },
  ],
};

void main() {
  group('withLegacy', () {
    test('zero: no legacy data or an empty list leaves Fab as is', () {
      final fab = [
        fabItem('f', ['A']),
      ];
      expect(withLegacy(fab, null), same(fab));
      expect(withLegacy(fab, {'assets': [], 'catalog': {}}), same(fab));
    });

    test('apps already in Fab are never duplicated', () {
      final fab = [
        fabItem('f', ['A', 'B']),
      ];
      final out = withLegacy(fab, {
        'assets': [launcher('c1', 'A'), launcher('c1', 'B')],
        'catalog': {
          'c1': catalogItem('c1', ['A', 'B']),
        },
      });
      expect(out, fab);
    });

    test('an item missing from Fab becomes a legacy asset', () {
      final out = withLegacy([], {
        'assets': [launcher('c1', 'Old_4.26'), launcher('c1', 'Old_4.27')],
        'catalog': {
          'c1': catalogItem(
            'c1',
            ['Old_4.26', 'Old_4.27', 'NotOwned_4.25'],
            categories: ['plugins', 'plugins/engine'],
          ),
        },
      });
      final item = LibraryItem.fromJson(out.single);
      expect(item.key, 'ue/c1');
      expect(item.isLegacy, isTrue);
      expect(item.url, isNull);
      expect(item.title, 'Old c1');
      expect(item.seller, 'Dev');
      expect(item.description, '<p>long</p>');
      expect(item.distributionMethod, 'CODE_PLUGIN');
      expect(item.categories, ['Engine']);
      expect(item.images.map((i) => i.width), [284, 894]);
      expect(item.projectVersions.map((v) => v.artifactId), [
        'Old_4.26',
        'Old_4.27',
      ]);
      final v = item.projectVersions.first;
      expect(v.isLegacy, isTrue);
      expect(v.catalogItemId, 'c1');
      expect(v.namespace, 'ue');
      expect(v.engineVersions, ['UE_4.26', 'UE_4.27', 'UE_5.0EA']);
      expect(v.targetPlatforms, ['Windows', 'Mac']);
      expect(
        v.buildVersions['Windows'],
        '4.21.0-1+++depot+UE4-UserContent-Windows',
      );
    });

    test('missing versions attach to the one Fab asset sharing the item', () {
      final fab = [
        fabItem('f', ['P_5.3']),
        fabItem('g', ['Other']),
      ];
      final out = withLegacy(fab, {
        'assets': [
          launcher('c1', 'P_5.1'),
          launcher('c1', 'P_5.2'),
          launcher('c1', 'P_5.3'),
        ],
        'catalog': {
          'c1': catalogItem('c1', ['P_5.1', 'P_5.2', 'P_5.3']),
        },
      });
      expect(out, hasLength(2));
      final f = LibraryItem.fromJson(out.first);
      expect(f.isLegacy, isFalse);
      expect(f.projectVersions.map((v) => '${v.artifactId} ${v.isLegacy}'), [
        'P_5.3 false',
        'P_5.1 true',
        'P_5.2 true',
      ]);
      expect(fab.first['projectVersions'], hasLength(1), reason: 'not mutated');
    });

    test('an asset listed twice still counts as one Fab asset', () {
      final out = withLegacy(
        [
          fabItem('f', ['P_5.3']),
          fabItem('f', ['P_5.3']),
        ],
        {
          'assets': [launcher('c1', 'P_5.1'), launcher('c1', 'P_5.3')],
          'catalog': {},
        },
      );
      expect(out, hasLength(2));
      expect(
        LibraryItem.fromJson(
          out.first,
        ).projectVersions.map((v) => v.artifactId),
        ['P_5.3', 'P_5.1'],
      );
    });

    test('an item split over several Fab assets stays a separate asset', () {
      final out = withLegacy(
        [
          fabItem('f', ['P_5.2']),
          fabItem('g', ['P_5.3']),
        ],
        {
          'assets': [
            launcher('c1', 'P_5.1'),
            launcher('c1', 'P_5.2'),
            launcher('c1', 'P_5.3'),
          ],
          'catalog': {},
        },
      );
      expect(out, hasLength(3));
      final legacy = LibraryItem.fromJson(out.last);
      expect(legacy.key, 'ue/c1');
      expect(legacy.projectVersions.map((v) => v.artifactId), ['P_5.1']);
    });

    test('legacy-only here, on Fab in another account: one asset key, with '
        'only the legacy versions', () {
      final other = [
        fabItem('f', ['P_5.3']),
        fabItem('g', ['Q_5.3']),
      ];
      final legacy = {
        'assets': [
          launcher('c1', 'P_5.2'),
          launcher('c1', 'P_5.3'),
          launcher('c2', 'R_4.27'),
        ],
        'catalog': {},
      };
      final out = withLegacy([], legacy, others: other);
      expect(out.map((r) => LibraryItem.fromJson(r).key), [
        '$fabNs/f',
        'ue/c2',
      ]);
      final f = LibraryItem.fromJson(out.first);
      expect(f.title, 'Fab f');
      expect(f.projectVersions.map((v) => '${v.artifactId} ${v.isLegacy}'), [
        'P_5.2 true',
        'P_5.3 true',
      ]);
      expect(
        other.first['projectVersions'],
        hasLength(1),
        reason: 'not mutated',
      );
      expect(
        withLegacy(
          [
            fabItem('f', ['P_5.3']),
          ],
          legacy,
          others: other,
        ).map((r) => LibraryItem.fromJson(r).projectVersions.length),
        [2, 1],
        reason: 'own Fab entry: missing versions attach to it as before',
      );
    });

    test('no releaseInfo or catalog: engine from the build, Windows', () {
      final out = withLegacy([], {
        'assets': [launcher('c1', 'App')],
        'catalog': {
          'c1': {'id': 'c1', 'title': 'T'},
        },
      });
      final item = LibraryItem.fromJson(out.single);
      expect(item.distributionMethod, isNull);
      final v = item.projectVersions.single;
      expect(v.engineVersions, ['UE_4.21']);
      expect(v.targetPlatforms, ['Windows']);
      final bare = LibraryItem.fromJson(
        withLegacy([], {
          'assets': [launcher('c2', 'App2')],
        }).single,
      );
      expect(bare.title, 'App2');
    });
  });

  group('client', () {
    late Directory dir;
    late HttpServer server;
    late List<HttpRequest> seen;
    late List<String> bodies;
    late Future<void> Function(HttpRequest) handler;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('legacy_client');
      File(p.join(dir.path, '$id.json')).writeAsStringSync(
        jsonEncode({
          'access_token': 'tok',
          'refresh_token': 'r',
          'expires_at': DateTime.now()
              .add(const Duration(hours: 8))
              .toIso8601String(),
        }),
      );
      seen = [];
      bodies = [];
      server = await serve((r) async {
        seen.add(r);
        bodies.add(await utf8.decodeStream(r));
        await handler(r);
      });
    });
    tearDown(() async {
      await server.close(force: true);
      await dir.delete(recursive: true);
    });

    FabClient client() => FabClient(
      AccountStore(dir.path),
      base: urlOf(server),
      retryDelays: const [Duration.zero, Duration.zero],
    );

    test('lists ue assets not in Fab and their catalog in batches', () async {
      final ids = [for (var i = 0; i < 60; i++) 'c$i'];
      handler = (r) async {
        if (r.uri.path == '/launcher/api/public/assets/Windows') {
          return json(r, [
            for (final c in ids) launcher(c, 'App$c'),
            launcher('c0', 'InFab'),
            launcher('fabOnly', 'InFab2'),
            launcher('eng', 'UE_5.3'),
            {...launcher('game', 'Game'), 'namespace': 'fn'},
          ]);
        }
        json(r, {
          for (final m in RegExp(r'id=(\w+)').allMatches(bodies.last))
            m[1]!: {
              ...catalogItem(m[1]!, ['App${m[1]}']),
              'keyImages': [
                {'type': 'Screenshot', 'url': 'u'},
                {'type': 'Thumbnail', 'url': 't'},
              ],
              'technicalDetails': 'dropped',
            },
        });
      };
      final legacy = await client().fetchLegacyLibrary(
        id,
        fabLibrary: [
          fabItem('f', ['InFab', 'InFab2']),
        ],
      );
      expect(seen.first.uri.queryParameters, {'label': 'Live'});
      expect(seen.first.headers.value('authorization'), 'bearer tok');
      final catalogCalls = seen.skip(1).toList();
      expect(catalogCalls, hasLength(2));
      expect(
        catalogCalls.first.headers.contentType?.mimeType,
        'application/x-www-form-urlencoded',
      );
      expect(catalogCalls.first.uri.path, '/catalog/api/shared/bulk/items');
      expect(RegExp('id=').allMatches(bodies[1]), hasLength(50));
      final assets = (legacy['assets'] as List).cast<Map>();
      expect(assets.map((a) => a['appName']), [
        for (final c in ids) 'App$c',
        'InFab',
      ]);
      final catalog = legacy['catalog'] as Map;
      expect(catalog.keys, ids);
      expect((catalog['c0'] as Map).containsKey('technicalDetails'), isFalse);
      expect((catalog['c0'] as Map)['keyImages'], [
        {'type': 'Thumbnail', 'url': 't'},
      ]);
    });

    test('empty launcher list makes no catalog call', () async {
      handler = (r) async => json(r, []);
      final legacy = await client().fetchLegacyLibrary(id);
      expect(legacy, {'assets': [], 'catalog': {}});
      expect(seen, hasLength(1));
    });

    test('launcher failure throws after retries', () async {
      handler = (r) async => json(r, {'errorCode': 'boom'}, status: 500);
      await expectLater(
        client().fetchLegacyLibrary(id),
        throwsA(
          isA<EpicApiException>().having((e) => e.statusCode, 'status', 500),
        ),
      );
      expect(seen, hasLength(3));
    });

    group('manifest', () {
      final manifest = utf8.encode('manifest bytes');
      final legacyVersion = LibraryItem.fromJson(
        withLegacy([], {
          'assets': [launcher('cat1', 'App_4.27')],
          'catalog': {
            'cat1': catalogItem('cat1', ['App_4.27']),
          },
        }).single,
      );

      test('request dispatches to the launcher and signs URLs', () async {
        handler = (r) async {
          if (r.uri.path.endsWith('.manifest')) {
            return r.response.add(manifest);
          }
          json(r, {
            'elements': [
              {
                'appName': 'App_4.27',
                'buildVersion': '4.27-b',
                'hash': sha1.convert(manifest).toString().toUpperCase(),
                'manifests': [
                  {
                    'uri':
                        '${urlOf(server)}/cdn/Builds/App/CloudDir/x.manifest',
                    'queryParams': [
                      {'name': 'f_token', 'value': 'a b&c'},
                    ],
                  },
                ],
              },
            ],
          });
        };
        final info = await client().requestDownload(
          id,
          legacyVersion,
          legacyVersion.projectVersions.single,
          platform: 'Mac',
        );
        expect(
          seen.single.uri.path,
          '/launcher/api/public/assets/v2/platform/Mac/namespace/ue/'
          'catalogItem/cat1/app/App_4.27/label/Live',
        );
        expect(info.buildVersion, '4.27-b');
        expect(info.manifestHash, sha1.convert(manifest).toString());
        expect(info.manifestUrls.single.queryParameters, {'f_token': 'a b&c'});
        await expectLater(client().fetchManifest(info), throwsFormatException);
        expect(info.baseUrls, isEmpty);
      });

      test('Fab versions still use the Fab call', () async {
        handler = (r) async => json(r, {'errorCode': 'x'}, status: 404);
        final fab = LibraryItem.fromJson(fabItem('f', ['A']));
        await expectLater(
          client().requestDownload(id, fab, fab.projectVersions.single),
          throwsA(isA<EpicApiException>()),
        );
        expect(seen.single.uri.path, '/e/artifacts/A/manifest');
      });

      test('403 missing_permission is final, not retried', () async {
        handler = (r) async => json(r, {
          'errorCode': 'errors.com.epicgames.common.missing_permission',
        }, status: 403);
        await expectLater(
          client().requestDownload(
            id,
            legacyVersion,
            legacyVersion.projectVersions.single,
          ),
          throwsA(
            isA<EpicApiException>().having(
              (e) => e.errorCode,
              'code',
              contains(missingPermission),
            ),
          ),
        );
        expect(seen, hasLength(1));
      });

      test('404 download_info_not_found and empty elements', () async {
        handler = (r) async => json(r, {
          'errorCode': 'errors.com.epicgames.launcher.download_info_not_found',
        }, status: 404);
        final v = legacyVersion.projectVersions.single;
        await expectLater(
          client().requestDownload(id, legacyVersion, v),
          throwsA(isA<EpicApiException>()),
        );
        expect(seen, hasLength(1));
        handler = (r) async => json(r, {'elements': []});
        await expectLater(
          client().requestDownload(id, legacyVersion, v),
          throwsStateError,
        );
      });
    });
  });
}
