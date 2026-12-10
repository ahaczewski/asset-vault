// Drives the real app to take screenshots and measure frame timings:
//   PROBE_OUT=<dir> flutter run --profile -d macos -t tool/perf_probe.dart
// PROBE_DATA=<dir> uses another data dir (default: the real one);
// PROBE_SYNC=1 also syncs from Fab first; PROBE_ALIASES=1 shows the accounts
// as "Account 1", "Account 2". Writes PNGs and timings.json to
// PROBE_OUT, prints a summary, then quits.
// ignore_for_file: avoid_print, invalid_use_of_protected_member

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asset_vault/app/app_state.dart';
import 'package:asset_vault/app/asset.dart';
import 'package:asset_vault/epic/epic.dart';
import 'package:asset_vault/main.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'probe_util.dart';

Future<void> main() async {
  final env = Platform.environment;
  final out = env['PROBE_OUT']!;
  final sync = env['PROBE_SYNC'] == '1';
  final state = AppState.forDataDir(env['PROBE_DATA'] ?? dataDir());
  runAssetVault(state, sync: sync);
  await Directory(out).create(recursive: true);

  final lib = state.library;
  await waitFor(() => lib.loaded);
  if (env['PROBE_ALIASES'] == '1') aliasAccounts(lib);
  if (sync) {
    await Future<void>.delayed(const Duration(seconds: 1));
    await waitFor(() => !lib.accounts.any((a) => a.syncing), seconds: 300);
  }
  await waitFor(() => lib.assets.isNotEmpty);
  await Future<void>.delayed(const Duration(seconds: 6));
  await shot(out, '01-grid');

  final results = <String, Object>{
    'assets': lib.assets.length,
    'accounts': lib.accounts.map((a) => a.count).toList(),
  };

  // Filtering cost: recompute is synchronous inside update().
  final sw = Stopwatch();
  final filterMs = <double>[];
  for (final text in ['a', 'tree', 'quixel megascans', 'zzzz', '']) {
    sw
      ..reset()
      ..start();
    state.browse.update((q) => q.text = text);
    sw.stop();
    filterMs.add(sw.elapsedMicroseconds / 1000);
  }
  results['filterMs'] = filterMs;
  await Future<void>.delayed(const Duration(seconds: 1));

  final grid = gridPosition();
  final max = grid.maxScrollExtent;
  results['scrollExtentPx'] = max.round();
  for (final (name, speed) in [('down5k', 5000.0), ('up20k', 20000.0)]) {
    final target = name.startsWith('down') ? max : 0.0;
    final ms = ((grid.pixels - target).abs() / speed * 1000).round();
    results['scroll_$name'] = await timed(
      () => grid.animateTo(
        target,
        duration: Duration(milliseconds: ms),
        curve: Curves.linear,
      ),
    );
  }
  // Wheel-like: many short jumps, one per frame, through the whole list.
  results['scroll_jumps'] = await timed(() async {
    for (var y = 0.0; y < max; y += 900) {
      grid.jumpTo(y);
      await SchedulerBinding.instance.endOfFrame;
    }
  });
  grid.jumpTo(0);

  results['typing'] = await timed(() async {
    for (final t in ['t', 'tr', 'tre', 'tree', 'tre', 'tr', 't', '']) {
      state.browse.setText(t);
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });

  state.browse.update((q) => q.text = 'tree');
  await Future<void>.delayed(const Duration(seconds: 3));
  await shot(out, '02-search-tree');

  state.browse.update((q) {
    q
      ..text = ''
      ..kind = AssetKind.plugin;
  });
  await Future<void>.delayed(const Duration(seconds: 3));
  await shot(out, '03-filter-plugins');

  state.browse.select(1);
  await Future<void>.delayed(const Duration(seconds: 3));
  await shot(out, '04-detail');

  state.browse.update((q) => q.kind = null);
  state.browse.select(0);
  state.browse.select(5, range: true);
  await Future<void>.delayed(const Duration(seconds: 2));
  await shot(out, '05-multiselect');

  // Legacy Marketplace assets: Source filter, badge, detail panel.
  state.browse.clearSelection();
  state.browse.update((q) => q.legacy = true);
  await Future<void>.delayed(const Duration(seconds: 4));
  await shot(out, '06-legacy-only');
  results['legacyAssets'] = state.browse.results.length;
  if (state.browse.results.isNotEmpty) {
    state.browse.select(0);
    await Future<void>.delayed(const Duration(seconds: 3));
    await shot(out, '07-legacy-detail');
  }
  state.browse.update((q) => q.legacy = null);

  results['thumbDownloads'] = state.thumbs.downloads;
  final json = const JsonEncoder.withIndent('  ').convert(results);
  await File('$out/timings.json').writeAsString(json);
  print('PROBE RESULTS $json');
  exit(0);
}
