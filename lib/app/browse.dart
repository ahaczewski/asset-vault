import 'dart:async';

import 'package:flutter/foundation.dart';

import 'asset.dart';
import 'library.dart';
import 'organization.dart';
import 'query.dart';

/// The grid's view of the library: the [query], its [results] and the
/// selection. Recomputes when the library, the organization, [status] or the
/// query changes.
class Browse extends ChangeNotifier {
  /// [flagsOf] gives an asset's [AssetFlag] bits by key; [status] notifies
  /// when they change.
  Browse(
    this.library,
    this.organization, {
    this.typingDelay = const Duration(milliseconds: 120),
    this.status,
    int Function(String key)? flagsOf,
  }) : flagsOf = flagsOf ?? _noFlags {
    library.addListener(_libraryChanged);
    organization.addListener(_recompute);
    status?.addListener(_recompute);
    _libraryChanged();
  }

  final Library library;
  final Organization organization;
  final Duration typingDelay;
  final Listenable? status;
  final int Function(String key) flagsOf;
  static int _noFlags(String _) => 0;

  final Query query = Query();
  List<Asset> results = const [];
  Facets facets = Facets(const []);

  /// Selected asset keys. One selected asset opens the detail panel.
  final Set<String> selected = {};

  /// Index into [results] that keyboard moves and Shift-click start from.
  int? anchor;

  List<Asset>? _libraryAssets;
  final _sorted = <SortBy, List<Asset>>{};
  Timer? _typing;

  /// The single selected asset, if exactly one is selected and visible.
  Asset? get focused {
    if (selected.length != 1) return null;
    final i = anchor;
    if (i != null && i < results.length && selected.contains(results[i].key)) {
      return results[i];
    }
    final key = selected.first;
    for (final a in results) {
      if (a.key == key) return a;
    }
    return null;
  }

  /// Changes the query through [change] and recomputes immediately.
  void update(void Function(Query q) change) {
    change(query);
    _typing?.cancel();
    _recompute();
  }

  /// Sets the search text, recomputing after a short pause in typing.
  void setText(String text) {
    query.text = text;
    _typing?.cancel();
    _typing = Timer(typingDelay, _recompute);
  }

  void clearFilters() => update((q) {
    q
      ..text = ''
      ..account = null
      ..kind = null
      ..legacy = null
      ..listingType = null
      ..engineVersion = null
      ..category = null
      ..tag = null
      ..favoritesOnly = false
      ..flags = 0
      ..hideCurrent = false;
  });

  /// Selects [index] of [results]. With [toggle] (Cmd/Ctrl-click) flips it in
  /// the selection; with [range] (Shift-click) selects from [anchor] to it.
  void select(int index, {bool toggle = false, bool range = false}) {
    final key = results[index].key;
    if (range && anchor != null) {
      final from = anchor!.clamp(0, results.length - 1);
      final lo = from < index ? from : index, hi = from < index ? index : from;
      if (!toggle) selected.clear();
      selected.addAll(results.sublist(lo, hi + 1).map((a) => a.key));
    } else if (toggle) {
      if (!selected.remove(key)) selected.add(key);
      anchor = index;
    } else {
      selected
        ..clear()
        ..add(key);
      anchor = index;
    }
    notifyListeners();
  }

  /// Moves the single selection by [delta] results, clamped. Returns the new
  /// index, or null when there is nothing to move.
  int? move(int delta) {
    if (results.isEmpty) return null;
    final i = ((anchor ?? -1) + delta).clamp(0, results.length - 1);
    select(i);
    return i;
  }

  void clearSelection() {
    if (selected.isEmpty) return;
    selected.clear();
    anchor = null;
    notifyListeners();
  }

  void _libraryChanged() {
    if (identical(library.assets, _libraryAssets)) return;
    _libraryAssets = library.assets;
    _sorted.clear();
    facets = Facets(library.assets);
    _recompute();
  }

  void _recompute() {
    final sorted = _sorted[query.sort] ??= sortAssets(
      library.assets,
      query.sort,
    );
    final words = searchWords(query.text);
    final org = organization;
    final anchorKey = anchor != null && anchor! < results.length
        ? results[anchor!].key
        : null;
    results = [
      for (final a in sorted)
        if (assetMatches(a, query, org[a.key], words, flagsOf(a.key))) a,
    ];
    final visible = {for (final a in results) a.key};
    selected.retainAll(visible);
    final i = anchorKey == null
        ? -1
        : results.indexWhere((a) => a.key == anchorKey);
    anchor = i >= 0 ? i : null;
    notifyListeners();
  }

  @override
  void dispose() {
    _typing?.cancel();
    library.removeListener(_libraryChanged);
    organization.removeListener(_recompute);
    status?.removeListener(_recompute);
    super.dispose();
  }
}
