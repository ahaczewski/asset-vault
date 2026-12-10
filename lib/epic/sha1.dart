import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:crypto/crypto.dart' show Digest;

export 'package:crypto/crypto.dart' show Digest;

/// Whether this isolate hashes with the operating system (CommonCrypto on
/// macOS, CNG on Windows) rather than the much slower package:crypto.
bool get nativeSha1 => _native != null;

/// Returns the SHA-1 of [data], which may be a view at any offset.
Digest sha1Of(Uint8List data) {
  final n = _native;
  if (n == null) return crypto.sha1.convert(data);
  final out = Uint8List(20);
  n.once(data, out);
  return Digest(out);
}

/// Returns the SHA-1 of the contents of [file].
Future<Digest> sha1OfFile(File file) async {
  final h = Sha1Hasher();
  await file.openRead().forEach((b) => h.add(b as Uint8List));
  return h.finish();
}

/// SHA-1 over data that arrives in pieces: [add] each piece in order, then
/// call [finish] once for the digest. Use within one isolate. A hasher dropped
/// without [finish] (a cancelled download) frees its native state when it is
/// garbage collected.
class Sha1Hasher implements Finalizable {
  Sha1Hasher() {
    final n = _native;
    if (n == null) {
      _fallback = crypto.sha1.startChunkedConversion(_sink);
    } else {
      _state = n.start(this);
    }
  }

  final _sink = _DigestSink();
  Object? _state;
  Sink<List<int>>? _fallback;

  /// Appends [data], which may be a view at any offset.
  void add(Uint8List data) {
    final s = _state;
    if (s == null) {
      _fallback!.add(data);
    } else {
      _native!.add(s, data);
    }
  }

  /// Returns the SHA-1 of everything added. Call at most once.
  Digest finish() {
    final s = _state;
    if (s == null) {
      _fallback!.close();
      return _sink.value;
    }
    final out = Uint8List(20);
    _native!.finish(this, s, out);
    return Digest(out);
  }
}

class _DigestSink implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

// Top-level finals are per isolate, so each isolate binds its own functions.
final _Native? _native = _load();

_Native? _load() {
  try {
    final n = Platform.isMacOS
        ? _CommonCrypto()
        : Platform.isWindows
        ? _Cng()
        : null;
    if (n == null) return null;
    final abc = Uint8List.fromList('abc'.codeUnits), out = Uint8List(20);
    n.once(abc, out);
    return Digest(out) == crypto.sha1.convert(abc) ? n : null;
  } catch (_) {
    return null;
  }
}

// Both APIs take 32-bit lengths.
const _maxPiece = 1 << 30;

Uint8List _piece(Uint8List data, int start) =>
    start == 0 && data.length <= _maxPiece
    ? data
    : Uint8List.sublistView(data, start, min(start + _maxPiece, data.length));

abstract class _Native {
  /// State for one hash, released by [finish] or when [owner] is collected.
  Object start(Finalizable owner);
  void add(Object state, Uint8List data);
  void finish(Finalizable owner, Object state, Uint8List out);
  void once(Uint8List data, Uint8List out);
}

// Unresolved symbols throw on first call, which _load turns into the fallback.
@Native<Int32 Function(Pointer<Uint8>)>(symbol: 'CC_SHA1_Init', isLeaf: true)
external int _ccInit(Pointer<Uint8> ctx);

@Native<Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Uint32)>(
  symbol: 'CC_SHA1_Update',
  isLeaf: true,
)
external int _ccUpdate(Pointer<Uint8> ctx, Pointer<Uint8> data, int len);

@Native<Int32 Function(Pointer<Uint8>, Pointer<Uint8>)>(
  symbol: 'CC_SHA1_Final',
  isLeaf: true,
)
external int _ccFinal(Pointer<Uint8> md, Pointer<Uint8> ctx);

class _CommonCrypto implements _Native {
  // CC_SHA1_CTX holds no pointers, so it can live in a movable Dart list.
  final _onceCtx = Uint8List(96);

  @override
  Object start(Finalizable owner) {
    final ctx = Uint8List(96);
    _ccInit(ctx.address);
    return ctx;
  }

  @override
  void add(Object state, Uint8List data) {
    final ctx = state as Uint8List;
    for (var i = 0; i < data.length; i += _maxPiece) {
      final p = _piece(data, i);
      _ccUpdate(ctx.address, p.address, p.length);
    }
  }

  @override
  void finish(Finalizable owner, Object state, Uint8List out) =>
      _ccFinal(out.address, (state as Uint8List).address);

  @override
  void once(Uint8List data, Uint8List out) {
    _ccInit(_onceCtx.address);
    add(_onceCtx, data);
    _ccFinal(out.address, _onceCtx.address);
  }
}

@Native<
  Int32 Function(
    IntPtr,
    Pointer<Int64>,
    Pointer<Uint8>,
    Uint32,
    Pointer<Uint8>,
    Uint32,
    Uint32,
  )
>(symbol: 'BCryptCreateHash', isLeaf: true)
external int _bcryptCreateHash(
  int alg,
  Pointer<Int64> hash,
  Pointer<Uint8> object,
  int objectLen,
  Pointer<Uint8> secret,
  int secretLen,
  int flags,
);

@Native<Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Uint32)>(
  symbol: 'BCryptHashData',
  isLeaf: true,
)
external int _bcryptHashData(int hash, Pointer<Uint8> data, int len, int flags);

@Native<Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Uint32)>(
  symbol: 'BCryptFinishHash',
  isLeaf: true,
)
external int _bcryptFinishHash(
  int hash,
  Pointer<Uint8> out,
  int len,
  int flags,
);

@Native<Int32 Function(IntPtr)>(symbol: 'BCryptDestroyHash', isLeaf: true)
external int _bcryptDestroyHash(int hash);

class _Cng implements _Native {
  _Cng() {
    // Loads bcrypt.dll so the @Native process lookup finds its exports.
    final lib = DynamicLibrary.open('bcrypt.dll');
    // The NTSTATUS it returns is ignored, which the Windows x64 and arm64
    // calling conventions allow.
    _finalizer = NativeFinalizer(lib.lookup('BCryptDestroyHash'));
  }

  // BCRYPT_SHA1_ALG_HANDLE: needs no open or close, unlike a provider handle
  // per isolate.
  static const _sha1Alg = 0x31;

  late final NativeFinalizer _finalizer;
  final _handle = Int64List(1);

  static void _check(int status, String what) {
    if (status != 0) {
      throw StateError(
        '$what failed: NTSTATUS 0x${status.toUnsigned(32).toRadixString(16)}',
      );
    }
  }

  int _new() {
    _check(
      _bcryptCreateHash(_sha1Alg, _handle.address, nullptr, 0, nullptr, 0, 0),
      'BCryptCreateHash',
    );
    return _handle[0];
  }

  @override
  Object start(Finalizable owner) {
    final h = _new();
    _finalizer.attach(owner, Pointer.fromAddress(h), detach: owner);
    return h;
  }

  @override
  void add(Object state, Uint8List data) {
    for (var i = 0; i < data.length; i += _maxPiece) {
      final p = _piece(data, i);
      _check(
        _bcryptHashData(state as int, p.address, p.length, 0),
        'BCryptHashData',
      );
    }
  }

  @override
  void finish(Finalizable owner, Object state, Uint8List out) {
    _finalizer.detach(owner);
    try {
      _check(
        _bcryptFinishHash(state as int, out.address, out.length, 0),
        'BCryptFinishHash',
      );
    } finally {
      _bcryptDestroyHash(state as int);
    }
  }

  @override
  void once(Uint8List data, Uint8List out) {
    final h = _new();
    try {
      add(h, data);
      _check(
        _bcryptFinishHash(h, out.address, out.length, 0),
        'BCryptFinishHash',
      );
    } finally {
      _bcryptDestroyHash(h);
    }
  }
}
