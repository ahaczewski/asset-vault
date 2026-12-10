import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asset_vault/app/app_state.dart';
import 'package:asset_vault/app/organization.dart';
import 'package:asset_vault/app/thumbs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'fake.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('assetvault_app'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('Organization', () {
    String path() => p.join(tmp.path, 'organization.json');

    test('missing file means no notes; edits persist and reload', () async {
      final org = Organization(path(), debounce: Duration.zero);
      await org.load();
      expect(org['x'], isNull);
      org.update(['x', 'y'], (n) {
        n.favorite = true;
        n.tags.addAll([' b ', 'a', 'b', '']);
      });
      org.update(['x'], (n) => n.note = 'hi');
      await org.flush();
      final again = Organization(path());
      await again.load();
      expect(again['x']!.tags, ['a', 'b']);
      expect(again['x']!.note, 'hi');
      expect(again['y']!.favorite, isTrue);
      expect(again.tagCounts(), {'a': 2, 'b': 2});
    });

    test('clearing everything drops the entry', () async {
      final org = Organization(path(), debounce: Duration.zero);
      await org.load();
      org.update(['x'], (n) => n.hidden = true);
      org.update(['x'], (n) => n.hidden = false);
      await org.flush();
      final j = jsonDecode(File(path()).readAsStringSync());
      expect(j, {'assets': {}});
      expect(org.tagCounts(), isEmpty);
    });

    test('debounces writes', () async {
      final org = Organization(
        path(),
        debounce: const Duration(milliseconds: 50),
      );
      await org.load();
      org.update(['x'], (n) => n.favorite = true);
      expect(File(path()).existsSync(), isFalse);
      // Polled: a loaded CI runner takes far longer than the debounce.
      for (var i = 0; i < 100 && !File(path()).existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await org.flush();
      expect(File(path()).existsSync(), isTrue);
    });

    test('nothing is written before load or without changes', () async {
      File(path()).writeAsStringSync('{"assets":{"k":{"favorite":true}}}');
      final org = Organization(path(), debounce: Duration.zero);
      org.update(['x'], (n) => n.favorite = true);
      await org.flush();
      expect(File(path()).readAsStringSync(), contains('"k"'));
      final loaded = Organization(path(), debounce: Duration.zero);
      await loaded.load();
      await loaded.flush();
      expect(File(path()).readAsStringSync(), contains('"k"'));
    });

    test('a corrupt file is kept as .bad and reported', () async {
      File(path()).writeAsStringSync('{not json');
      final org = Organization(path(), debounce: Duration.zero);
      await org.load();
      expect(org.loadError, isNotNull);
      expect(File('${path()}.bad').readAsStringSync(), '{not json');
      org.update(['x'], (n) => n.favorite = true);
      await org.flush();
      expect(File(path()).readAsStringSync(), contains('"x"'));
    });
  });

  group('Library', () {
    test('zero accounts', () async {
      final s = fakeAppState(tmp.path);
      await s.start(sync: false);
      expect(s.library.loaded, isTrue);
      expect(s.library.accounts, isEmpty);
      expect(s.browse.results, isEmpty);
    });

    test('shows caches at start, unified across accounts', () async {
      writeAccount(tmp.path, accountA, 'Alice');
      writeAccount(tmp.path, accountB, 'Bob');
      writeCache(tmp.path, accountA, [rawItem('1'), rawItem('2')]);
      writeCache(tmp.path, accountB, [rawItem('2'), rawItem('3')]);
      final s = fakeAppState(tmp.path);
      await s.start(sync: false);
      expect(s.library.assets, hasLength(3));
      expect(s.library.accounts.map((a) => (a.name, a.count)), [
        ('Alice', 2),
        ('Bob', 2),
      ]);
      expect(s.browse.results, hasLength(3));
    });

    test(
      'sync replaces the cache; failure keeps it and records error',
      () async {
        writeAccount(tmp.path, accountA, 'Alice');
        writeCache(tmp.path, accountA, [rawItem('1')]);
        var fail = false;
        final s = fakeAppState(
          tmp.path,
          handler: (req) async {
            if (fail) return http.Response('{"errorCode":"boom"}', 400);
            expect(req.headers['Authorization'], 'bearer fake');
            return http.Response(
              jsonEncode({
                'results': [rawItem('1'), rawItem('9')],
                'cursors': {'next': null},
              }),
              200,
            );
          },
        );
        await s.start(sync: false);
        await s.library.sync(accountA);
        expect(s.library.assets.map((a) => a.item.assetId), ['1', '9']);
        expect(s.library.accounts.single.error, isNull);
        expect(s.library.accounts.single.syncedAt, isNotNull);

        fail = true;
        await s.library.sync(accountA);
        expect(s.library.assets, hasLength(2));
        expect(s.library.accounts.single.error, contains('400'));
        expect(s.library.accounts.single.syncing, isFalse);
      },
    );

    group('legacy Marketplace', () {
      Map<String, Object?> launcherAsset(String catalogItemId, String app) => {
        'appName': app,
        'catalogItemId': catalogItemId,
        'namespace': 'ue',
        'buildVersion': '4.27.0-1+++depot+UE4-UserContent-Windows',
      };

      http.Response respond(http.Request req, {bool legacyFails = false}) {
        final path = req.url.path;
        if (path.startsWith('/e/accounts/')) {
          return http.Response(
            jsonEncode({
              'results': [rawItem('1'), rawItem('2', artifact: 'Plug_5.3')],
            }),
            200,
          );
        }
        if (legacyFails) return http.Response('{"errorCode":"down"}', 400);
        if (path.startsWith('/launcher/')) {
          return http.Response(
            jsonEncode([
              launcherAsset('old', 'OldPack'),
              launcherAsset('plug', 'Plug_5.32'),
              launcherAsset('plug', 'Plug_5.1'),
            ]),
            200,
          );
        }
        expect(req.body, 'id=old&id=plug');
        return http.Response(
          jsonEncode({
            'old': {
              'id': 'old',
              'title': 'Old pack',
              'categories': [
                {'path': 'assets'},
              ],
              'releaseInfo': [
                {
                  'appId': 'OldPack',
                  'compatibleApps': ['UE_4.27'],
                  'platform': ['Windows'],
                },
              ],
            },
            'plug': {'id': 'plug', 'title': 'Plugin'},
          }),
          200,
        );
      }

      test(
        'sync adds legacy-only assets and attaches missing versions',
        () async {
          writeAccount(tmp.path, accountA, 'Alice');
          final s = fakeAppState(tmp.path, handler: (r) async => respond(r));
          await s.start(sync: false);
          await s.library.sync(accountA);
          expect(s.library.accounts.single.error, isNull);
          expect(
            File(
              p.join(tmp.path, 'library', '$accountA.legacy.json'),
            ).existsSync(),
            isTrue,
          );
          final keys = s.library.assets.map((a) => a.key).toList();
          expect(keys, ['$ns/1', '$ns/2', 'ue/old']);
          final plugin = s.library.assets[1];
          expect(plugin.item.projectVersions.map((v) => v.artifactId), [
            'Plug_5.32',
            'Plug_5.1',
          ]);
          expect(s.browse.facets.sources, {false: 2, true: 1});
          s.browse.update((q) => q.legacy = true);
          expect(s.browse.results.map((a) => a.title), ['Old pack']);
          s.browse.update((q) => q.legacy = false);
          expect(s.browse.results, hasLength(2));

          // Instant startup from both caches, without network.
          final again = fakeAppState(tmp.path);
          await again.start(sync: false);
          expect(again.library.assets.map((a) => a.key), keys);

          await again.library.removeAccount(accountA);
          expect(Directory(p.join(tmp.path, 'library')).listSync(), isEmpty);
        },
      );

      test('legacy-only in B, Fab in A: one asset, B\'s entry carries the '
          'legacy versions', () async {
        writeAccount(tmp.path, accountA, 'Alice');
        writeAccount(tmp.path, accountB, 'Bob');
        writeCache(tmp.path, accountA, [rawItem('1', artifact: 'P_5.3')]);
        writeCache(tmp.path, accountB, []);
        File(
          p.join(tmp.path, 'library', '$accountB.legacy.json'),
        ).writeAsStringSync(
          jsonEncode({
            'assets': [
              launcherAsset('c1', 'P_5.31'),
              launcherAsset('c1', 'P_5.2'),
            ],
            'catalog': {},
          }),
        );
        final s = fakeAppState(tmp.path);
        await s.start(sync: false);
        final a = s.library.assets.single;
        expect(a.key, '$ns/1');
        expect(a.owners, [accountA, accountB]);
        expect(
          a.byAccount[accountB]!.projectVersions.map(
            (v) => '${v.artifactId} ${v.isLegacy}',
          ),
          ['P_5.31 true', 'P_5.2 true'],
        );
        expect(
          a.byAccount[accountA]!.projectVersions.map((v) => v.artifactId),
          ['P_5.31'],
        );
        expect(s.library.accounts.map((x) => x.count), [1, 1]);
      });

      test('a legacy failure keeps the new Fab library', () async {
        writeAccount(tmp.path, accountA, 'Alice');
        final s = fakeAppState(
          tmp.path,
          handler: (r) async => respond(r, legacyFails: true),
        );
        await s.start(sync: false);
        await s.library.sync(accountA);
        expect(s.library.assets, hasLength(2));
        expect(s.library.accounts.single.error, startsWith('Legacy'));
        expect(s.browse.facets.sources, {false: 2});
      });

      test('an unreadable legacy cache still shows the Fab library', () async {
        writeAccount(tmp.path, accountA, 'Alice');
        writeCache(tmp.path, accountA, [rawItem('1')]);
        File(
          p.join(tmp.path, 'library', '$accountA.legacy.json'),
        ).writeAsStringSync('[1]');
        final s = fakeAppState(tmp.path);
        await s.start(sync: false);
        expect(s.library.assets, hasLength(1));
        expect(s.library.accounts.single.error, contains('Legacy'));
      });
    });

    test(
      'an unreadable accounts folder is an error, not an endless load',
      () async {
        final accounts = Directory(p.join(tmp.path, 'accounts'))..createSync();
        Process.runSync('chmod', ['000', accounts.path]);
        addTearDown(() => Process.runSync('chmod', ['755', accounts.path]));
        final s = fakeAppState(tmp.path);
        await s.start(sync: false);
        expect(s.library.loaded, isTrue);
        expect(s.library.error, contains('accounts'));
        expect(s.library.accounts, isEmpty);
      },
      skip: Platform.isWindows ? 'POSIX permissions' : null,
    );

    test('unreadable cache is reported per account', () async {
      writeAccount(tmp.path, accountA, 'Alice');
      Directory(p.join(tmp.path, 'library')).createSync();
      File(
        p.join(tmp.path, 'library', '$accountA.json'),
      ).writeAsStringSync('x');
      final s = fakeAppState(tmp.path);
      await s.start(sync: false);
      expect(s.library.assets, isEmpty);
      expect(s.library.accounts.single.error, contains('unreadable'));
    });

    test('removeAccount deletes token and cache, keeps the other', () async {
      writeAccount(tmp.path, accountA, 'Alice');
      writeAccount(tmp.path, accountB, 'Bob');
      writeCache(tmp.path, accountA, [rawItem('1')]);
      writeCache(tmp.path, accountB, [rawItem('2')]);
      final s = fakeAppState(tmp.path);
      await s.start(sync: false);
      await s.library.removeAccount(accountA);
      expect(
        File(p.join(tmp.path, 'accounts', '$accountA.json')).existsSync(),
        isFalse,
      );
      expect(
        File(p.join(tmp.path, 'library', '$accountA.json')).existsSync(),
        isFalse,
      );
      expect(
        File(p.join(tmp.path, 'accounts', '$accountB.json')).existsSync(),
        isTrue,
      );
      expect(s.library.accounts.map((a) => a.name), ['Bob']);
      expect(s.library.assets.map((a) => a.item.assetId), ['2']);
    });

    test('an expired login asks to log in again; Epic asking for action on '
        'the web keeps its link', () async {
      writeAccount(tmp.path, accountA, 'Alice');
      var answer = http.Response(
        jsonEncode({
          'errorCode':
              'errors.com.epicgames.account.auth_token.'
              'invalid_refresh_token',
        }),
        400,
      );
      final s = fakeAppState(tmp.path, handler: (_) async => answer);
      await s.start(sync: false);
      await s.library.sync(accountA);
      final a = s.library.accounts.single;
      expect(a.error, contains('log in again'));
      expect(a.needsLogin, isTrue);
      expect(a.continuationUrl, isNull);

      answer = http.Response(
        jsonEncode({
          'errorCode': 'errors.com.epicgames.common.corrective_action_required',
          'errorMessage': 'Accept the new EULA',
          'continuationUrl': 'https://www.epicgames.com/id/eula',
        }),
        409,
      );
      await s.library.sync(accountA);
      expect(a.needsLogin, isFalse);
      expect(a.continuationUrl, 'https://www.epicgames.com/id/eula');
      expect(a.error, contains('Epic needs you to act on the web'));
    });

    test('removing an account mid-sync waits and leaves no files', () async {
      writeAccount(tmp.path, accountA, 'Alice');
      final release = Completer<void>();
      final s = fakeAppState(
        tmp.path,
        handler: (_) async {
          await release.future;
          return http.Response(
            jsonEncode({
              'results': [rawItem('1')],
            }),
            200,
          );
        },
      );
      await s.start(sync: false);
      final syncing = s.library.sync(accountA);
      final removing = s.library.removeAccount(accountA);
      expect(s.library.accounts, isEmpty);
      release.complete();
      await Future.wait([syncing, removing]);
      expect(Directory(p.join(tmp.path, 'accounts')).listSync(), isEmpty);
      expect(
        File(p.join(tmp.path, 'library', '$accountA.json')).existsSync(),
        isFalse,
      );
      expect(s.library.assets, isEmpty);
    });

    test('addAccount rejects a bad code without network', () async {
      var calls = 0;
      final s = fakeAppState(
        tmp.path,
        handler: (_) async {
          calls++;
          return http.Response('', 500);
        },
      );
      await s.start(sync: false);
      await expectLater(s.library.addAccount('nope'), throwsFormatException);
      expect(calls, 0);
    });
  });

  group('Browse', () {
    Future<AppState> state(int n) async {
      writeAccount(tmp.path, accountA, 'Alice');
      writeCache(tmp.path, accountA, [
        for (var i = 0; i < n; i++)
          rawItem('$i', title: 'T${'$i'.padLeft(3, '0')}'),
      ]);
      final s = fakeAppState(tmp.path);
      await s.start(sync: false);
      return s;
    }

    test('click, toggle, range, move', () async {
      final s = await state(10);
      final b = s.browse;
      b.select(2);
      expect(b.focused!.item.assetId, '2');
      b.select(5, range: true);
      expect(b.selected, hasLength(4));
      expect(b.focused, isNull);
      b.select(7, toggle: true);
      expect(b.selected, hasLength(5));
      b.select(7, toggle: true);
      expect(b.selected, hasLength(4));
      b.select(0);
      expect(b.move(-1), 0);
      expect(b.move(3), 3);
      expect(b.move(100), 9);
      expect(b.focused!.item.assetId, '9');
      b.clearSelection();
      expect(b.selected, isEmpty);
    });

    test('move on empty results does nothing', () async {
      final s = await state(0);
      expect(s.browse.move(1), isNull);
    });

    test(
      'filtering drops selection outside results; typing is debounced',
      () async {
        final s = await state(20);
        final b = s.browse;
        b.select(3);
        b.setText('T019');
        expect(b.results, hasLength(20), reason: 'not yet applied');
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(b.results.map((a) => a.item.assetId), ['19']);
        expect(b.selected, isEmpty);
      },
    );

    test('hiding an asset removes it from results', () async {
      final s = await state(3);
      s.organization.update([
        s.browse.results.first.key,
      ], (n) => n.hidden = true);
      expect(s.browse.results, hasLength(2));
      s.browse.update((q) => q.showHidden = true);
      expect(s.browse.results, hasLength(3));
    });
  });

  group('ThumbCache', () {
    test(
      'bounded concurrency, newest first, cancelled never fetched',
      () async {
        final started = <String>[];
        final gates = <String, Completer<void>>{};
        final cache = ThumbCache(
          p.join(tmp.path, 'thumbs'),
          maxConcurrent: 2,
          client: MockClient((req) async {
            started.add(req.url.path);
            await (gates[req.url.path] = Completer()).future;
            return http.Response.bytes([1, 2, 3], 200);
          }),
        );
        await cache.init();
        final got = <String, File?>{};
        // Polled: a loaded CI runner takes far longer than a fixed delay.
        Future<void> until(bool Function() done) async {
          for (var i = 0; i < 100 && !done(); i++) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        }

        final reqs = [
          for (var i = 0; i < 100; i++)
            cache.request('https://h/$i', (f) => got['$i'] = f),
        ];
        await Future<void>.delayed(Duration.zero);
        expect(started, ['/0', '/1']);
        for (var i = 2; i < 98; i++) {
          reqs[i].cancel();
        }
        gates['/0']!.complete();
        gates['/1']!.complete();
        await until(() => started.length == 4);
        expect(started, ['/0', '/1', '/99', '/98']);
        gates['/99']!.complete();
        gates['/98']!.complete();
        await until(() => got.length == 4);
        expect(got.keys.toSet(), {'0', '1', '98', '99'});
        expect(got['0']!.readAsBytesSync(), [1, 2, 3]);
        expect(cache.downloads, 4);

        // Cached now, also for a new cache on the same dir.
        final again = ThumbCache(
          p.join(tmp.path, 'thumbs'),
          client: MockClient((_) async => fail('no network')),
        );
        await again.init();
        expect(again.cached('https://h/0'), isNotNull);
        expect(again.cached('https://h/5'), isNull);
      },
    );

    test('failures are retried only after a cool-down', () async {
      var calls = 0;
      final cache = ThumbCache(
        p.join(tmp.path, 'thumbs'),
        retryAfter: const Duration(milliseconds: 200),
        client: MockClient((_) async {
          calls++;
          return http.Response('', 404);
        }),
      );
      final results = <File?>[];
      cache.request('https://h/x', results.add);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      cache.request('https://h/x', results.add);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(results, [null, null]);
      expect(calls, 1);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      cache.request('https://h/x', results.add);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(results, [null, null, null]);
      expect(calls, 2);
    });
  });
}
