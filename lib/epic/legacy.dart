import 'fab.dart';

/// Joins one account's raw Fab library [fab] with its legacy Marketplace
/// content [legacy] (from [FabClient.fetchLegacyLibrary]) into raw library
/// results in the Fab shape, so the rest of the app treats both alike.
///
/// Per legacy catalog item, only app names that are no artifact of [fab]
/// are used. When the item's app names are artifacts of exactly one Fab
/// asset of [fab] or [others] (the other accounts' raw Fab libraries), its
/// extra versions are added to that asset: to this account's entry, or to a
/// copy of another account's entry holding only them, so the asset stays one
/// grid entry. Otherwise the item becomes its own asset `ue/<catalogItemId>`
/// with `source: "legacy"`. Legacy versions carry `source: "legacy"`,
/// `namespace` and `catalogItemId` for [FabClient.requestDownload]. [fab]
/// and [others] are not modified.
List<Map<String, dynamic>> withLegacy(
  List<Map<String, dynamic>> fab,
  Map<String, dynamic>? legacy, {
  List<Map<String, dynamic>> others = const [],
}) {
  final assets = legacy?['assets'];
  if (assets is! List || assets.isEmpty) return fab;
  final catalog = legacy!['catalog'] is Map ? legacy['catalog'] as Map : {};

  // Artifact -> asset keys over all accounts, and each own key's first
  // entry: the library can list one asset twice, and mergeLibrary later
  // unions their versions.
  final owner = <String, Set<String>>{};
  final own = <String>{};
  final firstOf = <String, int>{};
  for (var i = 0; i < fab.length; i++) {
    final item = LibraryItem.fromJson(fab[i]);
    firstOf.putIfAbsent(item.key, () => i);
    for (final v in item.projectVersions) {
      (owner[v.artifactId] ??= {}).add(item.key);
      own.add(v.artifactId);
    }
  }
  final elsewhere = <String, Map<String, dynamic>>{};
  for (final raw in others) {
    final item = LibraryItem.fromJson(raw);
    if (item.isEngine) continue;
    elsewhere.putIfAbsent(item.key, () => raw);
    for (final v in item.projectVersions) {
      (owner[v.artifactId] ??= {}).add(item.key);
    }
  }
  final byItem = <String, Map<String, String>>{};
  for (final a in assets.whereType<Map>()) {
    final id = a['catalogItemId'], app = a['appName'];
    if (id is! String || app is! String) continue;
    (byItem[id] ??= {})[app] = a['buildVersion'] as String? ?? '';
  }

  final out = [...fab];
  final extra = <int, List<Map<String, dynamic>>>{};
  for (final MapEntry(key: id, value: builds) in byItem.entries) {
    final missing = {
      for (final e in builds.entries)
        if (!own.contains(e.key)) e.key: e.value,
    };
    if (missing.isEmpty) continue;
    final c = catalog[id] is Map<String, dynamic>
        ? catalog[id] as Map<String, dynamic>
        : const <String, dynamic>{};
    final versions = _versions(id, missing, c);
    final fabOwners = {for (final app in builds.keys) ...?owner[app]};
    if (fabOwners.length == 1) {
      final key = fabOwners.single;
      final i = firstOf[key] ??= out.length;
      if (i == out.length) out.add({...elsewhere[key]!, 'projectVersions': []});
      (extra[i] ??= []).addAll(versions);
    } else {
      out.add(_item(id, c, versions));
    }
  }
  for (final MapEntry(key: i, value: versions) in extra.entries) {
    out[i] = {
      ...out[i],
      'projectVersions': [...?out[i]['projectVersions'] as List?, ...versions],
    };
  }
  return out;
}

List<Map<String, dynamic>> _versions(
  String catalogItemId,
  Map<String, String> builds,
  Map<String, dynamic> catalog,
) {
  final releases = {
    for (final r in _list(catalog['releaseInfo']))
      if (r is Map && r['appId'] is String) r['appId'] as String: r,
  };
  return [
    for (final MapEntry(key: app, value: build) in builds.entries)
      {
        'artifactId': app,
        'engineVersions': releases[app] == null
            ? [?_engineOfBuild(build)]
            : [
                for (final e in _list(releases[app]!['compatibleApps']))
                  if (e is String && e.startsWith('UE_')) e,
              ],
        'targetPlatforms': releases[app] == null
            ? ['Windows']
            : [
                for (final p in const ['Windows', 'Mac'])
                  if (_list(releases[app]!['platform']).contains(p)) p,
              ],
        'buildVersions': [
          if (build.isNotEmpty) {'platform': 'Windows', 'buildVersion': build},
        ],
        'source': 'legacy',
        'namespace': 'ue',
        'catalogItemId': catalogItemId,
      },
  ];
}

Map<String, dynamic> _item(
  String id,
  Map<String, dynamic> c,
  List<Map<String, dynamic>> versions,
) {
  final paths = [
    for (final x in _list(c['categories']))
      if (x is Map && x['path'] is String) x['path'] as String,
  ];
  bool top(String s) => paths.any((p) => p.split('/').first == s);
  return {
    'assetNamespace': 'ue',
    'assetId': id,
    'title': c['title'] as String? ?? versions.first['artifactId'],
    'description': c['longDescription'] ?? c['description'],
    'seller': c['developer'],
    'distributionMethod': top('plugins')
        ? 'CODE_PLUGIN'
        : top('projects')
        ? 'COMPLETE_PROJECT'
        : top('assets')
        ? 'ASSET_PACK'
        : null,
    'categories': [
      for (final p in paths)
        if (p.contains('/') && !p.endsWith('/'))
          {'name': _label(p.split('/').last)},
    ],
    'images': [
      for (final i in _list(c['keyImages']))
        if (i is Map && i['url'] is String)
          {
            'type': i['type'],
            'url': i['url'],
            'width': '${i['width']}',
            'height': '${i['height']}',
            'uploadedDate': i['uploadedDate'],
          },
    ],
    'projectVersions': versions,
    'source': 'legacy',
  };
}

String _label(String segment) => segment == 'fx'
    ? 'FX'
    : segment == '2d'
    ? '2D'
    : '${segment[0].toUpperCase()}${segment.substring(1)}';

/// `4.21.0-6954822+++...` -> `UE_4.21`.
String? _engineOfBuild(String build) {
  final m = RegExp(r'^(\d+)\.(\d+)').firstMatch(build);
  return m == null ? null : 'UE_${m[1]}.${m[2]}';
}

List<Object?> _list(Object? v) => v is List ? v : const [];
