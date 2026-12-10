import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'common.dart';

final _hex32 = RegExp(r'^[0-9a-fA-F]{32}$');

/// Where the token JSON of each account is kept, by account id (32 hex).
abstract interface class TokenSafe {
  /// Ids of the stored accounts, in any order. Empty when none are stored.
  Future<List<String>> ids();

  /// The JSON stored for [id]. Throws [FileSystemException] when [id] is not
  /// stored and [StateError] when the operating system refuses to hand it
  /// out.
  Future<String> read(String id);

  /// Stores [json] for [id], replacing what was stored.
  Future<void> write(String id, String json);

  /// Forgets [id]; does nothing when it is not stored.
  Future<void> delete(String id);
}

/// The operating system's safe for the tokens of the accounts folder [dir]:
/// the login Keychain on macOS, files in [dir] encrypted with DPAPI for the
/// current user on Windows. Null on other systems.
TokenSafe? osSafe(String dir) {
  if (Platform.isMacOS) return Keychain('AssetVault:${p.absolute(dir)}');
  if (Platform.isWindows) {
    return TokenFiles(
      dir,
      extension: '.dpapi',
      seal: (b) => _dpapi('CryptProtectData', b),
      open: (b) => _dpapi('CryptUnprotectData', b),
    );
  }
  return null;
}

/// One file per account at `<dir>/<id><extension>`, written atomically with
/// mode 600 on POSIX. Plain JSON unless [seal] and [open] encode and decode
/// the content.
class TokenFiles implements TokenSafe {
  TokenFiles(this.dir, {this.extension = '.json', this.seal, this.open});

  final String dir;
  final String extension;
  final Uint8List Function(Uint8List plain)? seal;
  final Uint8List Function(Uint8List sealed)? open;

  String _path(String id) => p.join(dir, '$id$extension');

  @override
  Future<List<String>> ids() async {
    final d = Directory(dir);
    if (!await d.exists()) return [];
    return [
      await for (final f in d.list())
        if (f is File &&
            p.extension(f.path) == extension &&
            _hex32.hasMatch(p.basenameWithoutExtension(f.path)))
          p.basenameWithoutExtension(f.path),
    ];
  }

  @override
  Future<String> read(String id) async {
    final bytes = await File(_path(id)).readAsBytes();
    // A damaged file must read as damaged tokens, not fail the whole store.
    return utf8.decode(open?.call(bytes) ?? bytes, allowMalformed: true);
  }

  @override
  Future<void> write(String id, String json) {
    final bytes = utf8.encode(json);
    return writeBytesAtomic(
      _path(id),
      seal?.call(bytes) ?? bytes,
      private: true,
    );
  }

  @override
  Future<void> delete(String id) async {
    final f = File(_path(id));
    if (await f.exists()) await f.delete();
  }
}

final class _Blob extends Struct {
  @Uint32()
  external int size;
  external Pointer<Uint8> data;
}

typedef _CryptC =
    Int32 Function(
      Pointer<_Blob>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Void>,
      Uint32,
      Pointer<_Blob>,
    );
typedef _Crypt =
    int Function(
      Pointer<_Blob>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Void>,
      int,
      Pointer<_Blob>,
    );

/// Runs `CryptProtectData` or `CryptUnprotectData` ([function]) on [input]
/// with the current user's key and no prompt.
Uint8List _dpapi(String function, Uint8List input) {
  final kernel32 = DynamicLibrary.open('kernel32.dll');
  final alloc = kernel32
      .lookupFunction<
        Pointer<Void> Function(Uint32, IntPtr),
        Pointer<Void> Function(int, int)
      >('LocalAlloc');
  final free = kernel32
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)
      >('LocalFree');
  final crypt = DynamicLibrary.open(
    'crypt32.dll',
  ).lookupFunction<_CryptC, _Crypt>(function);

  // One zeroed block: the in and out DATA_BLOBs, then the input bytes.
  final head = 2 * sizeOf<_Blob>();
  final block = alloc(0x40, head + input.length);
  if (block == nullptr) throw StateError('Out of memory.');
  try {
    final blobs = block.cast<_Blob>();
    final bytes = block.cast<Uint8>() + head;
    bytes.asTypedList(input.length).setAll(0, input);
    blobs.ref
      ..size = input.length
      ..data = bytes;
    final out = blobs + 1;
    const noPrompt = 1; // CRYPTPROTECT_UI_FORBIDDEN
    if (crypt(blobs, nullptr, nullptr, nullptr, nullptr, noPrompt, out) == 0) {
      throw StateError(
        function == 'CryptProtectData'
            ? 'Windows could not encrypt the login (DPAPI).'
            : 'Windows could not decrypt the login (DPAPI): it was saved by '
                  'another Windows user or the file is damaged.',
      );
    }
    try {
      return Uint8List.fromList(out.ref.data.asTypedList(out.ref.size));
    } finally {
      free(out.ref.data.cast());
    }
  } finally {
    free(block);
  }
}

/// Generic passwords of one [service] in the user's login Keychain on macOS,
/// one item per account id.
///
/// macOS ties an item to the app build that wrote it. A build signed ad hoc
/// (not with a Developer ID) is a different app after every update, so the
/// first read after an update asks the user to allow it.
class Keychain implements TokenSafe {
  Keychain(this.service);

  final String service;

  // Each call runs in a helper isolate: it blocks while macOS asks the user.
  Future<T> _run<T>(T Function(_Keychain) body) {
    final service = this.service;
    return Isolate.run(() {
      final k = _Keychain(service);
      try {
        return body(k);
      } finally {
        k.dispose();
      }
    });
  }

  @override
  Future<List<String>> ids() => _run((k) => k.ids());

  @override
  Future<String> read(String id) => _run((k) => k.read(id));

  @override
  Future<void> write(String id, String json) => _run((k) => k.write(id, json));

  @override
  Future<void> delete(String id) => _run((k) => k.delete(id));
}

typedef _Ref = Pointer<Void>;

const _utf8 = 0x08000100; // kCFStringEncodingUTF8
const _notFound = -25300; // errSecItemNotFound

/// Security.framework's SecItem calls for one service. Every Core Foundation
/// object it creates is released by [dispose].
class _Keychain {
  _Keychain(this.service);

  final String service;
  final _owned = <_Ref>[];

  final _cf = DynamicLibrary.open(
    '/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation',
  );
  final _sec = DynamicLibrary.open(
    '/System/Library/Frameworks/Security.framework/Security',
  );
  late final _malloc = DynamicLibrary.process()
      .lookupFunction<
        Pointer<Void> Function(IntPtr),
        Pointer<Void> Function(int)
      >('malloc');
  late final _free = DynamicLibrary.process()
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('free');
  late final _release = _cf
      .lookupFunction<Void Function(_Ref), void Function(_Ref)>('CFRelease');
  late final _dataCreate = _cf
      .lookupFunction<
        _Ref Function(_Ref, Pointer<Uint8>, IntPtr),
        _Ref Function(_Ref, Pointer<Uint8>, int)
      >('CFDataCreate');
  late final _dataPtr = _cf
      .lookupFunction<
        Pointer<Uint8> Function(_Ref),
        Pointer<Uint8> Function(_Ref)
      >('CFDataGetBytePtr');
  late final _dataLength = _cf
      .lookupFunction<IntPtr Function(_Ref), int Function(_Ref)>(
        'CFDataGetLength',
      );
  late final _stringFromData = _cf
      .lookupFunction<
        _Ref Function(_Ref, _Ref, Uint32),
        _Ref Function(_Ref, _Ref, int)
      >('CFStringCreateFromExternalRepresentation');
  late final _stringToData = _cf
      .lookupFunction<
        _Ref Function(_Ref, _Ref, Uint32, Uint8),
        _Ref Function(_Ref, _Ref, int, int)
      >('CFStringCreateExternalRepresentation');
  late final _dictCreate = _cf
      .lookupFunction<
        _Ref Function(_Ref, IntPtr, _Ref, _Ref),
        _Ref Function(_Ref, int, _Ref, _Ref)
      >('CFDictionaryCreateMutable');
  late final _dictSet = _cf
      .lookupFunction<
        Void Function(_Ref, _Ref, _Ref),
        void Function(_Ref, _Ref, _Ref)
      >('CFDictionarySetValue');
  late final _dictGet = _cf
      .lookupFunction<_Ref Function(_Ref, _Ref), _Ref Function(_Ref, _Ref)>(
        'CFDictionaryGetValue',
      );
  late final _arrayCount = _cf
      .lookupFunction<IntPtr Function(_Ref), int Function(_Ref)>(
        'CFArrayGetCount',
      );
  late final _arrayAt = _cf
      .lookupFunction<_Ref Function(_Ref, IntPtr), _Ref Function(_Ref, int)>(
        'CFArrayGetValueAtIndex',
      );
  late final _copyMatching = _sec
      .lookupFunction<
        Int32 Function(_Ref, Pointer<_Ref>),
        int Function(_Ref, Pointer<_Ref>)
      >('SecItemCopyMatching');
  late final _add = _sec
      .lookupFunction<
        Int32 Function(_Ref, Pointer<_Ref>),
        int Function(_Ref, Pointer<_Ref>)
      >('SecItemAdd');
  late final _update = _sec
      .lookupFunction<Int32 Function(_Ref, _Ref), int Function(_Ref, _Ref)>(
        'SecItemUpdate',
      );
  late final _delete = _sec
      .lookupFunction<Int32 Function(_Ref), int Function(_Ref)>(
        'SecItemDelete',
      );
  late final _errorMessage = _sec
      .lookupFunction<_Ref Function(Int32, _Ref), _Ref Function(int, _Ref)>(
        'SecCopyErrorMessageString',
      );

  void dispose() => _owned.forEach(_release);

  _Ref _own(_Ref ref) {
    if (ref == nullptr) throw StateError('Keychain: out of memory.');
    _owned.add(ref);
    return ref;
  }

  /// The value of the exported constant [name], such as `kSecClass`.
  _Ref _constant(String name) {
    final lib = name.startsWith('kCF') ? _cf : _sec;
    return lib.lookup<_Ref>(name).value;
  }

  _Ref _data(List<int> bytes) {
    final native = _malloc(bytes.length + 1).cast<Uint8>();
    try {
      native.asTypedList(bytes.length).setAll(0, bytes);
      return _own(_dataCreate(nullptr, native, bytes.length));
    } finally {
      _free(native.cast());
    }
  }

  Uint8List _bytes(_Ref data) =>
      Uint8List.fromList(_dataPtr(data).asTypedList(_dataLength(data)));

  _Ref _string(String s) =>
      _own(_stringFromData(nullptr, _data(utf8.encode(s)), _utf8));

  String _dartString(_Ref string) =>
      utf8.decode(_bytes(_own(_stringToData(nullptr, string, _utf8, 0))));

  /// A dictionary of [entries], keyed by exported constant name.
  _Ref _dict(Map<String, _Ref> entries) {
    final d = _own(
      _dictCreate(
        nullptr,
        0,
        _cf.lookup<Void>('kCFTypeDictionaryKeyCallBacks'),
        _cf.lookup<Void>('kCFTypeDictionaryValueCallBacks'),
      ),
    );
    entries.forEach((k, v) => _dictSet(d, _constant(k), v));
    return d;
  }

  Map<String, _Ref> _item([String? id]) => {
    'kSecClass': _constant('kSecClassGenericPassword'),
    'kSecAttrService': _string(service),
    'kSecAttrAccount': ?(id == null ? null : _string(id)),
  };

  void _check(int status) {
    if (status == 0) return;
    final message = _errorMessage(status, nullptr);
    throw StateError(
      'Keychain: ${message == nullptr ? 'error' : _dartString(_own(message))} '
      '($status).',
    );
  }

  /// The object a query for [query] finds, or null when nothing matches.
  _Ref? _find(Map<String, _Ref> query) {
    final out = _malloc(sizeOf<_Ref>()).cast<_Ref>();
    try {
      out.value = nullptr;
      final status = _copyMatching(_dict(query), out);
      if (status == _notFound) return null;
      _check(status);
      return _own(out.value);
    } finally {
      _free(out.cast());
    }
  }

  List<String> ids() {
    final found = _find({
      ..._item(),
      'kSecMatchLimit': _constant('kSecMatchLimitAll'),
      'kSecReturnAttributes': _constant('kCFBooleanTrue'),
    });
    if (found == null) return [];
    final account = _constant('kSecAttrAccount');
    final names = [
      for (var i = 0; i < _arrayCount(found); i++)
        _dictGet(_arrayAt(found, i), account),
    ];
    return [
      for (final name in names)
        if (name != nullptr) _dartString(name),
    ].where(_hex32.hasMatch).toList();
  }

  String read(String id) {
    final found = _find({
      ..._item(id),
      'kSecReturnData': _constant('kCFBooleanTrue'),
    });
    if (found == null) {
      throw FileSystemException('No login in the Keychain', '$service/$id');
    }
    return utf8.decode(_bytes(found));
  }

  void write(String id, String json) {
    final value = {'kSecValueData': _data(utf8.encode(json))};
    final status = _update(_dict(_item(id)), _dict(value));
    if (status != _notFound) return _check(status);
    _check(_add(_dict({..._item(id), ...value}), nullptr));
  }

  void delete(String id) {
    final status = _delete(_dict(_item(id)));
    if (status != _notFound) _check(status);
  }
}
