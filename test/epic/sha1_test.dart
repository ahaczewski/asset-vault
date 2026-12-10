import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:asset_vault/epic/sha1.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

String hex(Uint8List data) => sha1Of(data).toString();

String incremental(Uint8List data, List<int> sizes) {
  final h = Sha1Hasher();
  var at = 0;
  for (var i = 0; at < data.length; i++) {
    final end = (at + sizes[i % sizes.length]).clamp(0, data.length);
    h.add(Uint8List.sublistView(data, at, end));
    at = end;
  }
  return h.finish().toString();
}

void main() {
  final big = randomBytes(5 << 20, 7);

  test('uses the native implementation on macOS and Windows', () {
    expect(nativeSha1, Platform.isMacOS || Platform.isWindows);
  });

  test('known vectors', () {
    expect(hex(Uint8List(0)), 'da39a3ee5e6b4b0d3255bfef95601890afd80709');
    expect(
      hex(Uint8List.fromList(utf8.encode('abc'))),
      'a9993e364706816aba3e25717850c26c9cd0d89d',
    );
    expect(hex(big), crypto.sha1.convert(big).toString());
    expect(Sha1Hasher().finish(), crypto.sha1.convert([]));
  });

  test('hashes only the bytes of an offset view', () {
    final view = Uint8List.sublistView(big, 12345, 12345 + 70001);
    expect(hex(view), crypto.sha1.convert(view.toList()).toString());
    expect(incremental(view, [7]), hex(view));
  });

  test('odd-sized pieces match one-shot', () {
    expect(incremental(big, [1, 63, 64, 65, 4097, 99991]), hex(big));
    expect(incremental(big, [0, 1 << 20]), hex(big));
  });

  test('many hashers interleaved', () {
    final hashers = [for (var i = 0; i < 20; i++) Sha1Hasher()];
    // An abandoned hasher must not disturb the others.
    Sha1Hasher().add(big);
    for (var at = 0; at < big.length; at += 1 << 16) {
      for (var i = 0; i < hashers.length; i++) {
        final end = (at + (1 << 16)).clamp(0, big.length - i);
        if (at < end) hashers[i].add(Uint8List.sublistView(big, at, end));
        sha1Of(Uint8List.sublistView(big, i, i + 100));
      }
    }
    for (var i = 0; i < hashers.length; i++) {
      expect(
        hashers[i].finish(),
        crypto.sha1.convert(Uint8List.sublistView(big, 0, big.length - i)),
      );
    }
  });

  test('works in other isolates at once', () async {
    final want = hex(big);
    final results = await Future.wait([
      for (var i = 0; i < 4; i++)
        Isolate.run(() => (nativeSha1, hex(big), incremental(big, [999]))),
    ]);
    for (final r in results) {
      expect(r, (nativeSha1, want, want));
    }
  });

  test('hashes a file', () async {
    final dir = await Directory.systemTemp.createTemp('sha1_test');
    addTearDown(() => dir.delete(recursive: true));
    final f = File('${dir.path}/f')..writeAsBytesSync(big);
    expect(await sha1OfFile(f), crypto.sha1.convert(big));
  });
}
