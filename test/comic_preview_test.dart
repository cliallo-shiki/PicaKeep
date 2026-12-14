import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/components/bounded_comic_preview.dart';
import 'package:picakeep/foundation/comic_preview.dart';

void main() {
  test('EH retains independent, sprite, missing-image page identity and query',
      () {
    final result = parseEhPreviews('''
      <div id="gdt" class="gt100">
      <a href="/s/a/42-1"><div style="width:100px;height:140px;background:transparent url(//ehgt.org/sprite.jpg) 0px 0px no-repeat"></div></a>
      <a href="/s/b/42-2"><div style="width:100px;height:140px;background-image:url(/sprite.webp);background-position:-100px 0px;background-size:200px 140px"></div></a>
      <a href="/s/c/42-3"><img data-src="/third.jpg"></a>
      <a href="/s/d/42-4"></a></div>
      <table class="ptt"><tr><td><a href="?p=1">2</a></td><td><a href="?p=2">3</a></td></tr></table>
      ''', Uri.parse('https://exhentai.org/g/42/token/?nw=1'));
    expect(result.entries.map((e) => e.pageNumber), [1, 2, 3, 4]);
    expect(
        result.entries[0].thumbnail.toString(), 'https://ehgt.org/sprite.jpg');
    expect(result.entries[0].crop!.width, 100);
    expect(result.entries[1].crop!.x, 100);
    expect(result.entries[1].crop!.backgroundWidth, 200);
    expect(result.entries[2].thumbnail.toString(),
        'https://exhentai.org/third.jpg');
    expect(result.entries[3].thumbnail, isNull);
    expect(result.next.toString(), 'https://exhentai.org/g/42/token/?nw=1&p=1');
  });
  test('EH 200px sprite, independent CSS and final page never guess slots', () {
    final result = parseEhPreviews('''<div id="gdt" class="gt200">
      <a href="/s/a/42-41"><div style="width:200px;height:280px;background:transparent url(/s.jpg) -3800px 0px"></div></a>
      <a href="/s/b/42-42"><div style="background:transparent url(/one.jpg)"></div></a>
      <a href="/s/c/42-43"><div style="background:transparent url(/bad.jpg) -4000px 0px"></div></a>
      </div>''', Uri.parse('https://e-hentai.org/g/42/token/?p=1'));
    expect(result.entries.first.pageNumber, 41);
    expect(result.entries.first.crop!.x, 3800);
    expect(result.entries[1].crop, isNull);
    expect(result.entries[2].thumbnail, isNull);
    expect(result.next, isNull);
  });
  test('NH genuine targets and lazy images retain hole without original pages',
      () {
    final result = parseNhentaiPreviews('''
      <a class="gallerythumb" href="/g/42/1/"><img src="data:image/gif,x" data-src="//t.example/one.webp"></a>
      <a class="gallerythumb" href="/g/42/2/"></a>
      <a class="gallerythumb" href="/g/42/3/"><img src="../last.jpg"></a>
      ''', Uri.parse('https://nhentai.net/g/42/'));
    expect(result.entries.map((e) => e.pageNumber), [1, 2, 3]);
    expect(result.entries.first.thumbnail.toString(),
        'https://t.example/one.webp');
    expect(result.entries[1].thumbnail, isNull);
    expect(result.entries.last.thumbnail.toString(),
        'https://nhentai.net/g/last.jpg');
    expect(
        result.entries.every((e) => e.crop == null && !e.sharedSheet), isTrue);
    expect(result.next, isNull);
  });
  test('EH shared sprite without proven geometry fails explicitly', () {
    final result = parseEhPreviews('''
      <div id="gdt" class="gt200">
      <a href="/s/a/42-1"><div style="width:200px;height:280px;background-image:url(/sheet.webp)"></div></a>
      <a href="/s/b/42-2"><div style="width:200px;height:280px;background-image:url(/sheet.webp)"></div></a>
      </div>''', Uri.parse('https://e-hentai.org/g/42/token/'));
    expect(result.entries.map((e) => e.pageNumber), [1, 2]);
    for (final entry in result.entries) {
      expect(entry.thumbnail, isNull,
          reason: 'a shared sheet without a proven crop must not be drawn '
              'as a whole page');
      expect(entry.crop, isNull);
      expect(entry.sharedSheet, isTrue);
    }
  });
  test('EH shared image URL without background geometry fails explicitly', () {
    final result = parseEhPreviews('''
      <div id="gdt" class="gt200">
      <a href="/s/a/42-1"><img src="/same.jpg"></a>
      <a href="/s/b/42-2"><img src="/same.jpg"></a>
      </div>''', Uri.parse('https://e-hentai.org/g/42/token/'));
    expect(result.entries.map((e) => e.pageNumber), [1, 2]);
    for (final entry in result.entries) {
      expect(entry.thumbnail, isNull);
      expect(entry.crop, isNull);
      expect(entry.sharedSheet, isTrue);
    }
  });
  test('EH shared sprite with a proven per-page position keeps its crop', () {
    final result = parseEhPreviews('''
      <div id="gdt" class="gt200">
      <a href="/s/a/42-1"><div style="width:200px;height:280px;background:transparent url(/sheet.webp) 0px 0px no-repeat"></div></a>
      <a href="/s/b/42-2"><div style="width:200px;height:280px;background:transparent url(/sheet.webp) -200px 0px no-repeat"></div></a>
      </div>''', Uri.parse('https://e-hentai.org/g/42/token/'));
    expect(result.entries.map((e) => e.pageNumber), [1, 2]);
    expect(result.entries.first.crop!.x, 0);
    expect(result.entries.first.crop!.width, 200);
    expect(result.entries[1].crop!.x, 200);
    expect(result.entries.first.thumbnail, isNotNull);
    expect(result.entries[1].thumbnail, isNotNull);
    expect(result.entries.every((e) => e.sharedSheet), isTrue);
    expect(result.entries.every((e) => !e.crop!.inferred), isTrue);
  });
  test('EH shared sprite with identical positions never reuses page one', () {
    final result = parseEhPreviews('''
      <div id="gdt" class="gt200">
      <a href="/s/a/42-1"><div style="width:200px;height:280px;background-image:url(/sheet.webp);background-position:0px 0px;background-size:400px 280px"></div></a>
      <a href="/s/b/42-2"><div style="width:200px;height:280px;background-image:url(/sheet.webp);background-position:0px 0px;background-size:400px 280px"></div></a>
      </div>''', Uri.parse('https://e-hentai.org/g/42/token/'));
    for (final entry in result.entries) {
      expect(entry.thumbnail, isNull);
      expect(entry.crop, isNull);
      expect(entry.sharedSheet, isTrue);
    }
  });
  test('EH unique background with background-size stays a whole image', () {
    for (final size in ['400px 560px', '600px 840px', '800px 1120px']) {
      final result = parseEhPreviews('''
        <div id="gdt" class="gt200">
        <a href="/s/a/42-1"><div style="width:200px;height:280px;background-image:url(/only.jpg);background-size:$size"></div></a>
        </div>''', Uri.parse('https://e-hentai.org/g/42/token/'));
      final entry = result.entries.single;
      expect(entry.thumbnail, isNotNull, reason: size);
      expect(entry.crop, isNull, reason: size);
      expect(entry.sharedSheet, isFalse, reason: size);
    }
  });
  test('EH distinct background URLs stay independent whole images', () {
    final result = parseEhPreviews('''
      <div id="gdt" class="gt200">
      <a href="/s/a/42-1"><div style="width:200px;height:280px;background-image:url(/one.jpg)"></div></a>
      <a href="/s/b/42-2"><div style="width:200px;height:280px;background-image:url(/two.jpg)"></div></a>
      </div>''', Uri.parse('https://e-hentai.org/g/42/token/'));
    expect(result.entries.map((e) => e.pageNumber), [1, 2]);
    for (final entry in result.entries) {
      expect(entry.thumbnail, isNotNull);
      expect(entry.crop, isNull);
      expect(entry.sharedSheet, isFalse);
    }
  });
  test('EH single background page one is a whole image but later pages fail',
      () {
    final first = parseEhPreviews('''
      <div id="gdt" class="gt200">
      <a href="/s/a/42-1"><div style="width:200px;height:280px;background-image:url(/only.webp)"></div></a>
      </div>''', Uri.parse('https://e-hentai.org/g/42/token/'));
    expect(first.entries.single.thumbnail, isNotNull);
    expect(first.entries.single.crop, isNull);
    expect(first.entries.single.sharedSheet, isFalse);

    for (final html in [
      '''<div id="gdt" class="gt200">
      <a href="/s/a/42-21"><div style="width:200px;height:280px;background-image:url(/only.webp)"></div></a>
      </div>''',
      '''<div id="gdt">
      <a href="/s/a/42-21"><div style="width:200px;height:280px;background-image:url(/only.webp)"></div></a>
      </div>''',
    ]) {
      final later = parseEhPreviews(
          html, Uri.parse('https://e-hentai.org/g/42/token/?p=1'));
      final entry = later.entries.single;
      expect(entry.thumbnail, isNull,
          reason: 'a lone background after page one has no proven column');
      expect(entry.crop, isNull);
      expect(entry.sharedSheet, isTrue);
    }
  });
  test('EH data URI placeholder does not hide the real sprite URL', () {
    final result = parseEhPreviews('''
      <div id="gdt" class="gt200">
      <a href="/s/a/42-1"><div style="width:200px;height:280px;background-image:url(data:image/gif;base64,R0lGODlhAQABAAAAACw=)"><div style="background-image:url(/only.webp)"></div></div></a>
      </div>''', Uri.parse('https://e-hentai.org/g/42/token/'));
    final entry = result.entries.single;
    expect(entry.thumbnail.toString(), 'https://e-hentai.org/only.webp');
    expect(entry.crop, isNull);
    expect(entry.sharedSheet, isFalse);
  });
  test('EH shared background with unknown extension or missing class fails',
      () {
    for (final html in [
      '''<div id="gdt" class="gt100">
      <a href="/s/a/42-1"><div style="width:100px;height:140px;background-image:url(/sheet.avif)"></div></a>
      <a href="/s/b/42-2"><div style="width:100px;height:140px;background-image:url(/sheet.avif)"></div></a>
      </div>''',
      '''<div id="gdt">
      <a href="/s/a/42-1"><div style="width:200px;height:280px;background-image:url(/sheet.webp)"></div></a>
      <a href="/s/b/42-2"><div style="width:200px;height:280px;background-image:url(/sheet.webp)"></div></a>
      </div>''',
    ]) {
      final result =
          parseEhPreviews(html, Uri.parse('https://e-hentai.org/g/42/token/'));
      for (final entry in result.entries) {
        expect(entry.thumbnail, isNull);
        expect(entry.crop, isNull);
        expect(entry.sharedSheet, isTrue);
      }
    }
  });

  // 预览区「手动翻页」形态（实现见 `BoundedComicPreview`）：横滑 + 按钮翻页、
  // 首/末页禁用、停在末页自动预取、失败可重试、scope 失效只给提示。
  _previewPagingTests();
}

// 预览区「手动翻页」形态的 widget 用例。
//
// 形态（详见 `BoundedComicPreview` 类注释）：
// - 横向 `PageView`，一页 = 12 个单元的一批，左右滑动翻页；
// - 底部「上一页 / 下一页」按钮 + 「第 x / y 页」指示，首/末页禁用；
// - 每页仍是 venera 网格几何（单元最大 200、比例 0.68、圆角 8 + outline）；
// - 停在最后一页自动预取下一批；预取失败给错误 + 重试，不无限转圈；
// - scope 不匹配时只显示提示，不画网格、不抛异常。

ComicPreviewDocument _pages(int count, {int from = 1, Uri? next}) =>
    ComicPreviewDocument([
      for (var page = from; page < from + count; page++)
        ComicPreviewEntry(
            pageNumber: page, target: Uri.parse('https://example.org/$page'))
    ], next: next);

const _pageSize = BoundedComicPreview.pageSize;

/// 把预览区放进详情页真实的位置：`Column`（基类 `afterDescription` 是 box 插槽）。
Widget _host(Widget preview) => MaterialApp(
    home: Scaffold(
        body: SingleChildScrollView(
            child: Column(children: [preview]))));

/// 网格所在的 `GridView`（一页一个；PageView 只建可见页）。
GridView _grid(WidgetTester tester) => tester.widget<GridView>(
    find.descendant(
        of: find.byType(BoundedComicPreview),
        matching: find.byType(GridView)));

int _indicatorPage(WidgetTester tester) {
  final text = tester
      .widgetList<Text>(find.descendant(
          of: find.byType(BoundedComicPreview), matching: find.byType(Text)))
      .map((text) => text.data ?? '')
      .firstWhere((data) => data.startsWith('第 '));
  return int.parse(RegExp(r'第 (\d+)').firstMatch(text)!.group(1)!);
}

void _previewPagingTests() {
  testWidgets('PageView 分页：网格几何仍符合 venera，一页一批', (tester) async {
    await tester.pumpWidget(_host(BoundedComicPreview(
      document: _pages(30),
      scope: 'account-a',
      currentScope: () => 'account-a',
      headers: (_) => const <String, String>{},
      onRead: (_) async {},
    )));
    await tester.pump();
    expect(tester.takeException(), isNull);

    // 标题保留 Preview。
    expect(find.text('Preview'), findsOneWidget);
    // 横向 PageView 存在。
    final pageView = tester.widget<PageView>(find.byType(PageView));
    expect(pageView.scrollDirection, Axis.horizontal);
    expect(pageView.controller!.initialPage, 0);

    // venera 网格几何：单元最大宽 200、比例 0.68。
    final grid = _grid(tester);
    expect(grid.gridDelegate, isA<SliverGridDelegateWithMaxCrossAxisExtent>());
    final delegate =
        grid.gridDelegate as SliverGridDelegateWithMaxCrossAxisExtent;
    expect(delegate.maxCrossAxisExtent, BoundedComicPreview.maxCrossAxisExtent);
    expect(delegate.maxCrossAxisExtent, 200);
    expect(delegate.childAspectRatio, BoundedComicPreview.childAspectRatio);
    expect(delegate.childAspectRatio, 0.68);

    // 单元矩形等于网格项矩形：宽 ≤ 200、比例 0.68。
    final cells = find
        .descendant(
            of: find.byType(BoundedComicPreview),
            matching: find.byType(Padding))
        .evaluate()
        .where((element) =>
            element.widget is Padding &&
            (element.widget as Padding).padding == const EdgeInsets.all(8))
        .toList();
    expect(cells, isNotEmpty);
    expect(cells.length, lessThanOrEqualTo(_pageSize),
        reason: '一页只放一批单元');
    for (final element in cells) {
      final box = element.renderObject as RenderBox;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      expect(rect.width, lessThanOrEqualTo(200.0));
      expect(rect.width / rect.height, closeTo(0.68, 0.01));
    }

    // 圆角 8 + outline 描边：每个单元一个。
    final outlined = find.descendant(
        of: find.byType(BoundedComicPreview),
        matching: find.byWidgetPredicate((widget) {
          if (widget is! DecoratedBox) return false;
          final decoration = widget.decoration;
          if (decoration is! BoxDecoration) return false;
          final border = decoration.border;
          return decoration.borderRadius == BorderRadius.circular(8) &&
              border is Border &&
              border.top.width > 0;
        }));
    expect(outlined, findsNWidgets(cells.length));

    // 图下只写页码（venera `Text((index + 1).toString())`），且只出现本批页码。
    //
    // `skipOffstage: false`：网格是懒构建的，800x600 的测试视口里最后两行
    // （第 9..12 格）落在视口外、未进入构建列表，属于正常懒加载而不是缺格。
    for (var page = 1; page <= _pageSize; page++) {
      expect(find.text('$page', skipOffstage: false), findsOneWidget,
          reason: '第 $page 格页码');
    }
    expect(find.text('${_pageSize + 1}', skipOffstage: false), findsNothing,
        reason: '第 2 批的单元不在第 1 页');
    // 页码不是「第 N 页」这种文案（那是 Semantics label 与徽标的事）。
    expect(
        find.byWidgetPredicate(
            (widget) => widget is Text && widget.data == '第 1 页'),
        findsNothing);
  });

  testWidgets('左右滑动可翻页', (tester) async {
    await tester.pumpWidget(_host(BoundedComicPreview(
      document: _pages(30),
      scope: 'account-a',
      currentScope: () => 'account-a',
      headers: (_) => const <String, String>{},
      onRead: (_) async {},
    )));
    await tester.pump();
    expect(_indicatorPage(tester), 1);

    // 滑动起点取翻页条上方的留白（页头右侧），不要落在单元 InkWell 上：
    // 命中任何一个缩略图都会让那个 InkWell 参与手势竞技场，干扰 PageView 判定。
    final viewport = tester.getRect(find.byType(PageView));
    final start = Offset(viewport.right - 12, viewport.top + 24);
    const travel = 600.0;

    // 向左滑 = 下一页。
    await tester.dragFrom(start, const Offset(-travel, 0));
    await tester.pumpAndSettle();
    expect(_indicatorPage(tester), 2);
    expect(find.text('13', skipOffstage: false), findsOneWidget);
    expect(find.text('1', skipOffstage: false), findsNothing);

    // 向右滑 = 上一页。
    await tester.dragFrom(start, const Offset(travel, 0));
    await tester.pumpAndSettle();
    expect(_indicatorPage(tester), 1);
    expect(find.text('1', skipOffstage: false), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('按钮可翻页，首/末页按钮禁用', (tester) async {
    await tester.pumpWidget(_host(BoundedComicPreview(
      document: _pages(30),
      scope: 'account-a',
      currentScope: () => 'account-a',
      headers: (_) => const <String, String>{},
      onRead: (_) async {},
    )));
    await tester.pump();

    TextButton buttonOf(String label) => tester.widget<TextButton>(
        find.ancestor(of: find.text(label), matching: find.byType(TextButton)));

    // 首页：上一页禁用、下一页可用。
    expect(find.text(BoundedComicPreview.previousPageLabel), findsOneWidget);
    expect(find.text(BoundedComicPreview.nextPageLabel), findsOneWidget);
    expect(buttonOf(BoundedComicPreview.previousPageLabel).onPressed, isNull);
    expect(buttonOf(BoundedComicPreview.nextPageLabel).onPressed, isNotNull);
    expect(find.text('第 1 / 3 页'), findsOneWidget);

    // 点下一页 → 第 2 页。
    await tester.tap(find.text(BoundedComicPreview.nextPageLabel));
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 3 页'), findsOneWidget);
    expect(find.text('13'), findsOneWidget);
    expect(buttonOf(BoundedComicPreview.previousPageLabel).onPressed, isNotNull);
    expect(buttonOf(BoundedComicPreview.nextPageLabel).onPressed, isNotNull);

    // 点上一页 → 回到第 1 页。
    await tester.tap(find.text(BoundedComicPreview.previousPageLabel));
    await tester.pumpAndSettle();
    expect(find.text('第 1 / 3 页'), findsOneWidget);

    // 跳到末页：下一页禁用。
    await tester.tap(find.text(BoundedComicPreview.nextPageLabel));
    await tester.pumpAndSettle();
    await tester.tap(find.text(BoundedComicPreview.nextPageLabel));
    await tester.pumpAndSettle();
    expect(find.text('第 3 / 3 页'), findsOneWidget);
    expect(find.text('25'), findsOneWidget);
    expect(buttonOf(BoundedComicPreview.nextPageLabel).onPressed, isNull);
    expect(buttonOf(BoundedComicPreview.previousPageLabel).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('停在最后一页自动预取下一批：失败给错误 + 重试，重试成功页码连续', (tester) async {
    var attempts = 0, chosen = 0;
    await tester.pumpWidget(_host(BoundedComicPreview(
      document: _pages(24, next: Uri.parse('https://example.org/?p=1')),
      scope: 'account-a',
      currentScope: () => 'account-a',
      headers: (_) => const <String, String>{},
      onRead: (page) async => chosen = page,
      loadDocumentWithAbort: (next, _) async {
        expect(next.queryParameters['p'], '1');
        attempts++;
        if (attempts == 1) throw StateError('synthetic failure');
        return _pages(6, from: 25);
      },
    )));
    await tester.pump();
    // 第 1 页不是最后一页：不发请求。
    expect(attempts, 0);

    // 翻到最后一页（第 2 页）→ 触发预取；第一次故意失败。
    await tester.tap(find.text(BoundedComicPreview.nextPageLabel));
    await tester.pumpAndSettle();
    expect(attempts, 1);
    expect(find.text('预览加载失败，请重试'), findsOneWidget);
    // 失败态：不无限转圈（末页的加载指示不出现）。
    expect(
        find.descendant(
            of: find.byType(BoundedComicPreview),
            matching: find.byType(CircularProgressIndicator)),
        findsNothing);

    // 重试成功 → 第 3 页出现第 25 张。
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('预览加载失败，请重试'), findsNothing);
    expect(find.text('第 2 / 3 页'), findsOneWidget);
    await tester.tap(find.text(BoundedComicPreview.nextPageLabel));
    await tester.pumpAndSettle();
    expect(find.text('第 3 / 3 页'), findsOneWidget);
    expect(find.text('25'), findsOneWidget);

    // 点单元 → 读到正确的页码（页码文本在点击热区外，用 Semantics 定位热区）。
    final tile = find.bySemanticsLabel(RegExp(r'第 25 页'));
    expect(tile, findsOneWidget);
    await tester.tap(find.descendant(of: tile, matching: find.byType(InkWell)));
    await tester.pump();
    expect(chosen, 25);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首批为空（源只实现分页）时自动取首批，不留一屏空白', (tester) async {
    var attempts = 0;
    await tester.pumpWidget(_host(BoundedComicPreview(
      // `thumbnails == null` 但源实现了 loadThumbnails：JS 详情页给出的
      // 「空首批 + 偏移 0 的起始游标」，常态是纯空文档（连 entries 都没有）。
      document: ComicPreviewDocument(const [], next: Uri.parse('https://c/?o=0')),
      scope: 'account-a',
      currentScope: () => 'account-a',
      headers: (_) => const <String, String>{},
      onRead: (_) async {},
      loadDocumentWithAbort: (next, _) async {
        attempts++;
        return _pages(12, from: 1, next: Uri.parse('https://c/?o=12'));
      },
    )));
    // 首批回来之前底部有加载指示（无限动画），用有限次 pump 而不是 pumpAndSettle。
    for (var i = 0; i < 8 && attempts == 0; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    // 唯一一页就是最后一页、且是空页 → 立刻取首批（不需要用户先翻页）。
    expect(attempts, 1);
    for (var i = 0; i < 4 && find.text('12', skipOffstage: false).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.text('1', skipOffstage: false), findsOneWidget);
    expect(find.text('12', skipOffstage: false), findsOneWidget);
    // 首批 12 条正好一页：页码指示在「第 1 / 1 页」与「第 1 / 2 页」之间按
    // 时间先后都可能出现（末页预取与首批落帧在同一批 pump 里），只断言元素存在
    // 且页码是第 1 页。
    expect(_indicatorPage(tester), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('scope 不匹配时整个预览区换成提示，不画网格、不抛异常', (tester) async {
    await tester.pumpWidget(_host(BoundedComicPreview(
      // 文档是打开时（account-a）的快照。
      document: _pages(6, next: Uri.parse('https://example.org/?p=1')),
      scope: 'account-a',
      // 但当前已经是 account-b（换了账号）。
      currentScope: () => 'account-b',
      headers: (_) => const <String, String>{},
      onRead: (_) async {},
      loadDocumentWithAbort: (next, _) async => const ComicPreviewDocument([]),
    )));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('来源或账号已改变，请重新打开详情'), findsOneWidget);
    expect(find.byType(PageView), findsNothing);
    expect(find.byType(GridView), findsNothing);
  });
}
