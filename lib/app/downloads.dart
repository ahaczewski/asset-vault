import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:asset_vault/epic/epic.dart';
import 'package:asset_vault/vault/vault.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'asset.dart';
import 'library.dart';
import 'query.dart';

enum JobState { queued, running, done, failed, cancelled }

/// One download of an artifact into the vault. Notifies on progress (at most
/// ~10 times a second) and state changes.
class DownloadJob extends ChangeNotifier {
  DownloadJob._(
    this.assetKey,
    this.title,
    this.accountId,
    this.item,
    this.artifactId,
    this.platform,
  ) {
    _result.future.ignore();
  }

  final String assetKey;
  final String title;
  final String accountId;

  /// The downloading account's own library entry.
  final LibraryItem item;
  final String artifactId;
  final String platform;

  JobState state = JobState.queued;
  int bytesDone = 0;
  int bytesTotal = 0;

  /// Manifest path being written; null while existing files are checked.
  String? currentFile;

  /// Bytes per second over the last second or so.
  double speed = 0;

  /// Plain-language reason when [state] is [JobState.failed].
  String? error;
  bool cancelRequested = false;

  bool get active => state == JobState.queued || state == JobState.running;
  double? get fraction => bytesTotal == 0 ? null : bytesDone / bytesTotal;

  /// Completes with the complete vault entry, or throws [DownloadFailed] or
  /// [DownloadCancelled].
  Future<VaultEntry> get result => _result.future;
  final _result = Completer<VaultEntry>();

  SendPort? _control;
  int _sampleBytes = 0;
  DateTime? _sampleAt;

  void _progress(int done, int total, String? file) {
    bytesDone = done;
    bytesTotal = total;
    currentFile = file;
    final now = DateTime.now();
    final at = _sampleAt;
    if (at == null || file == null) {
      _sampleAt = now;
      _sampleBytes = done;
    } else if (now.difference(at) >= const Duration(seconds: 1)) {
      speed = (done - _sampleBytes) * 1e6 / now.difference(at).inMicroseconds;
      _sampleAt = now;
      _sampleBytes = done;
    }
    notifyListeners();
  }
}

/// A download ended with an error; [message] is meant for the user.
class DownloadFailed implements Exception {
  DownloadFailed(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The vault: its entries by artifact id, the download queue, and per-asset
/// [AssetFlag] bits for badges and filters.
///
/// Each download runs in its own isolate (hashing and inflating GBs would
/// stall the UI); token refreshes stay on this isolate, where
/// [AccountStore] serializes them. Notifies on structural changes only
/// (entries, job states); progress goes through each [DownloadJob].
class Downloads extends ChangeNotifier {
  /// [fabBase] and [retryDelays] are passed to the [FabClient] of each job;
  /// overridable for tests.
  Downloads(
    this.library, {
    this.parallel = 2,
    this.fabBase,
    this.retryDelays = defaultRetryDelays,
  }) {
    library.addListener(_reindex);
  }

  final Library library;
  final int parallel;
  final Uri? fabBase;
  final List<Duration> retryDelays;

  /// Vault directory; empty until [start].
  String root = '';
  Settings? _settings;

  /// False until the vault was listed once.
  bool loaded = false;
  Map<String, VaultEntry> entries = {};

  /// All jobs of this run, oldest first.
  final jobs = <DownloadJob>[];
  final _active = <String, DownloadJob>{};
  final _installing = <String, int>{};

  /// Entries no library asset lists (other tools, removed listings).
  List<VaultEntry> orphans = [];
  Map<String, int> _flags = {};

  /// [AssetFlag.inVault], [AssetFlag.update] and [AssetFlag.downloading]
  /// bits of the asset with [key].
  int flagsOf(String key) => _flags[key] ?? 0;

  /// The queued or running job of [artifactId], else its newest job.
  DownloadJob? jobFor(String artifactId) =>
      _active[artifactId] ??
      jobs.reversed.where((j) => j.artifactId == artifactId).firstOrNull;

  bool get busy => _active.isNotEmpty || _installing.isNotEmpty;

  /// Why the vault folder could not be listed; null when it could.
  String? error;
  int _generation = 0;
  bool isBusy(String artifactId) =>
      _active.containsKey(artifactId) || _installing.containsKey(artifactId);

  // A vault folder the user chose is never created implicitly: missing, it
  // is most likely on a drive that is not plugged in.
  bool _chosen = false;

  String get _missing =>
      'The vault folder $root is missing. Reconnect its drive, or choose '
      'another folder in Settings.';

  Future<void> start(Settings settings) async {
    _settings = settings;
    root = settings.vaultPath;
    _chosen = settings.json['vaultPath'] is String;
    await refresh();
  }

  /// Re-lists the vault off the UI isolate.
  Future<void> refresh() async {
    final gen = ++_generation;
    List<VaultEntry> list;
    try {
      if (_chosen && !await Directory(root).exists()) {
        throw StateError(_missing);
      }
      list = await _listVault(root);
      if (gen != _generation) return;
      error = null;
    } on StateError catch (e) {
      if (gen != _generation) return;
      list = const [];
      error = e.message;
    } on Object catch (e) {
      if (gen != _generation) return;
      list = const [];
      error = 'Cannot read the vault folder: ${describeError(e)}';
    }
    entries = {for (final e in list) e.artifactId: e};
    loaded = true;
    _reindex();
  }

  /// Points the app at another vault directory and saves the setting. Files
  /// are not moved. Throws [StateError] while downloads or installs run.
  Future<void> setRoot(String path) async {
    if (busy) {
      throw StateError('Wait for downloads and installs to finish first.');
    }
    root = path;
    _chosen = true;
    _settings?.vaultPath = path;
    await _settings?.save();
    loaded = false;
    await refresh();
  }

  /// Queues a download of [version] of [asset] with [accountId] (one of
  /// [Asset.byAccount]) for [platform]. Returns the job already queued or
  /// running for that artifact, if any. Throws [StateError] while the
  /// artifact is being installed.
  DownloadJob download(
    Asset asset,
    String accountId,
    ProjectVersion version,
    String platform,
  ) {
    final item = asset.byAccount[accountId];
    if (item == null) throw ArgumentError.value(accountId, 'accountId');
    return _enqueue(
      DownloadJob._(
        asset.key,
        asset.title,
        accountId,
        item,
        version.artifactId,
        platform,
      ),
    );
  }

  /// Queues [job] again as a new job (after a failure or cancel).
  DownloadJob retry(DownloadJob job) => _enqueue(
    DownloadJob._(
      job.assetKey,
      job.title,
      job.accountId,
      job.item,
      job.artifactId,
      job.platform,
    ),
  );

  DownloadJob _enqueue(DownloadJob job) {
    final running = _active[job.artifactId];
    if (running != null) return running;
    if (_installing.containsKey(job.artifactId)) {
      throw StateError('${job.title} is being installed.');
    }
    if (!library.accounts.any((a) => a.id == job.accountId)) {
      throw StateError('The account was removed.');
    }
    jobs.add(job);
    _active[job.artifactId] = job;
    _pump();
    _reindex();
    return job;
  }

  /// The complete vault entry of [version]: as it is when the vault has one,
  /// whatever its build or platform (replacing a complete entry is the
  /// user's choice, see [isCurrent]), else downloaded for [platform]; a
  /// running download of it is awaited. Throws what [DownloadJob.result]
  /// throws.
  Future<VaultEntry> ensure(
    Asset asset,
    String accountId,
    ProjectVersion version,
    String platform,
  ) {
    final e = entries[version.artifactId];
    if (e != null && e.complete && !_active.containsKey(version.artifactId)) {
      return Future.value(e);
    }
    return download(asset, accountId, version, platform).result;
  }

  /// Whether [e] is a complete build for [platform] that the library of
  /// [item] has no newer build of.
  static bool isCurrent(VaultEntry e, LibraryItem item, String platform) =>
      e.complete &&
      (e.platform == null || e.platform == platform) &&
      !updateAvailable(e, item);

  /// Cancels [job]: a queued job at once, a running one at its next check.
  /// Files verified so far and the written part of the current file stay;
  /// downloading again resumes.
  void cancel(DownloadJob job) {
    if (!job.active || job.cancelRequested) return;
    job.cancelRequested = true;
    if (job.state == JobState.queued) {
      _finish(job, JobState.cancelled, null);
    } else {
      job._control?.send('cancel');
      job.notifyListeners();
    }
  }

  /// Cancels the downloads of [accountId] and waits until they stopped, so
  /// none asks for its tokens any more.
  Future<void> cancelAccount(String accountId) async {
    final mine = jobs.where((j) => j.active && j.accountId == accountId);
    for (final j in [...mine]) {
      cancel(j);
    }
    await Future.wait([
      for (final j in mine) j.result.then<void>((_) {}, onError: (_) {}),
    ]);
  }

  /// Cancels all downloads and waits for them and for running installs to
  /// stop, so quitting leaves no half-copied install, but at most [limit]
  /// so a stuck copy cannot keep the app from quitting. Downloads resume on
  /// the next start.
  Future<void> shutdown({Duration limit = const Duration(seconds: 30)}) async {
    final deadline = DateTime.now().add(limit);
    final running = [...jobs.where((j) => j.active)];
    for (final j in running) {
      cancel(j);
    }
    await Future.wait([
      for (final j in running) j.result.then<void>((_) {}, onError: (_) {}),
    ]).timeout(limit, onTimeout: () => const []);
    while (_installing.isNotEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  /// Drops finished, failed and cancelled jobs from [jobs].
  void clearFinished() {
    jobs.removeWhere((j) => !j.active);
    notifyListeners();
  }

  /// Deletes the vault entry of [artifactId]. Throws [StateError] while it
  /// downloads or installs.
  Future<void> delete(String artifactId) async {
    if (isBusy(artifactId)) {
      throw StateError('It is downloading or being installed.');
    }
    await _deleteEntry(root, artifactId);
    await refresh();
  }

  /// Bytes the entry uses on disk, counted off the UI isolate.
  Future<int> diskSize(VaultEntry entry) => _diskSize(root, entry);

  /// Runs [use] with the complete entry of [artifactId] while blocking
  /// downloads and deletes of it. Throws [StateError] when it is missing,
  /// incomplete or downloading.
  Future<T> withEntry<T>(
    String artifactId,
    Future<T> Function(VaultEntry e) use,
  ) async {
    final e = entries[artifactId];
    if (e == null || !e.complete || _active.containsKey(artifactId)) {
      throw StateError('$artifactId is not fully in the vault.');
    }
    _installing[artifactId] = (_installing[artifactId] ?? 0) + 1;
    try {
      return await use(e);
    } finally {
      final n = _installing[artifactId]! - 1;
      n == 0 ? _installing.remove(artifactId) : _installing[artifactId] = n;
    }
  }

  void _pump() {
    final running = jobs.where((j) => j.state == JobState.running).length;
    final next = jobs
        .where((j) => j.state == JobState.queued)
        .take(parallel - running);
    for (final j in [...next]) {
      _run(j);
    }
  }

  Future<void> _run(DownloadJob job) async {
    job.state = JobState.running;
    job.notifyListeners();
    notifyListeners();
    final rx = ReceivePort();
    final end = Completer<(JobState, String?)>();
    rx.listen((m) {
      switch (m) {
        case SendPort control:
          job._control = control;
          if (job.cancelRequested) control.send('cancel');
        case ('progress', int done, int total, String? file):
          job._progress(done, total, file);
        case ('token', int id, String account, String? rejected):
          _token(job, id, account, rejected);
        case ('done',):
          if (!end.isCompleted) end.complete((JobState.done, null));
        case ('cancelled',):
          if (!end.isCompleted) end.complete((JobState.cancelled, null));
        case ('error', String message):
          if (!end.isCompleted) end.complete((JobState.failed, message));
        case [final error, _]:
          if (!end.isCompleted) end.complete((JobState.failed, '$error'));
        case null:
          if (!end.isCompleted) {
            end.complete((
              JobState.failed,
              'The download stopped unexpectedly.',
            ));
          }
      }
    });
    try {
      if (_chosen && !await Directory(root).exists()) {
        throw StateError(_missing);
      }
      await Isolate.spawn(
        _jobMain,
        _JobArgs(
          rx.sendPort,
          root,
          job.accountId,
          job.item.json,
          job.artifactId,
          job.platform,
          fabBase,
          retryDelays,
        ),
        onError: rx.sendPort,
        onExit: rx.sendPort,
        debugName: 'download ${job.artifactId}',
      );
    } on Object catch (e) {
      if (!end.isCompleted) end.complete((JobState.failed, describeError(e)));
    }
    var (state, error) = await end.future;
    rx.close();
    VaultEntry? entry;
    try {
      if (state == JobState.done) entry = await _lookup(root, job.artifactId);
      await refresh();
    } on Object catch (e) {
      error ??= describeError(e);
    } finally {
      _finish(job, state, error, entry);
    }
  }

  Future<void> _token(
    DownloadJob job,
    int id,
    String account,
    String? rejected,
  ) async {
    Object reply;
    try {
      reply = (
        id,
        await library.store.accessToken(account, rejected: rejected),
        null,
      );
    } on EpicApiException catch (e) {
      reply = (id, null, [e.statusCode, e.errorCode, e.errorMessage]);
    } on Object catch (e) {
      reply = (id, null, [describeError(e)]);
    }
    job._control?.send(reply);
  }

  void _finish(
    DownloadJob job,
    JobState state,
    String? error, [
    VaultEntry? entry,
  ]) {
    job.state = state;
    job.error = error;
    if (_active[job.artifactId] == job) _active.remove(job.artifactId);
    switch (state) {
      case JobState.done:
        final e = entry;
        if (e != null && e.complete) {
          job._result.complete(e);
        } else {
          job.state = JobState.failed;
          job.error = 'The download finished but the vault entry is missing.';
          job._result.completeError(DownloadFailed(job.error!));
        }
      case JobState.cancelled:
        job._result.completeError(DownloadCancelled());
      default:
        job._result.completeError(DownloadFailed(error ?? 'Download failed.'));
    }
    job.notifyListeners();
    _pump();
    _reindex();
  }

  void _reindex() {
    final flags = <String, int>{};
    final listed = <String>{};
    for (final a in library.assets) {
      var f = 0;
      for (final v in a.item.projectVersions) {
        listed.add(v.artifactId);
        if (_active.containsKey(v.artifactId)) f |= AssetFlag.downloading;
        final e = entries[v.artifactId];
        if (e == null || !e.complete) continue;
        f |= AssetFlag.inVault;
        final item = a.byAccount[e.accountId] ?? a.item;
        if (updateAvailable(e, item)) f |= AssetFlag.update;
      }
      if (f != 0) flags[a.key] = f;
    }
    _flags = flags;
    orphans = [
      for (final e in entries.values)
        if (!listed.contains(e.artifactId)) e,
    ];
    notifyListeners();
  }

  @override
  void dispose() {
    library.removeListener(_reindex);
    super.dispose();
  }
}

// Top-level so the isolate closures capture only their arguments.
Future<List<VaultEntry>> _listVault(String root) =>
    Isolate.run(() => Vault(root).list());
Future<VaultEntry?> _lookup(String root, String artifactId) =>
    Isolate.run(() => Vault(root).lookup(artifactId));
Future<void> _deleteEntry(String root, String artifactId) => Isolate.run(() {
  // The vault may be pointed at a folder holding other things; only delete
  // folders laid out like vault entries.
  final dir = p.join(root, artifactId);
  if (Directory(dir).existsSync() &&
      !File(p.join(dir, 'vault.json')).existsSync() &&
      !File(p.join(dir, 'manifest')).existsSync()) {
    throw StateError('$dir does not look like a vault entry; not deleting.');
  }
  return Vault(root).delete(artifactId);
});
Future<int> _diskSize(String root, VaultEntry e) =>
    Isolate.run(() => Vault(root).diskSize(e));

class _JobArgs {
  _JobArgs(
    this.port,
    this.root,
    this.accountId,
    this.item,
    this.artifactId,
    this.platform,
    this.fabBase,
    this.retryDelays,
  );

  final SendPort port;
  final String root;
  final String accountId;
  final Map<String, dynamic> item;
  final String artifactId;
  final String platform;
  final Uri? fabBase;
  final List<Duration> retryDelays;
}

/// Asks the main isolate for tokens, so refresh-token rotation happens in
/// one place: file locks do not exclude isolates of the same process.
class _RemoteTokens extends AccountStore {
  _RemoteTokens(this._ask) : super('');

  final Future<String> Function(String accountId, String? rejected) _ask;

  @override
  Future<String> accessToken(String accountId, {String? rejected}) =>
      _ask(accountId, rejected);
}

Future<void> _jobMain(_JobArgs a) async {
  final rx = ReceivePort();
  a.port.send(rx.sendPort);
  var cancelled = false;
  var nextId = 0;
  final waiting = <int, Completer<String>>{};
  rx.listen((m) {
    switch (m) {
      case 'cancel':
        cancelled = true;
      case (int id, String token, null):
        waiting.remove(id)?.complete(token);
      case (int id, null, [int status, String? code, String? message]):
        waiting
            .remove(id)
            ?.completeError(EpicApiException(status, code, message));
      case (int id, null, [String message]):
        waiting.remove(id)?.completeError(StateError(message));
    }
  });
  final tokens = _RemoteTokens((account, rejected) {
    final id = nextId++;
    final c = waiting[id] = Completer<String>();
    a.port.send(('token', id, account, rejected));
    return c.future;
  });
  final fab = FabClient(tokens, base: a.fabBase, retryDelays: a.retryDelays);
  Object result;
  try {
    final item = LibraryItem.fromJson(a.item);
    final version = item.projectVersions.firstWhere(
      (v) => v.artifactId == a.artifactId,
      orElse: () => throw StateError('The library no longer lists this build.'),
    );
    var last = DateTime(0);
    await Vault(a.root).downloadToVault(
      fab,
      a.accountId,
      item,
      version,
      platform: a.platform,
      onProgress: (p) {
        final now = DateTime.now();
        if (now.difference(last) < const Duration(milliseconds: 100)) return;
        last = now;
        a.port.send(('progress', p.bytesDone, p.bytesTotal, p.currentFile));
      },
      isCancelled: () => cancelled,
    );
    result = ('done',);
  } on DownloadCancelled {
    result = ('cancelled',);
  } on Object catch (e) {
    result = ('error', describeError(e));
  }
  // Exits at once, also with idle HTTP connections still open.
  Isolate.exit(a.port, result);
}
