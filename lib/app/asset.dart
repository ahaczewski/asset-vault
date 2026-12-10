import 'package:asset_vault/epic/epic.dart';
import 'package:asset_vault/vault/vault.dart'
    show isCodePlugin, normalizeEngineVersion;

enum AssetKind {
  assetPack('Asset pack'),
  plugin('Plugin'),
  completeProject('Complete project'),
  other('Other');

  const AssetKind(this.label);
  final String label;

  /// Kind from `distributionMethod`; Fab casing varies, so match substrings.
  static AssetKind of(String? distributionMethod) {
    final d = (distributionMethod ?? '').toLowerCase();
    if (d.contains('plugin')) return plugin;
    if (d.contains('project')) return completeProject;
    if (d.contains('asset')) return assetPack;
    return other;
  }
}

/// One grid entry: an asset (`<assetNamespace>/<assetId>`) owned by one or
/// more accounts. Derived fields are computed once so filtering stays cheap.
class Asset {
  /// [byAccount] holds each owning account's own merged entry; [order] is the
  /// position of the asset in the library listing, used to break sort ties.
  Asset(this.byAccount, this.order)
    : item = mergeLibrary(byAccount.values).single,
      assert(byAccount.isNotEmpty) {
    key = item.key;
    kind = AssetKind.of(item.distributionMethod);
    categories = item.categories;
    engineVersions = {
      for (final v in item.projectVersions) ...v.engineVersions,
    };
    codePlugin = isCodePlugin(item);
    engineRanks = {...engineVersions.map(engineRank).whereType<int>()};
    lowestEngineRank = engineRanks.isEmpty
        ? null
        : engineRanks.reduce((a, b) => a < b ? a : b);
    final images = item.images;
    thumbUrl = images.isEmpty ? null : pickImage(images).url;
    newest = images
        .map((i) => i.uploadedDate)
        .whereType<DateTime>()
        .fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
    searchText = [
      item.title,
      item.seller ?? '',
      ...categories,
    ].join('\n').toLowerCase();
    titleSort = item.title.toLowerCase();
    sellerSort = (item.seller ?? '').toLowerCase();
  }

  /// Entries per owning account id. Downloads must go through one of these
  /// accounts with that account's entry.
  final Map<String, LibraryItem> byAccount;

  /// The entries of all owners merged, for display.
  final LibraryItem item;
  final int order;
  late final String key;
  late final AssetKind kind;
  late final List<String> categories;
  late final Set<String> engineVersions;
  late final bool codePlugin;

  /// [engineRank]s of [engineVersions], and the lowest of them.
  late final Set<int> engineRanks;
  late final int? lowestEngineRank;
  late final String? thumbUrl;
  late final DateTime? newest;

  /// Lowercase title, seller and categories, for text search.
  late final String searchText;
  late final String titleSort;
  late final String sellerSort;

  Iterable<String> get owners => byAccount.keys;
  String get title => item.title;

  /// Whether a build of this asset can be used with the engine of [rank]
  /// (see [engineRank]): code plugins need that exact version, anything else
  /// fits newer engines too. Same rule as `pickArtifact`, without parsing.
  bool fitsEngine(int rank) => codePlugin
      ? engineRanks.contains(rank)
      : lowestEngineRank != null && lowestEngineRank! <= rank;
}

/// `UE_5.4` -> 5004, comparable as ints; null when unparseable.
int? engineRank(String engine) {
  final n = normalizeEngineVersion(engine);
  if (n == null) return null;
  final parts = n.substring(3).split('.');
  return int.parse(parts[0]) * 1000 + int.parse(parts[1]);
}

/// The narrowest image at least [minWidth] px wide, else the widest one.
/// [images] must not be empty.
FabImage pickImage(List<FabImage> images, {int minWidth = 300}) {
  FabImage? best;
  FabImage widest = images.first;
  for (final i in images) {
    final w = i.width ?? 0;
    if (w > (widest.width ?? 0)) widest = i;
    if (w >= minWidth && (best == null || w < best.width!)) best = i;
  }
  return best ?? widest;
}

final _blockEnd = RegExp(
  r'<\s*(br|/p|/li|/h\d|/div)\b[^>]*>',
  caseSensitive: false,
);
final _listItem = RegExp(r'<\s*li\b[^>]*>', caseSensitive: false);
final _tag = RegExp(r'<[^>]*>');
final _entity = RegExp(
  r'&(#x[0-9a-f]+|#\d+|amp|lt|gt|quot|apos|nbsp);',
  caseSensitive: false,
);
final _blankLines = RegExp(r'\n[ \t]*(\n[ \t]*)+');

/// Fab descriptions are HTML; this turns them into plain paragraphs.
String htmlToText(String html) {
  final s = html
      .replaceAll(_blockEnd, '\n')
      .replaceAll(_listItem, '- ')
      .replaceAll(_tag, '')
      .replaceAllMapped(_entity, (m) {
        final e = m[1]!.toLowerCase();
        if (e.startsWith('#x')) {
          return String.fromCharCode(int.parse(e.substring(2), radix: 16));
        }
        if (e.startsWith('#')) {
          return String.fromCharCode(int.parse(e.substring(1)));
        }
        return const {
          'amp': '&',
          'lt': '<',
          'gt': '>',
          'quot': '"',
          'apos': "'",
          'nbsp': ' ',
        }[e]!;
      });
  return s.replaceAll(_blankLines, '\n\n').trim();
}

/// Builds the unified asset list from each account's raw library results.
/// Engines are dropped and duplicates merged per account (see
/// [mergeLibrary]); then entries are joined across accounts by key. Order
/// follows the first account listing each asset, accounts taken in map order.
List<Asset> buildAssets(Map<String, List<Map<String, dynamic>>> rawByAccount) {
  final owners = <String, Map<String, LibraryItem>>{};
  for (final MapEntry(key: account, value: raw) in rawByAccount.entries) {
    for (final item in mergeLibrary(raw.map(LibraryItem.fromJson))) {
      (owners[item.key] ??= {})[account] = item;
    }
  }
  var i = 0;
  return [for (final byAccount in owners.values) Asset(byAccount, i++)];
}
