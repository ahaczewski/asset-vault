import 'dart:convert';
import 'dart:io';

import 'package:asset_vault/vault/vault.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'vault_helpers.dart';

const mp = 'Engine/Plugins/Marketplace';

void main() {
  late Directory tmp;
  late Vault vault;
  late String uproject;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fab_install');
    vault = Vault(p.join(tmp.path, 'vault'));
    uproject = p.join(tmp.path, 'Game', 'Game.uproject');
    await File(uproject).create(recursive: true);
    await File(uproject).writeAsString('{"EngineAssociation": "5.4"}');
  });
  tearDown(() => tmp.delete(recursive: true));

  String game(String rel) => p.joinAll([tmp.path, 'Game', ...rel.split('/')]);

  Future<VaultEntry> plugin({String build = '1.0'}) => makeEntry(
    vault,
    'Foo_5.4',
    {
      '$mp/Foo_5.4/Foo.uplugin': bytes('{}'),
      '$mp/Foo_5.4/Source/Foo.cpp': bytes('code $build'),
      '$mp/Foo_5.4/Binaries/Mac/libFoo.dylib': bytes('bin'),
      '$mp/Foo_5.4/Intermediate/Build/x.o': bytes('junk'),
    },
    executable: {'$mp/Foo_5.4/Binaries/Mac/libFoo.dylib'},
    build: build,
  );

  group('plugin into project', () {
    test(
      'copies the plugin folder without Intermediate, with marker',
      () async {
        expect(await installedPlugins(uproject), isEmpty);
        final progress = <int>[];
        final dirs = await installPluginToProject(
          await plugin(),
          uproject,
          onProgress: (done, total) => progress.add(done),
        );
        expect(dirs, [game('Plugins/Foo')]);
        expect(tree(game('Plugins')), {
          'Foo/Foo.uplugin',
          'Foo/Source/Foo.cpp',
          'Foo/Binaries/Mac/libFoo.dylib',
          'Foo/.assetvault.json',
        });
        expect(progress.last, 2 + 'code 1.0'.length + 3);
        if (!Platform.isWindows) {
          final mode = File(
            game('Plugins/Foo/Binaries/Mac/libFoo.dylib'),
          ).statSync().mode;
          expect(mode & 0x49, 0x49, reason: 'executable bit kept');
        }
        final installed = await installedPlugins(uproject);
        expect(installed.single.name, 'Foo');
        expect(installed.single.artifactId, 'Foo_5.4');
        expect(installed.single.buildVersion, '1.0');
        expect(installed.single.assetId, 'asset-Foo_5.4');
      },
    );

    test('reinstall replaces the old copy completely', () async {
      await installPluginToProject(await plugin(), uproject);
      await File(game('Plugins/Foo/Stale.txt')).writeAsString('old');
      await vault.delete('Foo_5.4');
      await installPluginToProject(await plugin(build: '2.0'), uproject);
      expect(tree(game('Plugins')), isNot(contains('Foo/Stale.txt')));
      expect(
        File(game('Plugins/Foo/Source/Foo.cpp')).readAsStringSync(),
        'code 2.0',
      );
      expect((await installedPlugins(uproject)).single.buildVersion, '2.0');
      expect(Directory(game('Plugins')).listSync(), hasLength(1));
    });

    test('a failed copy leaves the installed plugin untouched', () async {
      await installPluginToProject(await plugin(), uproject);
      final entry = await plugin(build: '2.0');
      await File(p.join(entry.dataDir, '$mp/Foo_5.4/Source/Foo.cpp')).delete();
      await expectLater(
        installPluginToProject(entry, uproject),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        File(game('Plugins/Foo/Source/Foo.cpp')).readAsStringSync(),
        'code 1.0',
      );
      expect(Directory(game('Plugins')).listSync(), hasLength(1));
    });

    test('stages under Intermediate/AssetVault, never inside Plugins/; crash '
        'leftovers are cleaned or restored by the next install', () async {
      final stage = game('Intermediate/AssetVault');
      await installPluginToProject(await plugin(), uproject);
      expect(Directory(game('Plugins')).listSync(), hasLength(1));
      expect(Directory(stage).listSync(), isEmpty);

      // Crash between moving the old copy aside and moving the new one in.
      Directory(game('Plugins/Foo')).renameSync(p.join(stage, 'Foo.old'));
      await File(
        p.join(stage, 'Foo.new', 'Foo.uplugin'),
      ).create(recursive: true);
      final failing = await plugin(build: '2.0');
      await File(
        p.join(failing.dataDir, '$mp/Foo_5.4/Source/Foo.cpp'),
      ).delete();
      await expectLater(
        installPluginToProject(failing, uproject),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        File(game('Plugins/Foo/Source/Foo.cpp')).readAsStringSync(),
        'code 1.0',
        reason: 'the old copy came back',
      );
      expect(Directory(stage).listSync(), isEmpty);

      await Directory(p.join(stage, 'Foo.old', 'x')).create(recursive: true);
      await installPluginToProject(await plugin(build: '3.0'), uproject);
      expect(Directory(stage).listSync(), isEmpty);
      expect(Directory(game('Plugins')).listSync(), hasLength(1));
    });

    test(
      'an old copy that cannot be deleted does not fail the install',
      () async {
        await installPluginToProject(await plugin(), uproject);
        final locked = game('Plugins/Foo/Source');
        await Process.run('chmod', ['555', locked]);
        addTearDown(
          () => Process.run('chmod', [
            '-R',
            '755',
            game('Intermediate/AssetVault'),
          ]),
        );
        await installPluginToProject(await plugin(build: '2.0'), uproject);
        expect((await installedPlugins(uproject)).single.buildVersion, '2.0');
      },
      skip: Platform.isWindows ? 'POSIX permissions' : null,
    );

    test('refuses to replace a plugin folder it did not install', () async {
      final own = File(game('Plugins/Foo/Source/Mine.cpp'));
      await own.create(recursive: true);
      await expectLater(
        installPluginToProject(await plugin(), uproject),
        throwsA(isA<InstallException>()),
      );
      expect(tree(game('Plugins')), {'Foo/Source/Mine.cpp'});
      await installPluginToProject(
        await plugin(),
        uproject,
        replaceForeign: true,
      );
      expect(own.existsSync(), isFalse);
    });

    test('many plugins in one build', () async {
      final e = await makeEntry(vault, 'Suite', {
        '$mp/Suite/A/A.uplugin': bytes('{}'),
        '$mp/Suite/A/Content/x.uasset': bytes('a'),
        '$mp/Suite/B/B.uplugin': bytes('{}'),
        '$mp/Suite/B/HostProject/Plugins/B/B.uplugin': bytes('{}'),
      });
      await installPluginToProject(e, uproject);
      expect((await installedPlugins(uproject)).map((i) => i.name), ['A', 'B']);
      expect(tree(game('Plugins/A')), {
        'A.uplugin',
        'Content/x.uasset',
        '.assetvault.json',
      });
    });

    test('every foreign folder of a many-plugin build is reported at once, '
        'none touched', () async {
      final e = await makeEntry(vault, 'Suite', {
        '$mp/Suite/A/A.uplugin': bytes('{}'),
        '$mp/Suite/B/B.uplugin': bytes('{}'),
        '$mp/Suite/C/C.uplugin': bytes('{}'),
      });
      for (final n in ['A', 'C']) {
        await File(game('Plugins/$n/mine.txt')).create(recursive: true);
      }
      await expectLater(
        installPluginToProject(e, uproject),
        throwsA(
          isA<ForeignPluginException>().having((x) => x.folders, 'folders', [
            game('Plugins/A'),
            game('Plugins/C'),
          ]),
        ),
      );
      expect(tree(game('Plugins')), {'A/mine.txt', 'C/mine.txt'});
    });

    test('refusals: no .uplugin, wrong kind, incomplete, no project', () async {
      final noUplugin = await makeEntry(vault, 'NoPlug', {
        '$mp/NoPlug/Source/x.cpp': bytes('x'),
      });
      await expectLater(
        installPluginToProject(noUplugin, uproject),
        throwsA(isA<InstallException>()),
      );
      final pack = await makeEntry(vault, 'Pack', {
        'Content/Pack/a.uasset': bytes('a'),
      });
      await expectLater(
        installPluginToProject(pack, uproject),
        throwsA(isA<InstallException>()),
      );
      final e = await plugin();
      await File(e.manifestPath).delete();
      await expectLater(
        installPluginToProject((await vault.lookup('Foo_5.4'))!, uproject),
        throwsA(isA<InstallException>()),
      );
      await expectLater(
        installPluginToProject(e, p.join(tmp.path, 'none.uproject')),
        throwsA(isA<InstallException>()),
      );
      expect(Directory(game('Plugins')).existsSync(), isFalse);
    });
  });

  group('plugin into engine', () {
    late String engine;
    setUp(() async {
      engine = p.join(tmp.path, 'UE_5.4');
      await Directory(
        p.join(engine, 'Engine', 'Plugins'),
      ).create(recursive: true);
    });

    test('installs as-is, reinstall allowed', () async {
      final e = await plugin();
      final dirs = await installPluginToEngine(e, engine);
      expect(dirs, [
        p.join(engine, 'Engine', 'Plugins', 'Marketplace', 'Foo_5.4'),
      ]);
      expect(tree(dirs.single), {
        'Foo.uplugin',
        'Source/Foo.cpp',
        'Binaries/Mac/libFoo.dylib',
        'Intermediate/Build/x.o',
        '.assetvault.json',
      });
      await installPluginToEngine(e, engine);
      expect(Directory(p.join(engine, mp)).listSync(), hasLength(1));
      expect(
        Directory(
          p.join(engine, 'Engine', 'Intermediate', 'AssetVault'),
        ).listSync(),
        isEmpty,
      );
    });

    test('refuses built-in plugins, stray files and non-engines', () async {
      final builtIn = Directory(p.join(engine, 'Engine', 'Plugins', 'Bridge'));
      await builtIn.create();
      final bridge = await makeEntry(vault, 'Bridge', {
        'Engine/Plugins/Bridge/Bridge.uplugin': bytes('{}'),
      });
      await expectLater(
        installPluginToEngine(bridge, engine),
        throwsA(isA<InstallException>()),
      );
      expect(builtIn.listSync(), isEmpty);

      final stray = await makeEntry(vault, 'Stray', {
        '$mp/S/S.uplugin': bytes('{}'),
        'Engine/Binaries/evil.dll': bytes('x'),
      });
      await expectLater(
        installPluginToEngine(stray, engine),
        throwsA(isA<InstallException>()),
      );
      await expectLater(
        installPluginToEngine(await plugin(), tmp.path),
        throwsA(isA<InstallException>()),
      );
      expect(
        Directory(
          p.join(engine, 'Engine', 'Plugins', 'Marketplace'),
        ).existsSync(),
        isFalse,
      );

      // A Marketplace folder from EGL may be replaced.
      await Directory(p.join(engine, mp, 'Foo_5.4')).create(recursive: true);
      await installPluginToEngine(await plugin(), engine);
    });
  });

  group('asset pack', () {
    Future<VaultEntry> pack() => makeEntry(vault, 'Pack', {
      'Content/Pack/A.uasset': bytes('a'),
      'Content/Pack/Sub/B.uasset': bytes('b'),
      'Config/DefaultGame.ini': bytes('ini'),
    });

    test('plan, install, replan, confirm overwrite', () async {
      final e = await pack();
      var plan = await planAssetPack(e, uproject);
      expect(plan.add, ['Content/Pack/A.uasset', 'Content/Pack/Sub/B.uasset']);
      expect(plan.overwrite, isEmpty);
      await installAssetPack(e, uproject);
      expect(tree(game('Content')), {'Pack/A.uasset', 'Pack/Sub/B.uasset'});
      expect(File(game('Config/DefaultGame.ini')).existsSync(), isFalse);

      plan = await planAssetPack(e, uproject);
      expect(plan.unchanged, hasLength(2));
      expect(plan.add, isEmpty);

      await File(game('Content/Pack/A.uasset')).writeAsString('edited');
      plan = await planAssetPack(e, uproject);
      expect(plan.overwrite, ['Content/Pack/A.uasset']);
      await expectLater(
        installAssetPack(e, uproject),
        throwsA(isA<InstallException>()),
      );
      expect(File(game('Content/Pack/A.uasset')).readAsStringSync(), 'edited');
      await installAssetPack(e, uproject, overwrite: true);
      expect(File(game('Content/Pack/A.uasset')).readAsStringSync(), 'a');
      expect(tree(game('Content')), hasLength(2), reason: 'no temp files');
    });

    test('refuses a plugin', () async {
      await expectLater(
        planAssetPack(await plugin(), uproject),
        throwsA(isA<InstallException>()),
      );
    });
  });

  group('complete project', () {
    Future<VaultEntry> project() => makeEntry(vault, 'Sample', {
      'Sample.uproject': bytes('{}'),
      'Content/Maps/M.umap': bytes('m'),
      'Config/DefaultEngine.ini': bytes('i'),
    });

    test('into a new and into an empty folder', () async {
      final e = await project();
      final target = p.join(tmp.path, 'New');
      expect(await createProject(e, target), [
        p.join(target, 'Sample.uproject'),
      ]);
      expect(tree(target), {
        'Sample.uproject',
        'Content/Maps/M.umap',
        'Config/DefaultEngine.ini',
      });
      final empty = await Directory(p.join(tmp.path, 'Empty')).create();
      await createProject(e, empty.path);
      expect(tree(empty.path), hasLength(3));
    });

    test('folders beside the new project are never touched', () async {
      final e = await project();
      for (final n in ['New.old', 'New.new']) {
        File(p.join(tmp.path, n, 'mine.txt'))
          ..createSync(recursive: true)
          ..writeAsStringSync(n);
      }
      final before = Directory(tmp.path).listSync().length;
      await createProject(e, p.join(tmp.path, 'New'));
      for (final n in ['New.old', 'New.new']) {
        expect(File(p.join(tmp.path, n, 'mine.txt')).readAsStringSync(), n);
      }
      expect(Directory(tmp.path).listSync(), hasLength(before + 1));
    });

    test('refuses a non-empty folder and other kinds', () async {
      final e = await project();
      await expectLater(
        createProject(e, p.join(tmp.path, 'Game')),
        throwsA(isA<InstallException>()),
      );
      expect(tree(p.join(tmp.path, 'Game')), {'Game.uproject'});
      await expectLater(
        createProject(await plugin(), p.join(tmp.path, 'X')),
        throwsA(isA<InstallException>()),
      );
    });
  });

  test('marker content', () async {
    await installPluginToProject(await plugin(), uproject);
    final j = jsonDecode(
      File(game('Plugins/Foo/.assetvault.json')).readAsStringSync(),
    );
    expect(j, containsPair('accountId', 'a' * 32));
    expect(j, containsPair('assetNamespace', 'ns'));
  });

  test('a partial update next to a complete build changes no install: '
      'plugin to project and engine, asset pack, new project', () async {
    // Every file of the old build, changed, plus new ones, partials and a
    // stale data.old, as a cancelled update and an earlier swap leave them.
    Future<VaultEntry> withPartialUpdate(VaultEntry e) async {
      final m = await e.readManifest();
      for (final staged in ['data.new', 'data.old']) {
        for (final f in m.files) {
          final path = p.joinAll([e.dir, staged, ...f.path.split('/')]);
          await File(path).create(recursive: true);
          await File(path).writeAsString('v2 ${f.path}');
          await File('$path.avpart').writeAsString('partial');
        }
        final extra = p.posix.join(p.posix.dirname(m.files.first.path), 'X');
        await File(
          p.joinAll([e.dir, staged, ...extra.split('/')]),
        ).create(recursive: true);
      }
      final again = (await vault.lookup(e.artifactId))!;
      expect(again.complete, isTrue);
      expect(again.partialUpdate, isTrue);
      return again;
    }

    // Every installed file holds what data/ holds.
    void expectCopy(VaultEntry e, String dest, String from) {
      for (final rel in tree(dest)..remove(installMarker)) {
        expect(
          File(p.joinAll([dest, ...rel.split('/')])).readAsStringSync(),
          File(
            p.joinAll([e.dir, 'data', ...'$from$rel'.split('/')]),
          ).readAsStringSync(),
          reason: rel,
        );
      }
    }

    final plug = await withPartialUpdate(await plugin());
    await installPluginToProject(plug, uproject);
    expect(tree(game('Plugins')), {
      'Foo/Foo.uplugin',
      'Foo/Source/Foo.cpp',
      'Foo/Binaries/Mac/libFoo.dylib',
      'Foo/.assetvault.json',
    });
    expectCopy(plug, game('Plugins/Foo'), '$mp/Foo_5.4/');

    final engine = p.join(tmp.path, 'UE_5.4');
    await Directory(
      p.join(engine, 'Engine', 'Plugins'),
    ).create(recursive: true);
    await installPluginToEngine(plug, engine);
    final engineCopy = p.join(engine, 'Engine', 'Plugins', 'Marketplace');
    expect(tree(engineCopy), {
      'Foo_5.4/Foo.uplugin',
      'Foo_5.4/Source/Foo.cpp',
      'Foo_5.4/Binaries/Mac/libFoo.dylib',
      'Foo_5.4/Intermediate/Build/x.o',
      'Foo_5.4/.assetvault.json',
    });
    expectCopy(plug, p.join(engineCopy, 'Foo_5.4'), '$mp/Foo_5.4/');

    final pack = await withPartialUpdate(
      await makeEntry(vault, 'Pack', {
        'Content/Pack/A.uasset': bytes('a'),
        'Content/Pack/Sub/B.uasset': bytes('b'),
      }),
    );
    expect((await planAssetPack(pack, uproject)).add, hasLength(2));
    await installAssetPack(pack, uproject);
    expect(tree(game('Content')), {'Pack/A.uasset', 'Pack/Sub/B.uasset'});
    expectCopy(pack, game('Content'), 'Content/');

    final sample = await withPartialUpdate(
      await makeEntry(vault, 'Sample', {
        'Sample.uproject': bytes('{}'),
        'Content/Maps/M.umap': bytes('m'),
      }),
    );
    final target = p.join(tmp.path, 'New');
    await createProject(sample, target);
    expect(tree(target), {'Sample.uproject', 'Content/Maps/M.umap'});
    expectCopy(sample, target, '');
  });
}
