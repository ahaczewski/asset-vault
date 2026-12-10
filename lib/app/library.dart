import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:asset_vault/epic/epic.dart';
import 'package:asset_vault/vault/vault.dart'
    show describeError, isLoginExpired;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'asset.dart';

export 'package:asset_vault/vault/vault.dart'
    show describeError, isLoginExpired;

/// Sync state of one account, shown next to it in the UI.
class AccountState {
  AccountState(this.account);

  Account account;
  int count = 0;
  bool syncing = false;
  String? error;
  DateTime? syncedAt;

  /// The last sync failed because Epic no longer accepts the stored login;
  /// adding the account again replaces its tokens.
  bool needsLogin = false;

  /// Page where Epic wants the user to act (accept terms, verify) before
  /// the last sync can succeed.
  String? continuationUrl;

  String get id => account.id;
  String get name => account.displayName ?? account.id.substring(0, 8);
}

/// Accounts and their owned assets. Each account's raw library is cached at
/// `<dataDir>/library/<accountId>.json` as `{"fetchedAt", "results"}`, its
/// legacy Marketplace content at `<accountId>.legacy.json` (see [withLegacy]);
/// the cache files are the source of [assets], rebuilt off the UI isolate.
class Library extends ChangeNotifier {
  Library(this.store, this.fab, this.dataDir);

  final AccountStore store;
  final FabClient fab;
  final String dataDir;

  List<AccountState> accounts = [];
  List<Asset> assets = const [];

  /// False until accounts and caches were read once.
  bool loaded = false;

  /// Why the accounts could not be read at [start]; null when they were.
  String? error;
  int _generation = 0;
  final _syncs = <String, Future<void>>{};

  String _cachePath(String id) => p.join(dataDir, 'library', '$id.json');
  String _legacyPath(String id) =>
      p.join(dataDir, 'library', '$id.legacy.json');

  /// Shows the cached libraries, then (with [sync]) refreshes every account
  /// from Fab one after another.
  Future<void> start({bool sync = true}) async {
    try {
      await _reload();
    } on Object catch (e) {
      error = 'Cannot read the accounts in ${store.dir}: ${describeError(e)}';
    }
    loaded = true;
    notifyListeners();
    if (sync && error == null) await syncAll();
  }

  Future<void> syncAll() async {
    for (final a in [...accounts]) {
      await sync(a.id);
    }
  }

  /// Fetches the Fab library of account [id], then its legacy Marketplace
  /// content, and replaces their caches. Errors are kept in the account's
  /// [AccountState.error]; the old cache stays shown. A failed legacy fetch
  /// keeps the new Fab library.
  Future<void> sync(String id) {
    final state = _state(id);
    if (state == null || state.syncing) return _syncs[id] ?? Future.value();
    return _syncs[id] = _sync(state).whenComplete(() {
      // Returning the removed future would make it wait on itself.
      _syncs.remove(id);
    });
  }

  Future<void> _sync(AccountState state) async {
    final id = state.id;
    state
      ..syncing = true
      ..error = null
      ..needsLogin = false
      ..continuationUrl = null;
    notifyListeners();
    try {
      final raw = await fab.fetchLibrary(id);
      if (_state(id) != state) return;
      await _writeCache(_cachePath(id), {
        'fetchedAt': DateTime.now().toUtc().toIso8601String(),
        'results': raw,
      });
      await _rebuild();
      try {
        final legacy = await fab.fetchLegacyLibrary(id, fabLibrary: raw);
        if (_state(id) != state) return;
        await _writeCache(_legacyPath(id), {
          'fetchedAt': DateTime.now().toUtc().toIso8601String(),
          ...legacy,
        });
        await _rebuild();
      } on Object catch (e) {
        state.error = 'Legacy Marketplace items: ${describeError(e)}';
      }
    } on Object catch (e) {
      state
        ..error = describeError(e)
        ..needsLogin = isLoginExpired(e)
        ..continuationUrl = e is EpicApiException ? e.continuationUrl : null;
    } finally {
      final unsaved = store.saveError(id);
      if (unsaved != null) {
        state.error =
            'Could not save the refreshed login, so it lasts only until the '
            'app quits: ${describeError(unsaved)}';
      }
      state.syncing = false;
      notifyListeners();
    }
  }

  /// Logs in with an authorization code (bare or the pasted JSON page), then
  /// syncs the account in the background. Throws what
  /// [AccountStore.addAccount] throws.
  Future<Account> addAccount(String codeOrJson) async {
    final account = await store.addAccount(codeOrJson);
    await _reload();
    error = null;
    notifyListeners();
    sync(account.id);
    return account;
  }

  /// Deletes the account's token file and library cache. The account leaves
  /// [accounts] at once, so no new sync or download of it starts; the files
  /// go after a running sync of it ends and [stop] completes (a token
  /// refresh in either would write the token file back).
  Future<void> removeAccount(String id, {Future<void> Function()? stop}) async {
    accounts.removeWhere((a) => a.id == id);
    notifyListeners();
    await _syncs[id];
    await stop?.call();
    await store.remove(id);
    for (final path in [_cachePath(id), _legacyPath(id)]) {
      final f = File(path);
      if (await f.exists()) await f.delete();
    }
    await _reload();
    notifyListeners();
  }

  AccountState? _state(String id) {
    for (final a in accounts) {
      if (a.id == id) return a;
    }
    return null;
  }

  Future<void> _reload() async {
    final old = {for (final a in accounts) a.id: a};
    accounts = [
      for (final a in await store.accounts())
        (old[a.id]?..account = a) ?? AccountState(a),
    ];
    await _rebuild();
  }

  Future<void> _rebuild() async {
    final gen = ++_generation;
    final paths = {
      for (final a in accounts) a.id: (_cachePath(a.id), _legacyPath(a.id)),
    };
    final result = await _loadInIsolate(paths);
    if (gen != _generation) return;
    assets = result.assets;
    for (final a in accounts) {
      a.count = result.counts[a.id] ?? 0;
      final cacheError = result.errors[a.id];
      if (cacheError != null) a.error ??= cacheError;
      a.syncedAt = result.fetchedAt[a.id] ?? a.syncedAt;
    }
  }
}

class _Loaded {
  _Loaded(this.assets, this.counts, this.errors, this.fetchedAt);

  final List<Asset> assets;
  final Map<String, int> counts;
  final Map<String, String> errors;
  final Map<String, DateTime> fetchedAt;
}

// Top-level so the isolate closures cannot capture a Library. Encoding a
// library of thousands of items would stall frames.
Future<void> _writeCache(String path, Map<String, Object?> json) =>
    Isolate.run(() => writeJsonAtomic(path, json));
Future<_Loaded> _loadInIsolate(Map<String, (String, String)> paths) =>
    Isolate.run(() => _loadCaches(paths));

Future<_Loaded> _loadCaches(Map<String, (String, String)> paths) async {
  final raw = <String, List<Map<String, dynamic>>>{};
  final errors = <String, String>{};
  final fetchedAt = <String, DateTime>{};
  for (final MapEntry(key: id, value: (path, _)) in paths.entries) {
    final f = File(path);
    if (!f.existsSync()) continue;
    try {
      final j = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      raw[id] = (j['results'] as List).cast<Map<String, dynamic>>();
      final at = DateTime.tryParse(j['fetchedAt'] as String? ?? '');
      if (at != null) fetchedAt[id] = at;
    } on Object catch (e) {
      errors[id] = 'Library cache unreadable, sync to replace it: $e';
    }
  }
  // Every account's Fab library first: legacy content of one account may
  // belong to an asset only another account has on Fab.
  final fab = {...raw};
  for (final MapEntry(key: id, value: (_, legacyPath)) in paths.entries) {
    final legacy = File(legacyPath);
    if (!fab.containsKey(id) || !legacy.existsSync()) continue;
    try {
      raw[id] = withLegacy(
        fab[id]!,
        jsonDecode(legacy.readAsStringSync()) as Map<String, dynamic>,
        others: [
          for (final MapEntry(:key, :value) in fab.entries)
            if (key != id) ...value,
        ],
      );
    } on Object catch (e) {
      errors[id] = 'Legacy library cache unreadable, sync to replace it: $e';
    }
  }
  final assets = buildAssets(raw);
  final counts = <String, int>{};
  for (final a in assets) {
    for (final o in a.owners) {
      counts[o] = (counts[o] ?? 0) + 1;
    }
  }
  return _Loaded(assets, counts, errors, fetchedAt);
}
