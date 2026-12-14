// venera 风格网格：单元最大 200、比例 0.68、圆角 8 + outline 边框、图下页码。
//
// 形态是横向 `PageView` 手动翻页（一页 = 一批 12 个单元）；**停在最后一页**时
// 自动预取下一批（替代旧的「连续滚动滚到底」触发）。
//
// 缩略图不碰网络：`loadThumbnail` 注入真实的 200x280 PNG，并走真实
// [StreamImageProvider]「取字节 → 解码 → 画」链路。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:picakeep/components/bounded_comic_preview.dart';
import 'package:picakeep/foundation/comic_preview.dart';
import 'package:picakeep/foundation/image_loader/stream_image_provider.dart';

ComicPreviewDocument _document({int count = 6, Uri? next}) =>
    ComicPreviewDocument([
      for (var page = 1; page <= count; page++)
        ComicPreviewEntry(
            pageNumber: page,
            target: Uri.parse('https://example.org/s/a/$page'))
    ], next: next);

final _png = img.encodePng(
    img.Image(width: 200, height: 280)..clear(img.ColorRgb8(120, 90, 60)));

class _Harness {
  _Harness(this.tester, {this.count = 6, this.next});
  final WidgetTester tester;
  final int count;
  final Uri? next;
  final pages = <int>[];
  final requests = <Uri>[];
  int failures = 0;
  StreamImageAbortSignal? documentAbort;
  var scope = 'account-a';
  late ScrollController controller;
  Finder get preview => find.byType(BoundedComicPreview);

  Future<void> pump() async {
    controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                controller: controller,
                child: BoundedComicPreview(
                  document: _document(count: count, next: next),
                  scope: scope,
                  currentScope: () => scope,
                  headers: (_) => const {},
                  onRead: (page) async => pages.add(page),
                  loadThumbnail: (uri, abort) async {
                    requests.add(uri);
                    return StreamImageLoadResult(
                        stream: Stream.value(_png),
                        expectedTotalBytes: _png.length);
                  },
                  loadDocumentWithAbort: (uri, abort) async {
                    documentAbort = abort;
                    if (failures > 0) {
                      failures--;
                      throw StateError('synthetic page failure');
                    }
                    return _document(count: 4, next: null);
                  },
                )))));
    await settle();
  }

  /// 解码是真异步（`runAsync`），所以有限次等待而不是 pumpAndSettle。
  Future<void> settle([int rounds = 12]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
  }

}

void main() {
  testWidgets(
      'grid geometry: max 200 wide, 0.68 ratio, radius 8 outline and page labels',
      (tester) async {
    final harness = _Harness(tester, count: 6);
    await harness.pump();
    expect(tester.takeException(), isNull);

    final grid = tester.widget<SliverGrid>(find.descendant(
        of: harness.preview, matching: find.byType(SliverGrid)));
    expect(grid.gridDelegate, isA<SliverGridDelegateWithMaxCrossAxisExtent>());
    final delegate =
        grid.gridDelegate as SliverGridDelegateWithMaxCrossAxisExtent;
    expect(delegate.maxCrossAxisExtent, 200);
    expect(delegate.childAspectRatio, 0.68);

    // 单元矩形 = 网格项矩形（cell 由 SliverGrid 的 delegate 直接给出）。
    final cells = find
        .descendant(of: harness.preview, matching: find.byType(Padding))
        .evaluate()
        .where((element) =>
            element.widget is Padding &&
            (element.widget as Padding).padding == const EdgeInsets.all(8))
        .toList();
    expect(cells, hasLength(6));
    final rects = cells
        .map((element) =>
            (element.renderObject as RenderBox).localToGlobal(Offset.zero) &
            (element.renderObject as RenderBox).size)
        .toList();
    for (final rect in rects) {
      expect(rect.width, lessThanOrEqualTo(200.0), reason: '单元最大宽 200');
      expect(rect.width / rect.height, closeTo(0.68, 0.01), reason: '单元比例 0.68');
    }

    // 圆角 8 + outline 描边：每个单元一个。
    final outlined = find.descendant(
        of: harness.preview,
        matching: find.byWidgetPredicate((widget) {
          if (widget is! DecoratedBox) return false;
          final decoration = widget.decoration;
          if (decoration is! BoxDecoration) return false;
          final border = decoration.border;
          return decoration.borderRadius == BorderRadius.circular(8) &&
              border is Border &&
              border.top.width > 0;
        }));
    expect(outlined, findsNWidgets(6));

    // 图下只写页码（venera `Text((index + 1).toString())`）。
    for (var page = 1; page <= 6; page++) {
      expect(find.descendant(of: harness.preview, matching: find.text('$page')),
          findsOneWidget,
          reason: '第 $page 格页码');
    }
    // PageView 形态下页码指示是「第 x / y 页」，单元里只有数字；这里断言没有「第 N 页」
    // 这类**单元**文案（翻页条的「第 1 / 1 页」不算）。
    expect(find.text('第 1 页，点击阅读'), findsNothing);

    // 缩略图在点击(InkWell)层，页码文本在热区外——点单元热区的中心。
    // 按 widget 属性找单元（Semantics.label），不依赖语义树是否已建立。
    final tile3 = find.byWidgetPredicate((widget) =>
        widget is Semantics && widget.properties.label == '第 3 页，点击阅读');
    await tester.tapAt(tester.getCenter(tile3));
    expect(harness.pages, [3], reason: '点单元跳到阅读器对应页');
  });

  // 旧用例「连续滚动到底自动加载」换成翻页形态下的对应行为：**停在最后一页**
  // 时自动预取下一批。这里首屏 3 条 = 1 页（首页即末页），挂载后就会预取。
  testWidgets('last page prefetches the next document page',
      (tester) async {
    final harness = _Harness(
        tester, count: 3, next: Uri.parse('https://example.org/g/42/?p=1'));
    await harness.pump();
    expect(harness.documentAbort, isNotNull, reason: '末页（首页即末页）触发预取');
    await harness.settle();

    // 预取到第 2 批（_document(count: 4) 取的是页码 1..4，与首批去重后
    // 只剩第 4 页是新的）：总页数变成 1，页码指示仍停在首页。
    expect(find.text('4', skipOffstage: false), findsOneWidget);
    expect(find.text('1', skipOffstage: false), findsOneWidget,
        reason: '追加而不是替换');
    expect(tester.takeException(), isNull);
  });

  testWidgets('paging has no batch buttons', (tester) async {
    final harness = _Harness(
        tester, count: 3, next: Uri.parse('https://example.org/g/42/?p=1'));
    await harness.pump();
    expect(find.text('下一批'), findsNothing);
    expect(find.text('上一批'), findsNothing);
    expect(find.text('已到最后一批'), findsNothing);
  });
}
