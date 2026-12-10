import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asset_vault/app/app_state.dart';
import 'package:asset_vault/app/asset.dart';
import 'package:asset_vault/app/downloads.dart';
import 'package:asset_vault/app/query.dart';
import 'package:asset_vault/epic/epic.dart';
import 'package:asset_vault/vault/vault.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../epic/helpers.dart';
import '../vault/vault_helpers.dart' show makeEntry, tree;
import 'fake.dart';
import 'fake_fab.dart';

void main() {
  late Directory tmp;
  late FakeFab fab;
  late AppState state;
  late Downloads downloads;

  Future<void> boot({
    Map<String, List<Map<String, dynamic>>> caches = const {},
    int parallel = 2,
    MockHandler? tokens,
  }) async {
    writeAccount(tmp.path, accountA, 'Alice');
    writeAccount(tmp.path, accountB, 'Bob');
    for (final e in caches.entries) {
      writeCache(tmp.path, e.key, e.value);
    }
    state = fakeAppState(
      tmp.path,
      fabBase: fab.base,
      parallel: parallel,
      handler: tokens,
    );
    downloads = state.downloads;
    await state.start(sync: false);
  }

  Asset asset(String id) =>
      state.library.assets.firstWhere((a) => a.item.assetId == id);

  DownloadJob start(String id, {String account = ''}) {
    final a = asset(id);
    return downloads.download(
      a,
      account.isEmpty ? a.owners.first : account,
      a.item.projectVersions.single,
      'Windows',
    );
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('assetvault_dl');
    fab = await FakeFab.start();
    fab.builds['Art1'] = (pack, '1.0');
    fab.builds['Art2'] = (plugin, '1.0');
    fab.builds['Art3'] = (pack, '1.0');
  });
  tearDown(() async {
    await fab.close();
    tmp.deleteSync(recursive: true);
  });

  test('zero: empty vault, no jobs, no flags', () async {
    await boot();
    expect(downloads.loaded, isTrue);
    expect(downloads.root, p.join(tmp.path, 'vault'));
    expect(downloads.entries, isEmpty);
    expect(downloads.orphans, isEmpty);
    expect(downloads.jobs, isEmpty);
    expect(downloads.flagsOf('x/y'), 0);
    state.browse.update((q) => q.text = 'x');
    state.density.value = state.density.value;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      File(p.join(tmp.path, 'settings.json')).existsSync(),
      isFalse,
      reason: 'a plain start writes no settings',
    );
  });

  test('one download runs in an isolate with the main isolate token, '
      'reports progress and marks the asset in vault', () async {
    await boot(
      caches: {
        accountA: [item('1')],
      },
    );
    final job = start('1');
    expect(downloads.flagsOf(asset('1').key), AssetFlag.downloading);
    var notes = 0;
    job.addListener(() => notes++);
    final e = await job.result;
    expect(job.state, JobState.done);
    expect(notes, greaterThan(0));
    expect(e.complete, isTrue);
    expect(e.accountId, accountA);
    expect(e.kind, ContentKind.assetPack);
    expect(e.buildVersion, '1.0');
    expect(fab.auth, ['bearer fake']);
    expect(
      File(p.join(e.dataDir, 'Content', 'Pack', 'F9.uasset')).lengthSync(),
      500,
    );
    expect(downloads.entries.keys, ['Art1']);
    expect(downloads.flagsOf(asset('1').key), AssetFlag.inVault);
  });

  test('many: queue runs at most `parallel` at once; the same artifact '
      'twice is one job', () async {
    await boot(
      caches: {
        accountA: [item('1'), item('2', method: 'CODE_PLUGIN'), item('3')],
      },
    );
    fab.chunkDelay = const Duration(milliseconds: 20);
    var maxRunning = 0;
    downloads.addListener(() {
      final n = downloads.jobs.where((j) => j.state == JobState.running);
      if (n.length > maxRunning) maxRunning = n.length;
    });
    final jobs = [start('1'), start('2'), start('3')];
    expect(start('1'), same(jobs[0]));
    expect(jobs.map((j) => j.state), [
      JobState.running,
      JobState.running,
      JobState.queued,
    ]);
    await Future.wait(jobs.map((j) => j.result));
    expect(maxRunning, 2);
    expect(downloads.entries.keys, ['Art1', 'Art2', 'Art3']);
    expect(downloads.entries['Art2']!.kind, ContentKind.plugin);
  });

  test('an asset owned by two accounts downloads with the chosen one; '
      'a non-owner is refused', () async {
    await boot(
      caches: {
        accountA: [item('1')],
        accountB: [item('1')],
      },
    );
    expect(asset('1').owners, [accountA, accountB]);
    final e = await start('1', account: accountB).result;
    expect(e.accountId, accountB);
    expect(() => start('1', account: 'c' * 32), throwsA(isA<ArgumentError>()));
  });

  test('legacy builds download through the launcher, also when attached '
      'to a Fab asset; refused ones fail clearly at once', () async {
    writeAccount(tmp.path, accountA, 'Alice');
    Map<String, Object?> launcher(String c, String app) => {
      'appName': app,
      'catalogItemId': c,
      'namespace': 'ue',
      'buildVersion': '4.27-old',
    };
    File(p.join(tmp.path, 'library', '$accountA.legacy.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'assets': [
            launcher('old', 'OldPack'),
            launcher('gone', 'Gone'),
            launcher('p', 'Art2'),
            launcher('p', 'Plug_4.27'),
          ],
          'catalog': {},
        }),
      );
    fab.builds['OldPack'] = (pack, '4.27-old');
    fab.builds['Plug_4.27'] = (plugin, '4.27-old');
    fab.forbidden.add('Gone');
    await boot(
      caches: {
        accountA: [item('2', method: 'CODE_PLUGIN')],
      },
    );
    final old = asset('old');
    expect(old.item.isLegacy, isTrue);
    final e = await downloads
        .download(old, accountA, old.item.projectVersions.single, 'Windows')
        .result;
    expect(e.kind, ContentKind.assetPack);
    expect(e.assetNamespace, 'ue');
    expect(e.assetId, 'old');
    expect(e.buildVersion, '4.27-old');
    expect(downloads.flagsOf(old.key), AssetFlag.inVault);

    final plug = asset('2');
    final legacyVersion = plug.item.projectVersions.last;
    expect(legacyVersion.artifactId, 'Plug_4.27');
    final pe = await downloads
        .download(plug, accountA, legacyVersion, 'Windows')
        .result;
    expect(pe.kind, ContentKind.plugin);
    expect(pe.assetId, '2');

    final gone = asset('gone');
    final job = downloads.download(
      gone,
      accountA,
      gone.item.projectVersions.single,
      'Windows',
    );
    await expectLater(job.result, throwsA(isA<DownloadFailed>()));
    expect(job.error, 'Epic no longer offers this download.');
    expect(fab.manifestRequests, hasLength(3));
    expect(fab.manifestRequests, everyElement(startsWith('/launcher/')));
  });

  test('a throttled manifest request fails in plain language; retry '
      'succeeds', () async {
    await boot(
      caches: {
        accountA: [item('1')],
      },
    );
    fab.throttle = 1;
    final job = start('1');
    await expectLater(job.result, throwsA(isA<DownloadFailed>()));
    expect(job.state, JobState.failed);
    expect(job.error, 'Fab is rate limiting, try again in a minute.');
    final again = downloads.retry(job);
    expect((await again.result).complete, isTrue);
    expect(downloads.jobs, [job, again]);
    downloads.clearFinished();
    expect(downloads.jobs, isEmpty);
  });

  test('cancel a queued job at once and a running one midway; downloading '
      'again resumes with the verified files', () async {
    await boot(
      caches: {
        accountA: [item('1'), item('3')],
      },
      parallel: 1,
    );
    fab.chunkDelay = const Duration(milliseconds: 60);
    final running = start('1');
    final queued = start('3');
    downloads.cancel(queued);
    expect(queued.state, JobState.cancelled);
    await expectLater(queued.result, throwsA(isA<DownloadCancelled>()));

    final halfway = Completer<void>();
    running.addListener(() {
      if (running.bytesDone >= 1500 && !halfway.isCompleted) {
        halfway.complete();
      }
    });
    await halfway.future;
    downloads.cancel(running);
    expect(running.cancelRequested, isTrue);
    await expectLater(running.result, throwsA(isA<DownloadCancelled>()));
    expect(running.state, JobState.cancelled);
    final partial = downloads.entries['Art1']!;
    expect(partial.complete, isFalse);
    expect(downloads.flagsOf(asset('1').key), 0);
    final kept = Directory(partial.dataDir)
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.uasset'))
        .length;
    expect(kept, greaterThan(0));

    fab
      ..chunkDelay = Duration.zero
      ..chunkRequests = 0;
    final resumed = downloads.retry(running);
    expect((await resumed.result).complete, isTrue);
    expect(fab.chunkRequests, lessThan(pack.chunkFiles().length));
  });

  test('update: a different library build flags the asset; ensure() uses '
      'the complete entry as it is, never replacing it silently', () async {
    await boot(
      caches: {
        accountA: [item('1', build: '2.0')],
      },
    );
    final a = asset('1');
    final v = a.item.projectVersions.single;
    fab.builds['Art1'] = (pack, '1.0');
    await start('1').result;
    expect(downloads.flagsOf(a.key), AssetFlag.inVault | AssetFlag.update);
    expect(
      Downloads.isCurrent(downloads.entries['Art1']!, a.item, 'Windows'),
      isFalse,
    );
    fab.builds['Art1'] = (pack, '2.0');
    fab.auth.clear();
    expect(
      (await downloads.ensure(a, accountA, v, 'Windows')).buildVersion,
      '1.0',
    );
    expect(
      (await downloads.ensure(a, accountA, v, 'Mac')).platform,
      'Windows',
      reason: 'another platform is not swapped in either',
    );
    expect(fab.auth, isEmpty, reason: 'no request for a complete entry');
    final updated = await downloads.download(a, accountA, v, 'Windows').result;
    expect(updated.buildVersion, '2.0');
    expect(downloads.flagsOf(a.key), AssetFlag.inVault);
  });

  test(
    'ensure() downloads a missing entry and waits for a running job',
    () async {
      await boot(
        caches: {
          accountA: [item('1')],
        },
      );
      final a = asset('1');
      final v = a.item.projectVersions.single;
      final job = start('1');
      final e = await downloads.ensure(a, accountA, v, 'Windows');
      expect(job.state, JobState.done);
      expect(e.complete, isTrue);
    },
  );

  test('entries no library asset lists are orphans; delete removes entries '
      'but refuses folders that are not vault entries', () async {
    final vault = p.join(tmp.path, 'vault');
    Directory(p.join(vault, 'EglThing', 'data')).createSync(recursive: true);
    File(
      p.join(vault, 'EglThing', 'vault.json'),
    ).writeAsStringSync(jsonEncode({'title': 'From EGL', 'size': 7}));
    Directory(p.join(vault, 'MyStuff', 'Data')).createSync(recursive: true);
    await boot(
      caches: {
        accountA: [item('1')],
      },
    );
    expect(downloads.orphans.map((e) => e.artifactId), ['EglThing', 'MyStuff']);
    expect(downloads.orphans.first.title, 'From EGL');
    await downloads.delete('EglThing');
    expect(Directory(p.join(vault, 'EglThing')).existsSync(), isFalse);

    await expectLater(downloads.delete('MyStuff'), throwsA(isA<Error>()));
    expect(Directory(p.join(vault, 'MyStuff', 'Data')).existsSync(), isTrue);
    expect(downloads.entries.keys, ['MyStuff']);
  });

  test('while an entry is being deleted, downloads, installs, discards '
      'and a second delete of it are refused', () async {
    await boot(
      caches: {
        accountA: [item('1')],
      },
    );
    await start('1').result;
    final deleting = downloads.delete('Art1');
    expect(downloads.isBusy('Art1'), isTrue);
    expect(() => start('1'), throwsStateError);
    await expectLater(
      downloads.withEntry('Art1', (e) async => e),
      throwsStateError,
    );
    await expectLater(downloads.discardUpdate('Art1'), throwsStateError);
    await expectLater(downloads.delete('Art1'), throwsStateError);
    await deleting;
    expect(downloads.isBusy('Art1'), isFalse);
    expect(Directory(p.join(tmp.path, 'vault', 'Art1')).existsSync(), isFalse);
    expect((await start('1').result).complete, isTrue);
  });

  test('delete and vault moves are refused while busy; moving the vault '
      'saves the setting and lists the new folder', () async {
    await boot(
      caches: {
        accountA: [item('1')],
      },
    );
    fab.chunkDelay = const Duration(milliseconds: 50);
    final job = start('1');
    await expectLater(downloads.delete('Art1'), throwsA(isA<StateError>()));
    final other = p.join(tmp.path, 'other');
    await expectLater(downloads.setRoot(other), throwsA(isA<StateError>()));
    await job.result;
    await downloads.setRoot(other);
    expect(downloads.entries, isEmpty);
    expect(downloads.flagsOf(asset('1').key), 0);
    final saved = jsonDecode(
      File(p.join(tmp.path, 'settings.json')).readAsStringSync(),
    );
    expect(saved['vaultPath'], other);
    expect(
      Directory(p.join(tmp.path, 'vault', 'Art1')).existsSync(),
      isTrue,
      reason: 'files are not moved',
    );
  });

  test('two parallel jobs on an expiring token cause one refresh, done on '
      'the main isolate', () async {
    var refreshes = 0;
    await boot(
      caches: {
        accountA: [item('1'), item('3')],
      },
      tokens: (r) async {
        if (r.url.path.endsWith('/oauth/token')) {
          refreshes++;
          await Future<void>.delayed(const Duration(milliseconds: 50));
          return http.Response(
            jsonEncode({
              'access_token': 'fresh',
              'refresh_token': 'r2',
              'expires_at': '2099-01-01T00:00:00Z',
              'account_id': accountA,
            }),
            200,
          );
        }
        return http.Response('no', 404);
      },
    );
    File(p.join(tmp.path, 'accounts', '$accountA.json')).writeAsStringSync(
      jsonEncode({
        'access_token': 'old',
        'refresh_token': 'r1',
        'expires_at': '2000-01-01T00:00:00Z',
      }),
    );
    await Future.wait([start('1').result, start('3').result]);
    expect(refreshes, 1);
    expect(fab.auth, ['bearer fresh', 'bearer fresh']);
    final stored = jsonDecode(
      File(p.join(tmp.path, 'accounts', '$accountA.json')).readAsStringSync(),
    );
    expect(stored['refresh_token'], 'r2');
  });

  test('an unreadable vault folder is reported; jobs still finish and the '
      'queue goes on', () async {
    await boot(
      caches: {
        accountA: [item('1'), item('3')],
      },
      parallel: 1,
    );
    final root = Directory(downloads.root)..createSync(recursive: true);
    // Writable but not listable.
    Process.runSync('chmod', ['300', root.path]);
    addTearDown(() => Process.runSync('chmod', ['755', root.path]));
    final jobs = [start('1'), start('3')];
    final done = await Future.wait(jobs.map((j) => j.result));
    expect(done.map((e) => e.artifactId), ['Art1', 'Art3']);
    expect(downloads.error, contains('Cannot read the vault folder'));
    expect(downloads.loaded, isTrue);
    expect(downloads.busy, isFalse);
  }, skip: Platform.isWindows ? 'needs POSIX permissions' : null);

  test('a missing chosen vault folder (unplugged drive) is an error, never '
      're-created; the default one is created by the first download', () async {
    final gone = p.join(tmp.path, 'Drive', 'AssetVault');
    File(
      p.join(tmp.path, 'settings.json'),
    ).writeAsStringSync(jsonEncode({'vaultPath': gone}));
    await boot(
      caches: {
        accountA: [item('1')],
      },
    );
    expect(downloads.root, gone);
    expect(downloads.error, contains('missing'));
    final job = start('1');
    await expectLater(job.result, throwsA(isA<DownloadFailed>()));
    expect(job.error, contains('missing'));
    expect(Directory(p.join(tmp.path, 'Drive')).existsSync(), isFalse);

    Directory(gone).createSync(recursive: true);
    await downloads.refresh();
    expect(downloads.error, isNull);
    await downloads.retry(job).result;

    final fresh = p.join(tmp.path, 'Fresh');
    await downloads.setRoot(fresh);
    expect(downloads.error, contains('missing'), reason: 'chosen, not default');
  });

  test('removing an account refuses new downloads of it at once and deletes '
      'its tokens after its jobs stopped', () async {
    await boot(
      caches: {
        accountA: [item('1'), item('3')],
      },
    );
    fab.chunkDelay = const Duration(milliseconds: 100);
    final running = start('1');
    final removing = state.removeAccount(accountA);
    expect(() => start('3', account: accountA), throwsStateError);
    await removing;
    expect(running.state, JobState.cancelled);
    expect(
      File(p.join(tmp.path, 'accounts', '$accountA.json')).existsSync(),
      isFalse,
    );
  });

  test('removing an account stops only its downloads; quitting stops all '
      'and waits for installs', () async {
    await boot(
      caches: {
        accountA: [item('1')],
        accountB: [item('3')],
      },
    );
    fab.chunkDelay = const Duration(milliseconds: 100);
    final a = start('1'), b = start('3');
    await downloads.cancelAccount(accountA);
    expect(a.state, JobState.cancelled);
    expect(b.active, isTrue);
    await downloads.shutdown();
    expect(b.state, JobState.cancelled);
    expect(downloads.busy, isFalse);

    fab.chunkDelay = Duration.zero;
    await downloads.retry(a).result;
    final installing = Completer<void>();
    final install = downloads.withEntry('Art1', (_) => installing.future);
    var stopped = false;
    final quit = downloads.shutdown().then((_) => stopped = true);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(stopped, isFalse, reason: 'waits for the install');
    expect(
      (await downloads.ensure(
        asset('1'),
        accountA,
        asset('1').item.projectVersions.single,
        'Windows',
      )).artifactId,
      'Art1',
      reason: 'a second install of a current entry may run alongside',
    );
    await downloads.shutdown(limit: const Duration(milliseconds: 300));
    expect(stopped, isFalse, reason: 'a bounded quit gives up on the install');
    installing.complete();
    await install;
    await quit;
    expect(stopped, isTrue);
  });

  group('download all', () {
    Map<String, dynamic> versions(
      String id,
      List<(String, String, List<String>)> vs,
    ) => item(id)
      ..['projectVersions'] = [
        for (final (artifact, engine, platforms) in vs)
          {
            'artifactId': artifact,
            'engineVersions': [engine],
            'targetPlatforms': platforms,
            'buildVersions': [
              {'platform': 'Windows', 'buildVersion': '1.0'},
            ],
          },
      ];

    Future<void> entry(String artifactId, {bool complete = true}) async {
      final e = await makeEntry(Vault(downloads.root), artifactId, {
        'Content/Old.uasset': randomBytes(10, 1),
      }, platform: 'Windows');
      if (!complete) File(e.manifestPath).deleteSync();
    }

    Future<void> settle(List<DownloadJob> jobs) => Future.wait([
      for (final j in jobs) j.result.then((_) {}, onError: (_) {}),
    ]);

    test('zero shown assets: nothing planned or queued', () async {
      await boot(
        caches: {
          accountA: [item('1')],
        },
      );
      final plan = downloads.plan(const []);
      expect(plan.downloads, isEmpty);
      expect(plan.skipped, 0);
      expect(downloads.downloadAll(plan.downloads), isEmpty);
      expect(downloads.jobs, isEmpty);
    });

    test('one asset not in the vault: its newest engine version with the '
        'first owner, the host platform when listed; then nothing', () async {
      fab.builds['Art7a'] = (pack, '1.0');
      await boot(
        caches: {
          accountA: [
            versions('7', [
              ('Art7a', 'UE_5.2', ['Windows']),
              ('Art7b', 'UE_5.4', ['Windows', 'Mac']),
            ]),
          ],
          accountB: [item('7')],
        },
      );
      final plan = downloads.plan([asset('7')]);
      expect(plan.skipped, 0);
      final d = plan.downloads.single;
      expect(d.kind, PlannedKind.download);
      expect(d.version.artifactId, 'Art7b');
      expect(d.engine, 'UE_5.4');
      expect(d.engines, ['UE_5.2', 'UE_5.4']);
      expect(d.accountId, accountA);
      expect(d.platform, hostPlatform);
      expect(d.forEngine('UE_5.9'), same(d), reason: 'not offered');
      final older = d.forEngine('UE_5.2');
      expect(older.version.artifactId, 'Art7a');
      expect(older.platform, 'Windows', reason: 'the only one listed');
      expect(older.forEngine('UE_5.4').version.artifactId, 'Art7b');
      await settle(downloads.downloadAll([older]));
      expect(downloads.entries.keys, ['Art7a']);
      expect(downloads.entries['Art7a']!.complete, isTrue);
      final again = downloads.plan([asset('7')]);
      expect(again.downloads, isEmpty);
      expect(again.skipped, 1);
    });

    test('many: new, current, outdated, incomplete, nothing to download and '
        'already queued; one queue update; manifests fetched by the jobs '
        'only', () async {
      final nothing = item('5')..['projectVersions'] = [];
      for (final id in ['4', '6', '8a', '8b']) {
        fab.builds['Art$id'] = (pack, '1.0');
      }
      fab.builds['Art3'] = (pack, '2.0');
      await boot(
        caches: {
          accountA: [
            item('1'),
            item('2'),
            item('3', build: '2.0'),
            item('4'),
            nothing,
            item('6'),
            versions('8', [
              ('Art8a', 'UE_5.2', ['Windows']),
              ('Art8b', 'UE_5.4', ['Windows']),
            ]),
          ],
        },
      );
      await entry('Art2');
      await entry('Art3');
      await entry('Art4', complete: false);
      await entry('Art8a');
      await downloads.refresh();
      fab.chunkDelay = const Duration(milliseconds: 50);
      final queued = start('6');
      expect(fab.manifestRequests, isEmpty);

      final shown = state.browse.results;
      expect(shown, hasLength(7));
      final plan = downloads.plan(shown);
      expect(
        {for (final d in plan.downloads) d.version.artifactId: d.kind},
        {
          'Art1': PlannedKind.download,
          'Art3': PlannedKind.update,
          'Art4': PlannedKind.resume,
        },
      );
      expect(plan.downloads[1].engines, isEmpty, reason: 'tied to the vault');
      expect(plan.downloads[1].engine, 'UE_5.3');
      expect(plan.skipped, 4, reason: '2 current, 5 nothing, 6 and 8');

      var notes = 0;
      downloads.addListener(() => notes++);
      final jobs = downloads.downloadAll(plan.downloads);
      expect(notes, lessThan(4), reason: 'not one update per job');
      expect(jobs.map((j) => j.state), [
        JobState.running,
        JobState.queued,
        JobState.queued,
      ], reason: 'one slot was free');
      expect(fab.manifestRequests, isEmpty, reason: 'none at enqueue time');
      fab.chunkDelay = Duration.zero;
      await settle([...jobs, queued]);
      expect(jobs.map((j) => j.state), everyElement(JobState.done));
      expect(fab.manifestRequests, hasLength(4), reason: 'one per job');
      expect(downloads.entries['Art3']!.buildVersion, '2.0');
      expect(downloads.entries['Art4']!.complete, isTrue);
      expect(downloads.entries, isNot(contains('Art8b')));

      final again = downloads.plan(shown);
      expect(again.downloads, isEmpty);
      expect(again.skipped, 7);
    });

    test('a plan gone stale while the user chose queues only what is still '
        'missing', () async {
      await boot(
        caches: {
          accountA: [item('1'), item('3')],
        },
      );
      final plan = downloads.plan(state.browse.results);
      expect(plan.downloads, hasLength(2));
      await start('1').result;
      final jobs = downloads.downloadAll(plan.downloads);
      expect(jobs.map((j) => j.artifactId), ['Art3']);
      await settle(jobs);
    });

    test('a failing job does not stop the rest; running it twice queues '
        'nothing twice and then only what failed', () async {
      fab.builds.remove('Art2');
      await boot(
        caches: {
          accountA: [item('1'), item('2'), item('3')],
        },
        parallel: 1,
      );
      final shown = state.browse.results;
      final jobs = downloads.downloadAll(downloads.plan(shown).downloads);
      expect(jobs, hasLength(3));
      expect(downloads.plan(shown).downloads, isEmpty, reason: 'all queued');
      expect(downloads.downloadAll(downloads.plan(shown).downloads), isEmpty);
      await settle(jobs);
      expect(jobs.map((j) => j.state), [
        JobState.done,
        JobState.failed,
        JobState.done,
      ]);

      fab.builds['Art2'] = (plugin, '1.0');
      final retry = downloads.plan(shown);
      expect(retry.downloads.map((d) => d.version.artifactId), ['Art2']);
      await settle(downloads.downloadAll(retry.downloads));
      expect(downloads.entries.values.where((e) => e.complete), hasLength(3));
      expect(downloads.plan(shown).downloads, isEmpty);
    });

    test('an asset asked for by itself starts before the rest of a bulk '
        'queue, whether new or already queued', () async {
      fab.builds['Art3'] = (pack, '1.0');
      fab.builds['Art4'] = (pack, '1.0');
      await boot(
        caches: {
          accountA: [item('1'), item('2'), item('3')],
          accountB: [item('4')],
        },
        parallel: 1,
      );
      final shown = state.browse.results;
      final planned = downloads.plan(shown).downloads;
      final bulk = downloads.downloadAll(
        planned.where((d) => d.version.artifactId != 'Art4'),
      );
      expect(bulk.map((j) => j.artifactId), ['Art1', 'Art2', 'Art3']);
      DownloadJob single(String artifact) {
        final d = planned.singleWhere((d) => d.version.artifactId == artifact);
        return downloads.download(d.asset, d.accountId, d.version, d.platform);
      }

      expect(single('Art3'), same(bulk[2]), reason: 'already queued');
      final fresh = single('Art4');
      expect(downloads.jobs.map((j) => j.artifactId), [
        'Art1',
        'Art4',
        'Art3',
        'Art2',
      ]);
      await settle([...bulk, fresh]);
      expect(downloads.entries.values.where((e) => e.complete), hasLength(4));
    });

    test('cancel all stops every queued and running job at once; running '
        'again resumes', () async {
      final ids = [for (var i = 10; i < 40; i++) '$i'];
      for (final id in ids) {
        fab.builds['Art$id'] = (pack, '1.0');
      }
      await boot(caches: {accountA: ids.map(item).toList()});
      fab.chunkDelay = const Duration(milliseconds: 50);
      final shown = state.browse.results;
      final jobs = downloads.downloadAll(downloads.plan(shown).downloads);
      expect(jobs, hasLength(30));
      final started = Completer<void>();
      jobs.first.addListener(() {
        if (jobs.first.bytesDone > 0 && !started.isCompleted) {
          started.complete();
        }
      });
      await started.future;
      downloads.cancelAll();
      expect(
        jobs.where((j) => j.state == JobState.queued),
        isEmpty,
        reason: 'queued ones are cancelled without starting',
      );
      await settle(jobs);
      expect(jobs.map((j) => j.state), everyElement(JobState.cancelled));
      expect(downloads.busy, isFalse);

      fab.chunkDelay = Duration.zero;
      final again = downloads.plan(shown);
      expect(again.downloads, hasLength(30));
      expect(
        again.downloads.map((d) => d.kind),
        contains(PlannedKind.resume),
        reason: 'partial ones resume',
      );
      await settle(downloads.downloadAll(again.downloads));
      expect(downloads.entries.values.where((e) => e.complete), hasLength(30));
    });
  });

  group('projects', () {
    late String uproject;

    setUp(() {
      final dir = Directory(p.join(tmp.path, 'Game'))..createSync();
      uproject = p.join(dir.path, 'Game.uproject');
      File(uproject).writeAsStringSync('{"EngineAssociation": "5.3"}');
    });

    test('zero projects; add, select, install a plugin, see it installed '
        'and updatable; a foreign folder needs consent', () async {
      await boot(
        caches: {
          accountA: [item('1'), item('2', method: 'CODE_PLUGIN', build: '2.0')],
        },
      );
      final projects = state.projects;
      expect(projects.known, isEmpty);
      expect(projects.current, isNull);
      await expectLater(
        projects.add(p.join(tmp.path, 'missing.uproject')),
        throwsA(isA<FileSystemException>()),
      );
      await projects.add(uproject);
      await projects.select(uproject);
      expect(projects.current!.engineVersion, 'UE_5.3');

      await start('2').result;
      final foreign = Directory(p.join(tmp.path, 'Game', 'Plugins', 'Plug'))
        ..createSync(recursive: true);
      File(p.join(foreign.path, 'mine.txt')).writeAsStringSync('keep?');
      await expectLater(
        projects.installPlugin('Art2', uproject),
        throwsA(isA<ForeignPluginException>()),
      );
      expect(File(p.join(foreign.path, 'mine.txt')).existsSync(), isTrue);
      final dirs = await projects.installPlugin(
        'Art2',
        uproject,
        replaceForeign: true,
      );
      expect(dirs, [foreign.path]);
      expect(File(p.join(foreign.path, 'Plug.uplugin')).existsSync(), isTrue);
      final key = asset('2').key;
      expect(
        state.flagsOf(key),
        AssetFlag.inVault | AssetFlag.update | AssetFlag.installed,
        reason: 'library build 2.0, installed 1.0',
      );
      expect(projects.installed[key]!.platform, 'Windows');

      state.browse.update((q) => q.flags = AssetFlag.installed);
      expect(state.browse.results.map((a) => a.item.assetId), ['2']);

      final saved = jsonDecode(
        File(p.join(tmp.path, 'settings.json')).readAsStringSync(),
      );
      expect(saved['currentProject'], uproject);
      expect(saved['projects'], [uproject]);
    });

    test('asset pack plan counts new, changed and identical files; '
        'overwrites need consent', () async {
      await boot(
        caches: {
          accountA: [item('1')],
        },
      );
      await start('1').result;
      final content = p.join(tmp.path, 'Game', 'Content', 'Pack');
      Directory(content).createSync(recursive: true);
      File(p.join(content, 'F0.uasset')).writeAsBytesSync(randomBytes(500, 0));
      File(p.join(content, 'F1.uasset')).writeAsStringSync('edited');
      final plan = await state.projects.planPack('Art1', uproject);
      expect(plan.add, hasLength(8));
      expect(plan.overwrite, ['Content/Pack/F1.uasset']);
      expect(plan.unchanged, ['Content/Pack/F0.uasset']);
      await expectLater(
        state.projects.installPack('Art1', uproject),
        throwsA(isA<InstallException>()),
      );
      expect(File(p.join(content, 'F1.uasset')).readAsStringSync(), 'edited');
      await state.projects.installPack('Art1', uproject, overwrite: true);
      expect(File(p.join(content, 'F1.uasset')).lengthSync(), 500);
      expect(File(p.join(content, 'F9.uasset')).lengthSync(), 500);
    });

    test('two installs into one project: the second is refused while the '
        'first runs; other projects are not blocked', () async {
      await boot(
        caches: {
          accountA: [item('1'), item('2', method: 'CODE_PLUGIN')],
        },
      );
      await Future.wait([start('1').result, start('2').result]);
      final other = p.join(tmp.path, 'Other', 'Other.uproject');
      File(other)
        ..createSync(recursive: true)
        ..writeAsStringSync('{}');
      final projects = state.projects;
      var notes = 0;
      projects.addListener(() => notes++);
      final first = projects.installPlugin('Art2', uproject);
      expect(projects.isInstalling(uproject), isTrue);
      expect(
        projects.isInstalling(p.join(tmp.path, 'Game', 'Other.uproject')),
        isTrue,
        reason: 'keyed by project folder',
      );
      expect(projects.isInstalling(other), isFalse);
      await expectLater(
        projects.installPlugin('Art2', uproject),
        throwsStateError,
      );
      await expectLater(
        projects.installPack('Art1', uproject),
        throwsStateError,
      );
      await projects.installPlugin('Art2', other);
      await first;
      expect(projects.isInstalling(uproject), isFalse);
      expect(notes, greaterThan(0));
      expect(
        await projects.exclusive(
          uproject,
          () => projects.installPlugin('Art2', uproject),
        ),
        hasLength(1),
        reason: 'a flow holding the lock installs inside it',
      );
    });

    test('a failed update leaves the old build installable as it was; '
        'discarding it keeps that build; updating again completes', () async {
      await boot(
        caches: {
          accountA: [item('1', build: '2.0')],
        },
      );
      await start('1').result;
      final v1 = pack.files;
      final v2 = {...v1}..remove('Content/Pack/F9.uasset');
      for (final i in [5, 6, 7, 8]) {
        v2['Content/Pack/F$i.uasset'] = randomBytes(500, 100 + i);
      }
      v2['Content/Pack/New.uasset'] = randomBytes(500, 200);
      final build2 = TestBuild(v2, seed: 7);
      fab.builds['Art1'] = (build2, '2.0');
      // Fails inside F7 after its first parts were written.
      final m = build2.manifest;
      final f7 = m.files.firstWhere((f) => f.path.endsWith('F7.uasset'));
      fab.missingChunks.add(
        chunkPath(m.chunks[f7.parts[2].guid]!, m.featureLevel),
      );
      final failed = start('1');
      await expectLater(failed.result, throwsA(isA<DownloadFailed>()));

      var e = downloads.entries['Art1']!;
      final staged = tree(p.join(e.dir, 'data.new'));
      expect(staged, contains('Content/Pack/F0.uasset'), reason: 'seeded');
      expect(staged, contains('Content/Pack/F7.uasset.avpart'));
      expect(e.complete, isTrue);
      expect(e.partialUpdate, isTrue);
      expect(e.buildVersion, '1.0');
      final manifest = File(e.manifestPath).readAsBytesSync();
      final json = File(p.join(e.dir, 'vault.json')).readAsStringSync();

      final content = p.join(tmp.path, 'Game', 'Content');
      Future<void> expectV1Installs() async {
        if (Directory(content).existsSync()) {
          Directory(content).deleteSync(recursive: true);
        }
        await state.projects.installPack('Art1', uproject);
        expect(tree(content), {
          for (final k in v1.keys) k.substring('Content/'.length),
        });
        for (final f in v1.entries) {
          expect(
            File(
              p.joinAll([tmp.path, 'Game', ...f.key.split('/')]),
            ).readAsBytesSync(),
            f.value,
            reason: f.key,
          );
        }
      }

      await expectV1Installs();

      fab
        ..missingChunks.clear()
        ..chunkDelay = const Duration(milliseconds: 50);
      final running = start('1');
      await expectLater(downloads.discardUpdate('Art1'), throwsStateError);
      downloads.cancel(running);
      await expectLater(running.result, throwsA(isA<DownloadCancelled>()));
      final installing = Completer<void>();
      final hold = downloads.withEntry('Art1', (_) => installing.future);
      await expectLater(downloads.discardUpdate('Art1'), throwsStateError);
      installing.complete();
      await hold;
      expect(Directory(p.join(e.dir, 'data.new')).existsSync(), isTrue);

      Directory(
        p.join(e.dir, 'data.old', 'Content'),
      ).createSync(recursive: true);
      await downloads.discardUpdate('Art1');
      e = downloads.entries['Art1']!;
      final kept = {
        'vault.json',
        'manifest',
        for (final k in v1.keys) 'data/$k',
      };
      expect(tree(e.dir), kept);
      expect(Directory(e.dir).listSync().map((d) => p.basename(d.path)), {
        'vault.json',
        'manifest',
        'data',
      }, reason: 'data.old went too');
      expect(e.complete, isTrue);
      expect(e.partialUpdate, isFalse);
      expect(e.buildVersion, '1.0');
      expect(File(e.manifestPath).readAsBytesSync(), manifest);
      expect(File(p.join(e.dir, 'vault.json')).readAsStringSync(), json);
      await expectV1Installs();

      await downloads.discardUpdate('Art1');
      expect(tree(e.dir), kept, reason: 'nothing to discard');

      fab.chunkDelay = Duration.zero;
      e = await start('1').result;
      expect(e.buildVersion, '2.0');
      expect(e.partialUpdate, isFalse);
      expect(tree(e.dir), {
        'vault.json',
        'manifest',
        for (final k in v2.keys) 'data/$k',
      });
    });

    test('discarding leaves an incomplete entry alone: its data.new may be '
        'the verified build of an interrupted swap', () async {
      await boot(
        caches: {
          accountA: [item('1')],
        },
      );
      final vault = Vault(downloads.root);
      final e = await makeEntry(vault, 'Art1', {
        'Content/Pack/F0.uasset': randomBytes(500, 0),
      }, platform: 'Windows');
      Directory(e.dataDir).renameSync(p.join(e.dir, 'data.new'));
      File(e.manifestPath).deleteSync();
      await downloads.refresh();
      expect(downloads.entries['Art1']!.complete, isFalse);
      expect(downloads.entries['Art1']!.partialUpdate, isFalse);
      final before = tree(e.dir);
      await downloads.discardUpdate('Art1');
      await vault.discardUpdate('Art1');
      await downloads.discardUpdate('Missing');
      await vault.discardUpdate('Missing');
      expect(tree(e.dir), before);
      expect(before, contains('data.new/Content/Pack/F0.uasset'));
    });

    test('settings persist sort, card size, current project; a vanished '
        'project is reported, not fatal', () async {
      await boot();
      await state.projects.add(uproject);
      await state.projects.select(uproject);
      state.browse.update((q) => q.sort = SortBy.newest);
      state.density.value = Density.large;
      await state.settings!.save();
      File(uproject).deleteSync();

      final again = fakeAppState(tmp.path);
      await again.start(sync: false);
      expect(again.browse.query.sort, SortBy.newest);
      expect(again.density.value, Density.large);
      expect(again.projects.current, isNull);
      expect(again.projects.error, contains('Game.uproject'));
      expect(again.projects.known, [uproject]);
    });
  });
}

typedef MockHandler = Future<http.Response> Function(http.Request);
