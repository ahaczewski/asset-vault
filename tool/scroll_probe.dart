// Frame timings of grid scrolling without and during a download:
//   PROBE_OUT=<dir> PROBE_VAULT=<dir> PROBE_ASSET=<namespace/id> \
//     flutter run --profile -d macos -t tool/scroll_probe.dart
// Downloads the asset's newest build into PROBE_VAULT and cancels after the
// measurement. PROBE_DATA uses another data dir (default: the real one;
// settings.json is restored afterwards). PROBE_FAB sends the download to a
// local stand-in for Fab and its CDN instead, for a steady, repeatable load;
// use it only with a PROBE_DATA holding fake tokens.
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:developer';
import 'dart:io';

import 'package:asset_vault/app/app_state.dart';
import 'package:asset_vault/epic/epic.dart';
import 'package:asset_vault/main.dart';
import 'package:asset_vault/vault/vault.dart';
import 'package:path/path.dart' as p;

import 'probe_util.dart';

Future<void> main() async {
  final env = Platform.environment;
  final out = env['PROBE_OUT']!;
  final data = env['PROBE_DATA'] ?? dataDir();
  final fab = env['PROBE_FAB'];
  final settingsFile = File(p.join(data, 'settings.json'));
  final before = settingsFile.existsSync()
      ? settingsFile.readAsStringSync()
      : null;
  final state = AppState.forDataDir(
    data,
    fabBase: fab == null ? null : Uri.parse(fab),
  );
  runAssetVault(state, sync: false);
  final results = <String, Object?>{};
  await Directory(out).create(recursive: true);
  try {
    final downloads = state.downloads;
    await waitFor(() => state.library.loaded && downloads.loaded);
    await downloads.setRoot(env['PROBE_VAULT']!);
    final asset = state.library.assets.firstWhere(
      (a) => a.key == env['PROBE_ASSET'],
    );
    await Future<void>.delayed(const Duration(seconds: 2));
    Duration s(int n) => Duration(seconds: n);
    DateTime at(int n) => DateTime.now().add(s(n));
    final warm = at(25);
    await scrollWhile(() => DateTime.now().isBefore(warm));
    final base = at(20);
    // Timeline clock, to line the phases up with GC events in a trace.
    results['baselineStartUs'] = Timeline.now;
    results['baseline'] = await scrollWhile(
      () => DateTime.now().isBefore(base),
    );
    final item = asset.item;
    final version = pickArtifact(item, engineVersionsOf(item).last)!.version;
    final job = downloads.download(
      asset,
      asset.owners.first,
      version,
      pickPlatform(version),
    );
    await waitFor(() => job.bytesDone > 0 || !job.active, seconds: 300);
    final start = job.bytesDone;
    final during = at(20);
    results['duringStartUs'] = Timeline.now;
    results['duringDownload'] = await scrollWhile(
      () => job.active && DateTime.now().isBefore(during),
    );
    results['duringEndUs'] = Timeline.now;
    results['downloadedMB'] = (job.bytesDone - start) / 1e6;
    results['job'] = {'state': job.state.name, 'error': job.error};
    downloads.cancel(job);
    await waitFor(() => !job.active);
  } on Object catch (e, st) {
    results['error'] = '$e\n$st';
  } finally {
    if (before == null) {
      if (settingsFile.existsSync()) settingsFile.deleteSync();
    } else {
      settingsFile.writeAsStringSync(before);
    }
  }
  final json = const JsonEncoder.withIndent('  ').convert(results);
  await File('$out/scroll.json').writeAsString(json);
  print('PROBE RESULTS $json');
  exit(0);
}
