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
    expect(result.next, isNull);
  });
  testWidgets(
      'bounded batches reach whole range and pass exact page, failure retry preserves document',
      (tester) async {
    var attempts = 0, chosen = 0;
    var scope = 'account-a';
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: BoundedComicPreview(
      document: ComicPreviewDocument(
          List.generate(
              24,
              (i) => ComicPreviewEntry(
                  pageNumber: i + 1,
                  target: Uri.parse('https://example.org/${i + 1}'))),
          next: Uri.parse('https://example.org/?p=1')),
      scope: scope,
      currentScope: () => scope,
      headers: (_) => {},
      onRead: (page) async {
        chosen = page;
      },
      loadDocument: (next) async {
        expect(next.queryParameters['p'], '1');
        attempts++;
        if (attempts == 1) throw StateError('synthetic failure');
        return ComicPreviewDocument([
          ComicPreviewEntry(
              pageNumber: 25, target: Uri.parse('https://example.org/25'))
        ]);
      },
    )))));
    expect(find.text('第 12 页'), findsOneWidget);
    expect(find.text('第 13 页'), findsNothing);
    await tester.ensureVisible(find.text('下一批'));
    await tester.tap(find.text('下一批'));
    await tester.pump();
    expect(find.text('第 24 页'), findsOneWidget);
    expect(find.text('第 1 页'), findsNothing);
    await tester.ensureVisible(find.text('第 24 页'));
    await tester.tap(find.text('第 24 页'));
    expect(chosen, 24);
    await tester.ensureVisible(find.text('下一批'));
    await tester.tap(find.text('下一批'));
    await tester.pumpAndSettle();
    expect(find.text('预览加载失败，请重试'), findsOneWidget);
    await tester.ensureVisible(find.text('重试'));
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('第 25 页'), findsOneWidget);
    expect(find.text('已到最后一批'), findsOneWidget);
    expect(attempts, 2);
    scope = 'account-b';
    await tester.tap(find.text('第 25 页'));
    expect(chosen, 24);
  });
}
