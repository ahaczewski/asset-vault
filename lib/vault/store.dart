import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:asset_vault/epic/epic.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

/// Whether [name] can be used as one folder name: non-empty, no separators,
/// `..`, `:` or other names unsafe on macOS or Windows.
bool isPlainFolderName(String name) =>
    !name.contains('/') && isSafeRelativePath(name);

/// One `<vault>/<artifactId>` folder. Entries written by EGL or another tool
/// have no [ours] block; their Fab fields are null.
class VaultEntry {
  VaultEntry(
    this.dir,
    this.json, {
    required this.complete,
    this.partialUpdate = false,
  });

  /// The entry folder.
  final String dir;

  /// `vault.json`, or empty when missing or unreadable.
  final Map<String, dynamic> json;

  /// The `manifest` completion marker exists: `data/` holds the whole build.
  final bool complete;

  /// [complete] and a cancelled or failed update left a partial `data.new`
  /// next to it; installs still use `data/`. See [Vault.discardUpdate].
  final bool partialUpdate;

  String get artifactId => p.basename(dir);
  String get dataDir => p.join(dir, 'data');
  String get manifestPath => p.join(dir, 'manifest');

  /// This app's fields inside `vault.json` (EGL owns the top level).
  Map<String, dynamic>? get ours => json['assetVault'] as Map<String, dynamic>?;

  /// The account the build was downloaded with.
  String? get accountId => ours?['accountId'] as String?;
  String? get assetNamespace => ours?['assetNamespace'] as String?;
  String? get assetId => ours?['assetId'] as String?;
  String get title =>
      ours?['title'] as String? ?? json['title'] as String? ?? artifactId;
  String? get buildVersion =>
      ours?['buildVersion'] as String? ?? json['build'] as String?;

  /// `Windows` or `Mac`, the platform the build was requested for.
  String? get platform => ours?['platform'] as String?;
  List<String> get engineVersions => [
    for (final v in ours?['engineVersions'] as List? ?? const [])
      if (v is String) v,
  ];

  /// [ContentKind] decided from the manifest paths at download time.
  ContentKind? get kind =>
      ContentKind.values.where((k) => k.name == ours?['kind']).firstOrNull;

  /// Installed size of the build in bytes, from its manifest.
  int? get size => (ours?['size'] ?? json['size']) as int?;

  /// Parses the stored manifest. Throws when the entry is not [complete].
  Future<Manifest> readManifest() async =>
      Manifest.parse(await File(manifestPath).readAsBytes());
}

/// The vault directory: one EGL compatible folder per artifact,
/// `<artifactId>/data/...`, `vault.json`, and `manifest` written last.
class Vault {
  Vault(this.root);

  final String root;

  // Per isolate: catches two downloads of one artifact in the CLI and tests.
  static final _busy = <String>{};

  /// All entry folders, sorted by artifact id; empty when [root] does not
  /// exist. Folders of other tools and broken entries are listed (check
  /// [VaultEntry.complete]); plain files and hidden or unsafe names are not.
  Future<List<VaultEntry>> list() async {
    final d = Directory(root);
    if (!await d.exists()) return [];
    final out = <VaultEntry>[];
    await for (final e in d.list(followLinks: false)) {
      final name = p.basename(e.path);
      if (e is! Directory || name.startsWith('.') || !isPlainFolderName(name)) {
        continue;
      }
      out.add(await _read(e.path));
    }
    out.sort((a, b) => a.artifactId.compareTo(b.artifactId));
    return out;
  }

  /// The entry of [artifactId], or null when its folder does not exist.
  /// Throws [ArgumentError] when [artifactId] is not a plain folder name.
  Future<VaultEntry?> lookup(String artifactId) async {
    final dir = _dir(artifactId);
    return await Directory(dir).exists() ? _read(dir) : null;
  }

  Future<VaultEntry> _read(String dir) async {
    Map<String, dynamic> json = {};
    try {
      final j = jsonDecode(
        await File(p.join(dir, 'vault.json')).readAsString(),
      );
      if (j is Map<String, dynamic>) json = j;
    } on Object {
      // Foreign or broken entry.
    }
    if (json['assetVault'] is! Map<String, dynamic>) json.remove('assetVault');
    final complete = await File(p.join(dir, 'manifest')).exists();
    return VaultEntry(
      dir,
      json,
      complete: complete,
      partialUpdate:
          complete && await Directory(p.join(dir, 'data.new')).exists(),
    );
  }

  /// Downloads [version] of [item] for [platform] with [accountId] into the
  /// vault and returns the complete entry.
  ///
  /// A new or interrupted entry is written in place: verified files and the
  /// written part of the file it stopped in are kept. A complete entry
  /// (update, platform switch or repair) is staged in `data.new`, seeded
  /// with same-sized files of `data/`; only once every file verified is it
  /// swapped in, so a cancelled or failed update leaves the old build
  /// complete and usable, and the next run resumes in `data.new`.
  /// [onProgress] and [isCancelled] are passed to [download]. Throws
  /// [ArgumentError] for an unsafe artifact id, [StateError] when the same
  /// artifact is already downloading in this isolate (the app runs each
  /// download in its own isolate; `Downloads` keeps one job per artifact),
  /// plus whatever
  /// [FabClient] and [download] throw.
  Future<VaultEntry> downloadToVault(
    FabClient fab,
    String accountId,
    LibraryItem item,
    ProjectVersion version, {
    required String platform,
    http.Client? client,
    void Function(DownloadProgress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final dir = _dir(version.artifactId);
    if (!_busy.add(dir)) {
      throw StateError('${version.artifactId} is already downloading');
    }
    try {
      final data = Directory(p.join(dir, 'data'));
      final staging = Directory(p.join(dir, 'data.new'));
      final old = Directory(p.join(dir, 'data.old'));
      final marker = File(p.join(dir, 'manifest'));
      final staged = await marker.exists();
      if (!staged) await _recover(data, staging, old);
      final info = await fab.requestDownload(
        accountId,
        item,
        version,
        platform: platform,
      );
      final fetched = await fab.fetchManifest(info);
      final m = fetched.manifest;
      // download() rejects these too, but only after _seed copied files.
      final seen = <String>{};
      for (final f in m.files) {
        if (!isSafeRelativePath(f.path) || !seen.add(f.path.toLowerCase())) {
          throw FormatException('unsafe or duplicate path: ${f.path}');
        }
      }
      final target = staged ? staging : data;
      if (staged) await _seed(m, data.path, staging.path);
      await download(
        m,
        fetched.chunkBases,
        target.path,
        client: client,
        onProgress: onProgress,
        isCancelled: isCancelled,
        retryDelays: fab.retryDelays,
      );
      if (staged) {
        // A data.old an earlier run could not delete would block the swap;
        // failing here still leaves the old build complete.
        if (await old.exists()) await old.delete(recursive: true);
        // Without the marker a crash before the next one is written leaves
        // an incomplete entry that _recover finishes.
        await marker.delete();
        await data.rename(old.path);
        await staging.rename(data.path);
        await _deleteQuietly(old);
      }
      final now = DateTime.now().toUtc().toIso8601String();
      final prev = (await _read(dir)).json;
      final build = info.buildVersion.isEmpty
          ? m.buildVersion
          : info.buildVersion;
      await writeJsonAtomic(p.join(dir, 'vault.json'), {
        ...prev,
        'assetId': version.artifactId,
        'title': item.title,
        'version': build,
        'build': build,
        'size': m.totalSize,
        'description': item.description ?? '',
        'createdDate': prev['createdDate'] ?? now,
        'addedDate': prev['addedDate'] ?? now,
        'modifiedDate': now,
        'flags': 1,
        'vaultJSONVersion': 1,
        'assetVault': {
          'accountId': accountId,
          'assetNamespace': item.assetNamespace,
          'assetId': item.assetId,
          'title': item.title,
          'buildVersion': build,
          'platform': platform,
          'engineVersions': version.engineVersions,
          'kind': contentKind(m.files.map((f) => f.path)).name,
          'size': m.totalSize,
        },
      });
      await _writeBytesAtomic(marker.path, fetched.bytes);
      return await _read(dir);
    } finally {
      _busy.remove(dir);
    }
  }

  /// Deletes the entry folder of [artifactId]; nothing happens when it does
  /// not exist.
  Future<void> delete(String artifactId) async {
    final d = Directory(_dir(artifactId));
    if (!await d.exists()) return;
    // Marker first: an interrupted delete must not leave an entry that looks
    // complete with files missing.
    final marker = File(p.join(d.path, 'manifest'));
    if (await marker.exists()) await marker.delete();
    await d.delete(recursive: true);
  }

  /// Deletes the partly downloaded update (`data.new`) of the complete entry
  /// of [artifactId] and a leftover `data.old`; `data/`, `manifest` and
  /// `vault.json` stay. Nothing happens when the entry is missing or
  /// incomplete: there `data.new` may be a verified build the next download
  /// swaps in. Must not run while the artifact downloads.
  Future<void> discardUpdate(String artifactId) async {
    final dir = _dir(artifactId);
    if (!await File(p.join(dir, 'manifest')).exists()) return;
    for (final name in ['data.new', 'data.old']) {
      final d = Directory(p.join(dir, name));
      if (await d.exists()) await d.delete(recursive: true);
    }
  }

  /// Bytes used on disk by [entry]'s folder (all files, links not followed).
  Future<int> diskSize(VaultEntry entry) async {
    var total = 0;
    await for (final e in Directory(
      entry.dir,
    ).list(recursive: true, followLinks: false)) {
      if (e is File) total += await e.length();
    }
    return total;
  }

  String _dir(String artifactId) {
    if (!isPlainFolderName(artifactId) || artifactId.startsWith('.')) {
      throw ArgumentError.value(artifactId, 'artifactId', 'not a folder name');
    }
    return p.join(root, artifactId);
  }
}

/// Whether the library offers a different build of [entry]'s artifact for
/// the entry's platform than the one in the vault (see [otherBuildListed]).
/// False when the library item does not list the artifact or the entry's
/// platform is unknown.
bool updateAvailable(VaultEntry entry, LibraryItem item) {
  final v = item.projectVersions
      .where((v) => v.artifactId == entry.artifactId)
      .firstOrNull;
  final platform = entry.platform;
  return v != null &&
      platform != null &&
      otherBuildListed(v, platform, entry.buildVersion);
}

/// Whether [version] lists a build for [platform] other than [build].
///
/// Fab often lists only the Windows build, while a Mac download reports
/// e.g. `5.4.0-123+++UE5+Dev-Marketplace-Mac` for the Windows build
/// `...-Windows` of the same release. So when [platform] is not listed,
/// another platform's build is compared without the platform suffix. Legacy
/// builds of one release have different numbers per platform, so they are
/// compared only with a build listed for [platform].
bool otherBuildListed(ProjectVersion version, String platform, String? build) {
  final builds = version.buildVersions;
  final own = builds[platform];
  if (own != null) return own != build;
  if (version.isLegacy) return false;
  final any = builds.values.firstOrNull;
  if (any == null || build == null) return false;
  return _release(any) != _release(build);
}

String _release(String build) =>
    build.replaceFirst(RegExp(r'-(Windows|Win64|Mac|Linux)$'), '');

/// Puts an incomplete entry's folders back in order after a crash during a
/// staged update: a staged build (verified when the marker is gone) wins
/// over `data/`, and a `data/` moved aside comes back.
Future<void> _recover(Directory data, Directory staging, Directory old) async {
  if (await staging.exists()) {
    if (await old.exists()) await old.delete(recursive: true);
    if (await data.exists()) await data.rename(old.path);
    await staging.rename(data.path);
  } else if (!await data.exists() && await old.exists()) {
    await old.rename(data.path);
  }
  await _deleteQuietly(old);
}

/// Copies files of [from] that [to] lacks and whose size matches [m] into
/// [to]; [download] then verifies them like any other file present.
Future<void> _seed(Manifest m, String from, String to) async {
  String local(String root, String rel) => p.joinAll([root, ...rel.split('/')]);
  for (final f in m.files) {
    final src = File(local(from, f.path)), dst = File(local(to, f.path));
    if (await dst.exists() ||
        await File('${dst.path}.avpart').exists() ||
        !await src.exists() ||
        await src.length() != f.size) {
      continue;
    }
    await dst.parent.create(recursive: true);
    await src.copy(dst.path);
  }
}

/// A leftover that only costs disk space; the next run retries.
Future<void> _deleteQuietly(Directory d) async {
  try {
    if (await d.exists()) await d.delete(recursive: true);
  } on FileSystemException {
    // Kept for the next run.
  }
}

Future<void> _writeBytesAtomic(String path, Uint8List bytes) async {
  final tmp = File('$path.$pid.tmp');
  try {
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(path);
  } catch (_) {
    if (await tmp.exists()) await tmp.delete();
    rethrow;
  }
}
