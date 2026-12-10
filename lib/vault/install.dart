import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:asset_vault/epic/epic.dart';
import 'package:path/path.dart' as p;

import 'store.dart';

/// Called with bytes copied so far and the total to copy.
typedef InstallProgress = void Function(int bytesDone, int bytesTotal);

/// An install was refused; [message] is meant for the user.
class InstallException implements Exception {
  InstallException(this.message);

  final String message;

  @override
  String toString() => 'InstallException: $message';
}

/// A project already has plugin folders of these names that Asset Vault did
/// not install. Ask the user about all of [folders], then retry with
/// `replaceForeign: true`.
class ForeignPluginException extends InstallException {
  ForeignPluginException(this.folders)
    : super(
        'refusing to replace ${folders.join(', ')}: '
        'not installed by Asset Vault',
      );

  /// Every existing plugin folder the install would replace.
  final List<String> folders;
}

/// File written into every plugin folder this app installs.
const installMarker = '.assetvault.json';

/// A plugin folder carrying [installMarker].
class InstalledPlugin {
  InstalledPlugin(this.dir, this.json);

  /// The installed plugin folder.
  final String dir;

  /// The marker: `artifactId`, `buildVersion`, `platform`, `assetNamespace`,
  /// `assetId`, `accountId`, `installedAt`.
  final Map<String, dynamic> json;

  String get name => p.basename(dir);
  String? get artifactId => json['artifactId'] as String?;
  String? get buildVersion => json['buildVersion'] as String?;
  String? get assetNamespace => json['assetNamespace'] as String?;
  String? get assetId => json['assetId'] as String?;

  /// `Mac` or `Windows`; null for markers written before it was recorded.
  String? get platform => json['platform'] as String?;
}

/// Plugins this app installed into the project of [uprojectPath]
/// (`<Project>/Plugins/*` with a readable [installMarker]), sorted by name.
/// Compare [InstalledPlugin.buildVersion] with the vault or library to show
/// updates.
Future<List<InstalledPlugin>> installedPlugins(String uprojectPath) async {
  final plugins = Directory(p.join(p.dirname(uprojectPath), 'Plugins'));
  if (!await plugins.exists()) return [];
  final out = <InstalledPlugin>[];
  await for (final d in plugins.list(followLinks: false)) {
    if (d is! Directory) continue;
    try {
      final j = jsonDecode(
        await File(p.join(d.path, installMarker)).readAsString(),
      );
      if (j is Map<String, dynamic>) out.add(InstalledPlugin(d.path, j));
    } on Object {
      // Not ours, or a damaged marker.
    }
  }
  out.sort((a, b) => a.name.compareTo(b.name));
  return out;
}

/// Copies the plugin(s) of [entry] to `<Project>/Plugins/<uplugin name>/`,
/// without `Intermediate/`, replacing an existing copy safely. Returns the
/// installed plugin folders.
///
/// A plugin folder is one containing a `.uplugin`; a build may hold several.
/// Throws [InstallException] when [entry] is incomplete, not a plugin, has no
/// `.uplugin` or the project file does not exist, and
/// [ForeignPluginException] when a target plugin folder exists without this
/// app's [installMarker] (the user's own plugin) and [replaceForeign] is
/// false. Nothing is changed when it throws before
/// copying.
Future<List<String>> installPluginToProject(
  VaultEntry entry,
  String uprojectPath, {
  bool replaceForeign = false,
  InstallProgress? onProgress,
}) async {
  if (!await File(uprojectPath).exists()) {
    throw InstallException('project not found: $uprojectPath');
  }
  final m = await _manifest(entry, ContentKind.plugin);
  final jobs = <_Job>[];
  final foreign = <String>[];
  for (final (folder, name) in _pluginFolders(m, entry)) {
    final dest = p.join(p.dirname(uprojectPath), 'Plugins', name);
    if (!replaceForeign &&
        await Directory(dest).exists() &&
        !await File(p.join(dest, installMarker)).exists()) {
      foreign.add(dest);
    }
    jobs.add(
      _Job(dest, [
        for (final f in m.files)
          if (f.path.startsWith('$folder/') &&
              !f.path.substring(folder.length + 1).startsWith('Intermediate/'))
            (f, f.path.substring(folder.length + 1)),
      ]),
    );
  }
  if (foreign.isNotEmpty) throw ForeignPluginException(foreign);
  await _run(
    entry,
    jobs,
    p.join(p.dirname(uprojectPath), 'Intermediate', 'AssetVault'),
    onProgress,
  );
  return [for (final j in jobs) j.dest];
}

/// Copies the plugin(s) of [entry] into the engine at [engineRoot] (the
/// folder containing `Engine/`) with their manifest paths, e.g.
/// `Engine/Plugins/Marketplace/<Name>/`. Returns the installed plugin
/// folders.
///
/// Throws [InstallException] when a file lies outside `Engine/Plugins/` or
/// outside a plugin folder, when [engineRoot] has no `Engine/` folder, or
/// when a target plugin folder exists, was not installed by this app and is
/// not under `Engine/Plugins/Marketplace/` (built-in engine plugins are
/// never replaced). Nothing is changed when it throws before copying.
Future<List<String>> installPluginToEngine(
  VaultEntry entry,
  String engineRoot, {
  InstallProgress? onProgress,
}) async {
  if (!await Directory(p.join(engineRoot, 'Engine')).exists()) {
    throw InstallException('not an engine root (no Engine/): $engineRoot');
  }
  final m = await _manifest(entry, ContentKind.plugin);
  final folders = [for (final (f, _) in _pluginFolders(m, entry)) f];
  for (final f in m.files) {
    if (!f.path.startsWith('Engine/Plugins/')) {
      throw InstallException('file outside Engine/Plugins/: ${f.path}');
    }
    if (!folders.any((d) => f.path.startsWith('$d/'))) {
      throw InstallException('file outside a plugin folder: ${f.path}');
    }
  }
  final jobs = <_Job>[];
  for (final folder in folders) {
    final dest = p.joinAll([engineRoot, ...folder.split('/')]);
    if (await Directory(dest).exists() &&
        !await File(p.join(dest, installMarker)).exists() &&
        !folder.startsWith('Engine/Plugins/Marketplace/')) {
      throw InstallException(
        'refusing to replace $folder: it was not installed by Asset Vault',
      );
    }
    jobs.add(
      _Job(dest, [
        for (final f in m.files)
          if (f.path.startsWith('$folder/'))
            (f, f.path.substring(folder.length + 1)),
      ]),
    );
  }
  await _run(
    entry,
    jobs,
    p.join(engineRoot, 'Engine', 'Intermediate', 'AssetVault'),
    onProgress,
  );
  return [for (final j in jobs) j.dest];
}

/// What [installAssetPack] would do with each `Content/` file of a pack, by
/// manifest path.
class AssetPackPlan {
  AssetPackPlan(this.add, this.overwrite, this.unchanged);

  /// Files the project does not have.
  final List<String> add;

  /// Existing project files with different content: confirm before
  /// installing with `overwrite: true`.
  final List<String> overwrite;

  /// Existing project files that already match; not copied.
  final List<String> unchanged;
}

/// Compares the `Content/` files of asset pack [entry] with the project of
/// [uprojectPath]. Reads (hashes) existing files, writes nothing.
Future<AssetPackPlan> planAssetPack(
  VaultEntry entry,
  String uprojectPath,
) async {
  if (!await File(uprojectPath).exists()) {
    throw InstallException('project not found: $uprojectPath');
  }
  final m = await _manifest(entry, ContentKind.assetPack);
  final add = <String>[], overwrite = <String>[], unchanged = <String>[];
  for (final f in m.files) {
    if (!f.path.startsWith('Content/')) continue;
    final dest = File(_under(p.dirname(uprojectPath), f.path));
    if (!await dest.exists()) {
      add.add(f.path);
    } else if (await dest.length() == f.size &&
        await sha1.bind(dest.openRead()).first == Digest(f.sha1)) {
      unchanged.add(f.path);
    } else {
      overwrite.add(f.path);
    }
  }
  return AssetPackPlan(add, overwrite, unchanged);
}

/// Merges the `Content/` tree of asset pack [entry] into
/// `<Project>/Content/`; files outside `Content/` are not copied. Returns the
/// plan that was carried out.
///
/// Show [planAssetPack] first: when existing files would change, this throws
/// [InstallException] unless [overwrite] is true. Each file is replaced
/// atomically, the pack as a whole is not.
Future<AssetPackPlan> installAssetPack(
  VaultEntry entry,
  String uprojectPath, {
  bool overwrite = false,
  InstallProgress? onProgress,
}) async {
  final plan = await planAssetPack(entry, uprojectPath);
  if (plan.overwrite.isNotEmpty && !overwrite) {
    throw InstallException(
      '${plan.overwrite.length} existing files would be overwritten',
    );
  }
  final m = await entry.readManifest();
  final todo = {...plan.add, ...plan.overwrite};
  final files = m.files.where((f) => todo.contains(f.path)).toList();
  final total = files.fold(0, (s, f) => s + f.size);
  var done = 0;
  for (final f in files) {
    final dest = _under(p.dirname(uprojectPath), f.path);
    final tmp = File('$dest.assetvault-part');
    try {
      await _copy(_under(entry.dataDir, f.path), tmp.path);
      await tmp.rename(dest);
    } catch (_) {
      if (await tmp.exists()) await tmp.delete();
      rethrow;
    }
    onProgress?.call(done += f.size, total);
  }
  return plan;
}

/// Copies the whole build of complete project [entry] into the new folder
/// [targetDir]. Throws [InstallException] when [targetDir] exists and is not
/// empty. Returns the `.uproject` path(s) at the top of [targetDir].
Future<List<String>> createProject(
  VaultEntry entry,
  String targetDir, {
  InstallProgress? onProgress,
}) async {
  final m = await _manifest(entry, ContentKind.completeProject);
  final d = Directory(targetDir);
  if (await d.exists()) {
    if (!await d.list().isEmpty) {
      throw InstallException('$targetDir exists and is not empty');
    }
    await d.delete();
  }
  // A folder of its own beside the target: the user's siblings, whatever
  // their names, are never restored or deleted as leftovers.
  final parent = await Directory(p.dirname(targetDir)).create(recursive: true);
  final stage = await parent.createTemp('.assetvault-');
  try {
    await _run(
      entry,
      [
        _Job(targetDir, [for (final f in m.files) (f, f.path)], marker: false),
      ],
      stage.path,
      onProgress,
    );
  } finally {
    await stage.delete(recursive: true);
  }
  return [
    for (final f in m.files)
      if (!f.path.contains('/') && f.path.toLowerCase().endsWith('.uproject'))
        p.join(targetDir, f.path),
  ];
}

Future<Manifest> _manifest(VaultEntry entry, ContentKind want) async {
  if (!entry.complete) {
    throw InstallException('${entry.artifactId} is not fully downloaded');
  }
  final m = await entry.readManifest();
  for (final f in m.files) {
    if (!isSafeRelativePath(f.path)) {
      throw InstallException('unsafe path in manifest: ${f.path}');
    }
  }
  final kind = contentKind(m.files.map((f) => f.path));
  if (kind != want) {
    throw InstallException(
      '${entry.artifactId} is ${kind.name}, not ${want.name}',
    );
  }
  return m;
}

/// Plugin folders (manifest paths) and their `.uplugin` names; folders nested
/// in another plugin and `Intermediate/` or `HostProject/` copies are
/// ignored.
List<(String, String)> _pluginFolders(Manifest m, VaultEntry entry) {
  final uplugins =
      m.files
          .map((f) => f.path)
          .where(
            (x) =>
                x.toLowerCase().endsWith('.uplugin') &&
                !x.split('/').contains('Intermediate') &&
                !x.split('/').contains('HostProject'),
          )
          .toList()
        ..sort((a, b) => a.split('/').length - b.split('/').length);
  final out = <(String, String)>[];
  for (final u in uplugins) {
    final dir = p.posix.dirname(u);
    if (dir == '.' ||
        out.any((o) => dir == o.$1 || dir.startsWith('${o.$1}/'))) {
      continue;
    }
    final name = p.posix.basenameWithoutExtension(u);
    if (!isPlainFolderName(name)) {
      throw InstallException('bad plugin name: $u');
    }
    out.add((dir, name));
  }
  if (out.isEmpty) {
    throw InstallException('${entry.artifactId} contains no .uplugin');
  }
  return out;
}

class _Job {
  _Job(this.dest, this.files, {this.marker = true});

  final String dest;

  /// Manifest file and its path relative to [dest].
  final List<(FileEntry, String)> files;
  final bool marker;
}

/// Copies [jobs]; [stage] is a folder on the same volume that Unreal does not
/// scan for plugins, for the temp copies of [_replaceDir].
Future<void> _run(
  VaultEntry entry,
  List<_Job> jobs,
  String stage,
  InstallProgress? onProgress,
) async {
  final total = jobs.fold(
    0,
    (s, j) => j.files.fold(s, (s, f) => s + f.$1.size),
  );
  var done = 0;
  for (final j in jobs) {
    await _replaceDir(j.dest, stage, (dir) async {
      for (final (f, rel) in j.files) {
        await _copy(_under(entry.dataDir, f.path), _under(dir, rel));
        onProgress?.call(done += f.size, total);
      }
      if (j.marker) {
        await writeJsonAtomic(p.join(dir, installMarker), {
          'artifactId': entry.artifactId,
          'buildVersion': entry.buildVersion,
          'platform': entry.platform,
          'assetNamespace': entry.assetNamespace,
          'assetId': entry.assetId,
          'accountId': entry.accountId,
          'installedAt': DateTime.now().toUtc().toIso8601String(),
        });
      }
    });
  }
}

/// Fills `<stage>/<name>.new` with [fill], moves an existing [dest] aside to
/// `<stage>/<name>.old`, moves the new copy in, then deletes the old copy.
/// On failure [dest] is left as it was. Temp copies stay out of `Plugins/`:
/// Unreal would load a leftover after a crash as a duplicate plugin.
Future<void> _replaceDir(
  String dest,
  String stage,
  Future<void> Function(String dir) fill,
) async {
  final name = p.basename(dest);
  final fresh = Directory(p.join(stage, '$name.new'));
  final old = Directory(p.join(stage, '$name.old'));
  final target = Directory(dest);
  // A crash between the two renames below leaves only the old copy.
  if (!await target.exists() && await old.exists()) await old.rename(dest);
  for (final d in [fresh, old]) {
    if (await d.exists()) await d.delete(recursive: true);
  }
  try {
    await fresh.create(recursive: true);
    await fill(fresh.path);
    final hadOld = await target.exists();
    if (hadOld) await target.rename(old.path);
    try {
      await target.parent.create(recursive: true);
      await fresh.rename(dest);
    } catch (_) {
      if (hadOld) await old.rename(dest);
      rethrow;
    }
  } catch (_) {
    if (await fresh.exists()) await fresh.delete(recursive: true);
    rethrow;
  }
  try {
    if (await old.exists()) await old.delete(recursive: true);
  } on FileSystemException {
    // The install is done; the next install into this folder retries.
  }
}

/// `File.copy` keeps the mode bits (executable plugin binaries) on macOS.
Future<void> _copy(String src, String dst) async {
  await Directory(p.dirname(dst)).create(recursive: true);
  await File(src).copy(dst);
}

String _under(String root, String manifestPath) =>
    p.joinAll([root, ...manifestPath.split('/')]);
