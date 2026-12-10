// Renders the README screenshots from the real library, with accounts shown
// as "Account 1", "Account 2":
//   PROBE_OUT=<repo>/docs/screenshots PROBE_SCRATCH=<empty dir> \
//     flutter run --profile -d macos -t tool/screenshots.dart
// Reads the accounts and cached libraries of the real data dir (no sync, no
// token use, nothing written there). Settings, organization, thumbnails, a
// fake project "MyGame" and a few fake vault entries live in PROBE_SCRATCH,
// which becomes the working directory so the vault shows as `~/AssetVault`.
// Writes 2x PNGs; downscale them before committing (see docs/usage.md).
// ignore_for_file: avoid_print, invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

import 'dart:convert';
import 'dart:io';

import 'package:asset_vault/app/app_state.dart';
import 'package:asset_vault/app/asset.dart';
import 'package:asset_vault/app/browse.dart';
import 'package:asset_vault/app/library.dart';
import 'package:asset_vault/app/organization.dart';
import 'package:asset_vault/app/thumbs.dart';
import 'package:asset_vault/epic/epic.dart';
import 'package:asset_vault/main.dart';
import 'package:asset_vault/ui/download_all_dialog.dart';
import 'package:asset_vault/ui/downloads_dialog.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'probe_util.dart';

const engine = 'UE_5.6';
const vaultPath = '~/AssetVault';
const projectPath = '~/Unreal Projects/MyGame/MyGame.uproject';

Future<void> main() async {
  final env = Platform.environment;
  final out = env['PROBE_OUT']!;
  final scratch = env['PROBE_SCRATCH']!;
  final real = dataDir();
  Directory.current = scratch;
  final data = p.join(scratch, 'data');
  await File(projectPath).create(recursive: true);
  await File(projectPath).writeAsString('{"EngineAssociation": "5.6"}');
  await Directory(vaultPath).create(recursive: true);
  await File(p.join(data, 'settings.json')).create(recursive: true);
  await File(p.join(data, 'settings.json')).writeAsString(
    jsonEncode({
      'vaultPath': vaultPath,
      'projects': [projectPath],
      'currentProject': projectPath,
    }),
  );

  final accounts = p.join(real, 'accounts');
  final store = AccountStore(accounts, safe: osSafe(accounts));
  final library = Library(store, FabClient(store), real);
  final state = AppState(
    library: library,
    organization: Organization(p.join(data, 'organization.json')),
    thumbs: ThumbCache(p.join(data, 'thumbs')),
    environment: {...env, 'ASSET_VAULT_DATA': data},
  );
  runAssetVault(state, sync: false);
  await Directory(out).create(recursive: true);
  await waitFor(() => library.loaded && library.assets.isNotEmpty);
  aliasAccounts(library);

  final browse = state.browse;
  final assets = library.assets;
  bool shared(Asset a) =>
      a.byAccount.length > 1 &&
      a.thumbUrl != null &&
      (a.item.description ?? '').length > 400;
  final plugin = assets.firstWhere(
    (a) =>
        shared(a) &&
        a.kind == AssetKind.plugin &&
        a.engineVersions.contains(engine),
  );
  final pack = assets.firstWhere(
    (a) => shared(a) && a.kind == AssetKind.assetPack && a != plugin,
  );
  await _fakeVault(library, [
    plugin,
    pack,
    ...assets.take(40).skip(10).take(4),
  ]);
  await state.downloads.refresh();
  await waitFor(() => state.projects.current != null);

  Future<void> settle([int seconds = 4]) =>
      Future<void>.delayed(Duration(seconds: seconds));

  await settle(8);
  await shot(out, 'library');

  browse.update((q) => q.text = 'stylized');
  await settle();
  // The sidebar list builds the pickers only once they scroll into view.
  final sidebar = findAll((w) => w is Scrollable).where((e) {
    final box = e.findRenderObject() as RenderBox?;
    return box != null &&
        (e.widget as Scrollable).axisDirection == AxisDirection.down &&
        box.localToGlobal(Offset.zero).dx == 0;
  }).first;
  final sidebarPosition = (sidebar as StatefulElement).state as ScrollableState;
  sidebarPosition.position.jumpTo(sidebarPosition.position.maxScrollExtent);
  await settle(1);
  final field = findAll(
    (w) => w is TextField && w.decoration?.hintText == 'Any category',
  ).single;
  await tapElement(field);
  final controller = (field.widget as TextField).controller;
  final editable = findAll(
    (w) => w is EditableText && w.controller == controller,
  ).single;
  ((editable as StatefulElement).state as EditableTextState)
      .userUpdateTextEditingValue(
        const TextEditingValue(
          text: 'nat',
          selection: TextSelection.collapsed(offset: 3),
        ),
        SelectionChangedCause.keyboard,
      );
  await settle(2);
  await shot(out, 'search');
  FocusManager.instance.primaryFocus?.unfocus();
  sidebarPosition.position.jumpTo(0);
  browse.update((q) => q.text = '');
  await settle(2);

  _select(browse, plugin);
  await settle();
  await shot(out, 'detail');

  _select(browse, pack);
  await settle();
  final heading = findAll((w) => w is Text && w.data == 'Description').single;
  await Scrollable.ensureVisible(heading, alignment: 0.05);
  await settle(2);
  await shot(out, 'description');

  browse.clearSelection();
  browse.update((q) => q.legacy = true);
  await settle(6);
  browse.select(0);
  await settle();
  await shot(out, 'legacy');
  browse.clearSelection();
  final page = findAll((w) => w is Scaffold).first;
  showDownloadAllDialog(page, state.downloads.plan(browse.results)).ignore();
  await settle(2);
  await shot(out, 'download-all');
  Navigator.of(page, rootNavigator: true).pop();
  await settle();
  browse.update((q) => q.legacy = null);

  final context = findAll((w) => w is Scaffold).first;
  showDownloadsDialog(context, tab: 1).ignore();
  await settle();
  await shot(out, 'downloads');

  print('SCREENSHOTS DONE: plugin ${plugin.key}, pack ${pack.key}');
  exit(0);
}

void _select(Browse browse, Asset asset) {
  browse.clearSelection();
  browse.select(browse.results.indexWhere((a) => a.key == asset.key));
}

/// Complete-looking entries (empty `data/`) for [assets], so the vault list
/// and the badges have something to show; the second one looks outdated.
Future<void> _fakeVault(Library library, List<Asset> assets) async {
  var i = 0;
  for (final a in assets) {
    final versions = a.item.projectVersions;
    final v = versions.firstWhere(
      (v) => v.engineVersions.contains(engine),
      orElse: () => versions.last,
    );
    final build = v.buildVersions.values.firstOrNull ?? '1.0.0';
    final dir = p.join(vaultPath, v.artifactId);
    await Directory(p.join(dir, 'data')).create(recursive: true);
    await File(p.join(dir, 'manifest')).writeAsString('');
    await File(p.join(dir, 'vault.json')).writeAsString(
      jsonEncode({
        'assetId': v.artifactId,
        'title': a.item.title,
        'build': build,
        'assetVault': {
          'accountId': a.byAccount.keys.first,
          'assetNamespace': a.item.assetNamespace,
          'assetId': a.item.assetId,
          'title': a.item.title,
          'buildVersion': i == 1 ? '$build-old' : build,
          'platform': 'Mac',
          'engineVersions': v.engineVersions,
          'kind': a.kind == AssetKind.plugin ? 'plugin' : 'assetPack',
          'size': 180000000 + 731000000 * i,
        },
      }),
    );
    i++;
  }
  // One folder from the Epic launcher that matches no library asset.
  final egl = p.join(vaultPath, 'SampleFoliagePack');
  await Directory(p.join(egl, 'data')).create(recursive: true);
  await File(p.join(egl, 'manifest')).writeAsString('');
  await File(p.join(egl, 'vault.json')).writeAsString(
    jsonEncode({'title': 'Sample Foliage Pack', 'size': 2400000000}),
  );
}
