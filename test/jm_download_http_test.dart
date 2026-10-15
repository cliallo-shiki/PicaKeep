import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/log.dart';
import 'package:picakeep/foundation/online_download_manager.dart';
import 'package:picakeep/foundation/jm_download_image_encoding.dart';
import 'package:image/image.dart' as img;
import 'package:picakeep/network/eh_network/eh_main_network.dart';
import 'package:picakeep/network/jm_network/jm_network.dart';
import 'package:picakeep/network/picacg_network/picacg_network.dart';
import 'package:picakeep/network/res.dart';
import 'package:sqlite3/open.dart';
import 'package:sqlite3/sqlite3.dart';

import 'support/http_image_fixture.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getApplicationCachePath() async => p.join(root, 'cache');
}

JmComicInfo _jm() => const JmComicInfo(
    id: '41',
    title: 'HTTP Fixture',
    authors: [],
    description: '',
    likes: 0,
    views: 0,
    comments: 0,
    tags: [],
    works: [],
    actors: [],
    series: {1: '501'},
    epNames: ['One'],
    isFavourite: false,
    isLiked: false,
    coverUrl: '',
    relatedComics: []);

// A small PNG body with untrusted large IHDR dimensions. The real Flutter
// descriptor can inspect this header; JM admission must refuse before codec
// pixel decoding could allocate the declared raster or notice the short IDAT.
Uint8List _overBudgetHeader(Uint8List original) {
  final bytes = Uint8List.fromList(original);
  final data = ByteData.sublistView(bytes);
  data.setUint32(16, 4096, Endian.big);
  data.setUint32(20, 4096, Endian.big);
  var crc = 0xffffffff;
  for (final value in bytes.sublist(12, 29)) {
    crc ^= value;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb88320 : 0);
    }
  }
  data.setUint32(29, crc ^ 0xffffffff, Endian.big);
  return bytes;
}

// The dimensions from the reported page, with independently known row colors.
// Opaque RGB avoids attributing JPEG alpha conversion to restoration geometry.
Uint8List _reportedSizePng() {
  final image = img.Image(width: 2083, height: 3052, numChannels: 3);
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      final blue = x < 694
          ? 32
          : x < 1388
              ? 128
              : 224;
      image.setPixelRgb(x, y, y & 255, y >> 8, blue);
    }
  }
  return img.encodePng(image);
}

void _expectReportedSizeRestoration(
    Uint8List bytes, JmDownloadImageEncoding encoding) {
  final decoded = encoding == JmDownloadImageEncoding.legacyJpeg
      ? img.decodeJpg(bytes)
      : img.decodePng(bytes);
  expect(decoded, isNotNull,
      reason: 'The extension must represent a complete real encoded image');
  expect([decoded!.width, decoded.height], [2083, 3052]);
  // Ten source blocks are 305 rows, except the final block containing 307.
  // This reference uses the reported dimensions, not the production mapper.
  final sourceRows = [
    for (var y = 2745; y < 3052; y++) y,
    for (var block = 8; block >= 0; block--)
      for (var y = block * 305; y < (block + 1) * 305; y++) y,
  ];
  final tolerance = encoding == JmDownloadImageEncoding.legacyJpeg ? 3 : 0;
  for (var y = 0; y < 3052; y++) {
    final sourceY = sourceRows[y];
    for (final (x, blue) in const [(0, 32), (1041, 128), (2082, 224)]) {
      final pixel = decoded.getPixel(x, y);
      final expected = [sourceY & 255, sourceY >> 8, blue];
      final actual = [pixel.r, pixel.g, pixel.b];
      for (var channel = 0; channel < 3; channel++) {
        if ((actual[channel] - expected[channel]).abs() > tolerance) {
          throw StateError('Restored row/strip mismatch at ($x,$y), '
              'source row $sourceY: $actual, expected $expected '
              '(tolerance $tolerance)');
        }
      }
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    open.overrideFor(
        OperatingSystem.windows,
        () => DynamicLibrary.open(
            p.join(Directory.current.path, 'windows', 'sqlite3.dll')));
  }
  final png = syntheticHttpPng();
  final smallWire = gzip.encode(png);
  final largeWire = GZipCodec(level: 0).encode(png);
  late final reportedSizePng = _reportedSizePng();
  final originalPaths = PathProviderPlatform.instance;
  final savedSettings = List<String>.of(appdata.settings);
  final savedRecording = LogManager.recordingEnabled;
  late Directory workspace;
  late Directory root;
  final managers = <OnlineDownloadManager>[];

  setUpAll(() async {
    workspace = await Directory.systemTemp.createTemp('jm_http_download_056_');
    PathProviderPlatform.instance = _Paths(workspace.path);
    await App.init(dataPathOverride: p.join(workspace.path, 'app'));
    LogManager.recordingEnabled = false;
  });
  setUp(() async {
    root = await workspace.createTemp('case-');
    appdata.settings[22] = root.path;
    managers.clear();
  });
  tearDown(() async {
    for (final manager in managers) {
      manager.pauseAll();
      manager.removeAll(manager.tasks.map((e) => e.id).toList());
      await manager.persistQueue();
      manager.version.dispose();
    }
  });
  tearDownAll(() async {
    PathProviderPlatform.instance = originalPaths;
    appdata.settings
      ..clear()
      ..addAll(savedSettings);
    LogManager.recordingEnabled = savedRecording;
    // Ordinary downloads instantiate the EH slot gate even for non-EH URLs.
    // Its cookie DB belongs to this suite's isolated App.dataPath.
    EhNetwork().cookieJar.dispose();
    await workspace.delete(recursive: true);
  });

  Future<HttpImageFixture> serve(
      HttpImageReply Function(Uri, String) handler) async {
    final fixture = await HttpImageFixture.start(handler);
    addTearDown(fixture.close);
    return fixture;
  }

  Dio dio() {
    final value = directImageDio();
    addTearDown(() => value.close(force: true));
    return value;
  }

  Future<void> waitTask(OnlineDownloadManager manager, OnlineDownloadTask task,
      {Duration timeout = const Duration(seconds: 20)}) async {
    if (task.completed || task.error != null) return;
    final done = Completer<void>();
    void changed() {
      if ((task.completed || task.error != null) && !done.isCompleted) {
        done.complete();
      }
    }

    manager.version.addListener(changed);
    try {
      await done.future.timeout(timeout);
    } finally {
      manager.version.removeListener(changed);
    }
  }

  Map<String, dynamic> record(String id) {
    final db = sqlite3.open(p.join(root.path, 'download.db'));
    try {
      return Map<String, dynamic>.from(jsonDecode(
          db.select('select json from download where id=?', [id]).single['json']
              as String));
    } finally {
      db.dispose();
    }
  }

  for (final missing in [2, 3]) {
    test(
        'JM production HTTP missing page $missing retries only gap, then DB/queue complete',
        () async {
      var fail = true;
      final fixture = await serve((uri, headers) {
        expect(headers.toLowerCase(), contains('accept-encoding: gzip\r\n'));
        if (fail && uri.path == '/$missing.png') return HttpImageReply([]);
        return HttpImageReply(missing == 2 ? smallWire : largeWire,
            encoding: 'gzip');
      });
      final manager = OnlineDownloadManager.forTesting(
          downloadRoot: root.path,
          imageDio: dio(),
          chapterLoader: (_, __, ___, ____) async =>
              Res([for (var i = 1; i <= 3; i++) fixture.url('/$i.png')]));
      managers.add(manager);
      expect((await manager.enqueueJm(_jm())).success, isTrue);
      final task = manager.tasks.single;
      await waitTask(manager, task);
      expect(task.completed, isFalse);
      expect(task.error, isNotNull);
      expect(task.completedChapters, isEmpty);
      final chapter = p.join(root.path, 'HTTP Fixture', '1');
      expect(await File(p.join(chapter, '$missing.png')).exists(), isFalse);
      final preserved = <int, Digest>{};
      for (var i = 1; i <= 3; i++) {
        if (i == missing) continue;
        final file = File(p.join(chapter, '$i.png'));
        expect(await file.readAsBytes(), png);
        preserved[i] = sha256.convert(await file.readAsBytes());
      }
      await manager.persistQueue();
      expect(
          jsonDecode(await File(p.join(root.path, 'download_queue.json'))
              .readAsString()),
          isNotEmpty);
      fixture.requests.clear();
      fail = false;
      var sawCompleted = false;
      void verifyCommitOrder() {
        if (!task.completed) return;
        sawCompleted = true;
        expect(record('jm41')['downloadedChapters'], [0]);
        expect(
            jsonDecode(File(p.join(root.path, 'download_queue.json'))
                .readAsStringSync()),
            isEmpty);
        expect(File(p.join(chapter, '$missing.png')).readAsBytesSync(), png);
      }

      manager.version.addListener(verifyCommitOrder);
      try {
        manager.retry(task.id);
        await waitTask(manager, task);
      } finally {
        manager.version.removeListener(verifyCommitOrder);
      }
      expect(task.error, isNull);
      expect(task.completed, isTrue);
      expect(sawCompleted, isTrue);
      expect(fixture.requests.map((u) => u.path), ['/$missing.png']);
      for (final entry in preserved.entries) {
        expect(
            sha256.convert(
                await File(p.join(chapter, '${entry.key}.png')).readAsBytes()),
            entry.value);
      }
      expect(record('jm41')['chapterPageCounts'], {'0': 3});
      expect(
          await Directory(chapter)
              .list()
              .where((f) => f.path.endsWith('.part'))
              .toList(),
          isEmpty);
    });
  }

  test(
      'JM real budget refusal preserves completed checkpoint and retry never publishes scrambled bytes',
      () async {
    final largeHeader = _overBudgetHeader(png);
    final buffer = await ui.ImmutableBuffer.fromUint8List(largeHeader);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      expect([descriptor.width, descriptor.height], [4096, 4096]);
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
    final fixture = await serve((uri, _) =>
        HttpImageReply(uri.path == '/second.png' ? largeHeader : png));
    final manager = OnlineDownloadManager.forTesting(
        downloadRoot: root.path,
        imageDio: dio(),
        chapterLoader: (_, __, index, ___) async =>
            Res([fixture.url(index == 0 ? '/first.png' : '/second.png')]));
    managers.add(manager);
    const comic = JmComicInfo(
        id: '41',
        title: 'Budget checkpoint fixture',
        authors: [],
        description: '',
        likes: 0,
        views: 0,
        comments: 0,
        tags: [],
        works: [],
        actors: [],
        series: {1: '501', 2: '220981'},
        epNames: ['Preserved', 'Budget refusal'],
        isFavourite: false,
        isLiked: false,
        coverUrl: '',
        relatedComics: []);
    expect((await manager.enqueueJm(comic)).success, isTrue);
    final task = manager.tasks.single;
    await waitTask(manager, task);
    expect(task.completed, isFalse);
    expect(task.completedChapters, {0});
    expect(task.error, contains('JM 图片重组超出安全内存预算'));
    expect(task.error, contains('"width":4096'));
    expect(task.error, contains('"height":4096'));
    expect(task.error, contains('"maximumWorkingBytes":134217728'));
    final book = Directory(p.join(root.path, comic.title));
    final complete = File(p.join(book.path, '1', '1.png'));
    expect(await complete.readAsBytes(), png);
    final preserved = sha256.convert(await complete.readAsBytes());
    final rejected = Directory(p.join(book.path, '2'));
    expect(await rejected.list().where((entity) => entity is File).toList(),
        isEmpty,
        reason: 'No original scrambled image or partial file may be published');
    await manager.persistQueue();
    final queue = jsonDecode(
            await File(p.join(root.path, 'download_queue.json')).readAsString())
        as List;
    expect(queue.single['completedChapters'], [0]);
    expect(record('jm41')['downloadedChapters'], [0]);
    fixture.requests.clear();
    manager.retry(task.id);
    await waitTask(manager, task);
    expect(task.completed, isFalse);
    expect(task.completedChapters, {0});
    expect(task.error, contains('重组超出安全内存预算'));
    expect(
        fixture.requests.map((uri) => uri.path), isNot(contains('/first.png')));
    expect(fixture.requests, isNotEmpty);
    expect(fixture.requests.every((uri) => uri.path == '/second.png'), isTrue);
    expect(sha256.convert(await complete.readAsBytes()), preserved);
    expect(await rejected.list().where((entity) => entity is File).toList(),
        isEmpty);
  });

  for (final mode in JmDownloadImageEncoding.values) {
    test(
        'JM 2083x3052 ${mode.value} real HTTP resumes only missing page and preserves original files',
        () async {
      appdata.settings[jmDownloadImageEncodingSettingIndex] = mode.value;
      var failGap = true;
      final fixture = await serve((uri, _) => HttpImageReply(
          failGap && uri.path == '/gap.png' ? [] : reportedSizePng));
      Future<Res<List<String>>> loader(
              String _, String __, int chapter, String ____) async =>
          Res(chapter == 0
              ? [fixture.url('/original.png')]
              : [fixture.url('/restored.png'), fixture.url('/gap.png')]);
      final manager = OnlineDownloadManager.forTesting(
          downloadRoot: root.path, imageDio: dio(), chapterLoader: loader);
      managers.add(manager);
      const comic = JmComicInfo(
          id: '41',
          title: 'Reported size checkpoint',
          authors: [],
          description: '',
          likes: 0,
          views: 0,
          comments: 0,
          tags: [],
          works: [],
          actors: [],
          series: {1: '501', 2: '220981'},
          epNames: ['Original pass-through', 'Restored pages'],
          isFavourite: false,
          isLiked: false,
          coverUrl: '',
          relatedComics: []);
      expect((await manager.enqueueJm(comic)).success, isTrue);
      final task = manager.tasks.single;
      await waitTask(manager, task, timeout: const Duration(seconds: 60));
      expect(task.completed, isFalse);
      expect(task.error, isNotNull);
      expect(task.error, isNot(contains('安全内存预算')),
          reason: 'The reported dimensions must be restored without resizing');
      expect(task.completedChapters, {0});
      final book = p.join(root.path, comic.title);
      final original = File(p.join(book, '1', '1.png'));
      expect(await original.readAsBytes(), reportedSizePng,
          reason:
              'The no-reorder chapter preserves every original encoded byte');
      final originalHash = sha256.convert(await original.readAsBytes());
      final extension =
          mode == JmDownloadImageEncoding.legacyJpeg ? '.jpg' : '.png';
      final restored = File(p.join(book, '2', '1$extension'));
      final restoredBytes = await restored.readAsBytes();
      _expectReportedSizeRestoration(restoredBytes, mode);
      final restoredHash = sha256.convert(restoredBytes);
      final gap = File(p.join(book, '2', '2$extension'));
      expect(await gap.exists(), isFalse);
      final neighbor = File(p.join(book, '2', '99.jpeg'));
      const neighborBytes = [0xff, 0xd8, 0xff, 0x12, 0x34, 0xff, 0xd9];
      await neighbor.writeAsBytes(neighborBytes);
      await manager.persistQueue();
      final queued = jsonDecode(
          await File(p.join(root.path, 'download_queue.json'))
              .readAsString()) as List;
      expect(queued.single['completedChapters'], [0]);
      expect(queued.single['jmImageEncoding'], mode.value);
      expect(record('jm41')['downloadedChapters'], [0]);

      appdata.settings[jmDownloadImageEncodingSettingIndex] =
          (mode == JmDownloadImageEncoding.legacyJpeg
                  ? JmDownloadImageEncoding.losslessPng
                  : JmDownloadImageEncoding.legacyJpeg)
              .value;
      fixture.requests.clear();
      failGap = false;
      final restarted = OnlineDownloadManager.forTesting(
          downloadRoot: root.path, imageDio: dio(), chapterLoader: loader);
      managers.add(restarted);
      await restarted.loadQueue(strict: true);
      final resumed = restarted.tasks.single;
      expect(resumed.jmImageEncoding, mode);
      restarted.retry(resumed.id);
      await waitTask(restarted, resumed, timeout: const Duration(seconds: 60));
      // Completion is notified before the runner's queued persistence drains.
      await restarted.persistQueue();
      expect(resumed.error, isNull);
      expect(resumed.completed, isTrue);
      expect(resumed.completedChapters, {0, 1});
      expect(fixture.requests.map((uri) => uri.path), ['/gap.png']);
      _expectReportedSizeRestoration(await gap.readAsBytes(), mode);
      expect(sha256.convert(await original.readAsBytes()), originalHash);
      expect(sha256.convert(await restored.readAsBytes()), restoredHash);
      expect(await neighbor.readAsBytes(), neighborBytes);
      expect(record('jm41')['downloadedChapters'], [0, 1]);
      expect(record('jm41')['chapterPageCounts'], {'0': 1, '1': 2});
      expect(
          jsonDecode(await File(p.join(root.path, 'download_queue.json'))
              .readAsString()),
          isEmpty);
      expect(
          await Directory(book)
              .list(recursive: true)
              .where((entity) => entity.path.endsWith('.part'))
              .toList(),
          isEmpty);
    }, timeout: const Timeout(Duration(minutes: 3)));
  }

  for (final mode in JmDownloadImageEncoding.values) {
    test(
        'JM ${mode.value} task snapshots persisted encoding and writes matching real bytes/extension',
        () async {
      appdata.settings[jmDownloadImageEncodingSettingIndex] = mode.value;
      final fixture = await serve((_, __) => HttpImageReply(png));
      Future<Res<List<String>>> loader(
              String _, String __, int ___, String ____) async =>
          Res([fixture.url('/page.png')]);
      final manager = OnlineDownloadManager.forTesting(
          downloadRoot: root.path, imageDio: dio(), chapterLoader: loader);
      managers.add(manager);
      manager.pauseAll();
      const comic = JmComicInfo(
          id: '41',
          title: 'Encoding fixture',
          authors: [],
          description: '',
          likes: 0,
          views: 0,
          comments: 0,
          tags: [],
          works: [],
          actors: [],
          series: {1: '220981'},
          epNames: ['One'],
          isFavourite: false,
          isLiked: false,
          coverUrl: '',
          relatedComics: []);
      expect((await manager.enqueueJm(comic)).success, isTrue);
      final task = manager.tasks.single;
      expect(task.jmImageEncoding, mode);
      await manager.persistQueue();
      final queued = jsonDecode(
          await File(p.join(root.path, 'download_queue.json'))
              .readAsString()) as List;
      expect(queued.single['jmImageEncoding'], mode.value);
      appdata.settings[jmDownloadImageEncodingSettingIndex] =
          (mode == JmDownloadImageEncoding.legacyJpeg
                  ? JmDownloadImageEncoding.losslessPng
                  : JmDownloadImageEncoding.legacyJpeg)
              .value;
      if (mode == JmDownloadImageEncoding.legacyJpeg) {
        final legacyQueue = jsonDecode(jsonEncode(queued)) as List;
        (legacyQueue.single as Map).remove('jmImageEncoding');
        await File(p.join(root.path, 'download_queue.json'))
            .writeAsString(jsonEncode(legacyQueue));
        final legacy = OnlineDownloadManager.forTesting(
            downloadRoot: root.path, imageDio: dio(), chapterLoader: loader);
        managers.add(legacy);
        await legacy.loadQueue(strict: true);
        expect(legacy.tasks.single.jmImageEncoding,
            JmDownloadImageEncoding.losslessPng,
            reason:
                'pre-choice persisted tasks must preserve their old PNG behavior');
        await File(p.join(root.path, 'download_queue.json'))
            .writeAsString(jsonEncode(queued));
      }
      final restarted = OnlineDownloadManager.forTesting(
          downloadRoot: root.path, imageDio: dio(), chapterLoader: loader);
      managers.add(restarted);
      await restarted.loadQueue(strict: true);
      final restoredTask = restarted.tasks.single;
      expect(restoredTask.jmImageEncoding, mode);
      restarted.resumeAll();
      await waitTask(restarted, restoredTask);
      expect(restoredTask.completed, isTrue);
      expect(restoredTask.error, isNull);
      final extension =
          mode == JmDownloadImageEncoding.legacyJpeg ? '.jpg' : '.png';
      final chapter = p.join(root.path, comic.title, '1');
      final file = File(p.join(chapter, '1$extension'));
      final bytes = await file.readAsBytes();
      expect(img.decodeImage(bytes), isNotNull);
      expect(
          mode == JmDownloadImageEncoding.legacyJpeg
              ? img.decodeJpg(bytes)
              : img.decodePng(bytes),
          isNotNull);
      expect(
          await File(p.join(
                  chapter,
                  mode == JmDownloadImageEncoding.legacyJpeg
                      ? '1.png'
                      : '1.jpg'))
              .exists(),
          isFalse);
      expect(record('jm41')['downloadedChapters'], [0]);
      final existingHash = sha256.convert(bytes);
      fixture.requests.clear();
      expect((await restarted.enqueueJm(comic)).success, isTrue);
      expect(fixture.requests, isEmpty);
      expect(sha256.convert(await file.readAsBytes()), existingHash,
          reason: 'changing the global policy cannot convert completed files');
    });
  }

  for (final entry
      in {'small-wire': smallWire, 'large-wire': largeWire}.entries) {
    test(
        'local JM missing-page repair ${entry.key} uses same production HTTP bytes',
        () async {
      final fixture =
          await serve((_, __) => HttpImageReply(entry.value, encoding: 'gzip'));
      final chapter = await Directory(p.join(root.path, 'book', '1'))
          .create(recursive: true);
      final target = File(p.join(chapter.path, '1.png'));
      final neighbor = File(p.join(chapter.path, '1.jpg'));
      await neighbor.writeAsBytes([8, 9, 10]);
      final data = OnlineLocalReadingData(
          title: 'Local',
          id: 'jm41',
          rootDirectoryPath: chapter.parent.path,
          chapters: const {'1': 'One'},
          isJm: true,
          jmComicId: '41',
          imageDio: dio(),
          jmChapterLoader: (_) async =>
              (chapterId: '501', urls: [fixture.url('/1.png')]));
      expect(
          await data
              .loadImageNetwork(1, 1, target.path)
              .expand((e) => e)
              .toList(),
          png);
      expect(await target.readAsBytes(), png);
      expect(await neighbor.readAsBytes(), [8, 9, 10]);
      expect(await File('${target.path}.part').exists(), isFalse);
      expect(
          await data
              .loadImageNetwork(1, 1, target.path)
              .expand((e) => e)
              .toList(),
          png);
      expect(fixture.requests, hasLength(1));
    });
  }

  test(
      'local JM genuine truncated gzip never replaces old file; next retry works',
      () async {
    var fail = true;
    final fixture = await serve((_, __) => fail
        ? HttpImageReply(smallWire.sublist(0, smallWire.length - 5),
            encoding: 'gzip', declaredLength: smallWire.length)
        : HttpImageReply(smallWire, encoding: 'gzip'));
    final chapter =
        await Directory(p.join(root.path, 'book', '1')).create(recursive: true);
    final target = File(p.join(chapter.path, '1.png'));
    await target.writeAsBytes([]);
    final neighbor = File(p.join(chapter.path, '1.jpg'));
    await neighbor.writeAsBytes([7, 8]);
    final data = OnlineLocalReadingData(
        title: 'Local',
        id: 'jm41',
        rootDirectoryPath: chapter.parent.path,
        chapters: const {'1': 'One'},
        isJm: true,
        jmComicId: '41',
        imageDio: dio(),
        jmChapterLoader: (_) async =>
            (chapterId: '501', urls: [fixture.url('/1.png')]));
    await expectLater(
        data.loadImageNetwork(1, 1, target.path).toList(), throwsA(anything));
    expect(await target.readAsBytes(), isEmpty);
    expect(await neighbor.readAsBytes(), [7, 8]);
    expect(await File('${target.path}.part').exists(), isFalse);
    fail = false;
    expect(
        await data
            .loadImageNetwork(1, 1, target.path)
            .expand((e) => e)
            .toList(),
        png);
    expect(await neighbor.readAsBytes(), [7, 8]);
    expect(fixture.requests, hasLength(4));
  });

  test('ordinary picacg production stream still writes decoded gzip exactly',
      () async {
    final fixture =
        await serve((_, __) => HttpImageReply(largeWire, encoding: 'gzip'));
    final manager = OnlineDownloadManager.forTesting(
        downloadRoot: root.path,
        imageDio: dio(),
        chapterLoader: (_, __, ___, ____) async =>
            Res([fixture.url('/1.png')]));
    managers.add(manager);
    final comic = PicacgComicItem.fromApi(
        json: {'_id': '0123456789abcdef01234567', 'title': 'Ordinary'},
        eps: const ['One'],
        recommendation: const []);
    expect((await manager.enqueuePicacg(comic)).success, isTrue);
    final task = manager.tasks.single;
    await waitTask(manager, task);
    expect(task.error, isNull);
    expect(task.completed, isTrue);
    expect(
        await File(p.join(root.path, 'Ordinary', '1', '1.png')).readAsBytes(),
        png);
  });
}
