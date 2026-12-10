import 'dart:convert';
import 'dart:io';

import 'package:asset_vault/epic/auth.dart';
import 'package:asset_vault/epic/safe.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'auth_test.dart' show code, idA, idB, tokens;
import 'helpers.dart';

/// A safe in memory; [failing] makes writes throw.
class FakeSafe implements TokenSafe {
  final items = <String, String>{};
  bool failing = false;

  @override
  Future<List<String>> ids() async => [...items.keys];

  @override
  Future<String> read(String id) async =>
      items[id] ?? (throw FileSystemException('not stored', id));

  @override
  Future<void> write(String id, String json) async {
    if (failing) throw StateError('safe is locked');
    items[id] = json;
  }

  @override
  Future<void> delete(String id) async => items.remove(id);
}

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('fab_safe'));
  tearDown(() => dir.delete(recursive: true));

  File plain(String id) => File(p.join(dir.path, '$id.json'));

  group('plain token files move into the safe', () {
    test('zero: nothing to move, a missing folder is fine', () async {
      final safe = FakeSafe();
      final missing = p.join(dir.path, 'missing');
      expect(await AccountStore(missing, safe: safe).accounts(), isEmpty);
      expect(await AccountStore(dir.path, safe: safe).accounts(), isEmpty);
    });

    test('one and many, a damaged file included; other files stay', () async {
      const idC = 'cccccccccccccccccccccccccccccccc';
      final a = jsonEncode(tokens(idA, 1)), b = jsonEncode(tokens(idB, 1));
      plain(idA).writeAsStringSync(a);
      plain(idB).writeAsStringSync(b);
      plain(idC).writeAsBytesSync([0x7b, 0xff, 0xfe]); // not UTF-8
      File(p.join(dir.path, 'notes.json')).writeAsStringSync('mine');
      final safe = FakeSafe();
      final store = AccountStore(dir.path, safe: safe);
      final all = await store.accounts();
      expect(all.map((x) => x.id), [idA, idB, idC]);
      expect(all.map((x) => x.displayName), ['User $idA', 'User $idB', null]);
      expect(safe.items, {idA: a, idB: b, idC: '{\u{fffd}\u{fffd}'});
      expect(
        dir
            .listSync()
            .map((f) => p.basename(f.path))
            .where((n) => !n.endsWith('.lock')),
        ['notes.json'],
        reason: 'lock files hold no secrets and stay',
      );
      expect(await store.accessToken(idA), 'access-1');
    });

    test('moved on any first use, not only when listing', () async {
      plain(idA).writeAsStringSync(jsonEncode(tokens(idA, 1)));
      final safe = FakeSafe();
      expect(
        await AccountStore(dir.path, safe: safe).accessToken(idA),
        'access-1',
      );
      expect(plain(idA).existsSync(), isFalse);
    });

    test('a login already in the safe is newer and wins', () async {
      plain(idA).writeAsStringSync(jsonEncode(tokens(idA, 1)));
      final safe = FakeSafe()..items[idA] = jsonEncode(tokens(idA, 2));
      final store = AccountStore(dir.path, safe: safe);
      expect(await store.accessToken(idA), 'access-2');
      expect(plain(idA).existsSync(), isFalse);
    });

    test('a safe that refuses keeps the files and is tried again', () async {
      plain(idA).writeAsStringSync(jsonEncode(tokens(idA, 1)));
      final safe = FakeSafe()..failing = true;
      final store = AccountStore(dir.path, safe: safe);
      await expectLater(store.accounts(), throwsStateError);
      expect(plain(idA).existsSync(), isTrue);
      safe.failing = false;
      expect((await store.accounts()).single.id, idA);
      expect(plain(idA).existsSync(), isFalse);
    });

    test('removing an account deletes a file that was not moved', () async {
      final safe = FakeSafe()..items[idA] = jsonEncode(tokens(idA, 2));
      final store = AccountStore(dir.path, safe: safe);
      expect(await store.accounts(), hasLength(1));
      plain(idA).writeAsStringSync(jsonEncode(tokens(idA, 1)));
      await store.remove(idA);
      expect(plain(idA).existsSync(), isFalse);
      expect(safe.items, isEmpty);
    });
  });

  // Each backend runs against the real operating system service.
  void backend(String name, TokenSafe Function() make, {required bool here}) {
    group(name, () {
      late TokenSafe safe;
      setUp(() => safe = make());
      tearDown(() async {
        for (final id in await safe.ids()) {
          await safe.delete(id);
        }
      });

      test('zero, one, many, replace, delete', () async {
        expect(await safe.ids(), isEmpty);
        await expectLater(safe.read(idA), throwsA(isA<FileSystemException>()));
        await safe.delete(idA);
        // Longer than the 2560 bytes Windows Credential Manager would take.
        final long = jsonEncode({'t': 'ąż€-${'x' * 5000}'});
        await safe.write(idA, long);
        await safe.write(idB, '{"n":1}');
        expect((await safe.ids())..sort(), [idA, idB]);
        expect(await safe.read(idA), long);
        await safe.write(idB, '{"n":2}');
        expect(await safe.read(idB), '{"n":2}');
        await safe.delete(idA);
        expect(await safe.ids(), [idB]);
      });

      test('a login through the store leaves no token on disk', () async {
        final server = await serve((r) async => json(r, tokens(idA, 1)));
        addTearDown(() => server.close(force: true));
        final store = AccountStore(
          dir.path,
          safe: safe,
          tokenUri: urlOf(server, '/token'),
        );
        await store.addAccount(code);
        expect((await store.accounts()).single.displayName, 'User $idA');
        expect(await store.accessToken(idA), 'access-1');
        for (final f in dir.listSync().whereType<File>()) {
          expect(latin1.decode(f.readAsBytesSync()), isNot(contains('access')));
        }
        await store.remove(idA);
        expect(await store.accounts(), isEmpty);
      });
    }, skip: here ? null : 'needs the other operating system');
  }

  backend('Windows DPAPI', () => osSafe(dir.path)!, here: Platform.isWindows);
  backend(
    'macOS Keychain',
    () => Keychain('AssetVault test $pid'),
    here: Platform.isMacOS,
  );

  test('DPAPI: a file that is not ours is unreadable, not a crash', () async {
    final safe = osSafe(dir.path)!;
    File(p.join(dir.path, '$idA.dpapi')).writeAsStringSync('not encrypted');
    expect(await safe.ids(), [idA]);
    await expectLater(safe.read(idA), throwsStateError);
    final store = AccountStore(dir.path, safe: safe);
    expect((await store.accounts()).single.displayName, isNull);
  }, skip: Platform.isWindows ? null : 'Windows only');
}
