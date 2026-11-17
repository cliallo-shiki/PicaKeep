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
