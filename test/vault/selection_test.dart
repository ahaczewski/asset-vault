import 'dart:convert';
import 'dart:io';

import 'package:asset_vault/epic/epic.dart';
import 'package:asset_vault/vault/vault.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

LibraryItem item(String method, Map<String, List<String>> artifacts) =>
    LibraryItem.fromJson({
      'assetId': 'a',
      'assetNamespace': 'ns',
      'distributionMethod': method,
      'projectVersions': [
        for (final e in artifacts.entries)
          {'artifactId': e.key, 'engineVersions': e.value},
      ],
    });

void main() {
  test('normalizeEngineVersion', () {
    for (final s in ['UE_5.4', 'UE5.4', '5.4', ' 5.4.2 ', 'ue_5.04']) {
      expect(normalizeEngineVersion(s), 'UE_5.4', reason: s);
    }
    for (final s in [
      '',
      '{8A3F...}',
      'B2A4C1E14F2B4C6D9E0F1A2B3C4D5E6F',
      '5',
    ]) {
      expect(normalizeEngineVersion(s), isNull, reason: s);
    }
  });

  test('engineVersionsOf sorts numerically, zero and many', () {
    expect(engineVersionsOf(item('ASSET_PACK', {})), isEmpty);
    expect(
      engineVersionsOf(
        item('ASSET_PACK', {
          'A': ['UE_5.10', 'UE_4.27', 'UE_5.9'],
          'B': ['UE_5.9', 'UE_5.2'],
        }),
      ),
      ['UE_4.27', 'UE_5.2', 'UE_5.9', 'UE_5.10'],
    );
    expect(
      engineVersionsOf(
        item('ASSET_PACK', {
          'A': ['UE_4.26', 'UE_5.0EA', 'bogus'],
        }),
      ),
      ['UE_4.26'],
      reason: 'unreadable versions left out, so the newest is last',
    );
  });

  group('pickArtifact', () {
    final pack = item('ASSET_PACK', {
      'Old': ['UE_4.26', 'UE_4.27'],
      'New': ['UE_5.0', 'UE_5.1', 'UE_5.3'],
    });
    final plugin = item('CODE_PLUGIN', {
      'P53': ['UE_5.3'],
      'P54': ['UE_5.4'],
    });

    test('exact match in any spelling', () {
      final c = pickArtifact(plugin, '5.4')!;
      expect((c.version.artifactId, c.exact), ('P54', true));
      expect(pickArtifact(pack, 'UE4.27')!.version.artifactId, 'Old');
    });

    test('asset packs fall back to the nearest lower version', () {
      final c = pickArtifact(pack, 'UE_5.4')!;
      expect(
        (c.version.artifactId, c.engineVersion, c.exact),
        ('New', 'UE_5.3', false),
      );
      expect(pickArtifact(pack, '5.2')!.engineVersion, 'UE_5.1');
      expect(pickArtifact(pack, '4.25'), isNull, reason: 'nothing lower');
    });

    test('code plugins never fall back', () {
      expect(pickArtifact(plugin, '5.5'), isNull);
    });

    test('zero artifacts and unknown engines', () {
      expect(pickArtifact(item('ASSET_PACK', {}), '5.4'), isNull);
      expect(pickArtifact(pack, ''), isNull);
    });
  });

  test('pickPlatform', () {
    ProjectVersion v(List<String> t) => LibraryItem.fromJson({
      'projectVersions': [
        {'artifactId': 'x', 'targetPlatforms': t},
      ],
    }).projectVersions.single;
    expect(pickPlatform(v(['Windows', 'Mac']), host: 'Mac'), 'Mac');
    expect(pickPlatform(v(['Windows']), host: 'Mac'), 'Windows');
    expect(pickPlatform(v([]), host: 'Mac'), 'Mac');
    expect(pickPlatform(v(['Mac']), host: 'Windows'), 'Mac');
  });

  group('discovery', () {
    late Directory tmp;
    setUp(() async => tmp = await Directory.systemTemp.createTemp('fab_disc'));
    tearDown(() => tmp.delete(recursive: true));

    Future<UProject> project(Object json) async {
      final f = File(p.join(tmp.path, 'G.uproject'));
      await f.writeAsString(json is String ? json : jsonEncode(json));
      return readUProject(f.path, builds: {});
    }

    test('readUProject', () async {
      final u = await project({'FileVersion': 3, 'EngineAssociation': '5.4'});
      expect((u.name, u.engineVersion), ('G', 'UE_5.4'));
      expect(
        (await project({
          'EngineAssociation': '{8A3F9E21-4B6C-4D2E-9F1A-2B3C4D5E6F70}',
        })).engineVersion,
        isNull,
      );
      expect((await project({'EngineAssociation': ''})).engineVersion, isNull);
      expect((await project({})).engineVersion, isNull);
      await expectLater(project('[1]'), throwsFormatException);
      await expectLater(project('{bad'), throwsFormatException);
      await expectLater(
        readUProject(p.join(tmp.path, 'none.uproject')),
        throwsA(isA<FileSystemException>()),
      );
    });

    Future<String> engine(String name, Object version) async {
      final f = File(
        p.join(tmp.path, name, 'Engine', 'Build', 'Build.version'),
      );
      await f.create(recursive: true);
      await f.writeAsString(version is String ? version : jsonEncode(version));
      return p.join(tmp.path, name);
    }

    test('readUProject finds the version of a source build', () async {
      final e58 = await engine('E58', {'MajorVersion': 5, 'MinorVersion': 8});
      final e56 = await engine('E56', {'MajorVersion': 5, 'MinorVersion': 6});
      final bad = await engine('Bad', '{oops');
      final builds = {
        '{A}': e58,
        '5.6-custom': e56,
        '{BAD}': bad,
        '{GONE}': p.join(tmp.path, 'gone'),
      };
      Future<String?> via(String assoc, [Map<String, String>? b]) async {
        final f = File(p.join(tmp.path, 'G.uproject'));
        await f.writeAsString(jsonEncode({'EngineAssociation': assoc}));
        return (await readUProject(f.path, builds: b ?? builds)).engineVersion;
      }

      expect(await via('{A}'), 'UE_5.8');
      expect(await via('5.6-custom'), 'UE_5.6');
      expect(await via('{BAD}'), isNull);
      expect(await via('{GONE}'), isNull);
      expect(await via('{UNKNOWN}'), isNull);
      expect(await via('{A}', {}), isNull);
      expect(await via('5.4'), 'UE_5.4', reason: 'no lookup for a version');

      // An empty association means the project sits in the engine tree.
      final inTree = File(p.join(e58, 'Games', 'G', 'G.uproject'));
      await inTree.create(recursive: true);
      await inTree.writeAsString('{"EngineAssociation": ""}');
      expect(
        (await readUProject(inTree.path, builds: {})).engineVersion,
        'UE_5.8',
      );
      final atRoot = File(p.join(e56, 'G.uproject'));
      await atRoot.writeAsString('{}');
      expect(
        (await readUProject(atRoot.path, builds: {})).engineVersion,
        'UE_5.6',
        reason: 'beside Engine/',
      );
      final inBad = File(p.join(bad, 'G', 'G.uproject'));
      await inBad.create(recursive: true);
      await inBad.writeAsString('{}');
      expect(
        (await readUProject(inBad.path, builds: {})).engineVersion,
        isNull,
      );
    });

    test('registeredBuilds reads the registry', () {
      final builds = registeredBuilds();
      if (!Platform.isWindows) expect(builds, isEmpty);
      for (final root in builds.values) {
        expect(p.isAbsolute(root), isTrue, reason: root);
      }
    });

    test('installedEngines adds registered source builds', () async {
      final e58 = await engine('E58', {'MajorVersion': 5, 'MinorVersion': 8});
      final dat = File(p.join(tmp.path, 'LauncherInstalled.dat'));
      await dat.writeAsString(
        jsonEncode({
          'InstallationList': [
            {'InstallLocation': '/E/UE_5.10', 'AppName': 'UE_5.10'},
          ],
        }),
      );
      final builds = {
        '{A}': e58,
        'same engine': e58,
        '{GONE}': p.join(tmp.path, 'gone'),
      };
      expect(
        (await installedEngines(
          datPath: dat.path,
          builds: builds,
        )).map((e) => (e.version, e.location, e.appVersion)),
        [('UE_5.8', e58, ''), ('UE_5.10', '/E/UE_5.10', '')],
      );
      expect(
        (await installedEngines(
          datPath: p.join(tmp.path, 'none'),
          builds: builds,
        )).map((e) => e.location),
        [e58],
        reason: 'source builds without the launcher',
      );
    });

    test('installedEngines skips plugins and sorts', () async {
      final dat = File(p.join(tmp.path, 'LauncherInstalled.dat'));
      await dat.writeAsString(
        jsonEncode({
          'InstallationList': [
            {
              'InstallLocation': '/E/UE_5.10',
              'AppName': 'UE_5.10',
              'AppVersion': '5.10.0-1+++UE5+Release-5.10-Mac',
            },
            {'InstallLocation': '/E/UE_5.7', 'AppName': 'FabPlugin_5.7'},
            {'InstallLocation': '/E/UE_5.7', 'AppName': 'UE_5.7'},
            {'AppName': 'UE_5.6'},
            'junk',
          ],
        }),
      );
      final engines = await installedEngines(datPath: dat.path, builds: {});
      expect(engines.map((e) => (e.version, e.location)), [
        ('UE_5.7', '/E/UE_5.7'),
        ('UE_5.10', '/E/UE_5.10'),
      ]);
      expect(
        await installedEngines(datPath: p.join(tmp.path, 'none'), builds: {}),
        isEmpty,
      );
      await dat.writeAsString('{"InstallationList": null}');
      expect(await installedEngines(datPath: dat.path, builds: {}), isEmpty);
    });

    test('launcherInstalledPath', () {
      expect(
        launcherInstalledPath(environment: {'HOME': '/h'}, windows: false),
        '/h/Library/Application Support/Epic/UnrealEngineLauncher/LauncherInstalled.dat',
      );
      expect(
        launcherInstalledPath(
          environment: {'ProgramData': r'D:\PD'},
          windows: true,
        ),
        r'D:\PD\Epic\UnrealEngineLauncher\LauncherInstalled.dat',
      );
    });
  });

  group('settings', () {
    late Directory tmp;
    setUp(() async => tmp = await Directory.systemTemp.createTemp('fab_set'));
    tearDown(() => tmp.delete(recursive: true));

    test('defaults without a file', () async {
      final s = await Settings.load(
        environment: {'ASSET_VAULT_DATA': tmp.path},
      );
      expect(s.vaultPath, p.join(tmp.path, 'vault'));
      expect(s.projects, isEmpty);
      expect(s.file.existsSync(), isFalse, reason: 'load never writes');
      final home = await Settings.load(
        environment: {'HOME': tmp.path},
        windows: false,
      );
      expect(home.vaultPath, p.join(tmp.path, 'AssetVault'));
      final windows = await Settings.load(
        environment: {
          'APPDATA': tmp.path,
          'HOME': '/msys/home',
          'USERPROFILE': p.join(tmp.path, 'User'),
        },
        windows: true,
      );
      expect(
        windows.vaultPath,
        p.join(tmp.path, 'User', 'AssetVault'),
        reason: 'HOME set by MSYS or Git Bash is not the profile',
      );
    });

    test('round trip keeps unknown keys, projects deduplicated', () async {
      final env = {'ASSET_VAULT_DATA': tmp.path};
      File(
        p.join(tmp.path, 'settings.json'),
      ).writeAsStringSync(jsonEncode({'theme': 'dark'}));
      final s = await Settings.load(environment: env);
      s.vaultPath = '/v';
      s.addProject('/p/A.uproject');
      s.addProject('/p/B.uproject');
      s.addProject('/p/x/../A.uproject');
      await s.save();
      final again = await Settings.load(environment: env);
      expect(again.vaultPath, '/v');
      // Stored absolute: on Windows that adds the drive letter.
      String abs(String x) => p.normalize(p.absolute(x));
      expect(again.projects, [abs('/p/A.uproject'), abs('/p/B.uproject')]);
      expect(again.json['theme'], 'dark');
      again.removeProject('/p/A.uproject');
      expect(again.projects, [abs('/p/B.uproject')]);
    });

    test('damaged file gives defaults and is kept as .bad before the first '
        'save', () async {
      final file = File(p.join(tmp.path, 'settings.json'))
        ..writeAsStringSync('[oops');
      final s = await Settings.load(
        environment: {'ASSET_VAULT_DATA': tmp.path},
      );
      expect(s.projects, isEmpty);
      expect(s.loadError, contains('settings.json.bad'));
      expect(File('${file.path}.bad').readAsStringSync(), '[oops');
      s.addProject('/p/A.uproject');
      await s.save();
      expect(File('${file.path}.bad').readAsStringSync(), '[oops');
      final ok = await Settings.load(
        environment: {'ASSET_VAULT_DATA': tmp.path},
      );
      expect(ok.loadError, isNull);
    });

    test(
      'a damaged file that cannot be backed up is never overwritten',
      () async {
        final file = File(p.join(tmp.path, 'settings.json'))
          ..writeAsStringSync('[oops');
        Directory('${file.path}.bad').createSync();
        final s = await Settings.load(
          environment: {'ASSET_VAULT_DATA': tmp.path},
        );
        expect(s.loadError, contains('not be saved'));
        s.addProject('/p/A.uproject');
        await s.save();
        expect(file.readAsStringSync(), '[oops');
      },
    );
  });
}
