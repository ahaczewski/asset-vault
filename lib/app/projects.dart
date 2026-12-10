import 'dart:async';
import 'dart:isolate';

import 'package:asset_vault/vault/vault.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'downloads.dart';
import 'library.dart';
import 'query.dart';

/// Known projects (`Settings.projects`), the current project with the
/// plugins Asset Vault installed in it, and the install operations. Installs
/// run off the UI isolate and lock their vault entry through [Downloads].
class Projects extends ChangeNotifier {
  Projects(this.library, this.downloads) {
    library.addListener(_reindex);
  }

  final Library library;
  final Downloads downloads;
  Settings? _settings;

  /// `.uproject` paths, in the order added.
  List<String> known = [];

  /// The current project; null when none is chosen.
  UProject? current;

  /// Why the saved current project could not be opened.
  String? error;

  /// Plugins installed in [current], by asset key.
  Map<String, InstalledPlugin> installed = {};
  Map<String, int> _flags = {};

  /// [AssetFlag.installed] and [AssetFlag.update] bits for [current].
  int flagsOf(String key) => _flags[key] ?? 0;

  Future<void> start(Settings settings) async {
    _settings = settings;
    known = settings.projects;
    final saved = settings.json['currentProject'];
    if (saved is String && known.contains(saved)) {
      await select(saved, save: false);
    } else {
      notifyListeners();
    }
  }

  /// Reads the `.uproject` at [path] and remembers it. Returns the stored
  /// (absolute) path. Throws when the file is missing or not a project.
  Future<String> add(String path) async {
    await readUProject(path);
    final s = _settings!..addProject(path);
    known = s.projects;
    await s.save();
    notifyListeners();
    return p.normalize(p.absolute(path));
  }

  Future<void> remove(String path) async {
    if (current?.path == path) await select(null);
    final s = _settings!..removeProject(path);
    known = s.projects;
    await s.save();
    notifyListeners();
  }

  /// Makes [path] (one of [known], or null) the current project.
  Future<void> select(String? path, {bool save = true}) async {
    error = null;
    try {
      current = path == null ? null : await readUProject(path);
    } on Object catch (e) {
      current = null;
      error = 'Cannot open ${p.basename(path!)}: ${describeError(e)}';
    }
    installed = {};
    if (save && _settings != null) {
      _settings!.json['currentProject'] = current?.path;
      await _settings!.save();
    }
    await refresh();
  }

  /// Re-reads the plugins installed in [current].
  Future<void> refresh() async {
    final project = current;
    final list = project == null
        ? const <InstalledPlugin>[]
        : await _installedIn(project.path);
    if (project != current) return;
    installed = {
      for (final x in list)
        if (x.assetNamespace != null && x.assetId != null)
          '${x.assetNamespace}/${x.assetId}': x,
    };
    _reindex();
  }

  void _reindex() {
    final flags = <String, int>{};
    if (installed.isNotEmpty) {
      for (final a in library.assets) {
        final plugin = installed[a.key];
        if (plugin == null) continue;
        var f = AssetFlag.installed;
        for (final v in a.item.projectVersions) {
          if (v.artifactId == plugin.artifactId &&
              otherBuildListed(
                v,
                plugin.platform ?? hostPlatform,
                plugin.buildVersion,
              )) {
            f |= AssetFlag.update;
          }
        }
        flags[a.key] = f;
      }
    }
    _flags = flags;
    notifyListeners();
  }

  final _installing = <String>{};
  static final _held = Object();

  /// Whether an install into [dest] (a `.uproject`, engine root or new
  /// project folder) runs.
  bool isInstalling(String dest) => _installing.contains(_lockKey(dest));

  /// Runs [work] while holding the install lock of [dest] (see
  /// [isInstalling]); installs into [dest] from inside [work] use the held
  /// lock. Throws [StateError] when another install into [dest] runs: two
  /// installs would replace the same folders at once.
  Future<T> exclusive<T>(String dest, Future<T> Function() work) async {
    final key = _lockKey(dest);
    final held = Zone.current[_held] as Set<String>? ?? const {};
    if (held.contains(key)) return work();
    if (!_installing.add(key)) {
      throw StateError(
        'Another install into ${p.basename(dest)} is still running.',
      );
    }
    notifyListeners();
    try {
      return await runZoned(
        work,
        zoneValues: {
          _held: {...held, key},
        },
      );
    } finally {
      _installing.remove(key);
      notifyListeners();
    }
  }

  /// Installs the plugin(s) of [artifactId] into the project at [uproject];
  /// see [installPluginToProject]. Returns the plugin folders.
  Future<List<String>> installPlugin(
    String artifactId,
    String uproject, {
    bool replaceForeign = false,
  }) => exclusive(
    uproject,
    () => _done(
      uproject,
      downloads.withEntry(
        artifactId,
        (e) => _pluginToProject(e, uproject, replaceForeign),
      ),
    ),
  );

  /// See [planAssetPack].
  Future<AssetPackPlan> planPack(String artifactId, String uproject) =>
      downloads.withEntry(artifactId, (e) => _plan(e, uproject));

  /// See [installAssetPack].
  Future<AssetPackPlan> installPack(
    String artifactId,
    String uproject, {
    bool overwrite = false,
  }) => exclusive(
    uproject,
    () => _done(
      uproject,
      downloads.withEntry(artifactId, (e) => _pack(e, uproject, overwrite)),
    ),
  );

  /// See [installPluginToEngine].
  Future<List<String>> installToEngine(String artifactId, String engineRoot) =>
      exclusive(
        engineRoot,
        () => downloads.withEntry(
          artifactId,
          (e) => _pluginToEngine(e, engineRoot),
        ),
      );

  /// See [createProject]; the new project is added to [known].
  Future<List<String>> create(String artifactId, String targetDir) =>
      exclusive(targetDir, () async {
        final paths = await downloads.withEntry(
          artifactId,
          (e) => _create(e, targetDir),
        );
        if (paths.isNotEmpty) await add(paths.first);
        return paths;
      });

  Future<T> _done<T>(String uproject, Future<T> work) async {
    try {
      return await work;
    } finally {
      if (current?.path == uproject) await refresh();
    }
  }

  @override
  void dispose() {
    library.removeListener(_reindex);
    super.dispose();
  }
}

/// A `.uproject` locks its folder: projects side by side share `Plugins/`.
String _lockKey(String dest) => p.canonicalize(
  dest.toLowerCase().endsWith('.uproject') ? p.dirname(dest) : dest,
);

// Top-level so the isolate closures capture only their arguments.
Future<List<InstalledPlugin>> _installedIn(String uproject) =>
    Isolate.run(() => installedPlugins(uproject));
Future<List<String>> _pluginToProject(
  VaultEntry e,
  String uproject,
  bool replaceForeign,
) => Isolate.run(
  () => installPluginToProject(e, uproject, replaceForeign: replaceForeign),
);
Future<AssetPackPlan> _plan(VaultEntry e, String uproject) =>
    Isolate.run(() => planAssetPack(e, uproject));
Future<AssetPackPlan> _pack(VaultEntry e, String uproject, bool overwrite) =>
    Isolate.run(() => installAssetPack(e, uproject, overwrite: overwrite));
Future<List<String>> _pluginToEngine(VaultEntry e, String root) =>
    Isolate.run(() => installPluginToEngine(e, root));
Future<List<String>> _create(VaultEntry e, String dir) =>
    Isolate.run(() => createProject(e, dir));
