// CLI output is the point of this file.
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import 'package:asset_vault/epic/epic.dart';
import 'package:asset_vault/vault/vault.dart';
import 'package:path/path.dart' as p;

const _usage = '''
Usage: dart run bin/asset_vault.dart <command>

  login
  accounts
  library [--account <id>] [--json]
  manifest <accountId> <assetNamespace/assetId> <artifactId> [--platform Windows|Mac] [--save <file>]
  download <accountId> <assetNamespace/assetId> <artifactId> [--platform Windows|Mac] --out <dir>
  vault list
  vault get <accountId> <assetNamespace/assetId> [--engine 5.4] [--platform Windows|Mac]
  install <artifactId> (--project <path.uproject> [--yes] | --engine-root <dir> | --new-project <dir>)
  projects [add <path.uproject>]
  engines

Global: --vault <dir> overrides the vault path from settings.json.
Data dir: ASSET_VAULT_DATA or the platform default.''';

Future<void> main(List<String> argv) async {
  final args = [...argv];
  String? option(String name) {
    final i = args.indexOf(name);
    if (i < 0) return null;
    if (i + 1 >= args.length) _fail('$name needs a value');
    final v = args[i + 1];
    args.removeRange(i, i + 2);
    return v;
  }

  bool flag(String name) => args.remove(name);

  final accounts = p.join(dataDir(), 'accounts');
  final store = AccountStore(accounts, safe: osSafe(accounts));
  final fab = FabClient(store);
  final settings = await Settings.load();
  if (settings.loadError case final e?) stderr.writeln('warning: $e');
  final vault = Vault(option('--vault') ?? settings.vaultPath);
  try {
    switch (args.isEmpty ? '' : args.removeAt(0)) {
      case 'login':
        print('Open this URL, log in, then paste the JSON or the code:');
        print(loginUrl(logoutFirst: true));
        stdout.write('> ');
        final a = await store.addAccount(stdin.readLineSync() ?? '');
        print('added $a');
      case 'vault':
        final engine = option('--engine');
        final platform = option('--platform');
        switch (args) {
          case ['list']:
            await _vaultList(vault);
          case ['get', final account, final key]:
            await _vaultGet(fab, vault, account, key, engine, platform);
          default:
            _fail(_usage);
        }
      case 'install':
        final project = option('--project');
        final engineRoot = option('--engine-root');
        final newProject = option('--new-project');
        final yes = flag('--yes');
        if (args.length != 1) _fail(_usage);
        final entry = await vault.lookup(args.single);
        if (entry == null) _fail('${args.single} is not in ${vault.root}');
        await _install(entry, project, engineRoot, newProject, yes);
      case 'projects':
        if (args case ['add', final path]) {
          await readUProject(path);
          settings.addProject(path);
          await settings.save();
        } else if (args.isNotEmpty) {
          _fail(_usage);
        }
        for (final path in settings.projects) {
          try {
            final u = await readUProject(path);
            print(
              '$path  ${u.engineVersion ?? 'unknown engine '
                      '"${u.engineAssociation}"'}',
            );
            for (final i in await installedPlugins(path)) {
              print('  plugin ${i.name}  ${i.artifactId}  ${i.buildVersion}');
            }
          } on Exception catch (e) {
            print('$path  unreadable: $e');
          }
        }
        if (settings.projects.isEmpty) print('no projects');
      case 'engines':
        print('from ${launcherInstalledPath()}');
        final engines = await installedEngines();
        if (engines.isEmpty) print('no engines');
        for (final e in engines) {
          print('${e.version}  ${e.location}  ${e.appVersion}');
        }
      case 'accounts':
        final list = await store.accounts();
        if (list.isEmpty) print('no accounts');
        for (final a in list) {
          print('${a.id}  ${a.displayName ?? ''}');
        }
      case 'library':
        final account = option('--account');
        final asJson = flag('--json');
        final ids = account != null
            ? [account]
            : [for (final a in await store.accounts()) a.id];
        for (final id in ids) {
          await _library(fab, id, asJson);
        }
      case final cmd when cmd == 'manifest' || cmd == 'download':
        final platform = option('--platform') ?? 'Windows';
        final save = option('--save');
        final out = option('--out');
        if (args.length != 3) _fail(_usage);
        final key = args[1].split('/');
        if (key.length != 2) _fail('asset must be <assetNamespace/assetId>');
        final info = await fab.requestManifest(
          args[0],
          assetNamespace: key[0],
          assetId: key[1],
          artifactId: args[2],
          platform: platform,
        );
        final fetched = await fab.fetchManifest(info);
        _summary(info, fetched);
        if (save != null) await File(save).writeAsBytes(fetched.bytes);
        if (cmd == 'download') {
          if (out == null) _fail('download needs --out <dir>');
          await _download(fetched, out);
        }
      default:
        _fail(_usage);
    }
  } on ArgumentError catch (e) {
    _fail('$e');
  } on Object catch (e) {
    // The app's wording: never a request URL, which may carry a CDN token.
    _fail(describeError(e));
  }
  // Pooled keep-alive connections would otherwise hold the process open.
  exit(0);
}

/// The account's Fab library joined with its legacy Marketplace content.
Future<List<Map<String, dynamic>>> _fetchAll(
  FabClient fab,
  String accountId,
) async {
  final raw = await fab.fetchLibrary(accountId);
  return withLegacy(
    raw,
    await fab.fetchLegacyLibrary(accountId, fabLibrary: raw),
  );
}

Future<void> _library(FabClient fab, String accountId, bool asJson) async {
  final raw = await _fetchAll(fab, accountId);
  final items = raw.map(LibraryItem.fromJson).toList();
  final merged = mergeLibrary(items);
  if (asJson) {
    print(
      const JsonEncoder.withIndent('  ').convert([
        for (final i in merged)
          {
            ...i.json,
            'projectVersions': [for (final v in i.projectVersions) v.json],
          },
      ]),
    );
    return;
  }
  final engines = items.where((i) => i.isEngine).length;
  print(
    'account $accountId: ${raw.length} results, $engines engines dropped, '
    '${raw.length - engines - merged.length} duplicates merged, '
    '${merged.length} assets',
  );
  Map<String?, int> countBy(String? Function(LibraryItem) f) {
    final m = <String?, int>{};
    for (final i in items) {
      m[f(i)] = (m[f(i)] ?? 0) + 1;
    }
    return m;
  }

  print('  distributionMethod: ${countBy((i) => i.distributionMethod)}');
  print('  listingType: ${countBy((i) => i.listingType)}');
  print('  source: ${countBy((i) => i.source)}');
  final attached = [
    for (final i in merged)
      if (!i.isLegacy) ...i.projectVersions.where((v) => v.isLegacy),
  ];
  print(
    '  legacy: ${merged.where((i) => i.isLegacy).length} assets only on the '
    'old Marketplace, ${attached.length} legacy versions added to Fab assets',
  );
  for (final i in merged.take(10)) {
    final versions = i.projectVersions
        .map((v) => '${v.artifactId}[${v.engineVersions.join(',')}]')
        .join(' ');
    print('  ${i.key}  ${i.distributionMethod}  ${i.title}  $versions');
  }
}

void _summary(DownloadInfo info, FetchedManifest f) {
  final m = f.manifest;
  print('build ${info.buildVersion}');
  print(
    'feature level ${m.featureLevel}, ${m.files.length} files, '
    '${_mb(m.totalSize)} installed, ${m.chunks.length} chunks '
    '(${_mb(m.downloadSize)} to download)',
  );
  print('kind ${contentKind(m.files.map((e) => e.path)).name}');
  print('chunk CDNs: ${f.chunkBases.map((b) => b.host).join(', ')}');
  for (final e in m.files.take(8)) {
    print('  ${e.path}  ${e.size}');
  }
  if (m.files.length > 8) print('  ...');
}

Future<void> _download(FetchedManifest f, String out) async {
  // download() deletes unknown files, so only touch dirs this CLI created.
  final marker = File(p.join(out, '.fab-download'));
  final dir = Directory(out);
  if (await dir.exists() &&
      !await marker.exists() &&
      !await dir.list().isEmpty) {
    _fail('$out is not empty and was not created by this CLI');
  }
  await marker.create(recursive: true);
  out = p.join(out, 'data');
  var last = DateTime(0);
  final r = await download(
    f.manifest,
    f.chunkBases,
    out,
    onProgress: (pr) {
      final now = DateTime.now();
      if (now.difference(last) < const Duration(seconds: 1) &&
          pr.bytesDone < pr.bytesTotal) {
        return;
      }
      last = now;
      stderr.writeln(
        '${_mb(pr.bytesDone)} / ${_mb(pr.bytesTotal)}  '
        '${pr.currentFile ?? '(checking)'}',
      );
    },
  );
  print(
    'done: ${r.skipped} skipped, ${r.fetched} downloaded, '
    '${r.deleted} deleted',
  );
}

Future<void> _vaultList(Vault vault) async {
  final entries = await vault.list();
  if (entries.isEmpty) print('vault ${vault.root} is empty');
  for (final e in entries) {
    print(
      '${e.artifactId}  ${e.complete ? (e.kind?.name ?? 'foreign') : 'INCOMPLETE'}'
      '  ${e.platform ?? '-'}  ${e.buildVersion ?? '-'}  '
      '${_mb(await vault.diskSize(e))}  ${e.title}',
    );
  }
}

Future<void> _vaultGet(
  FabClient fab,
  Vault vault,
  String accountId,
  String key,
  String? engine,
  String? platform,
) async {
  final items = mergeLibrary(
    (await _fetchAll(fab, accountId)).map(LibraryItem.fromJson),
  );
  final item = items.where((i) => i.key == key).firstOrNull;
  if (item == null) _fail('$key is not in the library of $accountId');
  final versions = engineVersionsOf(item);
  print('${item.title} (${item.distributionMethod}), engines: $versions');
  final want = engine ?? (versions.isEmpty ? '' : versions.last);
  final choice = pickArtifact(item, want);
  if (choice == null) _fail('no artifact for $want');
  final v = choice.version;
  final plat = platform ?? pickPlatform(v);
  print(
    'artifact ${v.artifactId} for ${choice.engineVersion}'
    '${choice.exact ? '' : ' (nearest lower version)'}, platform $plat',
  );
  var last = DateTime(0);
  final e = await vault.downloadToVault(
    fab,
    accountId,
    item,
    v,
    platform: plat,
    onProgress: (pr) {
      final now = DateTime.now();
      if (now.difference(last) < const Duration(seconds: 2)) return;
      last = now;
      stderr.writeln('${_mb(pr.bytesDone)} / ${_mb(pr.bytesTotal)}');
    },
  );
  print('done: ${e.dir} (${e.kind?.name}, ${e.buildVersion})');
}

Future<void> _install(
  VaultEntry entry,
  String? project,
  String? engineRoot,
  String? newProject,
  bool yes,
) async {
  if ([project, engineRoot, newProject].nonNulls.length != 1) _fail(_usage);
  if (engineRoot != null) {
    for (final d in await installPluginToEngine(entry, engineRoot)) {
      print('installed $d');
    }
  } else if (newProject != null) {
    for (final u in await createProject(entry, newProject)) {
      print('created $u');
    }
  } else if (entry.complete &&
      contentKind((await entry.readManifest()).files.map((f) => f.path)) ==
          ContentKind.plugin) {
    for (final d in await installPluginToProject(
      entry,
      project!,
      replaceForeign: yes,
    )) {
      print('installed $d');
    }
  } else {
    final plan = await planAssetPack(entry, project!);
    print(
      'plan: ${plan.add.length} new, ${plan.overwrite.length} overwrite, '
      '${plan.unchanged.length} unchanged',
    );
    for (final f in plan.overwrite) {
      print('  overwrite $f');
    }
    if (plan.overwrite.isNotEmpty && !yes) {
      _fail('not installed: pass --yes to overwrite');
    }
    await installAssetPack(entry, project, overwrite: yes);
    print('installed into ${p.join(p.dirname(project), 'Content')}');
  }
}

String _mb(int bytes) => '${(bytes / (1 << 20)).toStringAsFixed(1)} MiB';

Never _fail(String message) {
  stderr.writeln(message);
  exit(1);
}
