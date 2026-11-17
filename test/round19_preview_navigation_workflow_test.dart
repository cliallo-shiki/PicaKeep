// Production EH/NH preview section -> actual reader -> detail -> search.
// Task-owned download.db and PNG originals avoid source network without
// replacing reading data, page providers, raster sources or reader pipelines.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/components/components.dart' show NaviObserver;
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/comic_preview.dart';
import 'package:picakeep/foundation/download_model.dart';
import 'package:picakeep/foundation/history.dart';
import 'package:picakeep/foundation/image_pipeline/image_disk_quota.dart';
import 'package:picakeep/foundation/image_pipeline/reader_page_source.dart';
import 'package:picakeep/foundation/local_data_source.dart';
import 'package:picakeep/foundation/local_favorites.dart';
import 'package:picakeep/foundation/reader_image_quality.dart';
import 'package:picakeep/network/eh_network/eh_main_network.dart';
import 'package:picakeep/network/eh_network/eh_models.dart';
import 'package:picakeep/network/nhentai_network/models.dart';
import 'package:picakeep/pages/online_comic/eh_comic_page_v2.dart';
import 'package:picakeep/pages/online_comic/nhentai_comic_page_v2.dart';
import 'package:picakeep/pages/reader/comic_reading_page.dart' as reader;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/open.dart';
import 'package:sqlite3/sqlite3.dart';

import 'support/image_disk_quota_fixture.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getApplicationCachePath() async => p.join(root, 'cache');
}

class _Offline extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw StateError('Preview workflow must not open real HTTP');
}

class _HtmlWire implements HttpClientAdapter {
  String html = '', redirected = '';
  int status = 200, requests = 0;
  final seen = <RequestOptions>[];
  Completer<void>? pending;
  VoidCallback? onCancel;
  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body,
      Future<void>? cancel) async {
    requests++;
    seen.add(options);
    if (cancel != null) {
      unawaited(cancel.then((_) => onCancel?.call()));
    }
    await pending?.future;
    if (redirected.isNotEmpty) {
      options.path = redirected;
    }
    return ResponseBody.fromString(html, status, headers: {
      Headers.contentTypeHeader: ['text/html']
    });
  }

  @override
  void close({bool force = false}) {}
  Dio dio(BaseOptions options) => Dio(options)..httpClientAdapter = this;
}

Future<void> _flush(WidgetTester tester, [int count = 1]) async {
  for (var i = 0; i < count; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _until(
    WidgetTester tester, bool Function() ready, String reason) async {
  for (var i = 0; i < 350 && !ready(); i++) {
    await _flush(tester);
  }
  expect(ready(), isTrue, reason: reason);
}

Future<T?> _drive<T>(WidgetTester tester, Future<T> Function() action) async {
  T? result;
  Object? error;
  StackTrace? stack;
  var done = false;
  unawaited(action().then<void>((v) {
    result = v;
    done = true;
  }, onError: (Object e, StackTrace s) {
    error = e;
    stack = s;
    done = true;
  }));
  await _until(tester, () => done, 'real asynchronous operation completes');
  if (error != null) Error.throwWithStackTrace(error!, stack!);
  return result;
}

String _galleryHtml(String preview) => '''<html>
  <h1 id="gn">Neutral gallery</h1><h1 id="gj"></h1>
  <div id="gleft"><div id="gd1"><div style="background:url(https://neutral.invalid/cover.jpg)"></div></div></div>
  <div id="gdn"><a>Neutral uploader</a></div>
  <div id="rating_image" style="background-position:0px 0px"></div>
  <div id="rating_label">Average: 0</div><div class="cs">manga</div>
  <div id="gdd"><table><tr><td class="gdt2">Neutral time</td></tr><tr><td class="gdt2">18 pages</td></tr></table></div>
  <a id="favoritelink"> Add to Favorites</a>$preview</html>''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final oldPaths = PathProviderPlatform.instance;
  final oldMode = managedDataSourceMode;
  final oldSettings = List<String>.of(appdata.settings);
  final oldSources = List<ComicSource>.of(ComicSource.sources);
  final oldHttp = HttpOverrides.current;
  final oldQuota = ImageDiskQuota.overrideForTesting;
  late Directory workspace, root;
  late ImageDiskQuota quota;
  var serial = 0;
  setUpAll(() async {
    if (Platform.isWindows) {
      open.overrideFor(
          OperatingSystem.windows,
          () => DynamicLibrary.open(
              p.join(Directory.current.path, 'windows', 'sqlite3.dll')));
    }
    workspace =
        await Directory.systemTemp.createTemp('pk_round19_preview_navigation_');
    PathProviderPlatform.instance = _Paths(workspace.path);
    await App.init(dataPathOverride: p.join(workspace.path, 'app'));
    quota = installTaskDiskQuota(() => [App.cachePath]);
  });
  setUp(() async {
    root = await Directory(p.join(workspace.path, 'case-${serial++}')).create();
    setManagedDataRootOverride(root.path);
    setManagedDataSourceMode(managedDataSourceModeCurrentOnly);
    SharedPreferences.setMockInitialValues({});
    await HistoryManager().init();
    await LocalFavoritesManager().init();
    ComicSource.sources
      ..clear()
      ..addAll([
        ComicSource.named(
            key: 'ehentai',
            name: 'Neutral EH',
            data: {'token': 'neutral-account'}),
        ComicSource.named(
            key: 'nhentai',
            name: 'Neutral NH',
            data: {'token': 'neutral-account'}),
      ]);
    appdata.settings[0] = '0';
    appdata.settings[7] = '0';
    appdata.settings[14] = '0';
    appdata.settings[28] = '0';
    appdata.settings[43] = '0';
    appdata.settings[49] = '0';
    appdata.settings[50] = 'cn';
    appdata.settings[55] = '0';
    appdata.settings[76] = '0';
    appdata.settings[20] = '0';
    appdata.settings[75] = '0';
    appdata.settings[22] = p.join(root.path, 'downloads');
    appdata.implicitData[1] = '0';
    await Directory(appdata.settings[22]).create();
    HttpOverrides.global = _Offline();
  });
  tearDown(() async {
    HttpOverrides.global = oldHttp;
    EhNetwork().dioFactoryOverride = null;
    HistoryManager().dispose();
    LocalFavoritesManager().dispose();
    downloadManager.dispose();
    await quota.refresh();
    await quota.drain();
  });
  tearDownAll(() async {
    setManagedDataRootOverride(null);
    setManagedDataSourceMode(oldMode);
    PathProviderPlatform.instance = oldPaths;
    ImageDiskQuota.overrideForTesting = oldQuota;
    appdata.settings
      ..clear()
      ..addAll(oldSettings);
    ComicSource.sources
      ..clear()
      ..addAll(oldSources);
    // EH's cookie singleton keeps its task-owned SQLite DB open to process exit.
  });

  Future<void> originals(String source, String id, String link) async {
    final directory = Directory(p.join(appdata.settings[22], source));
    await directory.create();
    for (var number = 1; number <= 18; number++) {
      final pixels = image.Image(width: 64, height: 96);
      image.fill(pixels,
          color:
              image.ColorRgb8(number * 10, source == 'ehentai' ? 30 : 100, 80));
      await File(p.join(directory.path, '$number.png'))
          .writeAsBytes(image.encodePng(pixels));
    }
    final item = source == 'ehentai'
        ? DownloadedGallery(galleryTitle: 'Neutral', link: link, pageCount: 18)
        : NhentaiDownloadedComic(comicID: id, title: 'Neutral');
    final db = sqlite3.open(p.join(appdata.settings[22], 'download.db'));
    db.execute(
        'CREATE TABLE download(id TEXT PRIMARY KEY,title TEXT,subtitle TEXT,time INT,directory TEXT,size REAL,json TEXT)');
    db.execute('INSERT INTO download VALUES(?,?,?,?,?,?,?)',
        [item.id, 'Neutral', '', 1, source, 1.0, jsonEncode(item.toJson())]);
    db.dispose();
    await downloadManager.init();
    expect(downloadManager.isExists(item.id), isTrue);
    expect(downloadManager.getComicLength(item.id), 18);
  }

  Future<void> targetPixels(WidgetTester tester, String source) async {
    var matched = false;
    for (var turn = 0; turn < 140 && !matched; turn++) {
      await _flush(tester);
      for (final element in find.byType(RawImage).evaluate()) {
        final raw = element.widget as RawImage;
        final box = element.renderObject;
        if (raw.image == null ||
            box is! RenderBox ||
            !box.attached ||
            !box.hasSize) {
          continue;
        }
        final rectangle = MatrixUtils.transformRect(
            box.getTransformTo(null), Offset.zero & box.size);
        if (!rectangle.overlaps(const Rect.fromLTWH(0, 0, 1200, 900))) continue;
        final clone = raw.image!.clone();
        try {
          final bytes = await _drive(
              tester,
              () =>
                  clone.toByteData(format: ui.ImageByteFormat.rawStraightRgba));
          if (bytes != null &&
              bytes.getUint8(0) == 140 &&
              bytes.getUint8(1) == (source == 'ehentai' ? 30 : 100) &&
              bytes.getUint8(2) == 80) {
            matched = true;
            break;
          }
        } finally {
          clone.dispose();
        }
      }
    }
    expect(matched, isTrue,
        reason:
            'actual visible reader pixels include clicked page 14, not old history or preview');
  }

  for (final source in ['ehentai', 'nhentai']) {
    for (final mode in ReaderDisplayMode.values) {
      for (final layout in [1, 5, 4]) {
        testWidgets(
            '$source preview page14 enters $mode layout$layout and both returns retain sessions',
            (tester) async {
          tester.view.physicalSize = const Size(1200, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final id = '65${serial.toString().padLeft(3, '0')}';
          final link = 'https://e-hentai.org/g/$id/neutral/';
          await tester.runAsync(() => originals(source, id, link));
          appdata.settings[9] = '$layout';
          appdata.settings[readerImagePipelineSettingIndex] =
              ReaderImagePipelineSettings(comic: mode, illust: mode).encode();
          await tester.runAsync(() => History.ensureForLocalRead(
              target: source == 'ehentai' ? link : id,
              type: source == 'ehentai'
                  ? HistoryType.ehentai
                  : HistoryType.nhentai,
              title: 'Old history',
              subtitle: '',
              cover: '',
              ep: 1,
              page: 2));
          final document = ComicPreviewDocument([
            for (var n = 1; n <= 18; n++)
              ComicPreviewEntry(
                  pageNumber: n,
                  target: Uri.parse('https://neutral.invalid/read/$n'))
          ]);
          final gallery = Gallery('Neutral EH', 'manga', '', '', 0, null, '',
              {}, [], {}, false, link, '18', 20, [], 'jpg', 100, null)
            ..previews = document;
          final nh = NhentaiComic(
              id,
              'Neutral NH',
              '',
              '',
              {
                'Pages': ['18']
              },
              false,
              [],
              [],
              '')
            ..previews = document;
          final searchScroll = ScrollController();
          final detailScroll = ScrollController();
          final navigator = GlobalKey<NavigatorState>();
          final detailKey = GlobalKey();
          var detailBuilds = 0;
          await tester.pumpWidget(MaterialApp(
              navigatorKey: navigator,
              navigatorObservers: [NaviObserver()],
              home: Scaffold(
                  body: ListView(controller: searchScroll, children: [
                const SizedBox(height: 500),
                Builder(
                    builder: (context) => TextButton(
                        onPressed: () {
                          Navigator.of(context)
                              .push(MaterialPageRoute<void>(builder: (context) {
                            detailBuilds++;
                            return Scaffold(
                                key: detailKey,
                                appBar: AppBar(title: const Text('原详情')),
                                body: SingleChildScrollView(
                                    controller: detailScroll,
                                    child: Column(children: [
                                      const SizedBox(height: 500),
                                      source == 'ehentai'
                                          ? EhentaiComicPageV2(link)
                                              .buildSectionAfterDescription(
                                                  context, gallery)!
                                          : NhentaiComicPageV2(id)
                                              .buildSectionAfterDescription(
                                                  context, nh)!,
                                      const SizedBox(height: 600),
                                    ])));
                          }));
                        },
                        child: const Text('搜索结果作品'))),
                const SizedBox(height: 1500),
              ]))));
          searchScroll.jumpTo(300);
          await tester.pump();
          final searchOffset = searchScroll.offset;
          await tester.tap(find.text('搜索结果作品'));
          await _flush(tester, 20);
          await tester.ensureVisible(find.text('下一批'));
          await tester.tap(find.text('下一批'));
          await tester.pump();
          await tester.ensureVisible(find.text('第 14 页'));
          await tester.pump();
          final detailOffset = detailScroll.offset;
          final retained = detailKey.currentState;
          await tester.tap(find.text('第 14 页'));
          await _until(
              tester,
              () => find.byType(reader.ComicReadingPage).evaluate().isNotEmpty,
              'actual source readPreviewPage pushes reader');
          final actual = tester.widget<reader.ComicReadingPage>(
              find.byType(reader.ComicReadingPage));
          expect(actual.initialPage, 14);
          expect(actual.initialEp, 1);
          expect(
              actual.readingData,
              source == 'ehentai'
                  ? isA<reader.EhReadingData>()
                  : isA<reader.NhentaiReadingData>());
          final logic = StateController.find<reader.ComicReadingPageLogic>();
          await _until(
              tester,
              () => !logic.isLoading && logic.urls.length == 18,
              'production metadata local lookup');
          await targetPixels(tester, source);
          expect(logic.index, layout == 5 ? 13 : 14);
          expect(find.byType(reader.ReaderOriginalPageImage), findsWidgets,
              reason: 'single-track reader renders original pages');
          navigator.currentState!.pop();
          await _flush(tester, 25);
          expect(find.text('第 14 页'), findsOneWidget);
          expect(find.text('第 1 页'), findsNothing);
          expect(detailScroll.offset, closeTo(detailOffset, .1));
          expect(detailKey.currentState, same(retained));
          expect(detailBuilds, 1);
          expect(
              HistoryManager().findSync(source == 'ehentai' ? link : id)!.page,
              layout == 5 ? 13 : 14);
          navigator.currentState!.pop();
          await _flush(tester, 25);
          expect(find.text('搜索结果作品'), findsOneWidget);
          expect(searchScroll.offset, closeTo(searchOffset, .1));
          await tester.pumpWidget(const SizedBox.shrink());
          await _flush(tester, 5);
          await tester.runAsync(quota.drain);
          expect(ReaderPageFileLease.activeLeaseCount, 0);
          expect(tester.takeException(), isNull);
          searchScroll.dispose();
          detailScroll.dispose();
        });
      }
    }
  }

  test(
      'EH real metadata parser preserves small, large, nested and independent profile geometry',
      () async {
    final wire = _HtmlWire();
    EhNetwork().dioFactoryOverride = wire.dio;
    for (final width in [100, 200]) {
      final height = width * 1.4;
      wire.html = _galleryHtml('''<div id="gdt" class="gt$width">
        <a href="/s/a/42-13"><div style="width:${width}px;height:${height}px"><div style="background:url(/sheet.webp);background-position:-${width * 2}px -${height}px;background-size:${width * 5}px ${height * 3}px"></div></div></a>
        <a href="/s/b/42-14"><img data-src="//thumb.neutral.invalid/page14.jpg"></a>
        <a href="/s/c/42-15"><div style="background:url(/unproven.webp) -100px 0px"></div></a>
        </div><table class="ptt"><tr><td><a href="?p=2">3</a></td></tr></table>''');
      final response = await EhNetwork()
          .getGalleryInfo('https://e-hentai.org/g/42/neutral/?nw=1&p=1');
      expect(response.error, isFalse);
      final previews = response.data.previews!;
      expect(previews.entries.map((e) => e.pageNumber), [13, 14, 15]);
      expect(previews.entries.first.crop!.width, width);
      expect(previews.entries.first.crop!.height, height);
      expect(previews.entries.first.crop!.x, width * 2);
      expect(previews.entries.first.crop!.y, height);
      expect(previews.entries[1].thumbnail.toString(),
          'https://thumb.neutral.invalid/page14.jpg');
      expect(previews.entries[2].thumbnail, isNull);
      expect(previews.next!.queryParameters, {'nw': '1', 'p': '2'});
    }
    expect(wire.requests, 2);
  });

  test('EH real metadata parser rejects a shared sheet without crop geometry',
      () async {
    final wire = _HtmlWire();
    EhNetwork().dioFactoryOverride = wire.dio;
    wire.html = _galleryHtml('''<div id="gdt" class="gt200">
      <a href="/s/a/42-1"><div style="width:200px;height:280px;background-image:url(/sheet.webp)"></div></a>
      <a href="/s/b/42-2"><div style="width:200px;height:280px;background-image:url(/sheet.webp)"></div></a>
      </div>''');
    final response = await EhNetwork()
        .getGalleryInfo('https://e-hentai.org/g/42/neutral/?nw=1');
    expect(response.error, isFalse);
    final previews = response.data.previews!;
    expect(previews.entries.map((e) => e.pageNumber), [1, 2]);
    for (final entry in previews.entries) {
      expect(entry.thumbnail, isNull,
          reason: 'the whole shared sheet must not be rendered per page');
      expect(entry.crop, isNull);
      expect(entry.sharedSheet, isTrue);
    }
    expect(wire.requests, 1);
  });

  test(
      'EH metadata rejects transport, login redirect, empty permission and warning pages',
      () async {
    final wire = _HtmlWire();
    EhNetwork().dioFactoryOverride = wire.dio;
    for (final example in [
      (503, 'Neutral unavailable', ''),
      (200, '<html>Login</html>', 'https://e-hentai.org/bounce_login.php'),
      (200, '', ''),
      (200, '<html>Content Warning Never Warn Me Again</html>', ''),
      (200, '<html>Neutral permission denied</html>', ''),
    ]) {
      wire.status = example.$1;
      wire.html = example.$2;
      wire.redirected = example.$3;
      final response = await EhNetwork()
          .getGalleryInfo('https://e-hentai.org/g/42/neutral/');
      expect(response.error, isTrue,
          reason:
              'permission/failed metadata cannot invent gallery or preview');
      expect(response.dataOrNull, isNull);
    }
    expect(wire.requests, 5);
  });

  testWidgets(
      'EH actual preview next document failure retries same URI and stale late response never changes batch',
      (tester) async {
    final wire = _HtmlWire()
      ..status = 503
      ..html = 'Neutral failure';
    EhNetwork().dioFactoryOverride = wire.dio;
    const link = 'https://e-hentai.org/g/42/neutral/?nw=1';
    final document = ComicPreviewDocument([
      for (var page = 1; page <= 3; page++)
        ComicPreviewEntry(
            pageNumber: page,
            target: Uri.parse('https://e-hentai.org/s/a/42-$page'))
    ], next: Uri.parse('$link&p=1'));
    final gallery = Gallery('Neutral', 'manga', '', '', 0, null, '', {}, [], {},
        false, link, '18', 20, [], 'jpg', 100, null)
      ..previews = document;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: Builder(
                    builder: (context) => const EhentaiComicPageV2(link)
                        .buildSectionAfterDescription(context, gallery)!)))));
    await tester.tap(find.text('下一批'));
    await _until(tester, () => find.text('预览加载失败，请重试').evaluate().isNotEmpty,
        'failure is explicit');
    expect(find.text('第 1 页'), findsOneWidget);
    wire.status = 200;
    wire.html =
        '<div id="gdt"><a href="/s/a/42-4"></a><a href="/s/b/42-5"></a></div>'
        '<table class="ptt"><tr><td><a href="?p=2">3</a></td></tr></table>';
    await tester.tap(find.text('重试'));
    await _until(tester, () => find.text('第 4 页').evaluate().isNotEmpty,
        'successful retry appends real targets');
    expect(wire.seen.map((r) => r.uri.toString()).toSet(), {'$link&p=1'});
    await tester.tap(find.text('上一批'));
    await tester.pump();
    expect(find.text('第 3 页'), findsOneWidget);
    expect(find.text('第 4 页'), findsNothing);
    await tester.tap(find.text('下一批'));
    await tester.pump();
    wire.pending = (await tester.runAsync(() async => Completer<void>()))!;
    wire.html = '<div id="gdt"><a href="/s/c/42-6"></a></div>';
    await tester.tap(find.text('下一批'));
    await _until(tester, () => wire.requests == 3, 'new metadata accepted');
    appdata.settings[75] = 'neutral-profile-changed';
    wire.pending!.complete();
    await _until(
        tester,
        () => find.text('来源或账号已改变，请重新打开详情').evaluate().isNotEmpty,
        'late metadata rejected after EH profile scope change');
    expect(find.text('第 6 页'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'EH disposing actual preview cancels in-flight metadata transport',
      (tester) async {
    final wire = _HtmlWire();
    wire.pending = (await tester.runAsync(() async => Completer<void>()))!;
    EhNetwork().dioFactoryOverride = wire.dio;
    const link = 'https://e-hentai.org/g/42/neutral/';
    final gallery = Gallery('Neutral', 'manga', '', '', 0, null, '', {}, [], {},
        false, link, '18', 20, [], 'jpg', 100, null)
      ..previews = ComicPreviewDocument([
        ComicPreviewEntry(
            pageNumber: 1, target: Uri.parse('https://e-hentai.org/s/a/42-1'))
      ], next: Uri.parse('$link?p=1'));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => const EhentaiComicPageV2(link)
                    .buildSectionAfterDescription(context, gallery)!))));
    await tester.runAsync(() => tester.tap(find.text('下一批')));
    await _until(
        tester, () => wire.requests == 1, 'metadata reached real Dio adapter');
    var canceled = false;
    wire.onCancel = () => canceled = true;
    await tester.pumpWidget(const SizedBox.shrink());
    await _until(
        tester, () => canceled, 'dispose propagates actual CancelToken');
    wire.pending!.complete();
    await _flush(tester, 5);
    expect(find.text('第 2 页'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
