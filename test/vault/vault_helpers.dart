import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:asset_vault/epic/epic.dart';
import 'package:asset_vault/vault/vault.dart';
import 'package:path/path.dart' as p;

import '../epic/helpers.dart';

/// Writes a complete vault entry for [files] without the network, as
/// [Vault.downloadToVault] would leave it. [executable] files get mode 755.
Future<VaultEntry> makeEntry(
  Vault vault,
  String artifactId,
  Map<String, Uint8List> files, {
  Set<String> executable = const {},
  String build = '1.0',
  String platform = 'Mac',
}) async {
  final dir = p.join(vault.root, artifactId);
  for (final e in files.entries) {
    final f = File(p.joinAll([dir, 'data', ...e.key.split('/')]));
    await f.create(recursive: true);
    await f.writeAsBytes(e.value);
    if (executable.contains(e.key)) {
      await Process.run('chmod', ['755', f.path]);
    }
  }
  await File(p.join(dir, 'vault.json')).writeAsString(
    jsonEncode({
      'assetId': artifactId,
      'assetVault': {
        'accountId': 'a' * 32,
        'assetNamespace': 'ns',
        'assetId': 'asset-$artifactId',
        'buildVersion': build,
        'platform': platform,
        'kind': contentKind(files.keys).name,
      },
    }),
  );
  await File(
    p.join(dir, 'manifest'),
  ).writeAsString(jsonEncode(TestBuild(files).manifestJson));
  return (await vault.lookup(artifactId))!;
}

/// Relative paths (with `/`) of all files under [dir].
Set<String> tree(String dir) => Directory(dir)
    .listSync(recursive: true)
    .whereType<File>()
    .map((f) => p.split(p.relative(f.path, from: dir)).join('/'))
    .toSet();

Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));
