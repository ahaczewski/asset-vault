import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'versions.dart';

/// An Unreal project, read from its `.uproject` file.
class UProject {
  UProject(this.path, this.engineAssociation);

  /// The `.uproject` file.
  final String path;

  /// Raw `EngineAssociation`: `5.4` for launcher engines, a GUID or empty
  /// for source builds.
  final String engineAssociation;

  String get name => p.basenameWithoutExtension(path);
  String get dir => p.dirname(path);

  /// `UE_5.4`, or null when the project uses a source build or an unknown
  /// engine: ask the user which version to use.
  String? get engineVersion => normalizeEngineVersion(engineAssociation);
}

/// Reads the `.uproject` at [path]. Throws [FileSystemException] when it is
/// missing and [FormatException] when it is not a JSON object.
Future<UProject> readUProject(String path) async {
  final j = jsonDecode(await File(path).readAsString());
  if (j is! Map) throw FormatException('not a .uproject: $path');
  final assoc = j['EngineAssociation'];
  return UProject(path, assoc is String ? assoc : '');
}

/// A launcher-installed engine.
class InstalledEngine {
  InstalledEngine(this.location, this.version, this.appVersion);

  /// Engine root, containing `Engine/`.
  final String location;

  /// `UE_5.4`.
  final String version;

  /// Full build string, e.g. `5.7.4-51494982+++UE5+Release-5.7-Mac`.
  final String appVersion;
}

/// Path of EGL's `LauncherInstalled.dat`: `%ProgramData%` on Windows,
/// `~/Library/Application Support` on macOS.
String launcherInstalledPath({
  Map<String, String>? environment,
  bool? windows,
}) {
  final env = environment ?? Platform.environment;
  const tail = ['Epic', 'UnrealEngineLauncher', 'LauncherInstalled.dat'];
  if (windows ?? Platform.isWindows) {
    return p.windows.joinAll([
      env['ProgramData'] ?? env['PROGRAMDATA'] ?? r'C:\ProgramData',
      ...tail,
    ]);
  }
  return p.posix.joinAll([
    env['HOME'] ?? '',
    'Library',
    'Application Support',
    ...tail,
  ]);
}

/// Engines the Epic launcher installed, sorted by version, read from
/// [datPath] (default [launcherInstalledPath]). Plugin entries in the same
/// file are skipped. Empty when the file is missing or unreadable.
Future<List<InstalledEngine>> installedEngines({String? datPath}) async {
  final Object? j;
  try {
    j = jsonDecode(
      await File(datPath ?? launcherInstalledPath()).readAsString(),
    );
  } on Object {
    return [];
  }
  final list = j is Map ? j['InstallationList'] : null;
  final out = <InstalledEngine>[];
  for (final e in list is List ? list : const []) {
    if (e is! Map) continue;
    final name = e['AppName'], loc = e['InstallLocation'];
    if (name is! String || loc is! String) continue;
    if (!RegExp(r'^UE_\d+\.\d+$').hasMatch(name)) continue;
    out.add(InstalledEngine(loc, name, e['AppVersion'] as String? ?? ''));
  }
  out.sort((a, b) => compareEngineVersions(a.version, b.version));
  return out;
}
