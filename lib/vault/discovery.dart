import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'versions.dart';

/// An Unreal project, read from its `.uproject` file.
class UProject {
  UProject(this.path, this.engineAssociation, this.engineVersion);

  /// The `.uproject` file.
  final String path;

  /// Raw `EngineAssociation`: `5.4` for launcher engines, a GUID or empty
  /// for source builds.
  final String engineAssociation;

  String get name => p.basenameWithoutExtension(path);
  String get dir => p.dirname(path);

  /// `UE_5.4`, or null when the engine could not be found (a source build
  /// registered on another machine, say): ask the user which version to use.
  final String? engineVersion;
}

/// Reads the `.uproject` at [path]. Throws [FileSystemException] when it is
/// missing and [FormatException] when it is not a JSON object.
///
/// The engine version comes from `EngineAssociation` when that is a version;
/// from the engine tree the project sits in (its own folder or one above)
/// when it is empty; else from the source build registered under that name
/// in [builds] (default [registeredBuilds]).
Future<UProject> readUProject(
  String path, {
  Map<String, String>? builds,
}) async {
  final j = jsonDecode(await File(path).readAsString());
  if (j is! Map) throw FormatException('not a .uproject: $path');
  final a = j['EngineAssociation'];
  final assoc = a is String ? a : '';
  var version = normalizeEngineVersion(assoc);
  if (version == null && assoc.isEmpty) {
    var dir = p.dirname(p.absolute(path));
    for (;;) {
      version = await engineVersionAt(dir);
      final up = p.dirname(dir);
      if (version != null || up == dir) break;
      dir = up;
    }
  } else if (version == null) {
    final root = (builds ?? registeredBuilds())[assoc];
    if (root != null) version = await engineVersionAt(root);
  }
  return UProject(path, assoc, version);
}

/// `UE_5.4` of the engine whose root (the folder holding `Engine/`) is
/// [root], read from its `Engine/Build/Build.version`; null when there is no
/// readable engine there.
Future<String?> engineVersionAt(String root) async {
  try {
    final j = jsonDecode(
      await File(
        p.join(root, 'Engine', 'Build', 'Build.version'),
      ).readAsString(),
    );
    if (j case {
      'MajorVersion': final int major,
      'MinorVersion': final int minor,
    }) {
      return 'UE_$major.$minor';
    }
  } on Object {
    // No engine here.
  }
  return null;
}

/// Source builds registered on this machine, engine root by the identifier
/// a `.uproject` names in `EngineAssociation` (a GUID or a custom name): the
/// string values of `HKCU\Software\Epic Games\Unreal Engine\Builds`. Empty
/// when there are none and off Windows.
Map<String, String> registeredBuilds() {
  if (!Platform.isWindows) return {};
  final kernel32 = DynamicLibrary.open('kernel32.dll');
  final advapi32 = DynamicLibrary.open('advapi32.dll');
  final alloc = kernel32
      .lookupFunction<
        Pointer<Void> Function(Uint32, IntPtr),
        Pointer<Void> Function(int, int)
      >('LocalAlloc');
  final free = kernel32
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)
      >('LocalFree');
  final open = advapi32
      .lookupFunction<
        Int32 Function(
          IntPtr,
          Pointer<Uint16>,
          Uint32,
          Uint32,
          Pointer<IntPtr>,
        ),
        int Function(int, Pointer<Uint16>, int, int, Pointer<IntPtr>)
      >('RegOpenKeyExW');
  final enumValue = advapi32
      .lookupFunction<
        Int32 Function(
          IntPtr,
          Uint32,
          Pointer<Uint16>,
          Pointer<Uint32>,
          Pointer<Void>,
          Pointer<Uint32>,
          Pointer<Uint16>,
          Pointer<Uint32>,
        ),
        int Function(
          int,
          int,
          Pointer<Uint16>,
          Pointer<Uint32>,
          Pointer<Void>,
          Pointer<Uint32>,
          Pointer<Uint16>,
          Pointer<Uint32>,
        )
      >('RegEnumValueW');
  final close = advapi32
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('RegCloseKey');

  // shortcut: names and paths longer than 1023 characters are skipped, retry
  // with larger buffers on ERROR_MORE_DATA once somebody has such a path.
  const chars = 1024;
  final mem = alloc(0x40, 24 + 4 * chars); // LPTR: zeroed
  if (mem == nullptr) return {};
  final key = mem.cast<IntPtr>();
  final nameLen = Pointer<Uint32>.fromAddress(mem.address + 8);
  final type = Pointer<Uint32>.fromAddress(mem.address + 12);
  final dataLen = Pointer<Uint32>.fromAddress(mem.address + 16);
  final name = Pointer<Uint16>.fromAddress(mem.address + 24);
  final data = Pointer<Uint16>.fromAddress(mem.address + 24 + 2 * chars);
  final out = <String, String>{};
  try {
    const subkey = r'Software\Epic Games\Unreal Engine\Builds';
    name.asTypedList(chars).setAll(0, [...subkey.codeUnits, 0]);
    const hkcu = -0x7FFFFFFF, keyRead = 0x20019;
    if (open(hkcu, name, 0, keyRead, key) != 0) return {};
    try {
      for (var i = 0; ; i++) {
        nameLen.value = chars;
        dataLen.value = 2 * chars;
        final status = enumValue(
          key.value,
          i,
          name,
          nameLen,
          nullptr,
          type,
          data,
          dataLen,
        );
        const moreData = 234, regSz = 1;
        if (status == moreData) continue;
        if (status != 0) break; // ERROR_NO_MORE_ITEMS
        if (type.value != regSz) continue;
        final root = String.fromCharCodes(
          data.asTypedList(dataLen.value ~/ 2).takeWhile((c) => c != 0),
        );
        if (root.isEmpty) continue;
        out[String.fromCharCodes(name.asTypedList(nameLen.value))] = p
            .normalize(root);
      }
    } finally {
      close(key.value);
    }
  } finally {
    free(mem);
  }
  return out;
}

/// An engine on this machine: launcher-installed or a registered source
/// build.
class InstalledEngine {
  InstalledEngine(this.location, this.version, this.appVersion);

  /// Engine root, containing `Engine/`.
  final String location;

  /// `UE_5.4`.
  final String version;

  /// Full build string, e.g. `5.7.4-51494982+++UE5+Release-5.7-Mac`; empty
  /// for source builds.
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

/// Engines on this machine, sorted by version: the ones the Epic launcher
/// installed, read from [datPath] (default [launcherInstalledPath], plugin
/// entries in the same file are skipped, as is a missing or unreadable
/// file), then the source builds in [builds] (default [registeredBuilds])
/// whose folder still holds an engine.
Future<List<InstalledEngine>> installedEngines({
  String? datPath,
  Map<String, String>? builds,
}) async {
  Object? j;
  try {
    j = jsonDecode(
      await File(datPath ?? launcherInstalledPath()).readAsString(),
    );
  } on Object {
    // No launcher on this machine.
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
  for (final root in (builds ?? registeredBuilds()).values.toSet()) {
    final version = await engineVersionAt(root);
    if (version != null) out.add(InstalledEngine(root, version, ''));
  }
  out.sort((a, b) => compareEngineVersions(a.version, b.version));
  return out;
}
