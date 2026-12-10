import 'dart:io';

import 'package:asset_vault/epic/epic.dart';

final _engineRe = RegExp(
  r'^(?:UE_?)?(\d+)\.(\d+)(?:\.\d+)?$',
  caseSensitive: false,
);

/// `UE_5.4` for `UE_5.4`, `UE5.4`, `5.4` or `5.4.2`; null for anything else
/// (a GUID or empty `EngineAssociation` of a source build, garbage).
String? normalizeEngineVersion(String input) {
  final m = _engineRe.firstMatch(input.trim());
  return m == null ? null : 'UE_${int.parse(m[1]!)}.${int.parse(m[2]!)}';
}

/// Orders engine versions numerically (`UE_5.10` after `UE_5.9`);
/// unparseable ones (`UE_5.0EA`) sort first, by text.
int compareEngineVersions(String a, String b) {
  final x = _parts(a), y = _parts(b);
  if (x == null || y == null) {
    return x != null ? 1 : (y != null ? -1 : a.compareTo(b));
  }
  return x.$1 != y.$1 ? x.$1 - y.$1 : x.$2 - y.$2;
}

(int, int)? _parts(String v) {
  final n = normalizeEngineVersion(v);
  if (n == null) return null;
  final s = n.substring(3).split('.');
  return (int.parse(s[0]), int.parse(s[1]));
}

/// Sorted, de-duplicated union of the engine versions of [item]'s artifacts,
/// e.g. `[UE_4.27, UE_5.3, UE_5.10]`; versions [normalizeEngineVersion]
/// cannot read (`UE_5.0EA`) are left out.
List<String> engineVersionsOf(LibraryItem item) => {
  for (final v in item.projectVersions)
    for (final e in v.engineVersions)
      if (_parts(e) != null) e,
}.toList()..sort(compareEngineVersions);

/// Whether [item] is a code plugin by its library `distributionMethod`.
bool isCodePlugin(LibraryItem item) =>
    item.distributionMethod?.toLowerCase().contains('plugin') ?? false;

/// The artifact of [item] to use for [engine] (any form accepted by
/// [normalizeEngineVersion]).
///
/// An artifact listing the version wins (`exact: true`). Otherwise, for
/// anything but code plugins, the artifact with the nearest lower version
/// (`exact: false`, [ArtifactChoice.engineVersion] says which); code plugin
/// binaries are tied to one engine version, so they get null. Null also when
/// [engine] cannot be parsed or nothing fits.
ArtifactChoice? pickArtifact(LibraryItem item, String engine) {
  final want = normalizeEngineVersion(engine);
  if (want == null) return null;
  ArtifactChoice? best;
  for (final v in item.projectVersions) {
    for (final e in v.engineVersions) {
      if (normalizeEngineVersion(e) == want) return ArtifactChoice(v, e, true);
      if (isCodePlugin(item) || compareEngineVersions(e, want) > 0) continue;
      if (_parts(e) == null) continue;
      if (best == null || compareEngineVersions(e, best.engineVersion) > 0) {
        best = ArtifactChoice(v, e, false);
      }
    }
  }
  return best;
}

/// Result of [pickArtifact].
class ArtifactChoice {
  ArtifactChoice(this.version, this.engineVersion, this.exact);

  final ProjectVersion version;

  /// The artifact's engine version that matched, as the library spells it.
  final String engineVersion;

  /// False when an asset pack for a lower engine version was chosen.
  final bool exact;
}

/// `Mac` on macOS, else `Windows`, in Fab's `targetPlatforms` spelling.
String get hostPlatform => Platform.isMacOS ? 'Mac' : 'Windows';

/// Platform to request for [version]: [host] (default [hostPlatform]) when
/// listed, else the first listed one (asset packs are often listed for
/// Windows only but are platform neutral), else [host].
String pickPlatform(ProjectVersion version, {String? host}) {
  final h = host ?? hostPlatform;
  final targets = version.targetPlatforms;
  return targets.contains(h) || targets.isEmpty ? h : targets.first;
}
