import 'package:asset_vault/vault/vault.dart' show compareEngineVersions;
import 'asset.dart';
import 'organization.dart';

enum SortBy {
  title('Title'),
  seller('Seller'),
  newest('Newest');

  const SortBy(this.label);
  final String label;
}

/// Grid card size.
enum Density {
  small('S', 180),
  medium('M', 240),
  large('L', 320);

  const Density(this.label, this.cardWidth);
  final String label;

  /// Target card width; actual cards stretch to fill the row.
  final double cardWidth;
}

/// Per-asset vault and project state bits, see `AppState.flagsOf`.
abstract final class AssetFlag {
  /// A complete build of one of the asset's artifacts is in the vault.
  static const inVault = 1;

  /// The library has a newer build than the vault or the current project.
  static const update = 2;

  /// Installed as a plugin in the current project.
  static const installed = 4;

  /// Queued or downloading.
  static const downloading = 8;
}

/// What the grid shows. Null filter fields mean "any".
class Query {
  String text = '';
  String? account;
  AssetKind? kind;

  /// True: only legacy Marketplace assets missing from Fab; false: only
  /// Fab assets.
  bool? legacy;
  String? listingType;

  /// E.g. `UE_5.3`: only assets usable with that engine version (asset
  /// packs for it or older, code plugins for exactly it).
  String? get engineVersion => _engineVersion;
  set engineVersion(String? v) {
    _engineVersion = v;
    _engineRank = v == null ? null : engineRank(v);
  }

  String? _engineVersion;
  int? _engineRank;
  String? category;
  String? tag;
  bool favoritesOnly = false;

  /// Only assets with all of these [AssetFlag] bits.
  int flags = 0;

  /// Hides assets whose vault builds are all current ([AssetFlag.inVault]
  /// without [AssetFlag.update]).
  bool hideCurrent = false;
  bool showHidden = false;
  SortBy sort = SortBy.title;

  bool get hasFilters =>
      text.isNotEmpty ||
      account != null ||
      kind != null ||
      legacy != null ||
      listingType != null ||
      engineVersion != null ||
      category != null ||
      tag != null ||
      favoritesOnly ||
      flags != 0 ||
      hideCurrent;
}

/// Lowercase search words of [text].
List<String> searchWords(String text) => text
    .toLowerCase()
    .split(RegExp(r'\s+'))
    .where((w) => w.isNotEmpty)
    .toList();

/// Whether [a] passes every filter of [q]. [words] is `searchWords(q.text)`;
/// each word must occur in the title, seller, categories or tags. [flags]
/// are the asset's [AssetFlag] bits.
bool assetMatches(
  Asset a,
  Query q,
  AssetNotes? notes,
  List<String> words, [
  int flags = 0,
]) {
  if (flags & q.flags != q.flags) return false;
  if (q.hideCurrent &&
      flags & (AssetFlag.inVault | AssetFlag.update) == AssetFlag.inVault) {
    return false;
  }
  if (!q.showHidden && (notes?.hidden ?? false)) return false;
  if (q.favoritesOnly && !(notes?.favorite ?? false)) return false;
  if (q.account != null && !a.byAccount.containsKey(q.account)) return false;
  if (q.kind != null && a.kind != q.kind) return false;
  if (q.legacy != null && a.item.isLegacy != q.legacy) return false;
  if (q.listingType != null && a.item.listingType != q.listingType) {
    return false;
  }
  if (q.engineVersion != null &&
      (q._engineRank == null || !a.fitsEngine(q._engineRank!))) {
    return false;
  }
  if (q.category != null && !a.categories.contains(q.category)) return false;
  if (q.tag != null && !(notes?.tags.contains(q.tag) ?? false)) return false;
  if (words.isEmpty) return true;
  final tags = notes == null || notes.tags.isEmpty
      ? ''
      : notes.tags.join('\n').toLowerCase();
  for (final w in words) {
    if (!a.searchText.contains(w) && !tags.contains(w)) return false;
  }
  return true;
}

/// [assets] sorted by [sort]; ties keep library order.
List<Asset> sortAssets(List<Asset> assets, SortBy sort) {
  int byOrder(Asset a, Asset b) => a.order.compareTo(b.order);
  final out = [...assets];
  switch (sort) {
    case SortBy.title:
      out.sort((a, b) {
        final c = a.titleSort.compareTo(b.titleSort);
        return c != 0 ? c : byOrder(a, b);
      });
    case SortBy.seller:
      out.sort((a, b) {
        final c = a.sellerSort.compareTo(b.sellerSort);
        if (c != 0) return c;
        final t = a.titleSort.compareTo(b.titleSort);
        return t != 0 ? t : byOrder(a, b);
      });
    case SortBy.newest:
      final epoch = DateTime.fromMillisecondsSinceEpoch(0);
      out.sort((a, b) {
        final c = (b.newest ?? epoch).compareTo(a.newest ?? epoch);
        return c != 0 ? c : byOrder(a, b);
      });
  }
  return out;
}

/// Filter choices offered in the sidebar, with asset counts over the whole
/// library.
class Facets {
  Facets(List<Asset> assets) {
    for (final a in assets) {
      _add(kinds, a.kind);
      _add(sources, a.item.isLegacy);
      final lt = a.item.listingType;
      if (lt != null) _add(listingTypes, lt);
      for (final c in a.categories) {
        _add(categories, c);
      }
      for (final v in a.engineVersions) {
        _add(engineVersions, v);
      }
    }
  }

  final kinds = <AssetKind, int>{};

  /// Asset counts by [LibraryItem.isLegacy].
  final sources = <bool, int>{};
  final listingTypes = <String, int>{};
  final categories = <String, int>{};
  final engineVersions = <String, int>{};

  List<AssetKind> get sortedKinds =>
      AssetKind.values.where(kinds.containsKey).toList();
  List<String> get sortedListingTypes => _sorted(listingTypes.keys);
  List<String> get sortedCategories => _sorted(categories.keys);

  /// Newest first.
  List<String> get sortedEngineVersions =>
      engineVersions.keys.toList()..sort((a, b) => compareEngineVersions(b, a));

  static void _add<K>(Map<K, int> m, K k) => m[k] = (m[k] ?? 0) + 1;
  static List<String> _sorted(Iterable<String> s) =>
      s.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}
