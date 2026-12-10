import 'dart:io';
import 'dart:typed_data';

import 'package:asset_vault/epic/epic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'helpers.dart';

const noDelay = [Duration.zero, Duration.zero];

void main() {
  late Directory tmp;
  late String out;
  late HttpServer server;
  late List<HttpRequest> seen;
  // Per CDN name: answers for chunk requests; null serves the real chunk.
  late Map<String, int? Function(String chunkPath)> cdnStatus;
  late Map<String, Uint8List> chunks;
  // Sends Content-Length, so chunks are read into the downloader's buffers.
  var withLength = false;
  // Chunk GUIDs answered late, so later chunks complete first.
  var slow = <String>{};

  final build = TestBuild({
    'Content/A.uasset': randomBytes(1000, 1),
    'Content/Sub/B.uasset': randomBytes(250, 2),
    'Content/Empty.txt': Uint8List(0),
    'Config/C.ini': randomBytes(37, 3),
    'Project.uproject': randomBytes(420, 4),
  }, chunkSize: 128);

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fab_dl');
    out = p.join(tmp.path, 'data');
    seen = [];
    cdnStatus = {};
    withLength = false;
    slow = {};
    chunks = build.chunkFiles();
    server = await serve((r) async {
      seen.add(r);
      final cdn = r.uri.pathSegments.first;
      final path = r.uri.pathSegments.skip(2).join('/');
      final status = cdnStatus[cdn]?.call(path);
      if (slow.any(path.contains)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final body = chunks[path];
      if (status != null || body == null) {
        r.response.statusCode = status ?? 404;
        return;
      }
      if (withLength) r.response.contentLength = body.length;
      r.response.add(body);
    });
  });
  tearDown(() async {
    await server.close(force: true);
    await tmp.delete(recursive: true);
  });

  List<Uri> bases([List<String> cdns = const ['cdn1']]) => [
    for (final c in cdns)
      urlOf(server, '/$c/CloudDir').replace(query: 'tok=$c'),
  ];

  Future<DownloadResult> run(
    Manifest m, {
    List<String> cdns = const ['cdn1'],
    void Function(DownloadProgress)? onProgress,
    bool Function()? isCancelled,
  }) => download(
    m,
    bases(cdns),
    out,
    onProgress: onProgress,
    isCancelled: isCancelled,
    retryDelays: noDelay,
  );

  void expectInstalled() {
    final files = Directory(out)
        .listSync(recursive: true)
        .whereType<File>()
        .map((f) => p.split(p.relative(f.path, from: out)).join('/'))
        .toSet();
    expect(files, build.files.keys.toSet());
    for (final e in build.files.entries) {
      expect(
        File(p.join(out, e.key)).readAsBytesSync(),
        e.value,
        reason: e.key,
      );
    }
  }

  test('full download, resume, repair', () async {
    final m = build.manifest;
    final progress = <DownloadProgress>[];
    var r = await run(m, onProgress: progress.add);
    expect((r.skipped, r.fetched, r.deleted), (0, 5, 0));
    expectInstalled();
    expect(progress.last.bytesDone, m.totalSize);
    expect(progress.last.bytesTotal, m.totalSize);
    expect(seen.length, chunks.length, reason: 'each chunk fetched once');
    expect(seen.every((r) => r.uri.query == 'tok=cdn1'), isTrue);
    expect(seen.every((r) => r.headers.value('authorization') == null), isTrue);

    seen.clear();
    r = await run(m);
    expect((r.skipped, r.fetched, r.deleted), (5, 0, 0));
    expect(seen, isEmpty);

    File(p.join(out, 'Config/C.ini')).deleteSync();
    final a = File(p.join(out, 'Content/A.uasset'));
    a.writeAsBytesSync(Uint8List.fromList(a.readAsBytesSync()..[10] ^= 0xff));
    File(p.join(out, 'Content/Stray.uasset')).writeAsStringSync('old build');
    File(p.join(out, 'Project.uproject.avpart')).writeAsStringSync('partial');
    r = await run(m);
    expect((r.skipped, r.fetched, r.deleted), (3, 2, 2));
    expectInstalled();
  });

  test('mixed directory case on a case-insensitive disk is kept, not '
      'deleted and fetched again', () async {
    final mixed = TestBuild({
      'Content/Foo/A.uasset': randomBytes(300, 5),
      'content/foo/B.uasset': randomBytes(200, 6),
      'Content/FOO/Sub/C.uasset': randomBytes(100, 7),
    }, chunkSize: 128);
    chunks = mixed.chunkFiles();
    final m = mixed.manifest;
    await run(m);
    seen.clear();
    final r = await run(m);
    expect((r.skipped, r.fetched, r.deleted), (3, 0, 0));
    expect(seen, isEmpty);
    File(p.join(out, 'Content', 'Foo', 'Stray.txt')).writeAsStringSync('x');
    expect((await run(m)).deleted, 1, reason: 'unlisted files still go');
  });

  test('upgrade to a manifest with zero files empties the directory', () async {
    await run(build.manifest);
    final r = await run(TestBuild({}).manifest);
    expect((r.skipped, r.fetched, r.deleted), (0, 0, 5));
    expect(Directory(out).listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test('one file, one chunk', () async {
    final one = TestBuild({'X': randomBytes(10, 9)}, chunkSize: 128);
    chunks = one.chunkFiles();
    final r = await run(one.manifest);
    expect(r.fetched, 1);
    expect(File(p.join(out, 'X')).readAsBytesSync(), one.files['X']);
  });

  test('CDN failover moves past a failing CDN', () async {
    cdnStatus['cdn1'] = (_) => 503;
    await run(build.manifest, cdns: ['cdn1', 'cdn2']);
    expectInstalled();
    final byCdn = seen.map((r) => r.uri.pathSegments.first).toList();
    expect(
      byCdn.where((c) => c == 'cdn1').length,
      lessThanOrEqualTo(8),
      reason: 'only requests already in flight hit the demoted CDN',
    );
    expect(
      seen
          .where((r) => r.uri.pathSegments.first == 'cdn2')
          .every((r) => r.uri.query == 'tok=cdn2'),
      isTrue,
    );
  });

  test('transient errors are retried with backoff', () async {
    final fails = <String, int>{};
    cdnStatus['cdn1'] = (path) =>
        (fails[path] = (fails[path] ?? 0) + 1) <= 2 ? 500 : null;
    await run(build.manifest);
    expectInstalled();
  });

  test('bad chunk SHA-1 on every CDN fails; the next run resumes', () async {
    final m = build.manifest;
    final victim = m.files.firstWhere((f) => f.path == 'Config/C.ini');
    final c = m.chunks[victim.parts.first.guid]!;
    chunks[chunkPath(c, m.featureLevel)] = chunkFile(
      c.guid,
      Uint8List(build.chunkData[c.guid]!.length),
    );
    final good = chunks[chunkPath(c, m.featureLevel)];
    await expectLater(run(m, cdns: ['cdn1', 'cdn2']), throwsStateError);
    expect(File(p.join(out, 'Config/C.ini')).existsSync(), isFalse);
    chunks[chunkPath(c, m.featureLevel)] = chunkFile(
      c.guid,
      build.chunkData[c.guid]!,
    );
    expect(good, isNotNull);
    await run(m);
    expectInstalled();
  });

  test('chunk with the wrong GUID is rejected', () async {
    final m = build.manifest;
    final c = m.chunks.values.first;
    chunks[chunkPath(c, m.featureLevel)] = chunkFile(
      '0' * 32,
      build.chunkData[c.guid]!,
    );
    await expectLater(run(m), throwsStateError);
  });

  test('unsafe paths are rejected before touching the disk', () async {
    for (final bad in [
      '/etc/passwd',
      '../x',
      'a/../../x',
      'a//b',
      'a/',
      'C:/x',
      r'a\b',
      './a',
      '',
      'CON',
      'Content/nul.txt',
      'dir./x',
      'x ',
      'a\nb',
      'x.avpart',
      'a<b',
      'a>b',
      'say"hi"',
      'a|b',
      'what?',
      'all*',
    ]) {
      expect(isSafeRelativePath(bad), isFalse, reason: bad);
      final m = TestBuild({bad: randomBytes(5, 1)}).manifest;
      await expectLater(run(m), throwsFormatException, reason: bad);
    }
    expect(Directory(out).existsSync(), isFalse);
    expect(isSafeRelativePath('Content/a b/c.uasset'), isTrue);
  });

  test('cancel stops the download', () async {
    var calls = 0;
    await expectLater(
      run(
        build.manifest,
        onProgress: (_) => calls++,
        isCancelled: () => calls >= 2,
      ),
      throwsA(isA<DownloadCancelled>()),
    );
    await run(build.manifest);
    expectInstalled();
  });

  group('resume inside a file', () {
    final big = TestBuild({'Content/Big.bin': randomBytes(2000, 9)});
    final bytes = big.files['Content/Big.bin']!;
    String part() => p.join(out, 'Content', 'Big.bin.avpart');
    void writePart(List<int> b) => File(part())
      ..createSync(recursive: true)
      ..writeAsBytesSync(b);
    Future<List<DownloadProgress>> go() async {
      chunks = big.chunkFiles();
      final progress = <DownloadProgress>[];
      await run(big.manifest, onProgress: progress.add);
      expect(File(p.join(out, 'Content', 'Big.bin')).readAsBytesSync(), bytes);
      expect(File(part()).existsSync(), isFalse);
      expect(progress.last.bytesDone, 2000);
      return progress;
    }

    test('mid-part partial continues from its last complete part', () async {
      writePart(bytes.sublist(0, 1050));
      final progress = await go();
      expect(seen, hasLength(10));
      expect(
        progress.where((x) => x.currentFile != null).first.bytesDone,
        1000,
      );
    });

    test('a corrupted partial is redone once from scratch', () async {
      writePart(Uint8List.fromList(bytes.sublist(0, 1000))..[500] ^= 1);
      await go();
      // The second half is still in the chunk cache.
      expect(seen, hasLength(20));
    });

    test('a partial of another build is redone once from scratch', () async {
      writePart(randomBytes(1300, 77));
      await go();
      expect(seen, hasLength(20));
    });

    test('a partial longer than the file is cut to it', () async {
      writePart([...bytes, ...randomBytes(50, 3)]);
      await go();
      expect(seen, isEmpty);
    });

    test('a zero-length partial starts at zero', () async {
      writePart([]);
      await go();
      expect(seen, hasLength(20));
    });

    test('a wrong file hash fails after one fresh retry', () async {
      final bad = TestBuild({'Content/Big.bin': bytes});
      (bad.manifestJson['FileManifestList'] as List).first['FileHash'] =
          blobBytes(List.filled(20, 7));
      chunks = bad.chunkFiles();
      writePart(bytes.sublist(0, 500));
      await expectLater(run(bad.manifest), throwsStateError);
      expect(seen, hasLength(20));
      expect(File(part()).existsSync(), isFalse);
    });

    test('a linked partial is deleted, never written through', () async {
      if (Platform.isWindows) return;
      final outside = File(p.join(tmp.path, 'important.bin'))
        ..writeAsBytesSync(bytes.sublist(0, 1050));
      Directory(p.join(out, 'Content')).createSync(recursive: true);
      Link(part()).createSync(outside.path);
      await go();
      expect(outside.readAsBytesSync(), bytes.sublist(0, 1050));
      expect(seen, hasLength(20));
    });

    test('stale partials are deleted', () async {
      writePart(bytes.sublist(0, 300));
      File(p.join(out, 'Gone.bin.avpart')).writeAsStringSync('old');
      await go();
      final r = await run(big.manifest);
      expect(r.deleted, 0);
      writePart(bytes.sublist(0, 300));
      expect((await run(big.manifest)).deleted, 1);
      expect(File(p.join(out, 'Gone.bin.avpart')).existsSync(), isFalse);
    });
  });

  test('many chunks shared across files with small parallelism', () async {
    final big = TestBuild({
      for (var i = 0; i < 40; i++) 'Content/F$i.bin': randomBytes(37 * i, i),
    }, chunkSize: 64);
    chunks = big.chunkFiles();
    await download(
      big.manifest,
      bases(),
      out,
      parallel: 2,
      retryDelays: noDelay,
    );
    for (final e in big.files.entries) {
      expect(File(p.join(out, e.key)).readAsBytesSync(), e.value);
    }
  });

  test('pooled buffers: compressed, stored, and unexpected sizes', () async {
    withLength = true;
    for (final compress in [true, false]) {
      final big = TestBuild(
        {
          for (var i = 0; i < 40; i++)
            'Content/F$i.bin': randomBytes(37 * i, i),
        },
        chunkSize: 64,
        compress: compress,
      );
      chunks = big.chunkFiles();
      slow = {big.manifest.files[1].parts.first.guid};
      if (compress) {
        // A chunk served at another size than listed is read the plain way.
        final c = big.manifest.chunks.values.first;
        chunks[chunkPath(c, big.manifest.featureLevel)] = chunkFile(
          c.guid,
          big.chunkData[c.guid]!,
          compress: false,
        );
      }
      final dir = p.join(tmp.path, 'c$compress');
      await download(
        big.manifest,
        bases(),
        dir,
        parallel: 2,
        retryDelays: noDelay,
      );
      for (final e in big.files.entries) {
        expect(File(p.join(dir, e.key)).readAsBytesSync(), e.value);
      }
    }
  });

  test('case-insensitive duplicate paths are rejected', () async {
    final m = TestBuild({
      'a/X': randomBytes(5, 1),
      'A/x': randomBytes(5, 2),
    }).manifest;
    await expectLater(run(m), throwsFormatException);
  });

  test('delete pass does not follow links out of the target', () async {
    if (Platform.isWindows) return;
    final outside = Directory(p.join(tmp.path, 'outside'))..createSync();
    final keep = File(p.join(outside.path, 'keep.txt'))..writeAsStringSync('x');
    Directory(out).createSync(recursive: true);
    Link(p.join(out, 'linked')).createSync(outside.path);
    await run(build.manifest);
    expect(keep.existsSync(), isTrue);
    expect(Link(p.join(out, 'linked')).existsSync(), isFalse);
    expectInstalled();

    final linkTarget = p.join(tmp.path, 'linktarget');
    Link(linkTarget).createSync(outside.path);
    await expectLater(
      download(build.manifest, bases(), linkTarget, retryDelays: noDelay),
      throwsArgumentError,
    );
    expect(keep.existsSync(), isTrue);
  });

  test('a failed download stops fetching in the background', () async {
    final m = build.manifest;
    final first = m.files.first.parts.first;
    cdnStatus['cdn1'] = (path) => path.contains(first.guid) ? 404 : null;
    await expectLater(run(m), throwsStateError);
    final after = seen.length;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(seen.length, after);
  });
}
