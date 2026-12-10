import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'common.dart';
import 'safe.dart';

const _clientId = '34a02cf8f4414e29b15921876da36f9a';
const _clientSecret = 'daafbccc737745039dffe53d94fc76cf';
const _refreshMargin = Duration(minutes: 10);

final _hex32 = RegExp(r'^[0-9a-fA-F]{32}$');

/// Epic token endpoint used by [AccountStore] unless overridden.
final epicTokenUri = Uri.parse(
  'https://account-public-service-prod03.ol.epicgames.com/account/api/oauth/token',
);

/// URL to open in a browser to get an authorization code. After login the
/// page shows JSON with `authorizationCode`; pass that (or the whole page) to
/// [AccountStore.addAccount].
///
/// With [logoutFirst], the browser's current Epic session is ended first, so
/// the user can log in as a different account.
String loginUrl({bool logoutFirst = false}) {
  final redirect =
      'https://www.epicgames.com/id/api/redirect?clientId=$_clientId&responseType=code';
  final login =
      'https://www.epicgames.com/id/login?redirectUrl=${Uri.encodeComponent(redirect)}';
  if (!logoutFirst) return login;
  return 'https://www.epicgames.com/id/logout?productName=epic-games&redirectUrl=${Uri.encodeComponent(login)}';
}

/// Extracts the authorization code from user input: the bare code (quotes
/// and whitespace tolerated) or the whole JSON page with `authorizationCode`.
/// Throws [FormatException] when no 32-hex code is found.
String parseAuthorizationCode(String input) {
  final s = input.trim();
  if (s.startsWith('{')) {
    final j = jsonDecode(s);
    final code = j is Map ? j['authorizationCode'] : null;
    if (code is String && _hex32.hasMatch(code)) return code;
    throw const FormatException('no authorizationCode in the pasted JSON');
  }
  final code = s.replaceAll('"', '').replaceAll("'", '').trim();
  if (_hex32.hasMatch(code)) return code;
  throw const FormatException('authorization code must be 32 hex characters');
}

/// A logged-in Epic account.
class Account {
  Account(this.id, this.displayName);

  /// Epic account id (32 hex), also the key of its tokens in the store.
  final String id;
  final String? displayName;

  @override
  String toString() => '$id ($displayName)';
}

/// Token store for several Epic accounts: Epic's raw token response of each
/// account, kept in a [TokenSafe].
///
/// Epic rotates refresh tokens, so every refresh is persisted before the new
/// access token is handed out (when the write fails, the tokens are kept in
/// memory, see [saveError]), and refreshes of one account are serialized
/// (in-process and across processes via a lock file in [dir]).
class AccountStore {
  /// [dir] is usually `<dataDir()>/accounts`. Without [safe] the tokens are
  /// plain files `<dir>/<accountId>.json` (mode 600). With [safe] (see
  /// [osSafe]) they are kept there, and plain files found in [dir] are moved
  /// into it on first use: a login from before the safe existed. [client] and
  /// [tokenUri] are overridable for tests.
  AccountStore(this.dir, {TokenSafe? safe, http.Client? client, Uri? tokenUri})
    : _plain = TokenFiles(dir),
      _moves = safe != null,
      _client = client ?? http.Client(),
      _tokenUri = tokenUri ?? epicTokenUri {
    _safe = safe ?? _plain;
  }

  final String dir;
  final TokenFiles _plain;
  late final TokenSafe _safe;
  final bool _moves;
  Future<void>? _moved;
  final http.Client _client;
  final Uri _tokenUri;
  static final _refreshing = <String, Future<String>>{};

  // Rotated tokens that could not be saved, and why, by [_key]. The safe
  // holds a refresh token Epic no longer accepts until they are saved, so
  // they are used from memory and saving is retried on each use.
  static final _unsaved = <String, (Map<String, dynamic>, Object)>{};
  static final _saving = <String, Future<void>>{};

  /// All stored accounts, sorted by id. Empty when none are stored. An
  /// account whose tokens cannot be read is still listed, without a display
  /// name. Throws what the safe throws when a plain token file cannot be
  /// moved into it; the file is kept and moving is tried again on next use.
  Future<List<Account>> accounts() async {
    await _move();
    final out = <Account>[];
    for (final id in await _safe.ids()) {
      String? name;
      try {
        name = (await _read(id))['displayName'] as String?;
      } on Object {
        // Damaged tokens still list the account; using it fails loudly.
      }
      out.add(Account(id, name));
    }
    out.sort((a, b) => a.id.compareTo(b.id));
    return out;
  }

  /// Exchanges an authorization code (bare or the pasted JSON page, see
  /// [parseAuthorizationCode]) for tokens and stores them. Adding an account
  /// that is already stored replaces its tokens. Throws [EpicApiException]
  /// when Epic rejects the code.
  Future<Account> addAccount(String codeOrJson) async {
    final code = parseAuthorizationCode(codeOrJson);
    final t = await _tokenRequest({
      'grant_type': 'authorization_code',
      'code': code,
    });
    final id = t['account_id'];
    if (id is! String || !_hex32.hasMatch(id)) {
      throw const FormatException('token response has no valid account_id');
    }
    await _move();
    await _safe.write(id, jsonEncode(t));
    _unsaved.remove(_key(id));
    return Account(id, t['displayName'] as String?);
  }

  /// A valid access token for [accountId], refreshed first when it expires
  /// within 10 minutes, or when it equals [rejected] (a token the server just
  /// answered 401 to). Throws [EpicApiException] when the refresh is rejected
  /// (the user must log in again; the stored tokens are kept), and
  /// [FileSystemException] when the account is not stored.
  Future<String> accessToken(String accountId, {String? rejected}) async {
    _checkId(accountId);
    await _move();
    // Keyed by path and static: file locks do not exclude other stores in
    // the same process.
    final key = _key(accountId);
    if (_unsaved.containsKey(key)) await (_saving[key] ??= _save(accountId));
    final t = await _read(accountId);
    if (!_stale(t, rejected)) return t['access_token'] as String;
    return _refreshing[key] ??= _refresh(accountId, rejected).whenComplete(() {
      // Returning the removed future here would make it wait on itself.
      _refreshing.remove(key);
    });
  }

  /// Why the tokens of [accountId] last refreshed in this process could not
  /// be saved; null when they were. Until saved they live in memory only,
  /// and quitting loses the login.
  Object? saveError(String accountId) => _unsaved[_key(accountId)]?.$2;

  /// Forgets [accountId]: deletes its tokens and lock file. A lock file
  /// another process holds open (Windows) is left behind.
  Future<void> remove(String accountId) async {
    _checkId(accountId);
    final key = _key(accountId);
    try {
      // A move in flight would write the tokens back after the delete.
      await _move();
    } on Object {
      // What could not be moved is deleted below.
    }
    // A save in flight would write the tokens back after the delete.
    await _saving[key];
    _unsaved.remove(key);
    await _safe.delete(accountId);
    // A plain file that could not be moved would bring the account back.
    await _plain.delete(accountId);
    try {
      final lock = File(p.join(dir, '$accountId.lock'));
      if (await lock.exists()) await lock.delete();
    } on FileSystemException {
      // Harmless: holds no secrets and is reused if the account comes back.
    }
  }

  Future<void> _move() {
    if (!_moves) return Future.value();
    return _moved ??= _movePlain().onError((Object e, StackTrace s) {
      _moved = null;
      Error.throwWithStackTrace(e, s);
    });
  }

  Future<void> _movePlain() async {
    for (final id in await _plain.ids()) {
      // Under the refresh lock: a refresh between the check and the write
      // would have its rotated tokens replaced by the dead ones.
      await _locked(id, () async {
        final stored = await _safe.ids();
        // Tokens already in the safe are the same or newer (rotated since).
        if (!stored.contains(id)) await _safe.write(id, await _plain.read(id));
        await _plain.delete(id);
      });
    }
  }

  Future<T> _locked<T>(String id, Future<T> Function() body) async {
    final lock = await File(
      p.join(dir, '$id.lock'),
    ).open(mode: FileMode.append);
    try {
      await lock.lock(FileLock.blockingExclusive);
      return await body();
    } finally {
      await lock.close();
    }
  }

  Future<void> _save(String id) async {
    final key = _key(id);
    try {
      final (tokens, _) = _unsaved[key]!;
      try {
        await _safe.write(id, jsonEncode(tokens));
        _unsaved.remove(key);
      } on Object catch (e) {
        _unsaved[key] = (tokens, e);
      }
    } finally {
      _saving.remove(key);
    }
  }

  Future<String> _refresh(String id, String? rejected) => _locked(id, () async {
    // Another process may have refreshed while we waited for the lock.
    final t = await _read(id);
    if (!_stale(t, rejected)) return t['access_token'] as String;
    final fresh = await _tokenRequest({
      'grant_type': 'refresh_token',
      'refresh_token': t['refresh_token'],
    });
    try {
      await _safe.write(id, jsonEncode(fresh));
      _unsaved.remove(_key(id));
    } on Object catch (e) {
      _unsaved[_key(id)] = (fresh, e);
    }
    return fresh['access_token'] as String;
  });

  Future<Map<String, dynamic>> _tokenRequest(Map<String, Object?> body) async {
    final auth = base64.encode(utf8.encode('$_clientId:$_clientSecret'));
    final r = await _client.post(
      _tokenUri,
      headers: {
        'Authorization': 'basic $auth',
        'User-Agent': launcherUserAgent,
      },
      body: {...body, 'token_type': 'eg1'},
    );
    if (r.statusCode != 200) throw EpicApiException.fromResponse(r);
    final j = jsonDecode(r.body);
    if (j is! Map<String, dynamic> || j['access_token'] is! String) {
      throw const FormatException('token response has no access_token');
    }
    return j;
  }

  bool _stale(Map<String, dynamic> t, String? rejected) {
    final at = DateTime.tryParse(t['expires_at'] as String? ?? '');
    return at == null ||
        at.difference(DateTime.now()) < _refreshMargin ||
        t['access_token'] is! String ||
        t['access_token'] == rejected;
  }

  Future<Map<String, dynamic>> _read(String id) async =>
      _unsaved[_key(id)]?.$1 ??
      jsonDecode(await _safe.read(id)) as Map<String, dynamic>;

  String _key(String id) => p.absolute(dir, id);

  void _checkId(String id) {
    if (!_hex32.hasMatch(id)) throw ArgumentError.value(id, 'accountId');
  }
}
