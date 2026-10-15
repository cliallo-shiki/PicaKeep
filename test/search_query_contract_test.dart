import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/comic_source/search_query.dart';
import 'package:picakeep/network/eh_network/eh_search_request.dart';
import 'package:picakeep/network/eh_network/eh_list_parsing.dart';
import 'package:picakeep/tools/tags_translation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('legacy languages and explicit clauses keep one effective constraint',
      () {
    expect(SearchLanguage.fromLegacy(1), SearchLanguage.chinese);
    expect(SearchLanguage.fromLegacy(2), SearchLanguage.english);
    expect(SearchLanguage.fromLegacy(3), SearchLanguage.japanese);
    expect(
        buildEffectiveSearchKeyword('sample', SearchLanguage.defaultPreference,
            supportsLanguage: true, defaultLanguageIndex: 2),
        'sample language:english');
    expect(
        buildEffectiveSearchKeyword(
            'sample language:japanese', SearchLanguage.defaultPreference,
            supportsLanguage: true, defaultLanguageIndex: 1),
        'sample language:japanese');
    expect(
        buildEffectiveSearchKeyword(
            'sample language:japanese', SearchLanguage.unrestricted,
            supportsLanguage: true),
        'sample');
    expect(
        buildEffectiveSearchKeyword('', SearchLanguage.chinese,
            supportsLanguage: true),
        'language:chinese');
    expect(
        buildEffectiveSearchKeyword('sample', SearchLanguage.chinese,
            supportsLanguage: false),
        'sample');
    expect(
        () => buildEffectiveSearchKeyword(
            'language:chinese OR language:english', SearchLanguage.japanese,
            supportsLanguage: true),
        throwsFormatException);
  });
  test('language parser refuses clauses nested within user quotes', () {
    expect(() => buildEffectiveSearchKeyword('title:"sample language:english another"', SearchLanguage.unrestricted, supportsLanguage:true), throwsFormatException);
  });
  test('EH combinations preserve zero/null and all included categories', () {
    const filters = EhSearchFilters(
        categoryMask: 6,
        startPages: 0,
        endPages: 20,
        minStars: 0,
        expunged: true);
    expect(filters.fCats, 1017);
    expect(filters.validationError, isNull);
    expect(const EhSearchFilters(categoryMask: 0).validationError, isNotNull);
    expect(const EhSearchFilters(startPages: 8, endPages: 7).validationError,
        isNotNull);
    final uri = buildEhSearchUri(
        'https://e-hentai.org', 'sample & # + 中文 "full color"',
        fCats: filters.fCats,
        startPages: filters.startPages,
        endPages: filters.endPages,
        minStars: filters.minStars,
        expunged: 1);
    expect(uri.queryParameters, {
      'f_search': 'sample & # + 中文 "full color"',
      'f_cats': '1017',
      'f_spf': '0',
      'f_spt': '20',
      'f_srdd': '0',
      'f_sh': 'on'
    });
    expect(
        buildEhSearchUri('https://e-hentai.org', 'sample')
            .queryParameters
            .length,
        1);
  });
  test('EH aliases are narrow and bare pipes never index missing namespace',
      () {
    expect(
        normalizeEhSearchAliases('sample | alternate'), 'sample | alternate');
    expect(normalizeEhSearchAliases('artist:"sample | alternate"'),
        'artist:"sample\$"');
    expect(normalizeEhSearchAliases('artist:sample:alternate | other'),
        'artist:sample:alternate | other');
  });
  test(
      'display translation preserves namespace raw input and non-Chinese locale',
      () {
    setTagTranslationsForTesting({
      'female': {'full color': '全彩'}
    });
    const raw = 'female:full color';
    expect(displayOnlineTag(raw, 'ehentai', const Locale('zh', 'CN')), '全彩');
    expect(displayOnlineTag(raw, 'ehentai', const Locale('en')), raw);
    expect(displayOnlineTag('full color', 'nhentai', const Locale('zh')), '全彩');
    expect(displayOnlineTag('123', 'nhentai', const Locale('zh')), '123');
    expect(
        displayOnlineTag('female:unknown:value', 'ehentai', const Locale('zh')),
        'female:unknown:value');
    resetTagTranslationsForTesting();
  });
  test('real EH parser distinguishes real half-star from absent styles', () {
    String html(String style) =>
        '''<table class="itg gltc"><tr class="gtr0"><td><div class="cn">Manga</div></td><td><div id="posted_1">2020-01-01 00:00</div><div class="ir" style="$style"></div></td><td><a href="/g/1/abcd/"><div class="glink">sample</div></a></td><td>sample uploader</td></tr></table>''';
    final known = parseEhGalleryList(html('background-position:-64px -21px'),
            responseUri: 'https://e-hentai.org/')
        .galleries
        .single;
    expect(known.starsKnown, isTrue);
    expect(known.stars, .5);
    final unknown =
        parseEhGalleryList(html(''), responseUri: 'https://e-hentai.org/')
            .galleries
            .single;
    expect(unknown.starsKnown, isFalse);
  });
  test(
      'simplified and traditional assets load asynchronously and invalidate fallback cache',
      () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler('flutter/assets', (message) async {
      final path = utf8.decode(message!.buffer
          .asUint8List(message.offsetInBytes, message.lengthInBytes));
      final json = jsonEncode({
        'female': {'full color': path.endsWith('tags_tw.json') ? '全彩繁' : '全彩简'}
      });
      return ByteData.sublistView(Uint8List.fromList(utf8.encode(json)));
    });
    addTearDown(() {
      messenger.setMockMessageHandler('flutter/assets', null);
      resetTagTranslationsForTesting();
    });
    resetTagTranslationsForTesting();
    expect(
        displayOnlineTag(
            'female:full color', 'ehentai', const Locale('zh', 'TW')),
        'female:full color');
    final revision = tagTranslationChanges.value;
    await Future.wait([loadTagTranslations(), loadTagTranslationsTW()]);
    expect(tagTranslationChanges.value, greaterThan(revision));
    expect(
        displayOnlineTag(
            'female:full color', 'ehentai', const Locale('zh', 'CN')),
        '全彩简');
    expect(
        displayOnlineTag(
            'female:full color', 'ehentai', const Locale('zh', 'TW')),
        '全彩繁');
    expect(displayOnlineTag('female:full color', 'ehentai', const Locale('en')),
        'female:full color');
  });
}
