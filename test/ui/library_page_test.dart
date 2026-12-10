import 'dart:io';

import 'package:asset_vault/app/app_state.dart';
import 'package:asset_vault/ui/app.dart';
import 'package:asset_vault/ui/asset_actions.dart';
import 'package:asset_vault/ui/asset_card.dart';
import 'package:asset_vault/ui/detail_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../app/fake.dart';

final searchField = find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.hintText?.startsWith('Search') == true,
);

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('assetvault_ui'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<AppState> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = fakeAppState(tmp.path);
    await tester.runAsync(() => state.start(sync: false));
    await tester.pumpWidget(AssetVaultApp(state: state));
    await tester.pump();
    return state;
  }

  testWidgets('zero accounts shows the add-account empty state', (
    tester,
  ) async {
    await pumpApp(tester);
    expect(find.text('No Epic accounts yet.'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Add account'));
    await tester.pumpAndSettle();
    expect(find.text('Add Epic account'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'not a code');
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.textContaining('32 hex'), findsOneWidget);
  });

  testWidgets('10k assets: builds, scrolls end to end, searches, filters, '
      'selects', (tester) async {
    writeAccount(tmp.path, accountA, 'Alice');
    writeAccount(tmp.path, accountB, 'Bob');
    final items = [
      for (var i = 0; i < 10000; i++)
        rawItem(
          '$i',
          title: 'Asset ${'$i'.padLeft(5, '0')}',
          method: i % 3 == 0 ? 'CODE_PLUGIN' : 'ASSET_PACK',
        ),
    ];
    writeCache(tmp.path, accountA, items.sublist(0, 7000));
    writeCache(tmp.path, accountB, items.sublist(5000));
    final state = await pumpApp(tester);
    expect(state.library.assets, hasLength(10000));
    expect(find.text('10000 assets'), findsOneWidget);
    final built = find.byType(AssetCard).evaluate().length;
    expect(built, inInclusiveRange(10, 200), reason: 'only visible cards');
    expect(find.text('Alice'), findsWidgets, reason: 'owner badges');
    expect(state.library.assets[6000].owners, [accountA, accountB]);

    // Scroll through the whole grid.
    ScrollPosition grid() => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(GridView),
            matching: find.byType(Scrollable),
          ),
        )
        .position;
    final max = grid().maxScrollExtent;
    for (var y = 0.0; y < max; y += max / 50) {
      grid().jumpTo(y);
      await tester.pump(const Duration(milliseconds: 16));
    }
    grid().jumpTo(max);
    await tester.pump();
    expect(find.text('Asset 09999'), findsOneWidget);
    await tester.fling(find.byType(GridView), const Offset(0, 3000), 8000);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);

    // Search: all words must match.
    await tester.enterText(searchField, 'asset 0999');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('11 assets'), findsOneWidget);
    await tester.enterText(searchField, 'asset 09999');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('1 asset'), findsOneWidget);
    await tester.enterText(searchField, 'asset nope');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('No assets match.'), findsOneWidget);
    expect(find.text('0 assets'), findsOneWidget);
    await tester.tap(find.text('Clear filters').last);
    await tester.pump();
    expect(find.text('10000 assets'), findsOneWidget);

    // Kind and account filters from the sidebar.
    await tester.tap(find.widgetWithText(ListTile, 'Plugin'));
    await tester.pump();
    expect(find.text('3334 assets'), findsOneWidget);
    await tester.tap(find.widgetWithText(ListTile, 'Bob'));
    await tester.pump();
    expect(find.text('1667 assets'), findsOneWidget);
    await tester.tap(find.widgetWithText(ListTile, 'All accounts'));
    await tester.tap(find.widgetWithText(ListTile, 'Plugin'));
    await tester.pump();

    // Select a card, open details, move with the keyboard.
    grid().jumpTo(0);
    await tester.pump();
    await tester.tap(find.text('Asset 00000'));
    await tester.pump();
    expect(find.byType(DetailPanel), findsOneWidget);
    expect(find.byType(AssetActions), findsOneWidget);
    expect(find.text('About 0', findRichText: true), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(state.browse.focused!.title, 'Asset 00001');

    // Favorite in the panel, then bulk select with Shift-click.
    await tester.tap(find.widgetWithText(FilterChip, 'Favorite'));
    await tester.pump();
    expect(state.organization.isFavorite(state.browse.focused!.key), isTrue);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(find.text('Asset 00004'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(find.text('4 selected'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.tap(find.text('Asset 00005'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(find.text('5 selected'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Hide'));
    await tester.pump();
    expect(find.text('9995 assets'), findsOneWidget);
    await tester.runAsync(state.organization.flush);
  });

  testWidgets('Cmd+F focuses the search field', (tester) async {
    writeAccount(tmp.path, accountA, 'Alice');
    writeCache(tmp.path, accountA, [rawItem('1')]);
    await pumpApp(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    final field = tester.widget<TextField>(searchField);
    expect(field.focusNode!.hasFocus, isTrue);
  });
}
