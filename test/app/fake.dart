import 'dart:convert';
import 'dart:io';

import 'package:asset_vault/app/app_state.dart';
import 'package:asset_vault/app/downloads.dart';
import 'package:asset_vault/app/library.dart';
import 'package:asset_vault/app/organization.dart';
import 'package:asset_vault/app/thumbs.dart';
import 'package:asset_vault/epic/epic.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

const ns = '89efe5924d3d467c839449ab6ab52e7f';
final accountA = 'a' * 32, accountB = 'b' * 32;

/// One raw Fab library result.
Map<String, dynamic> rawItem(
  String id, {
  String? title,
  String seller = 'Seller',
  String method = 'ASSET_PACK',
  String listingType = '3D',
  List<String> categories = const ['Trees'],
  List<String> engines = const ['UE_5.3'],
  String artifact = 'Art',
  String uploaded = '2025-01-01T00:00:00Z',
  String namespace = ns,
}) => {
  'assetId': id,
  'assetNamespace': namespace,
  'title': title ?? 'Item $id',
  'seller': seller,
  'description': '<p>About $id</p>',
  'distributionMethod': method,
  'listingType': listingType,
  'categories': [
    for (final c in categories) {'id': c, 'name': c},
  ],
  'images': [
    {
      'type': 'Featured',
      'url': 'https://media.example/$id.jpg',
      'width': '640',
      'height': '360',
      'uploadedDate': uploaded,
    },
  ],
  'projectVersions': [
    {
      'artifactId': '$artifact$id',
      'engineVersions': engines,
      'targetPlatforms': ['Windows'],
      'buildVersions': [],
    },
  ],
  'source': 'fab',
  'url': 'https://www.fab.com/listings/$id',
};

/// Writes a fake (never valid) token file so [AccountStore] lists [id].
void writeAccount(String dir, String id, String name) {
  Directory(p.join(dir, 'accounts')).createSync(recursive: true);
  File(p.join(dir, 'accounts', '$id.json')).writeAsStringSync(
    jsonEncode({
      'displayName': name,
      'access_token': 'fake',
      'expires_at': '2099-01-01T00:00:00Z',
    }),
  );
}

void writeCache(String dir, String id, List<Map<String, dynamic>> results) {
  Directory(p.join(dir, 'library')).createSync(recursive: true);
  File(
    p.join(dir, 'library', '$id.json'),
  ).writeAsStringSync(jsonEncode({'results': results}));
}

/// An [AppState] on [dir] whose HTTP all goes to [handler] (default: 404),
/// except downloads, which run in isolates against [fabBase] (default: a
/// closed port). Settings and the vault live under [dir].
AppState fakeAppState(
  String dir, {
  MockClientHandler? handler,
  Uri? fabBase,
  int parallel = 2,
}) {
  final client = MockClient(
    handler ?? (_) async => http.Response('not here', 404),
  );
  final store = AccountStore(p.join(dir, 'accounts'), client: client);
  final library = Library(
    store,
    FabClient(store, client: client, retryDelays: const []),
    dir,
  );
  return AppState(
    environment: {'ASSET_VAULT_DATA': dir},
    downloads: Downloads(
      library,
      parallel: parallel,
      fabBase: fabBase ?? Uri.parse('http://127.0.0.1:1'),
      retryDelays: const [],
    ),
    library: library,
    organization: Organization(
      p.join(dir, 'organization.json'),
      debounce: Duration.zero,
    ),
    thumbs: ThumbCache(p.join(dir, 'thumbs'), client: client),
  );
}
