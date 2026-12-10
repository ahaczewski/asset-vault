import 'package:asset_vault/app/asset.dart';
import 'package:asset_vault/app/organization.dart';
import 'package:asset_vault/app/query.dart';
import 'package:asset_vault/vault/vault.dart'
    show compareEngineVersions, pickArtifact;
import 'package:flutter_test/flutter_test.dart';

import 'fake.dart';

void main() {
  group('buildAssets', () {
    test('zero accounts and empty libraries give no assets', () {
      expect(buildAssets({}), isEmpty);
      expect(buildAssets({accountA: []}), isEmpty);
    });

    test('joins owners across accounts, drops engines, merges dups', () {
      final assets = buildAssets({
        accountA: [
          rawItem('1'),
          rawItem('2', artifact: 'Old', uploaded: '2024-01-01T00:00:00Z'),
          rawItem('2', artifact: 'New', uploaded: '2025-06-01T00:00:00Z'),
          rawItem('e', method: 'ENGINE'),
        ],
        accountB: [rawItem('3'), rawItem('1')],
      });
      expect(assets.map((a) => a.item.assetId), ['1', '2', '3']);
      expect(assets[0].owners, [accountA, accountB]);
      expect(assets[1].owners, [accountA]);
      expect(assets[1].item.projectVersions.map((v) => v.artifactId), [
        'New2',
        'Old2',
      ]);
      expect(assets[2].owners, [accountB]);
      expect(assets.map((a) => a.order), [0, 1, 2]);
    });

    test('same assetId in another namespace is another asset', () {
      final assets = buildAssets({
        accountA: [rawItem('1'), rawItem('1', namespace: 'ue')],
      });
      expect(assets, hasLength(2));
    });
  });

  test('kind from distributionMethod, any case', () {
    expect(AssetKind.of('ASSET_PACK'), AssetKind.assetPack);
    expect(AssetKind.of('code_plugin'), AssetKind.plugin);
    expect(AssetKind.of('COMPLETE_PROJECT'), AssetKind.completeProject);
    expect(AssetKind.of(null), AssetKind.other);
    expect(AssetKind.of('ENGINE'), AssetKind.other);
  });

  test('engine versions sort numerically', () {
    final v = ['UE_5.10', 'UE_4.27', 'UE_5.9', 'UE_4.3', 'weird']
      ..sort(compareEngineVersions);
    expect(v, ['weird', 'UE_4.3', 'UE_4.27', 'UE_5.9', 'UE_5.10']);
  });

  test('pickImage takes the narrowest image >= 300 px, else the widest', () {
    List<Map<String, dynamic>> raw(List<int> ws) => [
      for (final w in ws) {'url': 'u$w', 'width': '$w'},
    ];
    String pick(List<int> ws) {
      final item = rawItem('x')..['images'] = raw(ws);
      return buildAssets({
        accountA: [item],
      }).single.thumbUrl!;
    }

    expect(pick([1280, 320, 640]), 'u320');
    expect(pick([100, 200]), 'u200');
    expect(pick([640]), 'u640');
    final none = rawItem('x')..['images'] = [];
    expect(
      buildAssets({
        accountA: [none],
      }).single.thumbUrl,
      isNull,
    );
  });

  test('htmlToText strips tags and decodes entities', () {
    expect(
      htmlToText(
        '<p>A &amp; B</p><p></p><ul><li>one</li><li>two&#33;</li></ul>x&nbsp;y',
      ),
      'A & B\n\n- one\n- two!\nx y',
    );
    expect(htmlToText(''), '');
  });

  group('query', () {
    final assets = buildAssets({
      accountA: [
        rawItem(
          '1',
          title: 'Norway Maple',
          seller: 'Quixel',
          categories: ['Trees'],
          engines: ['UE_5.3', 'UE_5.4'],
        ),
        rawItem(
          '2',
          title: 'Actor Locker',
          seller: 'Gradess',
          method: 'CODE_PLUGIN',
          listingType: 'Tools & Plugins',
          categories: ['Engine Tools'],
          engines: ['UE_5.4'],
          uploaded: '2026-01-01T00:00:00Z',
        ),
      ],
      accountB: [
        rawItem(
          '3',
          title: 'Zen Garden',
          seller: 'Aardvark',
          method: 'COMPLETE_PROJECT',
          categories: [],
          engines: ['UE_4.27'],
          uploaded: '2020-01-01T00:00:00Z',
        ),
      ],
    });
    final notes = <String, AssetNotes>{
      assets[0].key: AssetNotes(favorite: true, tags: ['Forest Pack']),
      assets[2].key: AssetNotes(hidden: true),
    };
    List<String> run(Query q) => [
      for (final a in assets)
        if (assetMatches(a, q, notes[a.key], searchWords(q.text)))
          a.item.assetId,
    ];

    test('no filter shows everything except hidden', () {
      expect(run(Query()), ['1', '2']);
      expect(run(Query()..showHidden = true), ['1', '2', '3']);
    });

    test('text: case-insensitive, every word must match', () {
      expect(run(Query()..text = 'MAPLE'), ['1']);
      expect(run(Query()..text = 'quixel trees'), ['1']);
      expect(run(Query()..text = 'quixel plugins'), isEmpty);
      expect(run(Query()..text = 'engine tools'), ['2']);
      expect(run(Query()..text = 'forest'), ['1'], reason: 'tags searched');
      expect(run(Query()..text = '   '), ['1', '2']);
      expect(run(Query()..text = 'nothing-like-this'), isEmpty);
    });

    test('filters', () {
      expect(run(Query()..account = accountA), ['1', '2']);
      expect(run(Query()..account = 'c' * 32), isEmpty);
      expect(run(Query()..kind = AssetKind.plugin), ['2']);
      expect(run(Query()..listingType = '3D'), ['1']);
      expect(run(Query()..engineVersion = 'UE_5.4'), ['1', '2']);
      expect(run(Query()..engineVersion = 'UE_5.3'), ['1']);
      expect(run(Query()..engineVersion = 'UE_5.9'), [
        '1',
      ], reason: 'asset packs fit newer engines, code plugins do not');
      expect(run(Query()..engineVersion = 'UE_5.2'), isEmpty);
      expect(run(Query()..engineVersion = 'garbage'), isEmpty);
      expect(run(Query()..category = 'Trees'), ['1']);
      expect(run(Query()..tag = 'Forest Pack'), ['1']);
      expect(run(Query()..tag = 'forest pack'), isEmpty);
      expect(run(Query()..favoritesOnly = true), ['1']);
      expect(
        run(
          Query()
            ..showHidden = true
            ..account = accountB
            ..kind = AssetKind.completeProject,
        ),
        ['3'],
      );
    });

    test('flags: every requested bit must be set', () {
      final flags = {
        assets[0].key: AssetFlag.inVault | AssetFlag.update,
        assets[1].key: AssetFlag.inVault,
      };
      List<String> withFlags(int f) => [
        for (final a in assets)
          if (assetMatches(
            a,
            Query()..flags = f,
            null,
            const [],
            flags[a.key] ?? 0,
          ))
            a.item.assetId,
      ];
      expect(withFlags(0), ['1', '2', '3']);
      expect(withFlags(AssetFlag.inVault), ['1', '2']);
      expect(withFlags(AssetFlag.inVault | AssetFlag.update), ['1']);
      expect(withFlags(AssetFlag.installed), isEmpty);
    });

    test('hide downloaded: in the vault and current is hidden, an update '
        'keeps it shown', () {
      final flags = {
        assets[0].key: AssetFlag.inVault | AssetFlag.update,
        assets[1].key: AssetFlag.inVault | AssetFlag.installed,
        assets[2].key: AssetFlag.downloading,
      };
      List<String> shown(Query q) => [
        for (final a in assets)
          if (assetMatches(a, q, null, const [], flags[a.key] ?? 0))
            a.item.assetId,
      ];
      expect(shown(Query()..hideCurrent = true), ['1', '3']);
      expect(shown(Query()), ['1', '2', '3']);
      expect((Query()..hideCurrent = true).hasFilters, isTrue);
      expect(
        shown(
          Query()
            ..hideCurrent = true
            ..flags = AssetFlag.inVault,
        ),
        ['1'],
      );
    });

    test('sort', () {
      List<String> by(SortBy s) =>
          sortAssets(assets, s).map((a) => a.item.assetId).toList();
      expect(by(SortBy.title), ['2', '1', '3']);
      expect(by(SortBy.seller), ['3', '2', '1']);
      expect(by(SortBy.newest), ['2', '1', '3']);
      expect(sortAssets([], SortBy.title), isEmpty);
    });

    test('facets count the whole library', () {
      final f = Facets(assets);
      expect(f.kinds, {
        AssetKind.assetPack: 1,
        AssetKind.plugin: 1,
        AssetKind.completeProject: 1,
      });
      expect(f.sortedEngineVersions, ['UE_5.4', 'UE_5.3', 'UE_4.27']);
      expect(f.engineVersions['UE_5.4'], 2);
      expect(f.sortedCategories, ['Engine Tools', 'Trees']);
      expect(Facets(const []).kinds, isEmpty);
    });
  });

  test('engine filter agrees with pickArtifact for every kind and version', () {
    final engines = ['UE_4.26', 'UE_4.27', 'UE_5.0', 'UE_5.3', 'UE_5.10'];
    final assets = buildAssets({
      accountA: [
        for (final (i, method) in [
          'ASSET_PACK',
          'CODE_PLUGIN',
          'COMPLETE_PROJECT',
        ].indexed)
          for (final (j, list) in [
            <String>[],
            ['UE_4.27'],
            ['UE_5.0', 'UE_5.10'],
            ['UE_5.3', 'garbage'],
          ].indexed)
            rawItem('$i-$j', method: method, engines: list),
      ],
    });
    for (final a in assets) {
      for (final e in [...engines, 'UE_5.4', 'UE_6.0', 'UE_4.0']) {
        expect(
          a.fitsEngine(engineRank(e)!),
          pickArtifact(a.item, e) != null,
          reason: '${a.item.assetId} for $e',
        );
      }
    }
  });
}
