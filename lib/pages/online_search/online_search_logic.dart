import 'package:flutter/foundation.dart';
import 'package:picakeep/foundation/query_collections.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/comic_source_settings.dart';
import 'package:picakeep/foundation/eh_site_filter_preference.dart';
import 'package:picakeep/network/base_comic.dart';
import 'package:picakeep/network/res.dart';

class OnlineSearchLogic {
  OnlineSearchLogic();
  static ValueNotifier<int> get historyChanges =>
      QueryCollections.historyChanges;
  /// 可搜索的源：只包含已启用且当前应显示（isListed）的源。
  ///
  /// R18 内置源开关关闭时，四个内置 R18 源不会出现在在线搜索的源选择里。
  List<ComicSource> get searchableSources => ComicSource.listedSources
      .where((source) => source.searchPageData != null)
      .toList();
  List<ComicSource> get loggedInSearchableSources =>
      searchableSources.where((s) => !s.requiresLogin || s.isLoggedIn).toList();
  List<String> get searchHistory => appdata.searchHistory.reversed.toList();
  ComicSource? get defaultSource {
    final available = loggedInSearchableSources;
    final key = ComicSourceSettings.fromSettings(appdata.settings)
        .resolveDefaultSearchSource(available.map((s) => s.key));
    return available.where((s) => s.key == key).firstOrNull;
  }

  SearchQuery initialQuery(ComicSource source, {String keyword = ''}) =>
      SearchQuery(
          sourceKey: source.key,
          inputKeyword: keyword,
          option: source.key == 'picacg'
              ? ComicSourceSettings.fromSettings(appdata.settings)
                  .picacgDefaultSort
              : source.searchPageData?.defaultOption ?? '',
          // 草稿的兜底就是这里；打开设置页回来、切到 EH 源时草稿自带持久化值。
          bypassSiteFilters:
              source.key == 'ehentai' && readEhSiteFilterBypass(source: source));
  SearchQuery prepare(ComicSource source, SearchQuery query) {
    final data = source.searchPageData;
    if (data == null || !source.isEnabled) {
      throw const FormatException('该源当前不可搜索');
    }
    if (source.requiresLogin && !source.isLoggedIn) {
      throw const FormatException('请先登录该在线源');
    }
    final raw = query.inputKeyword.trim();
    if (raw.isEmpty && !data.supportsEmptyKeyword) {
      throw const FormatException('该源需要输入关键词');
    }
    if (data.supportsEhFilters && query.ehFilters.validationError != null) {
      throw FormatException(query.ehFilters.validationError!);
    }
    const nhOptions = {
      'date': '',
      'recent': '',
      'popular-today': '&sort=popular-today',
      'popular-week': '&sort=popular-week',
      'popular-month': '&sort=popular-month',
      'popular': '&sort=popular'
    };
    final requestedOption = source.key == 'nhentai'
        ? nhOptions[query.option] ?? query.option
        : query.option;
    var option = data.searchOptions.isEmpty ||
            data.searchOptions.any((o) => o.value == requestedOption)
        ? requestedOption
        : data.defaultOption;
    var filters =
        data.supportsEhFilters ? query.ehFilters : const EhSearchFilters();
    if (data.supportsEhFilters && option.isNotEmpty) {
      filters = EhSearchFilters(
          categoryMask: switch (option) {
            'doujinshi' => 2,
            'manga' => 4,
            _ => filters.categoryMask
          },
          startPages: filters.startPages,
          endPages: filters.endPages,
          minStars: switch (option) {
            'stars3' => 3,
            'stars4' => 4,
            _ => filters.minStars
          },
          expunged: filters.expunged);
      option = '';
    }
    final keyword = buildEffectiveSearchKeyword(raw, query.language,
        supportsLanguage: data.supportsLanguage,
        defaultLanguageIndex: int.tryParse(
            appdata.settings.length > 69 ? appdata.settings[69] : '0'));
    return query.copyWith(
        sourceKey: source.key,
        inputKeyword: raw,
        option: option,
        language: data.supportsLanguage
            ? query.language
            : SearchLanguage.defaultPreference,
        ehFilters: filters,
        // 非 EH 源强制清掉脏草稿，与 ehFilters 的重置同口径。
        bypassSiteFilters: data.supportsEhFilters && query.bypassSiteFilters,
        effectiveKeyword: keyword);
  }

  Future<void> _changeHistory(void Function(List<String>) edit) =>
      QueryCollections.editHistory(edit);

  Future<void> addSearchHistory(String keyword) {
    final raw = keyword.trim();
    if (raw.isEmpty) return Future.value();
    return _changeHistory((list) {
      list
        ..remove(raw)
        ..add(raw);
      if (list.length > 40) list.removeRange(0, list.length - 40);
    });
  }

  Future<void> removeSearchHistory(String keyword) =>
      _changeHistory((l) => l.remove(keyword));
  Future<void> clearSearchHistory() => _changeHistory((l) => l.clear());
  Future<Res<List<BaseComic>>> search(
      {required ComicSource source,
      required String keyword,
      required int page,
      required String option}) async {
    try {
      final query = prepare(
          source,
          SearchQuery(
              sourceKey: source.key, inputKeyword: keyword, option: option));
      return source.searchPageData!
          .loadPage(query.effectiveKeyword, page, query.option);
    } on FormatException catch (e) {
      return Res.error(e.message);
    }
  }
}
