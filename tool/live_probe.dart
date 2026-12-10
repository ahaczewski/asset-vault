// Drives the real app through download, install, update, cancel/resume and
// delete with real Fab downloads, taking screenshots and frame timings:
//   PROBE_OUT=<dir> PROBE_VAULT=<dir> PROBE_PROJECT=<dir> \
//     flutter run --profile -d macos -t tool/live_probe.dart
// Uses the real data dir (accounts, cached library). settings.json is
// restored to what it was before (deleted if it did not exist). PROBE_PLUGIN
// and PROBE_PACK are asset keys (namespace/id) of a small code plugin and
// asset pack owned by both accounts and available for UE 5.4.
// ignore_for_file: avoid_print, use_build_context_synchronously

import 'dart:convert';
import 'dart:io';

import 'package:asset_vault/app/app_state.dart';
import 'package:asset_vault/app/asset.dart';
import 'package:asset_vault/app/query.dart';
import 'package:asset_vault/epic/epic.dart';
import 'package:asset_vault/main.dart';
import 'package:asset_vault/ui/downloads_dialog.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'probe_util.dart';

Future<void> main() async {
  final env = Platform.environment;
  final out = env['PROBE_OUT']!;
  final vault = env['PROBE_VAULT']!;
  final projectDir = env['PROBE_PROJECT']!;
  final pluginKey = env['PROBE_PLUGIN']!;
  final packKey = env['PROBE_PACK']!;
  final data = dataDir();
  final settingsFile = File(p.join(data, 'settings.json'));
  final before = settingsFile.existsSync()
      ? settingsFile.readAsStringSync()
      : null;
  final results = <String, Object?>{};
  final state = AppState.forDataDir(data);
  runAssetVault(state, sync: false);
  await Directory(out).create(recursive: true);
  try {
    await _run(state, out, vault, projectDir, pluginKey, packKey, results);
    results['ok'] = true;
  } on Object catch (e, st) {
    results['error'] = '$e\n$st';
    await shot(out, '99-error');
  } finally {
    await state.settings?.save();
    if (before == null) {
      if (settingsFile.existsSync()) settingsFile.deleteSync();
    } else {
      settingsFile.writeAsStringSync(before);
    }
  }
  final json = const JsonEncoder.withIndent('  ').convert(results);
  await File('$out/live.json').writeAsString(json);
  print('PROBE RESULTS $json');
  exit(0);
}

Future<void> _run(
  AppState state,
  String out,
  String vault,
  String projectDir,
  String pluginKey,
  String packKey,
  Map<String, Object?> results,
) async {
  final downloads = state.downloads;
  final projects = state.projects;
  final browse = state.browse;
  await waitFor(() => state.library.loaded && downloads.loaded);
  await downloads.setRoot(vault);
  await Directory(projectDir).create(recursive: true);
  final uproject = p.join(projectDir, 'Fake.uproject');
  File(uproject).writeAsStringSync('{"EngineAssociation": "5.4"}');
  await projects.add(uproject);
  await projects.select(uproject);
  Asset asset(String key) =>
      state.library.assets.firstWhere((a) => a.key == key);
  final plugin = asset(pluginKey), pack = asset(packKey);
  results['owners'] = {
    'plugin': plugin.owners.length,
    'pack': pack.owners.length,
  };

  Future<void> open(Asset a) async {
    browse.update((q) => q.text = a.title);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    browse.select(browse.results.indexWhere((x) => x.key == a.key));
    await Future<void>.delayed(const Duration(seconds: 2));
  }

  // Plugin: pick the engine, then the second account, then one click.
  await open(plugin);
  await shot(out, '01-plugin-detail');
  await tapKey(const Key('engine'));
  await tapText('UE 5.3');
  await shot(out, '02-plugin-engine-5.3');
  await tapKey(const Key('engine'));
  await tapText('UE 5.4');
  final second = state.library.accounts
      .firstWhere((a) => a.id == plugin.owners.last)
      .name;
  await tapKey(const Key('account'));
  await tapText(second);
  await shot(out, '03-plugin-account-2');
  await tapText('Install to Fake');
  await waitFor(
    () => projects.flagsOf(plugin.key) & AssetFlag.installed != 0,
    seconds: 300,
  );
  await Future<void>.delayed(const Duration(seconds: 1));
  await shot(out, '04-plugin-installed');
  final pluginId = projects.installed[plugin.key]!.artifactId!;
  final pluginEntry = downloads.entries[pluginId]!;
  results['plugin'] = {
    'artifact': pluginId,
    'account': pluginEntry.accountId == plugin.owners.last,
    'build': pluginEntry.buildVersion,
    'platform': pluginEntry.platform,
    'installedDirs': Directory(
      p.join(projectDir, 'Plugins'),
    ).listSync().map((d) => p.basename(d.path)).toList(),
    'installedFiles': Directory(
      p.join(projectDir, 'Plugins'),
    ).listSync(recursive: true).whereType<File>().length,
  };

  // Asset pack: download with grid scrolling, cancel midway, resume.
  await open(pack);
  browse.update((q) => q.text = '');
  await Future<void>.delayed(const Duration(seconds: 2));
  // Warm the thumbnails, then a baseline without downloads.
  final warmUntil = DateTime.now().add(const Duration(seconds: 25));
  await scrollWhile(() => DateTime.now().isBefore(warmUntil));
  final baseUntil = DateTime.now().add(const Duration(seconds: 20));
  results['scrollBaseline'] = await scrollWhile(
    () => DateTime.now().isBefore(baseUntil),
  );
  await shot(out, '05-pack-detail');
  await tapText('Download');
  final job1 = downloads.jobFor(downloads.jobs.last.artifactId)!;
  await waitFor(() => (job1.fraction ?? 0) > 0.05, seconds: 300);
  results['scrollDuringDownload'] = await scrollWhile(
    () => job1.active && (job1.fraction ?? 0) < 0.4,
  );
  await shot(out, '06-pack-downloading');
  results['speedMBps'] = job1.speed / 1e6;
  await tapTooltip('Cancel download');
  await waitFor(() => !job1.active, seconds: 120);
  await Future<void>.delayed(const Duration(seconds: 1));
  await shot(out, '07-pack-cancelled');
  results['cancelledAt'] = job1.fraction;
  await tapText('Resume download');
  final job2 = downloads.jobs.last;
  await waitFor(() => job2.bytesTotal > 0, seconds: 120);
  results['resumeStartedAt'] = job2.fraction;
  final resumeUntil = DateTime.now().add(const Duration(seconds: 20));
  results['scrollDuringResume'] = await scrollWhile(
    () => job2.active && DateTime.now().isBefore(resumeUntil),
  );
  await waitFor(() => !job2.active, seconds: 600);
  results['packJob'] = {'state': job2.state.name, 'error': job2.error};
  await Future<void>.delayed(const Duration(seconds: 1));
  await shot(out, '08-pack-in-vault');

  // Install the pack: plan dialog, confirm.
  await tapText('Install to Fake');
  await waitFor(() => showsText('new files'), seconds: 120);
  await shot(out, '09-pack-plan');
  await tapText('Install');
  final content = Directory(p.join(projectDir, 'Content'));
  await waitFor(() => showsText('files copied'), seconds: 300);
  await shot(out, '10-pack-installed');
  final packEntry = downloads.entries[job2.artifactId]!;
  results['pack'] = {
    'artifact': packEntry.artifactId,
    'size': packEntry.size,
    'kind': packEntry.kind?.name,
    'projectContentFiles': content
        .listSync(recursive: true)
        .whereType<File>()
        .length,
    'vaultDataFiles': Directory(
      packEntry.dataDir,
    ).listSync(recursive: true).whereType<File>().length,
  };

  // Grid badges and the In vault filter.
  browse.clearSelection();
  browse.update((q) => q.flags = AssetFlag.inVault);
  await Future<void>.delayed(const Duration(seconds: 2));
  await shot(out, '11-filter-in-vault');
  results['inVaultFilter'] = browse.results.map((a) => a.title).toList();
  browse.update((q) => q.flags = 0);

  // Simulated update of the plugin: older build in vault and project.
  final vaultJson = File(p.join(pluginEntry.dir, 'vault.json'));
  final vj = jsonDecode(vaultJson.readAsStringSync()) as Map<String, dynamic>;
  (vj['assetVault'] as Map)['buildVersion'] = '5.4.0-1+++UE5+Old-Mac';
  vaultJson.writeAsStringSync(jsonEncode(vj));
  final marker = File(
    p.join(projects.installed[plugin.key]!.dir, '.assetvault.json'),
  );
  final mj = jsonDecode(marker.readAsStringSync()) as Map<String, dynamic>;
  mj['buildVersion'] = '5.4.0-1+++UE5+Old-Mac';
  marker.writeAsStringSync(jsonEncode(mj));
  await downloads.refresh();
  await projects.refresh();
  results['updateFlags'] = state.flagsOf(plugin.key);
  await open(plugin);
  browse.update((q) => q.text = '');
  await Future<void>.delayed(const Duration(seconds: 1));
  await shot(out, '12-plugin-update-available');
  await tapText('Update');
  await waitFor(
    () => downloads.entries[pluginId]!.buildVersion == pluginEntry.buildVersion,
    seconds: 300,
  );
  await tapText('Update in Fake');
  await waitFor(
    () => projects.flagsOf(plugin.key) & AssetFlag.update == 0,
    seconds: 300,
  );
  await Future<void>.delayed(const Duration(seconds: 1));
  await shot(out, '13-plugin-updated');
  results['afterUpdate'] = {
    'vaultBuild': downloads.entries[pluginId]!.buildVersion,
    'projectBuild': projects.installed[plugin.key]!.buildVersion,
    'flags': state.flagsOf(plugin.key),
  };

  // Downloads and vault views.
  final nav = Navigator.of(findAll((w) => w is Scaffold).first);
  showDownloadsDialog(nav.overlay!.context);
  await Future<void>.delayed(const Duration(seconds: 1));
  await shot(out, '14-downloads');
  await tapText('Vault');
  await Future<void>.delayed(const Duration(seconds: 2));
  await shot(out, '15-vault');
  nav.pop();
  await Future<void>.delayed(const Duration(milliseconds: 500));

  // Delete the plugin from the vault.
  await tapTooltip('Delete from vault');
  await shot(out, '16-delete-confirm');
  await tapText('Delete');
  await waitFor(() => !downloads.entries.containsKey(pluginId), seconds: 60);
  await Future<void>.delayed(const Duration(seconds: 1));
  await shot(out, '17-plugin-deleted');
  results['deleted'] = !Directory(p.join(vault, pluginId)).existsSync();
  results['projectPluginKept'] = Directory(
    p.join(projectDir, 'Plugins'),
  ).listSync().isNotEmpty;
}
