import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asset_vault/epic/epic.dart';
import 'package:flutter/foundation.dart';

/// The user's own data about one asset.
class AssetNotes {
  AssetNotes({
    this.favorite = false,
    this.hidden = false,
    List<String>? tags,
    this.note = '',
  }) : tags = tags ?? [];

  factory AssetNotes.fromJson(Map<String, dynamic> j) => AssetNotes(
    favorite: j['favorite'] == true,
    hidden: j['hidden'] == true,
    tags: [
      for (final t in (j['tags'] as List?) ?? const [])
        if (t is String) t,
    ],
    note: j['note'] as String? ?? '',
  );

  bool favorite;
  bool hidden;

  /// Sorted, unique, trimmed, non-empty.
  List<String> tags;
  String note;

  bool get isEmpty => !favorite && !hidden && tags.isEmpty && note.isEmpty;

  Map<String, Object> toJson() => {
    if (favorite) 'favorite': true,
    if (hidden) 'hidden': true,
    if (tags.isNotEmpty) 'tags': tags,
    if (note.isNotEmpty) 'note': note,
  };
}

/// Favorites, tags, hidden flags and notes keyed by asset key, persisted to
/// one JSON file. Changes are written after [debounce]; call [flush] before
/// exit.
class Organization extends ChangeNotifier {
  Organization(this.path, {this.debounce = const Duration(milliseconds: 500)});

  final String path;
  final Duration debounce;
  final _notes = <String, AssetNotes>{};
  Timer? _timer;
  Future<void> _writing = Future.value();

  /// Set when the file could not be read. It is then copied to `<path>.bad`
  /// before the first write, so nothing the user made is lost.
  String? loadError;

  // Writes are allowed only after load() and only with changes to write, so
  // an exit before load() finishes never replaces the user's file.
  bool _writable = false;
  bool _dirty = false;

  /// Reads the file; a missing file means no notes yet. Never throws; when
  /// the unreadable file cannot even be backed up, nothing is ever written.
  Future<void> load() async {
    final f = File(path);
    try {
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        final assets = j['assets'] as Map<String, dynamic>;
        for (final e in assets.entries) {
          _notes[e.key] = AssetNotes.fromJson(e.value as Map<String, dynamic>);
        }
      }
      _writable = true;
    } on Object catch (e) {
      loadError = 'organization.json could not be read: $e';
      try {
        await f.copy('$path.bad');
        _writable = true;
      } on Object catch (e) {
        loadError =
            '$loadError\nBackup failed ($e); changes will not be saved.';
      }
    }
    notifyListeners();
  }

  /// Notes of [key], or null when the user stored nothing for it.
  AssetNotes? operator [](String key) => _notes[key];

  bool isFavorite(String key) => _notes[key]?.favorite ?? false;
  bool isHidden(String key) => _notes[key]?.hidden ?? false;

  /// Applies [change] to the notes of every key in [keys] (creating them as
  /// needed), then saves.
  void update(Iterable<String> keys, void Function(AssetNotes n) change) {
    for (final k in keys) {
      final n = _notes[k] ?? AssetNotes();
      change(n);
      n.tags = {
        for (final t in n.tags)
          if (t.trim().isNotEmpty) t.trim(),
      }.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      if (n.isEmpty) {
        _notes.remove(k);
      } else {
        _notes[k] = n;
      }
    }
    _dirty = true;
    notifyListeners();
    _timer?.cancel();
    _timer = Timer(debounce, flush);
  }

  /// Every tag in use with the number of assets carrying it, sorted by name.
  Map<String, int> tagCounts() {
    final counts = <String, int>{};
    for (final n in _notes.values) {
      for (final t in n.tags) {
        counts[t] = (counts[t] ?? 0) + 1;
      }
    }
    final names = counts.keys.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return {for (final t in names) t: counts[t]!};
  }

  /// Set when the last write failed; cleared by the next successful one.
  String? saveError;

  /// Writes pending changes now, if [load] succeeded. Writes are serialized;
  /// a failure is kept in [saveError] and retried with the next flush.
  Future<void> flush() {
    _timer?.cancel();
    _timer = null;
    if (!_writable || !_dirty) return _writing;
    _dirty = false;
    final json = {
      'assets': {for (final e in _notes.entries) e.key: e.value.toJson()},
    };
    return _writing = _writing.then((_) async {
      final before = saveError;
      try {
        await writeJsonAtomic(path, json);
        saveError = null;
      } on Object catch (e) {
        saveError = 'Saving organization.json failed: $e';
        _dirty = true;
      }
      if (saveError != before) notifyListeners();
    });
  }
}
