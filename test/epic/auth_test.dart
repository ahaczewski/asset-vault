import 'dart:convert';
import 'dart:io';

import 'package:asset_vault/epic/auth.dart';
import 'package:asset_vault/epic/common.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'helpers.dart';

const idA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const idB = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const code = '0123456789abcdef0123456789abcdef';

Map<String, Object?> tokens(
  String id,
  int n, {
  Duration ttl = const Duration(hours: 8),
}) => {
  'access_token': 'access-$n',
  'refresh_token': 'refresh-$n',
  'expires_at': DateTime.now().toUtc().add(ttl).toIso8601String(),
  'account_id': id,
  'displayName': 'User $id',
};

void main() {
  late Directory dir;
  late HttpServer server;
  late List<Map<String, String>> requests;
  // What the fake token endpoint answers next.
  late Future<void> Function(HttpRequest, Map<String, String>) respond;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('fab_auth');
    requests = [];
    server = await serve((r) async {
      final form = Uri.splitQueryString(await utf8.decodeStream(r));
      requests.add({
        ...form,
        'authorization': r.headers.value('authorization') ?? '',
      });
      await respond(r, form);
    });
  });
  tearDown(() async {
    await server.close(force: true);
    await dir.delete(recursive: true);
  });

  AccountStore store() =>
      AccountStore(dir.path, tokenUri: urlOf(server, '/token'));

  Future<void> writeTokens(String id, Map<String, Object?> t) =>
      File(p.join(dir.path, '$id.json')).writeAsString(jsonEncode(t));

  Map<String, dynamic> readTokens(String id) =>
      jsonDecode(File(p.join(dir.path, '$id.json')).readAsStringSync());

  test('parseAuthorizationCode', () {
    expect(parseAuthorizationCode(code), code);
    expect(parseAuthorizationCode(' "$code"\n'), code);
    expect(
      parseAuthorizationCode(
        jsonEncode({
          'warning': 'x',
          'redirectUrl': 'https://x',
          'authorizationCode': code,
          'sid': null,
        }),
      ),
      code,
    );
    for (final bad in [
      '',
      'abc',
      '{}',
      '{"authorizationCode": null}',
      '{bad',
    ]) {
      expect(
        () => parseAuthorizationCode(bad),
        throwsFormatException,
        reason: bad,
      );
    }
  });

  test('loginUrl', () {
    final login = loginUrl();
    expect(
      login,
      startsWith('https://www.epicgames.com/id/login?redirectUrl='),
    );
    expect(
      Uri.parse(login).queryParameters['redirectUrl'],
      contains('clientId=34a02cf8f4414e29b15921876da36f9a&responseType=code'),
    );
    final logout = Uri.parse(loginUrl(logoutFirst: true));
    expect(logout.path, '/id/logout');
    expect(logout.queryParameters['redirectUrl'], login);
  });

  test('accounts: zero, one, many', () async {
    expect(await AccountStore(p.join(dir.path, 'missing')).accounts(), isEmpty);
    respond = (r, form) async => json(r, tokens(idB, 1));
    final added = await store().addAccount(code);
    expect(added.id, idB);
    expect(requests.single['grant_type'], 'authorization_code');
    expect(requests.single['code'], code);
    expect(requests.single['token_type'], 'eg1');
    expect(requests.single['authorization'], startsWith('basic '));
    expect((await store().accounts()).map((a) => a.id), [idB]);
    if (!Platform.isWindows) {
      final mode = File(p.join(dir.path, '$idB.json')).statSync().mode;
      expect(mode & 0x1ff, 0x180); // 0600
    }
    await writeTokens(idA, tokens(idA, 1));
    File(p.join(dir.path, 'notes.txt')).writeAsStringSync('ignored');
    expect((await store().accounts()).map((a) => a.id), [idA, idB]);
    const idC = 'cccccccccccccccccccccccccccccccc';
    File(p.join(dir.path, '$idC.json')).writeAsStringSync('{broken');
    final all = await store().accounts();
    expect(all.map((a) => a.id), [idA, idB, idC]);
    expect(all.last.displayName, isNull);
  });

  test('addAccount surfaces Epic errors', () async {
    respond = (r, form) async => json(r, {
      'errorCode':
          'errors.com.epicgames.account.oauth.authorization_code_not_found',
      'errorMessage':
          'Sorry the authorization code you supplied was not found.',
    }, status: 400);
    await expectLater(
      store().addAccount(code),
      throwsA(
        isA<EpicApiException>()
            .having((e) => e.statusCode, 'status', 400)
            .having(
              (e) => e.errorCode,
              'errorCode',
              contains('authorization_code_not_found'),
            ),
      ),
    );
    expect(await store().accounts(), isEmpty);
  });

  test('valid token is returned without a request', () async {
    await writeTokens(idA, tokens(idA, 1));
    expect(await store().accessToken(idA), 'access-1');
    expect(requests, isEmpty);
  });

  test('expiring token is refreshed and the rotated token persisted', () async {
    await writeTokens(idA, tokens(idA, 1, ttl: const Duration(minutes: 5)));
    respond = (r, form) async => json(r, tokens(idA, 2));
    final s = store();
    expect(await s.accessToken(idA), 'access-2');
    expect(requests.single['grant_type'], 'refresh_token');
    expect(requests.single['refresh_token'], 'refresh-1');
    expect(readTokens(idA)['refresh_token'], 'refresh-2');
    expect(await s.accessToken(idA), 'access-2');
    expect(requests, hasLength(1));
    if (!Platform.isWindows) {
      expect(
        File(p.join(dir.path, '$idA.json')).statSync().mode & 0x1ff,
        0x180,
      );
    }
  });

  test('a rotated token that cannot be saved is kept in memory, reported, '
      'and saved on a later use', () async {
    await writeTokens(idA, tokens(idA, 1, ttl: Duration.zero));
    File(p.join(dir.path, '$idA.lock')).createSync();
    var n = 1;
    respond = (r, form) async => json(r, tokens(idA, ++n));
    await Process.run('chmod', ['555', dir.path]);
    addTearDown(() => Process.run('chmod', ['755', dir.path]));
    final s = store();
    expect(await s.accessToken(idA), 'access-2');
    expect(s.saveError(idA), isA<FileSystemException>());
    expect(readTokens(idA)['refresh_token'], 'refresh-1');
    expect(await store().accessToken(idA), 'access-2', reason: 'per process');
    expect(requests, hasLength(1), reason: 'the dead refresh-1 is not used');

    await Process.run('chmod', ['755', dir.path]);
    expect(await s.accessToken(idA), 'access-2');
    expect(s.saveError(idA), isNull);
    expect(readTokens(idA)['refresh_token'], 'refresh-2');
    expect(requests, hasLength(1));

    await s.remove(idA);
    expect(File(p.join(dir.path, '$idA.json')).existsSync(), isFalse);
    expect(File(p.join(dir.path, '$idA.lock')).existsSync(), isFalse);
    await expectLater(s.accessToken(idA), throwsA(isA<FileSystemException>()));
  }, skip: Platform.isWindows ? 'POSIX permissions' : null);

  test('logging in again replaces tokens kept in memory', () async {
    await writeTokens(idA, tokens(idA, 1, ttl: Duration.zero));
    File(p.join(dir.path, '$idA.lock')).createSync();
    respond = (r, form) async => json(r, tokens(idA, 2));
    await Process.run('chmod', ['555', dir.path]);
    addTearDown(() => Process.run('chmod', ['755', dir.path]));
    final s = store();
    expect(await s.accessToken(idA), 'access-2');
    await Process.run('chmod', ['755', dir.path]);
    respond = (r, form) async => json(r, tokens(idA, 9));
    await s.addAccount(code);
    expect(await s.accessToken(idA), 'access-9');
    expect(readTokens(idA)['refresh_token'], 'refresh-9');
    expect(s.saveError(idA), isNull);
  }, skip: Platform.isWindows ? 'POSIX permissions' : null);

  test('concurrent callers share one refresh', () async {
    await writeTokens(idA, tokens(idA, 1, ttl: Duration.zero));
    respond = (r, form) async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      json(r, tokens(idA, 2));
    };
    final s = store();
    final results = await Future.wait([
      for (var i = 0; i < 5; i++) s.accessToken(idA),
      store().accessToken(idA), // a second store in the same process
    ]);
    expect(results.toSet(), {'access-2'});
    expect(requests, hasLength(1));
  });

  test('refresh failure keeps the stored tokens', () async {
    final old = tokens(idA, 1, ttl: Duration.zero);
    await writeTokens(idA, old);
    respond = (r, form) async => json(r, {
      'errorCode':
          'errors.com.epicgames.account.auth_token.invalid_refresh_token',
      'errorMessage': 'Sorry the refresh token is invalid',
    }, status: 400);
    await expectLater(
      store().accessToken(idA),
      throwsA(
        isA<EpicApiException>().having(
          (e) => e.errorCode,
          'errorCode',
          contains('invalid_refresh_token'),
        ),
      ),
    );
    expect(readTokens(idA)['refresh_token'], 'refresh-1');
    // A non-JSON error is still typed.
    respond = (r, form) async {
      r.response.statusCode = 503;
      r.response.write('upstream down');
    };
    await expectLater(
      store().accessToken(idA),
      throwsA(
        isA<EpicApiException>().having((e) => e.statusCode, 'status', 503),
      ),
    );
  });

  test('unknown or malformed account id', () async {
    await expectLater(
      store().accessToken(idA),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(store().accessToken('../x'), throwsArgumentError);
  });

  test('dataDir', () {
    expect(
      dataDir(environment: {'ASSET_VAULT_DATA': '/x', 'HOME': '/h'}),
      '/x',
    );
    expect(
      dataDir(environment: {'HOME': '/h'}, windows: false),
      '/h/Library/Application Support/AssetVault',
    );
    expect(
      dataDir(
        environment: {'APPDATA': r'C:\Users\u\AppData\Roaming'},
        windows: true,
      ),
      r'C:\Users\u\AppData\Roaming\AssetVault',
    );
    expect(() => dataDir(environment: {}, windows: false), throwsStateError);
  });
}
