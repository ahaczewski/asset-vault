import 'dart:convert';
import 'dart:io';

import 'package:asset_vault/epic/epic.dart';
import 'package:path/path.dart' as p;

/// `<dataDir>/settings.json`. Keys this class does not know (UI prefs) are
/// kept in [json] and written back unchanged by [save].
class Settings {
  Settings._(this.file, this.json, this._defaultVault);

  /// Reads `<dataDir>/settings.json`; a missing or unreadable file gives
  /// defaults. An unreadable file is copied to `settings.json.bad` first and
  /// [loadError] says so; when even that fails, [save] never writes. Never
  /// writes `settings.json`.
  ///
  /// The default vault is `~/AssetVault` (`%USERPROFILE%\AssetVault` on Windows)
  /// so large downloads stay out of the hidden app-support folder, except
  /// when `ASSET_VAULT_DATA` is set (tests, portable setups): then it is
  /// `<dataDir>/vault`.
  /// [windows] defaults to the host OS.
  static Future<Settings> load({
    Map<String, String>? environment,
    bool? windows,
  }) async {
    final env = environment ?? Platform.environment;
    final win = windows ?? Platform.isWindows;
    final dir = dataDir(environment: env, windows: win);
    final home = win ? env['USERPROFILE'] : env['HOME'];
    final custom = (env['ASSET_VAULT_DATA'] ?? '').isNotEmpty;
    final defaultVault = custom || home == null
        ? p.join(dir, 'vault')
        : p.join(home, 'AssetVault');
    final file = File(p.join(dir, 'settings.json'));
    Map<String, dynamic> json = {};
    String? error;
    var writable = true;
    if (await file.exists()) {
      try {
        json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      } on Object catch (e) {
        error = 'settings.json could not be read ($e)';
        try {
          await file.copy('${file.path}.bad');
          error = '$error; kept as settings.json.bad, using defaults.';
        } on Object catch (e) {
          writable = false;
          error = '$error; backup failed ($e), settings will not be saved.';
        }
      }
    }
    return Settings._(file, json, defaultVault)
      ..loadError = error
      .._writable = writable;
  }

  final File file;
  final Map<String, dynamic> json;
  final String _defaultVault;

  /// Why `settings.json` could not be read; null when it was or is missing.
  String? loadError;
  bool _writable = true;

  /// Vault directory (may not exist yet).
  String get vaultPath => json['vaultPath'] as String? ?? _defaultVault;
  set vaultPath(String v) => json['vaultPath'] = v;

  /// Known `.uproject` paths, in the order added.
  List<String> get projects => [
    for (final x in json['projects'] as List? ?? const [])
      if (x is String) x,
  ];

  /// Adds [uprojectPath] (made absolute) unless it is already known.
  void addProject(String uprojectPath) {
    final path = p.normalize(p.absolute(uprojectPath));
    if (!projects.contains(path)) json['projects'] = [...projects, path];
  }

  void removeProject(String uprojectPath) => json['projects'] = [
    for (final x in projects)
      if (x != p.normalize(p.absolute(uprojectPath))) x,
  ];

  /// Writes the file atomically. Saves run one after another (they share a
  /// temp file name); a failed save does not stop later ones.
  Future<void> save() => _saving = _saving
      .catchError((_) {})
      .then((_) => _writable ? writeJsonAtomic(file.path, json) : null);
  Future<void> _saving = Future.value();
}
