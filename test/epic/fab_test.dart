import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:asset_vault/epic/epic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'helpers.dart';

const id = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const fabNs = '89efe5924d3d467c839449ab6ab52e7f';

Map<String, Object?> item(
  String assetId, {
  String ns = fabNs,
  String method = 'ASSET_PACK',
  List<String> artifacts = const ['A'],
  String? uploaded,
}) => {
  'assetId': assetId,
  'assetNamespace': ns,
  'title': 'Title $assetId',
  'distributionMethod': method,
  'images': [
    if (uploaded != null)
      {
        'url': 'https://media.fab.com/$assetId.jpg',
        'type': 'Thumbnail',
        'width': '320',
        'height': '165',
        'uploadedDate': uploaded,
      },
  ],
  'projectVersions': [
    for (final a in artifacts)
      {
        'artifactId': a,
        'engineVersions': ['UE_5.3'],
        'targetPlatforms': ['Windows'],
        'buildVersions': [
          {'buildVersion': '5.3-$a', 'platform': 'Windows'},
        ],
      },
  ],
};

void main() {
  late Directory dir;
  late HttpServer server;
  late List<HttpRequest> seen;
  late Future<void> Function(HttpRequest) handler;
  const noDelay = [Duration.zero, Duration.zero, Duration.zero];

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('fab_client');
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
    server = await serve((r) async {
      seen.add(r);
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
    retryDelays: noDelay,
  );

  group('library', () {
    test('zero results', () async {
      handler = (r) async => json(r, {
        'cursors': {'next': null},
        'results': [],
      });
      expect(await client().fetchLibrary(id), isEmpty);
      expect(seen.single.uri.path, '/e/accounts/$id/ue/library');
      expect(seen.single.uri.queryParameters, {'count': '100'});
      expect(seen.single.headers.value('authorization'), 'bearer tok');
      expect(seen.single.headers.value('user-agent'), launcherUserAgent);
    });

    test('a large page (decoded off this isolate) and UTF-8 text', () async {
      handler = (r) async => json(r, {
        'results': [
          for (var i = 0; i < 1000; i++) item('$i')..['title'] = 'Zürich $i',
        ],
      });
      final raw = await client().fetchLibrary(id);
      expect(raw, hasLength(1000));
      expect(raw.last['title'], 'Zürich 999');
    });

    test('pages through cursors and retries throttling', () async {
      var throttled = false;
      handler = (r) async {
        final cursor = r.uri.queryParameters['cursor'];
        if (cursor == 'c2' && !throttled) {
          throttled = true;
          return json(r, {'errorCode': 'throttled'}, status: 403);
        }
        final (next, ids) = switch (cursor) {
          null => ('c1', ['a', 'b']),
          'c1' => ('c2', ['c']),
          _ => ('', ['d']),
        };
        json(r, {
          'cursors': {'next': next},
          'results': [for (final i in ids) item(i)],
        });
      };
      final raw = await client().fetchLibrary(id);
      expect(raw.map((j) => j['assetId']), ['a', 'b', 'c', 'd']);
      expect(seen, hasLength(4));
    });

    test('repeated cursor stops with an error', () async {
      handler = (r) async => json(r, {
        'cursors': {'next': 'same'},
        'results': [item('a')],
      });
      await expectLater(client().fetchLibrary(id), throwsStateError);
      expect(seen, hasLength(2));
    });

    test('persistent 403 surfaces after retries', () async {
      handler = (r) async =>
          json(r, {'errorCode': 'x', 'errorMessage': 'slow down'}, status: 403);
      await expectLater(
        client().fetchLibrary(id),
        throwsA(
          isA<EpicApiException>()
              .having((e) => e.statusCode, 'status', 403)
              .having((e) => e.errorMessage, 'message', 'slow down'),
        ),
      );
      expect(seen, hasLength(noDelay.length + 1));
    });
  });

  group('401 forces one token refresh', () {
    FabClient refreshing() => FabClient(
      AccountStore(dir.path, tokenUri: urlOf(server, '/token')),
      base: urlOf(server),
      retryDelays: noDelay,
    );
    Future<void> token(HttpRequest r) async {
      final form = Uri.splitQueryString(await utf8.decodeStream(r));
      expect(form['refresh_token'], 'r');
      json(r, {
        'access_token': 'tok2',
        'refresh_token': 'r2',
        'expires_at': DateTime.now()
            .add(const Duration(hours: 8))
            .toIso8601String(),
      });
    }

    test(
      'revoked token is refreshed, persisted and the call retried',
      () async {
        handler = (r) async {
          if (r.uri.path == '/token') return token(r);
          if (r.headers.value('authorization') != 'bearer tok2') {
            return json(r, {'errorCode': 'invalid_token'}, status: 401);
          }
          json(r, {
            'results': [item('a')],
          });
        };
        expect(await refreshing().fetchLibrary(id), hasLength(1));
        expect(seen.map((r) => r.uri.path), [
          '/e/accounts/$id/ue/library',
          '/token',
          '/e/accounts/$id/ue/library',
        ]);
        final stored = jsonDecode(
          File(p.join(dir.path, '$id.json')).readAsStringSync(),
        );
        expect(stored['refresh_token'], 'r2');
      },
    );

    test('a second 401 surfaces without another refresh', () async {
      handler = (r) async {
        if (r.uri.path == '/token') return token(r);
        json(r, {'errorCode': 'invalid_token'}, status: 401);
      };
      await expectLater(
        refreshing().fetchLibrary(id),
        throwsA(isA<EpicApiException>().having((e) => e.statusCode, 's', 401)),
      );
      expect(seen.where((r) => r.uri.path == '/token'), hasLength(1));
      expect(seen, hasLength(3));
    });
  });

  test('LibraryItem tolerates nulls', () {
    final bare = LibraryItem.fromJson({
      'assetId': 'x',
      'assetNamespace': fabNs,
      'categories': null,
      'images': null,
      'projectVersions': null,
      'customAttributes': null,
    });
    expect(bare.projectVersions, isEmpty);
    expect(bare.images, isEmpty);
    expect(bare.categories, isEmpty);
    expect(bare.title, '');

    final list = LibraryItem.fromJson({
      'categories': [
        {'id': '1', 'name': 'Weapons'},
      ],
    });
    expect(list.categories, ['Weapons']);

    final full = LibraryItem.fromJson(
      item('a', uploaded: '2024-10-17T10:32:58Z'),
    );
    expect(full.images.single.width, 320);
    expect(full.projectVersions.single.buildVersions, {'Windows': '5.3-A'});
  });

  test('mergeLibrary drops engines and merges duplicates', () {
    final merged = mergeLibrary(
      [
        item('a', artifacts: ['A1', 'A2'], uploaded: '2024-01-01T00:00:00Z'),
        item('engine', ns: 'ue', method: 'ENGINE', artifacts: ['UE_5.8']),
        item('b'),
        item('a', artifacts: ['A2', 'A3'], uploaded: '2025-01-01T00:00:00Z'),
        item('a', ns: 'other'),
      ].map(LibraryItem.fromJson),
    );
    expect(merged.map((i) => i.key), ['$fabNs/a', '$fabNs/b', 'other/a']);
    final a = merged.first;
    expect(a.images.single.uploadedDate!.year, 2025);
    expect(a.projectVersions.map((v) => v.artifactId), ['A2', 'A3', 'A1']);
    expect(mergeLibrary([]), isEmpty);
  });

  group('manifest', () {
    final manifestBytes = File(
      'test/fixtures/project_fl21_binary.manifest',
    ).readAsBytesSync();
    final hash = sha1.convert(manifestBytes).toString();
    final expiry = DateTime.now()
        .add(const Duration(minutes: 5))
        .toIso8601String();
    final stale = DateTime.now()
        .add(const Duration(seconds: 10))
        .toIso8601String();

    Map<String, Object?> downloadInfo() => {
      'downloadInfo': [
        {'artifactId': 'Other', 'manifestHash': 'x'},
        {
          'artifactId': 'Art',
          'buildVersion': '1.0',
          'manifestHash': hash.toUpperCase(),
          'distributionPoints': [
            {
              'manifestUrl': '${urlOf(server)}/expired/CloudDir/b.manifest?t=0',
              'signatureExpiration': stale,
            },
            {
              'manifestUrl': '${urlOf(server)}/down/CloudDir/b.manifest?t=1',
              'signatureExpiration': expiry,
            },
            {
              'manifestUrl': '${urlOf(server)}/corrupt/CloudDir/b.manifest?t=2',
              'signatureExpiration': expiry,
            },
            {
              'manifestUrl': '${urlOf(server)}/good/CloudDir/b.manifest?t=3',
              'signatureExpiration': expiry,
            },
          ],
          'distributionPointBaseUrls': [
            '${urlOf(server)}/good/CloudDir',
            '${urlOf(server)}/unsigned/CloudDir',
          ],
        },
      ],
    };

    test('request, CDN fallback, hash check, chunk bases', () async {
      handler = (r) async {
        if (r.uri.path.endsWith('/manifest')) {
          final body = jsonDecode(await utf8.decodeStream(r));
          expect(body, {
            'item_id': 'asset',
            'namespace': fabNs,
            'platform': 'Mac',
          });
          return json(r, downloadInfo());
        }
        switch (r.uri.pathSegments.first) {
          case 'down':
            r.response.statusCode = 503;
          case 'corrupt':
            r.response.add(Uint8List.fromList(manifestBytes)..[50] ^= 1);
          default:
            r.response.add(manifestBytes);
        }
      };
      final fab = client();
      final info = await fab.requestManifest(
        id,
        assetNamespace: fabNs,
        assetId: 'asset',
        artifactId: 'Art',
        platform: 'Mac',
      );
      expect(info.artifactId, 'Art');
      expect(info.manifestUrls, hasLength(3), reason: 'expired one dropped');
      final fetched = await fab.fetchManifest(info);
      expect(fetched.bytes, manifestBytes);
      expect(fetched.manifest.files, hasLength(145));
      expect(fetched.chunkBases.map((u) => '${u.path}?${u.query}'), [
        '/good/CloudDir?t=3',
        '/down/CloudDir?t=1',
        '/corrupt/CloudDir?t=2',
        '/unsigned/CloudDir?',
      ]);
      final cdn = seen.where((r) => !r.uri.path.startsWith('/e/'));
      expect(cdn.map((r) => r.uri.pathSegments.first), [
        'down',
        'corrupt',
        'good',
      ]);
      expect(
        cdn.every((r) => r.headers.value('authorization') == null),
        isTrue,
      );
      expect(seen.first.headers.value('authorization'), 'bearer tok');
    });

    test('no CDN serves a valid manifest', () async {
      handler = (r) async {
        if (r.uri.path.endsWith('/manifest')) return json(r, downloadInfo());
        r.response.statusCode = 404;
      };
      final fab = client();
      final info = await fab.requestManifest(
        id,
        assetNamespace: fabNs,
        assetId: 'asset',
        artifactId: 'Art',
      );
      await expectLater(fab.fetchManifest(info), throwsStateError);
    });

    test('empty downloadInfo', () async {
      handler = (r) async => json(r, {'downloadInfo': []});
      await expectLater(
        client().requestManifest(
          id,
          assetNamespace: fabNs,
          assetId: 'asset',
          artifactId: 'Art',
        ),
        throwsStateError,
      );
    });
  });
}
