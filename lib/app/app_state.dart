import 'dart:io';

import 'package:asset_vault/epic/epic.dart';
import 'package:asset_vault/vault/vault.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import 'browse.dart';
import 'downloads.dart';
import 'library.dart';
import 'organization.dart';
import 'projects.dart';
import 'query.dart';
import 'thumbs.dart';

/// Everything the UI works with, created once per app run.
class AppState {
  /// [environment] is what `Settings.load` reads (default: the process
  /// environment). [downloads] defaults to one over [library].
  AppState({
    required this.library,
    required this.organization,
    required this.thumbs,
    Downloads? downloads,
    this.environment,
  }) : downloads = downloads ?? Downloads(library) {
    projects = Projects(library, this.downloads);
    browse = Browse(
      library,
      organization,
      status: Listenable.merge([this.downloads, projects]),
      flagsOf: flagsOf,
    );
  }

  /// Wires the app to [dir] (see [dataDir()] for the default). [fabBase]
  /// sends downloads to a local stand-in for Epic, for probes.
  factory AppState.forDataDir(String dir, {Uri? fabBase}) {
    final accounts = p.join(dir, 'accounts');
    final store = AccountStore(accounts, safe: osSafe(accounts));
    final library = Library(store, FabClient(store), dir);
    return AppState(
      library: library,
      downloads: Downloads(library, fabBase: fabBase),
      organization: Organization(p.join(dir, 'organization.json')),
      thumbs: ThumbCache(p.join(dir, 'thumbs')),
      environment: dir == dataDir()
          ? null
          : {...Platform.environment, 'ASSET_VAULT_DATA': dir},
    );
  }

  final Library library;
  final Organization organization;
  final ThumbCache thumbs;
  final Downloads downloads;
  late final Projects projects;
  late final Browse browse;
  final Map<String, String>? environment;

  /// Grid card size, saved in settings.
  final density = ValueNotifier(Density.medium);

  /// Null until [start] read `settings.json`.
  Settings? settings;

  /// The asset's [AssetFlag] bits; O(1).
  int flagsOf(String key) => downloads.flagsOf(key) | projects.flagsOf(key);

  /// Loads local state, then syncs the libraries in the background (with
  /// [sync]).
  Future<void> start({bool sync = true}) async {
    try {
      await thumbs.init();
    } on FileSystemException {
      // An unreadable cache dir only costs re-downloads.
    }
    final s = settings = await Settings.load(environment: environment);
    _loadPrefs(s);
    await organization.load();
    await library.start(sync: false);
    await Future.wait([downloads.start(s), projects.start(s)]);
    if (sync) library.syncAll();
  }

  /// Removes the account: no new sync or download of it starts, its
  /// downloads are cancelled, then its tokens and caches are deleted.
  Future<void> removeAccount(String id) =>
      library.removeAccount(id, stop: () => downloads.cancelAccount(id));

  void _loadPrefs(Settings s) {
    final sort = SortBy.values.where((v) => v.name == s.json['sort']);
    if (sort.isNotEmpty) browse.update((q) => q.sort = sort.single);
    final size = Density.values.where((v) => v.name == s.json['cardSize']);
    if (size.isNotEmpty) density.value = size.single;
    var sorted = browse.query.sort;
    browse.addListener(() {
      if (browse.query.sort == sorted) return;
      sorted = browse.query.sort;
      s.json['sort'] = sorted.name;
      s.save().ignore();
    });
    density.addListener(() {
      s.json['cardSize'] = density.value.name;
      s.save().ignore();
    });
  }
}

/// Makes the [AppState] reachable from any widget below it.
class AppScope extends InheritedWidget {
  const AppScope({super.key, required this.state, required super.child});

  final AppState state;

  static AppState of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<AppScope>()!.state;

  @override
  bool updateShouldNotify(AppScope oldWidget) => state != oldWidget.state;
}
