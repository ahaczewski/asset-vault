import 'dart:async';
import 'dart:io';

import 'package:asset_vault/app/app_state.dart';
import 'package:asset_vault/vault/vault.dart';
import 'package:asset_vault/ui/app.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../app/fake.dart';
import '../app/fake_fab.dart';
import '../vault/vault_helpers.dart';

void main() {
  late Directory tmp;
  late FakeFab fab;
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('assetvault_actions');
    fab = await FakeFab.start();
    fab.builds['Art1'] = (pack, '1.0');
  });
  tearDown(() async {
    await fab.close();
    tmp.deleteSync(recursive: true);
  });

  final twoPlatforms = item('4')
    ..['projectVersions'] = [
      {
        'artifactId': 'Art4',
        'engineVersions': ['UE_5.3'],
        'targetPlatforms': ['Windows', 'Mac'],
        'buildVersions': [],
      },
    ];

  Future<AppState> pumpApp(WidgetTester tester, {String? project}) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    writeAccount(tmp.path, accountA, 'Alice');
    writeAccount(tmp.path, accountB, 'Bob');
    writeCache(tmp.path, accountA, [
      item('1'),
      item('2', method: 'CODE_PLUGIN'),
      twoPlatforms,
      item('5', method: 'HIDDEN'),
    ]);
    writeCache(tmp.path, accountB, [item('1')]);
    final state = fakeAppState(tmp.path, fabBase: fab.base);
    await tester.runAsync(() async {
      await state.start(sync: false);
      if (project != null) {
        await state.projects.add(project);
        await state.projects.select(project);
      }
    });
    await tester.pumpWidget(AssetVaultApp(state: state));
    await tester.pump();
    return state;
  }

  Future<void> open(WidgetTester tester, AppState state, String id) async {
    final i = state.browse.results.indexWhere((a) => a.item.assetId == id);
    state.browse.select(i);
    await tester.pumpAndSettle();
  }

  Future<void> entry(
    WidgetTester tester,
    AppState state, {
    String build = '1.0',
    bool complete = true,
  }) => tester.runAsync(() async {
    final e = await makeEntry(
      Vault(state.downloads.root),
      'Art1',
      {'Content/A.uasset': bytes('a')},
      build: build,
      platform: 'Windows',
    );
    if (!complete) File(e.manifestPath).deleteSync();
    await state.downloads.refresh();
  });

  Finder button(String label) => find.ancestor(
    of: find.text(label),
    matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
  );

  testWidgets('not in vault: Download; account choice only with two owners, '
      'platform choice only with two platforms', (tester) async {
    final state = await pumpApp(tester);
    await open(tester, state, '1');
    expect(button('Download'), findsOneWidget);
    expect(find.text('UE 5.3'), findsOneWidget);
    expect(find.byKey(const Key('account')), findsOneWidget);
    expect(find.byKey(const Key('platform')), findsNothing);
    expect(find.text('Install to project...'), findsOneWidget);

    await open(tester, state, '4');
    expect(find.byKey(const Key('account')), findsNothing);
    expect(find.byKey(const Key('platform')), findsOneWidget);

    await open(tester, state, '2');
    expect(find.text('Install to engine...'), findsOneWidget);
  });

  testWidgets('in vault: chip, reveal and delete with confirmation', (
    tester,
  ) async {
    final state = await pumpApp(tester);
    await entry(tester, state);
    await open(tester, state, '1');
    expect(find.text('In vault'), findsWidgets);
    expect(button('Download'), findsNothing);
    await tester.tap(find.byTooltip('Delete from vault'));
    await tester.pumpAndSettle();
    expect(find.textContaining('from the vault?'), findsOne);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(state.downloads.entries, contains('Art1'));

    await tester.tap(find.byTooltip('Delete from vault'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    // The delete continues in the fake-async zone; alternate real time for
    // the isolate with pumps for the zone.
    for (var i = 0; i < 100 && state.downloads.entries.isNotEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(state.downloads.entries, isEmpty);
    expect(button('Download'), findsOneWidget);
  });

  testWidgets('outdated entry offers Update; partial entry offers Resume', (
    tester,
  ) async {
    final state = await pumpApp(tester);
    await entry(tester, state, build: '0.9');
    await open(tester, state, '1');
    expect(button('Update'), findsOneWidget);
    expect(find.textContaining('Library has 1.0'), findsOneWidget);

    await entry(tester, state, complete: false);
    await tester.pump();
    expect(button('Resume download'), findsOneWidget);
  });

  testWidgets('a project engine with no exact build: asset packs fall back, '
      'code plugins have none', (tester) async {
    final dir = Directory(p.join(tmp.path, 'Game'))..createSync();
    final uproject = p.join(dir.path, 'Game.uproject');
    File(uproject).writeAsStringSync('{"EngineAssociation": "5.4"}');
    final state = await pumpApp(tester, project: uproject);
    await open(tester, state, '1');
    expect(find.text('UE 5.4'), findsOneWidget, reason: 'project default');
    expect(find.textContaining('uses the UE 5.3 one'), findsOneWidget);
    expect(find.text('Install to Game'), findsOneWidget);

    await open(tester, state, '2');
    expect(find.textContaining('code plugins need'), findsOneWidget);
    expect(button('Download'), findsNothing);
  });

  testWidgets('installing over an outdated vault build asks first; cancel '
      'leaves the vault alone', (tester) async {
    final dir = Directory(p.join(tmp.path, 'Game'))..createSync();
    final uproject = p.join(dir.path, 'Game.uproject');
    File(uproject).writeAsStringSync('{"EngineAssociation": "5.3"}');
    final state = await pumpApp(tester, project: uproject);
    await entry(tester, state, build: '0.9');
    await open(tester, state, '1');
    await tester.runAsync(() async {
      await tester.tap(button('Install to Game'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(find.text('Install the build in the vault'), findsOneWidget);
    expect(find.text('Update vault first'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(state.downloads.jobs, isEmpty);
    expect(state.downloads.entries['Art1']!.buildVersion, '0.9');
  });

  testWidgets('the install button is disabled while an install into the '
      'project runs', (tester) async {
    final dir = Directory(p.join(tmp.path, 'Game'))..createSync();
    final uproject = p.join(dir.path, 'Game.uproject');
    File(uproject).writeAsStringSync('{"EngineAssociation": "5.3"}');
    final state = await pumpApp(tester, project: uproject);
    await open(tester, state, '1');
    bool enabled() =>
        tester.widget<ButtonStyleButton>(button('Install to Game')).enabled;
    expect(enabled(), isTrue);
    final running = Completer<void>();
    final install = state.projects.exclusive(uproject, () => running.future);
    await tester.pump();
    expect(enabled(), isFalse);
    running.complete();
    await install;
    await tester.pump();
    expect(enabled(), isTrue);
  });

  testWidgets('an asset of unknown kind gets install buttons once its build '
      'in the vault tells the kind', (tester) async {
    final state = await pumpApp(tester);
    await open(tester, state, '5');
    expect(find.text('Install to project...'), findsNothing);
    await tester.runAsync(() async {
      await makeEntry(Vault(state.downloads.root), 'Art5', {
        'Engine/Plugins/Marketplace/Imp/Imp.uplugin': bytes('{}'),
      }, platform: 'Windows');
      await state.downloads.refresh();
    });
    await tester.pump();
    expect(find.text('Install to project...'), findsOneWidget);
    expect(find.text('Install to engine...'), findsOneWidget);
  });

  testWidgets('downloading shows progress and cancels', (tester) async {
    final state = await pumpApp(tester);
    fab.chunkDelay = const Duration(milliseconds: 100);
    await open(tester, state, '1');
    // Started in runAsync: the job's port handlers must run on the real
    // event loop, not in the test's fake-async zone.
    await tester.runAsync(() async {
      await tester.tap(button('Download'));
    });
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    final job = state.downloads.jobFor('Art1')!;
    await tester.runAsync(() async {
      for (var i = 0; i < 100 && job.bytesDone == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pump();
    expect(find.textContaining('%'), findsOneWidget);
    await tester.tap(find.byTooltip('Cancel download'));
    await tester.pump();
    expect(find.text('Cancelling...'), findsOneWidget);
    await tester.runAsync(() async {
      try {
        await job.result;
      } on Object {
        // Cancelled, as asked.
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(button('Resume download'), findsOneWidget);
  });
}
