import 'dart:io';

import 'package:asset_vault/app/app_state.dart';
import 'package:asset_vault/ui/app.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../app/fake.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('assetvault_sidebar'));
  tearDown(() => tmp.deleteSync(recursive: true));

  final categories = [
    'Cyberpunk',
    'Cyber City',
    'Trees',
    'Rocks',
    'A very long category name that cannot fit into the narrow sidebar at all',
    for (var i = 0; i < 40; i++) 'Filler $i',
  ];

  Future<AppState> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    writeAccount(tmp.path, accountA, 'Alice');
    writeCache(tmp.path, accountA, [
      for (var i = 0; i < categories.length; i++)
        rawItem('$i', categories: [categories[i]]),
    ]);
    final state = fakeAppState(tmp.path);
    await tester.runAsync(() => state.start(sync: false));
    await tester.pumpWidget(AssetVaultApp(state: state));
    await tester.pump();
    return state;
  }

  final field = find.descendant(
    of: find.byWidgetPredicate(
      (w) => w is DropdownMenu<String?> && w.hintText == 'Any category',
    ),
    matching: find.byType(TextField),
  );
  Finder item(String label) => find.widgetWithText(MenuItemButton, label);

  Future<void> type(WidgetTester tester, String text) async {
    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.enterText(field, text);
    await tester.pumpAndSettle();
  }

  // Enter in a text field arrives as the input action, not a key event.
  Future<void> enter(WidgetTester tester) async {
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
  }

  testWidgets('typing filters categories case-insensitively; Enter picks', (
    tester,
  ) async {
    final state = await pumpApp(tester);
    await type(tester, 'cyber');
    expect(item('Cyberpunk'), findsOneWidget);
    expect(item('Cyber City'), findsOneWidget);
    expect(item('Trees'), findsNothing);
    expect(item('Any category'), findsOneWidget);

    // The first match is highlighted; Down moves to the second.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await enter(tester);
    expect(state.browse.query.category, 'Cyberpunk');
    expect(state.browse.results, hasLength(1));
    expect(item('Cyber City'), findsNothing, reason: 'menu closed');
    expect(tester.takeException(), isNull);
  });

  testWidgets('mouse pick applies, Any clears, Esc closes and resets', (
    tester,
  ) async {
    final state = await pumpApp(tester);
    await type(tester, 'TREE');
    await tester.tap(item('Trees'));
    await tester.pumpAndSettle();
    expect(state.browse.query.category, 'Trees');
    expect(tester.widget<TextField>(field).controller!.text, 'Trees');

    // Focus selects the shown value, so typing replaces it.
    await tester.tap(field);
    await tester.pumpAndSettle();
    final c = tester.widget<TextField>(field).controller!;
    expect(c.selection, TextSelection(baseOffset: 0, extentOffset: 5));
    await tester.enterText(field, 'rock');
    await tester.pumpAndSettle();
    expect(item('Rocks'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(item('Rocks'), findsNothing);
    expect(c.text, 'Trees');
    expect(state.browse.query.category, 'Trees');

    // The menu scrolls to the selected value; Any is above it.
    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.ensureVisible(item('Any category'));
    await tester.pumpAndSettle();
    await tester.tap(item('Any category'));
    await tester.pumpAndSettle();
    expect(state.browse.query.category, isNull);
    expect(c.text, isEmpty);
    expect(state.browse.results, hasLength(categories.length));

    // Clear filters elsewhere empties the field too.
    await type(tester, 'rocks');
    await enter(tester);
    expect(state.browse.query.category, 'Rocks');
    state.browse.clearFilters();
    await tester.pumpAndSettle();
    expect(c.text, isEmpty);

    // Deleting the text and pressing Enter also clears.
    await type(tester, 'rocks');
    await enter(tester);
    await type(tester, '');
    await enter(tester);
    expect(state.browse.query.category, isNull);
  });

  testWidgets('zero matches shows an empty state; Enter keeps the filter', (
    tester,
  ) async {
    final state = await pumpApp(tester);
    await type(tester, 'trees');
    await enter(tester);
    expect(state.browse.query.category, 'Trees');

    await type(tester, 'zzz');
    expect(find.text('No matches'), findsOneWidget);
    expect(item('Any category'), findsOneWidget);
    expect(item('Trees'), findsNothing);
    await tester.tap(find.text('No matches'));
    await enter(tester);
    expect(tester.takeException(), isNull);
    expect(state.browse.query.category, 'Trees');
    expect(state.browse.results, hasLength(1));
  });

  testWidgets('a sidebar rebuild while arrowing keeps the highlight', (
    tester,
  ) async {
    final state = await pumpApp(tester);
    await type(tester, 'cyber');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    state.downloads.notifyListeners();
    await tester.pumpAndSettle();
    await enter(tester);
    expect(state.browse.query.category, 'Cyberpunk');
  });

  testWidgets('long list is capped and long labels ellipsize', (tester) async {
    await pumpApp(tester);
    await tester.tap(field);
    await tester.pumpAndSettle();
    final menu = find.ancestor(
      of: item('Cyberpunk'),
      matching: find.byType(Scrollable),
    );
    expect(tester.getSize(menu.first).height, lessThanOrEqualTo(420));
    expect(
      tester.getRect(menu.first).right,
      lessThanOrEqualTo(tester.getRect(field).right),
      reason: 'long labels ellipsize instead of widening the menu',
    );
    expect(tester.takeException(), isNull, reason: 'no overflow');
  });
}
