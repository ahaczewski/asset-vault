import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../epic/helpers.dart';
import 'fake.dart';

/// Local Fab + CDN: serves the builds in [builds] by artifact id.
class FakeFab {
  FakeFab._(this.server);

  static Future<FakeFab> start() async {
    late FakeFab fab;
    final server = await serve((r) => fab._handle(r));
    return fab = FakeFab._(server);
  }

  final HttpServer server;

  /// artifactId -> (build, buildVersion).
  final builds = <String, (TestBuild, String)>{};

  /// Answer this many manifest requests with 403 (Epic's throttle).
  int throttle = 0;

  /// Chunk paths (relative to a chunk base) answered with 404.
  final missingChunks = <String>{};

  /// Delay before each chunk response.
  Duration chunkDelay = Duration.zero;

  /// Legacy app names the launcher refuses with 403 `missing_permission`.
  final forbidden = <String>{};

  /// `Authorization` headers of manifest requests.
  final auth = <String>[];

  /// Paths of manifest requests, Fab and launcher.
  final manifestRequests = <String>[];
  int chunkRequests = 0;

  Uri get base => urlOf(server);

  Future<void> close() => server.close(force: true);

  Future<void> _handle(HttpRequest r) async {
    final segs = r.uri.pathSegments;
    if (r.uri.path.startsWith('/launcher/')) {
      auth.add(r.headers.value('authorization') ?? '');
      manifestRequests.add(r.uri.path);
      final app = segs[segs.length - 3];
      if (forbidden.contains(app)) {
        return json(r, {
          'errorCode': 'errors.com.epicgames.common.missing_permission',
        }, status: 403);
      }
      final (build, version) = builds[app]!;
      return json(r, {
        'elements': [
          {
            'appName': app,
            'buildVersion': version,
            'hash': sha1.convert(_manifest(build)).toString(),
            'manifests': [
              {
                'uri': '$base/cdn/$app/b.manifest',
                'queryParams': [
                  {'name': 'f_token', 'value': 'x'},
                ],
              },
            ],
          },
        ],
      });
    }
    if (r.uri.path.startsWith('/e/artifacts/')) {
      auth.add(r.headers.value('authorization') ?? '');
      manifestRequests.add(r.uri.path);
      if (throttle > 0) {
        throttle--;
        return json(r, {'errorCode': 'throttled'}, status: 403);
      }
      final id = segs[2];
      final (build, version) = builds[id]!;
      return json(r, {
        'downloadInfo': [
          {
            'artifactId': id,
            'buildVersion': version,
            'manifestHash': sha1.convert(_manifest(build)).toString(),
            'distributionPoints': [
              {'manifestUrl': '$base/cdn/$id/b.manifest'},
            ],
          },
        ],
      });
    }
    final id = segs[1];
    final (build, _) = builds[id]!;
    if (r.uri.path.endsWith('.manifest')) {
      return r.response.add(_manifest(build));
    }
    chunkRequests++;
    await Future<void>.delayed(chunkDelay);
    final path = segs.skip(2).join('/');
    final c = missingChunks.contains(path) ? null : build.chunkFiles()[path];
    if (c == null) {
      r.response.statusCode = 404;
    } else {
      r.response.add(c);
    }
  }

  static Uint8List _manifest(TestBuild b) =>
      utf8.encode(jsonEncode(b.manifestJson));
}

final pack = TestBuild({
  for (var i = 0; i < 10; i++) 'Content/Pack/F$i.uasset': randomBytes(500, i),
});
final plugin = TestBuild({
  'Engine/Plugins/Marketplace/Plug/Plug.uplugin': randomBytes(40, 20),
  'Engine/Plugins/Marketplace/Plug/Binaries/Mac/libPlug.dylib': randomBytes(
    300,
    21,
  ),
});

/// A library result with one artifact `Art<id>` for UE 5.3 on Windows.
Map<String, dynamic> item(
  String id, {
  String method = 'ASSET_PACK',
  String build = '1.0',
}) => rawItem(id, method: method)
  ..['projectVersions'] = [
    {
      'artifactId': 'Art$id',
      'engineVersions': ['UE_5.3'],
      'targetPlatforms': ['Windows'],
      'buildVersions': [
        {'platform': 'Windows', 'buildVersion': build},
      ],
    },
  ];
