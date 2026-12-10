import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'auth.dart';
import 'common.dart';
import 'manifest.dart';

/// One entry of the Fab library (`results[]` of the library endpoint).
/// Tolerates nulls everywhere; [json] keeps the raw object for caching.
class LibraryItem {
  LibraryItem._(this.json, this.projectVersions);

  /// Parses one raw library result.
  factory LibraryItem.fromJson(Map<String, dynamic> json) =>
      LibraryItem._(json, [
        for (final v in _list(json['projectVersions']))
          ProjectVersion._(v as Map<String, dynamic>),
      ]);

  final Map<String, dynamic> json;
  final List<ProjectVersion> projectVersions;

  String get assetNamespace => json['assetNamespace'] as String? ?? '';
  String get assetId => json['assetId'] as String? ?? '';

  /// Asset identity across accounts: `<assetNamespace>/<assetId>`.
  String get key => '$assetNamespace/$assetId';
  String get title => json['title'] as String? ?? '';
  String? get description => json['description'] as String?;
  String? get seller => json['seller'] as String?;

  /// E.g. `ASSET_PACK`, `CODE_PLUGIN`, `COMPLETE_PROJECT`, `ENGINE`.
  String? get distributionMethod => json['distributionMethod'] as String?;
  String? get listingType => json['listingType'] as String?;
  String? get source => json['source'] as String?;

  /// Built by [withLegacy] from an old Marketplace catalog item that the Fab
  /// library does not list; it has no Fab listing ([url] is null).
  bool get isLegacy => source == 'legacy';

  /// Fab listing page URL.
  String? get url => json['url'] as String?;
  bool get isEngine => distributionMethod?.toUpperCase() == 'ENGINE';
  List<String> get categories => [
    for (final c in _list(json['categories']))
      if (c is Map && c['name'] is String) c['name'] as String,
  ];
  List<FabImage> get images => [
    for (final i in _list(json['images']))
      if (i is Map<String, dynamic> && i['url'] is String) FabImage._(i),
  ];

  DateTime? get _newestImage => images
      .map((i) => i.uploadedDate)
      .whereType<DateTime>()
      .fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
}

/// One downloadable artifact of a [LibraryItem].
class ProjectVersion {
  ProjectVersion._(this.json);

  final Map<String, dynamic> json;

  String get artifactId => json['artifactId'] as String? ?? '';

  /// E.g. `UE_5.3`.
  List<String> get engineVersions => _strings(json['engineVersions']);

  /// `Windows` and/or `Mac`; pass one as the manifest `platform`.
  List<String> get targetPlatforms => _strings(json['targetPlatforms']);

  /// Downloaded through the launcher's legacy manifest call
  /// ([FabClient.requestLegacyManifest]) instead of Fab's.
  bool get isLegacy => json['source'] == 'legacy';

  /// Legacy versions only: the catalog item and namespace to request.
  String? get catalogItemId => json['catalogItemId'] as String?;
  String? get namespace => json['namespace'] as String?;

  /// Platform -> build version string.
  Map<String, String> get buildVersions => {
    for (final b in _list(json['buildVersions']))
      if (b is Map && b['platform'] is String && b['buildVersion'] is String)
        b['platform'] as String: b['buildVersion'] as String,
  };
}

class FabImage {
  FabImage._(this.json);

  final Map<String, dynamic> json;

  String get url => json['url'] as String;

  /// `Featured` or `Thumbnail`.
  String? get type => json['type'] as String?;
  int? get width => int.tryParse('${json['width']}');
  int? get height => int.tryParse('${json['height']}');
  DateTime? get uploadedDate =>
      DateTime.tryParse(json['uploadedDate'] as String? ?? '');
}

/// Drops engine entries and merges duplicates by [LibraryItem.key]: keeps the
/// entry with the newest image upload and unions `projectVersions` by
/// `artifactId`. Order follows the first occurrence of each key.
List<LibraryItem> mergeLibrary(Iterable<LibraryItem> items) {
  final byKey = <String, LibraryItem>{};
  for (final item in items) {
    if (item.isEngine) continue;
    final old = byKey[item.key];
    if (old == null) {
      byKey[item.key] = item;
      continue;
    }
    final oldDate = old._newestImage, newDate = item._newestImage;
    final keepNew =
        newDate != null && (oldDate == null || newDate.isAfter(oldDate));
    final keep = keepNew ? item : old, other = keepNew ? old : item;
    final ids = keep.projectVersions.map((v) => v.artifactId).toSet();
    byKey[item.key] = LibraryItem._(keep.json, [
      ...keep.projectVersions,
      ...other.projectVersions.where((v) => ids.add(v.artifactId)),
    ]);
  }
  return byKey.values.toList();
}

/// A build's download locations, from [FabClient.requestManifest]. Signed
/// URLs expire within minutes: fetch the manifest right away.
class DownloadInfo {
  DownloadInfo(
    this.artifactId,
    this.buildVersion,
    this.manifestHash,
    this.manifestUrls,
    this.baseUrls,
  );

  final String artifactId;
  final String buildVersion;

  /// SHA-1 hex of the manifest file.
  final String manifestHash;

  /// Signed manifest URLs, still valid for at least a minute, in server order.
  final List<Uri> manifestUrls;

  /// `distributionPointBaseUrls`, unsigned chunk bases.
  final List<Uri> baseUrls;
}

/// A downloaded and verified manifest.
class FetchedManifest {
  FetchedManifest(this.bytes, this.manifest, this.chunkBases);

  /// Raw manifest bytes as served (SHA-1 matches `manifestHash`).
  final Uint8List bytes;
  final Manifest manifest;

  /// Chunk base URLs for [download], best first. Each carries the query
  /// (CDN token) of its manifest URL, if any.
  final List<Uri> chunkBases;
}

/// Fab and Epic launcher API client over the accounts in an [AccountStore].
class FabClient {
  /// [base] (one host standing in for Fab, the launcher and the catalog
  /// service) and [retryDelays] are overridable for tests.
  FabClient(
    this.accounts, {
    http.Client? client,
    Uri? base,
    this.retryDelays = defaultRetryDelays,
  }) : _client = client ?? http.Client(),
       _base = base ?? Uri.parse('https://www.fab.com'),
       _launcher =
           base ??
           Uri.parse('https://launcher-public-service-prod06.ol.epicgames.com'),
       _catalog =
           base ??
           Uri.parse('https://catalog-public-service-prod06.ol.epicgames.com');

  final AccountStore accounts;
  final List<Duration> retryDelays;
  final http.Client _client;
  final Uri _base;
  final Uri _launcher;
  final Uri _catalog;

  /// All raw library results of [accountId], every page, engines and
  /// duplicates included (wrap with [LibraryItem.fromJson] + [mergeLibrary]).
  /// Throws [EpicApiException] on HTTP errors after retries, [StateError]
  /// when the server repeats a cursor.
  Future<List<Map<String, dynamic>>> fetchLibrary(String accountId) async {
    final out = <Map<String, dynamic>>[];
    final seen = <String>{};
    String? cursor;
    do {
      final uri = _base.replace(
        path: '/e/accounts/$accountId/ue/library',
        queryParameters: {'count': '100', 'cursor': ?cursor},
      );
      final j =
          await _send(accountId, () async => http.Request('GET', uri))
              as Map<String, dynamic>;
      out.addAll(_list(j['results']).cast<Map<String, dynamic>>());
      cursor = (j['cursors'] as Map?)?['next'] as String?;
      if (cursor != null && cursor.isNotEmpty && !seen.add(cursor)) {
        throw StateError('Fab library repeated cursor; stopping');
      }
    } while (cursor != null && cursor.isNotEmpty);
    return out;
  }

  /// The account's old Marketplace content that [withLegacy] needs, as
  /// `{"assets": [...], "catalog": {catalogItemId: item}}`: launcher assets
  /// in namespace `ue` (engines dropped) of every catalog item that has an
  /// app name no artifact of [fabLibrary] (raw results of [fetchLibrary])
  /// has, and the catalog metadata of those items. Throws
  /// [EpicApiException] on HTTP errors after retries.
  Future<Map<String, dynamic>> fetchLegacyLibrary(
    String accountId, {
    List<Map<String, dynamic>> fabLibrary = const [],
  }) async {
    final fabArtifacts = {
      for (final r in fabLibrary)
        for (final v in LibraryItem.fromJson(r).projectVersions) v.artifactId,
    };
    final all = await _send(
      accountId,
      () async => http.Request(
        'GET',
        _launcher.replace(
          path: '/launcher/api/public/assets/Windows',
          queryParameters: {'label': 'Live'},
        ),
      ),
    );
    final ue = [
      for (final a in _list(all))
        if (a is Map<String, dynamic> &&
            a['namespace'] == 'ue' &&
            a['catalogItemId'] is String &&
            a['appName'] is String &&
            !(a['appName'] as String).startsWith('UE_'))
          a,
    ];
    final wanted = {
      for (final a in ue)
        if (!fabArtifacts.contains(a['appName'])) a['catalogItemId'] as String,
    };
    final catalog = <String, dynamic>{};
    for (var i = 0; i < wanted.length; i += 50) {
      final batch = wanted.skip(i).take(50);
      final j = await _send(
        accountId,
        () async =>
            http.Request(
                'POST',
                _catalog.replace(
                  path: '/catalog/api/shared/bulk/items',
                  queryParameters: {
                    'includeDLCDetails': 'false',
                    'includeMainGameDetails': 'false',
                    'country': 'US',
                    'locale': 'en',
                  },
                ),
              )
              ..headers['Content-Type'] = 'application/x-www-form-urlencoded'
              ..body = batch
                  .map((id) => 'id=${Uri.encodeQueryComponent(id)}')
                  .join('&'),
      );
      if (j is Map) {
        for (final MapEntry(:key, :value) in j.entries) {
          if (value is Map<String, dynamic>) catalog['$key'] = _slim(value);
        }
      }
    }
    return {
      'assets': [
        for (final a in ue)
          if (wanted.contains(a['catalogItemId'])) a,
      ],
      'catalog': catalog,
    };
  }

  /// Asks the launcher where to download [appName] of the legacy catalog
  /// item [catalogItemId] for [platform]. Throws [EpicApiException]: 404
  /// `download_info_not_found` when no build exists for the platform, 403
  /// `missing_permission` when Epic no longer hands it out.
  Future<DownloadInfo> requestLegacyManifest(
    String accountId, {
    required String namespace,
    required String catalogItemId,
    required String appName,
    String platform = 'Windows',
  }) async {
    final path = [
      ...'launcher/api/public/assets/v2/platform'.split('/'),
      platform,
      'namespace',
      namespace,
      'catalogItem',
      catalogItemId,
      'app',
      appName,
      'label',
      'Live',
    ];
    final j = await _send(
      accountId,
      () async => http.Request('GET', _launcher.replace(pathSegments: path)),
    );
    final elements = _list((j as Map?)?['elements']);
    final e = elements.whereType<Map>().firstOrNull;
    if (e == null) throw StateError('no download info for $appName');
    return DownloadInfo(
      e['appName'] as String? ?? appName,
      e['buildVersion'] as String? ?? '',
      (e['hash'] as String? ?? '').toLowerCase(),
      [
        for (final m in _list(e['manifests']))
          if (m is Map && m['uri'] is String)
            _withQuery(Uri.parse(m['uri'] as String), _list(m['queryParams'])),
      ],
      const [],
    );
  }

  /// Where to download [version] of [item]: the launcher's legacy call for
  /// [ProjectVersion.isLegacy] versions, else Fab's. The one place that
  /// tells the two apart.
  Future<DownloadInfo> requestDownload(
    String accountId,
    LibraryItem item,
    ProjectVersion version, {
    String platform = 'Windows',
  }) => version.isLegacy
      ? requestLegacyManifest(
          accountId,
          namespace: version.namespace ?? 'ue',
          catalogItemId: version.catalogItemId ?? item.assetId,
          appName: version.artifactId,
          platform: platform,
        )
      : requestManifest(
          accountId,
          assetNamespace: item.assetNamespace,
          assetId: item.assetId,
          artifactId: version.artifactId,
          platform: platform,
        );

  /// Asks Fab where to download [artifactId] of asset
  /// [assetNamespace]/[assetId] for [platform] (`Windows` or `Mac`).
  /// Throws [EpicApiException] on HTTP errors after retries.
  Future<DownloadInfo> requestManifest(
    String accountId, {
    required String assetNamespace,
    required String assetId,
    required String artifactId,
    String platform = 'Windows',
  }) async {
    final uri = _base.replace(
      path: '/e/artifacts/${Uri.encodeComponent(artifactId)}/manifest',
    );
    final j =
        await _send(
              accountId,
              () async => http.Request('POST', uri)
                ..headers['Content-Type'] = 'application/json'
                ..body = jsonEncode({
                  'item_id': assetId,
                  'namespace': assetNamespace,
                  'platform': platform,
                }),
            )
            as Map<String, dynamic>;
    final infos = _list(j['downloadInfo']).cast<Map<String, dynamic>>();
    if (infos.isEmpty) throw StateError('no downloadInfo for $artifactId');
    final info = infos.firstWhere(
      (i) => i['artifactId'] == artifactId,
      orElse: () => infos.first,
    );
    final soon = DateTime.now().add(const Duration(minutes: 1));
    return DownloadInfo(
      info['artifactId'] as String? ?? artifactId,
      info['buildVersion'] as String? ?? '',
      (info['manifestHash'] as String? ?? '').toLowerCase(),
      [
        for (final d in _list(info['distributionPoints']))
          if (d is Map && d['manifestUrl'] is String)
            if (DateTime.tryParse(
                  d['signatureExpiration'] as String? ?? '',
                )?.isAfter(soon) ??
                true)
              Uri.parse(d['manifestUrl'] as String),
      ],
      [
        for (final b in _list(info['distributionPointBaseUrls']))
          if (b is String) Uri.parse(b),
      ],
    );
  }

  /// Downloads the manifest of [info] from the first CDN that serves bytes
  /// matching `manifestHash`, and parses it. Sends no Epic credentials.
  /// Throws [StateError] when no CDN delivers a valid manifest and
  /// [FormatException] when the verified manifest cannot be parsed.
  Future<FetchedManifest> fetchManifest(DownloadInfo info) async {
    final errors = <String>[];
    for (final url in info.manifestUrls) {
      final http.Response r;
      try {
        r = await _client.get(url, headers: {'User-Agent': launcherUserAgent});
      } on Exception catch (e) {
        errors.add('${url.host}: ${describeHttpError(e)}');
        continue;
      }
      if (r.statusCode != 200) {
        errors.add('${url.host}: HTTP ${r.statusCode}');
        continue;
      }
      if (sha1.convert(r.bodyBytes).toString() != info.manifestHash) {
        errors.add('${url.host}: SHA-1 mismatch');
        continue;
      }
      return FetchedManifest(
        r.bodyBytes,
        Manifest.parse(r.bodyBytes),
        _chunkBases(info, url),
      );
    }
    throw StateError('no CDN served the manifest: ${errors.join('; ')}');
  }

  List<Uri> _chunkBases(DownloadInfo info, Uri winner) {
    Uri baseOf(Uri m) {
      final segs = m.pathSegments;
      return Uri(
        scheme: m.scheme,
        host: m.host,
        port: m.hasPort ? m.port : null,
        pathSegments: segs.take(segs.length - 1),
        query: m.hasQuery ? m.query : null,
      );
    }

    String strip(Uri u) {
      final path = u.path.endsWith('/')
          ? u.path.substring(0, u.path.length - 1)
          : u.path;
      return '${u.scheme}://${u.authority}$path';
    }

    final bases = [
      baseOf(winner),
      for (final m in info.manifestUrls)
        if (m != winner) baseOf(m),
    ];
    final known = bases.map(strip).toSet();
    return [
      ...bases,
      for (final b in info.baseUrls)
        if (known.add(strip(b))) b,
    ];
  }

  Future<Object?> _send(
    String accountId,
    Future<http.Request> Function() build,
  ) async {
    String? rejected;
    for (var attempt = 0; ; attempt++) {
      var token = '';
      final r = await sendWithRetry(() async {
        final req = await build();
        token = await accounts.accessToken(accountId, rejected: rejected);
        req.headers['Authorization'] = 'bearer $token';
        req.headers['User-Agent'] = launcherUserAgent;
        req.headers['Accept'] = 'application/json';
        return http.Response.fromStream(await _client.send(req));
      }, delays: retryDelays);
      // Epic can revoke a token before it expires; refresh once and retry.
      if (r.statusCode == 401 && attempt == 0) {
        rejected = token;
        continue;
      }
      if (r.statusCode != 200) throw EpicApiException.fromResponse(r);
      final bytes = r.bodyBytes;
      // Library pages and the launcher's asset list run to megabytes;
      // decoding them on the calling (UI) isolate stalls frames.
      return bytes.length < 1 << 16 ? _decode(bytes) : _decodeElsewhere(bytes);
    }
  }
}

List<Object?> _list(Object? v) => v is List ? v : const [];

Object? _decode(Uint8List bytes) => jsonDecode(utf8.decode(bytes));

// Top-level so the closure captures only the bytes.
Future<Object?> _decodeElsewhere(Uint8List bytes) =>
    Isolate.run(() => _decode(bytes));

Uri _withQuery(Uri uri, List<Object?> params) {
  final q = [
    for (final p in params)
      if (p is Map && p['name'] is String && p['value'] is String)
        '${Uri.encodeQueryComponent(p['name'] as String)}='
            '${Uri.encodeQueryComponent(p['value'] as String)}',
  ].join('&');
  return q.isEmpty ? uri : uri.replace(query: q);
}

// Catalog items carry dozens of screenshots and long texts; the cache keeps
// what the grid and the detail panel show.
Map<String, dynamic> _slim(Map<String, dynamic> c) => {
  for (final k in const [
    'id',
    'title',
    'description',
    'longDescription',
    'developer',
    'categories',
    'releaseInfo',
    'status',
  ])
    if (c[k] != null) k: c[k],
  'keyImages': [
    for (final i in _list(c['keyImages']))
      if (i is Map && (i['type'] == 'Thumbnail' || i['type'] == 'Featured')) i,
  ],
};

List<String> _strings(Object? v) => _list(v).whereType<String>().toList();
