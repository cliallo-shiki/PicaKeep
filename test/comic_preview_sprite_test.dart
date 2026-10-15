import 'dart:ffi';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/components/bounded_comic_preview.dart';
import 'package:picakeep/foundation/comic_preview.dart';
import 'package:picakeep/foundation/image_pipeline/image_disk_quota.dart';
import 'package:picakeep/network/online_image/online_image_manager.dart';
import 'package:picakeep/foundation/image_loader/stream_image_provider.dart';
import 'package:sqlite3/open.dart';
import 'support/http_image_fixture.dart';
import 'support/image_disk_quota_fixture.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationCachePath() async => path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
      'sprite crops paint distinct neutral colors with one shared request, invalid rect stays visible',
      (tester) async {
    if (Platform.isWindows) {
      open.overrideFor(
          OperatingSystem.windows,
          () => DynamicLibrary.open(
              '${Directory.current.path}/windows/sqlite3.dll'));
    }
    final root = (await tester
        .runAsync(() => Directory.systemTemp.createTemp('pk065_sprite_')))!;
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    await tester
        .runAsync(() => App.init(dataPathOverride: '${root.path}/data'));
    final savedQuota = ImageDiskQuota.overrideForTesting;
    final quota = installTaskDiskQuota(() => [App.cachePath]);
    final sprite = img.Image(width: 200, height: 140);
    img.fillRect(sprite,
        x1: 0, y1: 0, x2: 99, y2: 139, color: img.ColorRgb8(200, 0, 0));
    img.fillRect(sprite,
        x1: 100, y1: 0, x2: 199, y2: 139, color: img.ColorRgb8(0, 0, 200));
    final fixture = (await tester.runAsync(() => HttpImageFixture.start(
        (_, __) => HttpImageReply(img.encodePng(sprite)))))!;
    final uri = Uri.parse(fixture.url('/sprite.png'));
    final images = OnlineImageManager.forTesting(directImageDio());
    final boundary = GlobalKey();
    try {
      final shared = await tester.runAsync(() => Future.wait(List.generate(
          3,
          (_) => images.getImageFile(uri.toString(),
              cacheIdentity: 'fixture:$uri', maximumBytes: 8 * 1024 * 1024))));
      expect(shared!.map((f) => f.path).toSet().length, 1);
      final encoded =
          (await tester.runAsync(() => shared.first.readAsBytes()))!;
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SingleChildScrollView(
                  child: RepaintBoundary(
                      key: boundary,
                      child: BoundedComicPreview(
                        document: ComicPreviewDocument([
                          ComicPreviewEntry(
                              pageNumber: 1,
                              target: uri,
                              thumbnail: uri,
                              crop: const PreviewCrop(0, 0, 100, 140)),
                          ComicPreviewEntry(
                              pageNumber: 2,
                              target: uri,
                              thumbnail: uri,
                              crop: const PreviewCrop(100, 0, 100, 140)),
                          ComicPreviewEntry(
                              pageNumber: 3,
                              target: uri,
                              thumbnail: uri,
                              crop: const PreviewCrop(200, 0, 100, 140)),
                        ]),
                        scope: 'fake-account',
                        currentScope: () => 'fake-account',
                        headers: (_) => {},
                        onRead: (_) async {},
                        loadThumbnail: (uri, abort) async =>
                            StreamImageLoadResult(
                                stream: Stream.value(encoded),
                                expectedTotalBytes: encoded.length),
                      ))))));
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
        if (find.text('预览裁切不可用').evaluate().isNotEmpty) break;
      }
      expect(fixture.requests.length, 1);
      expect(find.text('预览裁切不可用'), findsOneWidget);
      final paints = find.descendant(
          of: find.byType(BoundedComicPreview),
          matching: find.byWidgetPredicate((w) =>
              w is CustomPaint &&
              w.painter.runtimeType.toString() == '_PreviewPainter'));
      expect(paints, findsNWidgets(2));
      final box =
          boundary.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final captured = await tester.runAsync(() => box.toImage(pixelRatio: 1));
      final bytes = (await tester.runAsync(
          () => captured!.toByteData(format: ui.ImageByteFormat.rawRgba)))!;
      for (var i = 0; i < 2; i++) {
        final center = tester.getRect(paints.at(i)).center -
            box.localToGlobal(Offset.zero);
        final offset =
            (center.dy.floor() * captured!.width + center.dx.floor()) * 4;
        expect(bytes.getUint8(offset + (i == 0 ? 0 : 2)), 200);
        expect(bytes.getUint8(offset + (i == 0 ? 2 : 0)), 0);
      }
      captured!.dispose();
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    } finally {
      await tester.runAsync(() => fixture.close());
      await tester.runAsync(() => quota.drain());
      ImageDiskQuota.overrideForTesting = savedQuota;
      PathProviderPlatform.instance = paths;
      await tester.runAsync(() => root.delete(recursive: true));
    }
  });
}
