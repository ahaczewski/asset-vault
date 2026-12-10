import 'dart:io';

import 'package:asset_vault/app/app_state.dart';
import 'package:asset_vault/ui/app.dart';
import 'package:asset_vault/vault/vault.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../app/fake.dart';
import '../app/fake_fab.dart';
import '../vault/vault_helpers.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('assetvault_all'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Map<String, dynamic> engines(String id, List<String> vs) =>
      item(id)
        ..['projectVersions'] = [
          for (final v in vs)
            {
              'artifactId': 'Art$id$v',
              'engineVersions': [v],
              'targetPlatforms': ['Windows'],
              'buildVersions': [],
            },
        ];

  testWidgets('download all shown: disabled when nothing to queue; rows all '
      'checked; select, invert, none; engine choice for all with an asset '
      'lacking it, per-row override; queues exactly the checked rows', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    writeAccount(tmp.path, accountA, 'Alice');
    writeCache(tmp.path, accountA, [
      engines('a', ['UE_5.2', 'UE_5.4']),
      engines('b', ['UE_5.1', 'UE_5.3']),
      item('c', build: '2.0'),
      item('d'),
    ]);
    // Nothing runs, so the queued jobs stay inspectable.
    final AppState state = fakeAppState(tmp.path, parallel: 0);
    await tester.runAsync(() async {
      await state.start(sync: false);
      for (final id in ['Artc', 'Artd']) {
        await makeEntry(Vault(state.downloads.root), id, {
          'Content/A.uasset': bytes('a'),
        }, platform: 'Windows');
      }
      await state.downloads.refresh();
    });
    await tester.pumpWidget(AssetVaultApp(state: state));
    await tester.pump();

    final all = find.widgetWithIcon(IconButton, Icons.cloud_download_outlined);
    bool enabled() => tester.widget<IconButton>(all).onPressed != null;
    state.browse.update((q) => q.text = 'Item d');
    await tester.pump();
    expect(enabled(), isFalse, reason: 'only a current asset shown');
    state.browse.update((q) => q.text = '');
    await tester.pump();
    expect(enabled(), isTrue);

    await tester.tap(all);
    await tester.pumpAndSettle();
    final dialog = find.byType(Dialog);
    Finder row(String title) => find
        .ancestor(
          of: find.descendant(of: dialog, matching: find.text(title)),
          matching: find.byType(Row),
        )
        .first;
    Finder inRow(String title, Finder f) =>
        find.descendant(of: row(title), matching: f);
    bool checked(String title) =>
        tester.widget<Checkbox>(inRow(title, find.byType(Checkbox))).value!;
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    final queue = find.ancestor(
      of: find.textContaining(RegExp(r'^Queue \d')),
      matching: find.byType(FilledButton),
    );
    String queueLabel() => tester
        .widget<Text>(find.descendant(of: queue, matching: find.byType(Text)))
        .data!;

    expect(['Item a', 'Item b', 'Item c'].map(checked), everyElement(isTrue));
    expect(inRow('Item a', find.text('Download')), findsOneWidget);
    expect(inRow('Item a', find.text('UE 5.4')), findsOneWidget);
    expect(inRow('Item c', find.text('Update')), findsOneWidget);
    expect(
      inRow('Item c', find.byType(DropdownButton<String>)),
      findsNothing,
      reason: 'an update is tied to the vault artifact',
    );
    expect(queueLabel(), 'Queue 3 downloads');
    expect(find.textContaining('1 shown asset skipped'), findsOneWidget);
    expect(find.textContaining('free space'), findsOneWidget);
    expect(find.textContaining('0 run at a time'), findsOneWidget);

    await tap(inRow('Item b', find.byType(Checkbox)));
    expect(queueLabel(), 'Queue 2 downloads');
    await tap(find.text('Invert selection'));
    expect(['Item a', 'Item b', 'Item c'].map(checked), [false, true, false]);
    expect(queueLabel(), 'Queue 1 download');
    await tap(find.text('Select none'));
    expect(queueLabel(), 'Queue 0 downloads');
    expect(tester.widget<FilledButton>(queue).onPressed, isNull);
    await tap(find.text('Select all'));
    expect(queueLabel(), 'Queue 3 downloads');

    await tap(find.byKey(const Key('engine-all')));
    await tap(find.text('Engine version: UE 5.2').last);
    expect(inRow('Item a', find.text('UE 5.2')), findsOneWidget);
    expect(inRow('Item a', find.byIcon(Icons.warning_amber)), findsNothing);
    expect(inRow('Item b', find.text('UE 5.3')), findsOneWidget);
    expect(
      inRow('Item b', find.byIcon(Icons.warning_amber)),
      findsOneWidget,
      reason: 'lacks UE 5.2, keeps its newest',
    );

    await tap(inRow('Item b', find.byType(DropdownButton<String>)));
    await tap(find.text('UE 5.1').last);
    expect(inRow('Item b', find.text('UE 5.1')), findsOneWidget);
    expect(inRow('Item b', find.byIcon(Icons.warning_amber)), findsNothing);
    await tap(inRow('Item c', find.byType(Checkbox)));
    await tap(queue);

    expect(dialog, findsNothing);
    expect(state.downloads.jobs.map((j) => (j.artifactId, j.platform)), [
      ('ArtaUE_5.2', 'Windows'),
      ('ArtbUE_5.1', 'Windows'),
    ]);
    expect(enabled(), isTrue, reason: 'Item c still outdated');
  });
}
