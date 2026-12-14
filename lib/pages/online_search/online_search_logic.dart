import 'package:flutter/foundation.dart';
import 'package:picakeep/foundation/query_collections.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/comic_source/js_source/search_option_list.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/comic_source_settings.dart';
import 'package:picakeep/foundation/eh_site_filter_preference.dart';
import 'package:picakeep/network/base_comic.dart';
import 'package:picakeep/network/res.dart';

/// 「搜索源」在 `ComicSourceSettings.pageOrder` 里的分区名。
///
/// 另外三个分区（`explore` / `category` / `favorites`）由
/// `ComicSourcesSettings` 的 `_section` 字面量使用；搜索源此前没有分区，
/// 这里新起一个。**值选 `search`**：与 `ComicSource.searchPageData`、
/// `ComicSourceSettings.resolveDefaultSearchSource` 的用词一致，避免造新词。
const String comicSourceSearchSection = 'search';

/// 从配置里解析出「当前实际选中的搜索源 key 集合」。
///
/// ## 为什么需要这个函数而不是直接用 `pageOrder[section]`
///
/// `pageOrder` 只记**用户显式配置过**的源，而「配置」与「选中」不是一回事。
/// 三种情况必须分开处理：
///
/// 1. **配置为空**（从未配置过 / 点了「全部显示」）→ 全部可用源都算选中。
///    这是「空 = 全部显示」的既有语义，另三个分区也是这样。
/// 2. **配置里有已卸载/改名的 key** → 忽略它，不能让它占位。
/// 3. **新装的源不在配置里** → **不算选中**。用户既然显式配过白名单，
///    就不该被新装的源偷偷改变可见性；他可以在「搜索源管理」页手动勾上。
///    （这一点与「空配置 = 全部」不同：有没有过配置，语义不同。）
///
/// 所以「选中集合」= 配置里仍然可用的 key；**只有**在配置里一个可用源都没有
/// （含从未配置、以及配置全指向已卸载源）时才回落成全部可用 key——
/// 否则搜索页会空着，用户彻底没法搜索。
Set<String> resolveSelectedSearchSourceKeys({
  required Iterable<String> configured,
  required Iterable<String> available,
}) {
  final availableSet = available.toSet();
  final configuredUsable = configured.where(availableSet.contains).toSet();
  if (configuredUsable.isEmpty) return availableSet;
  return configuredUsable;
}

class OnlineSearchLogic {
  OnlineSearchLogic();
  static ValueNotifier<int> get historyChanges =>
      QueryCollections.historyChanges;
  /// 可搜索的源：只包含已启用、当前应显示（isListed）**且用户在「搜索源管理」
  /// 里勾选过**的源，顺序按用户排定的先后。
  ///
  /// R18 内置源开关关闭时，四个内置 R18 源不会出现在在线搜索的源选择里。
  ///
  /// ## 为什么不用 `orderPages`
  ///
  /// `orderPages` 的语义是「**全部保留**，只按配置排序」（多出来的页面排在末尾），
  /// 它服务的是 explore / category / favorites 那三个「页面列表」分区——那里
  /// 每个源都有页面，看不到的是另一套 `pageVisibility` 开关。
  ///
  /// 搜索源的语义不同：`pageOrder['search']` 就是**白名单**，没进列表的源不该
  /// 出现在目标里。用 `orderPages` 会把用户取消勾选的源又排到末尾加回来。
  List<ComicSource> get searchableSources {
    final config = ComicSourceSettings.fromSettings(appdata.settings);
    final candidates = ComicSource.listedSources
        .where((source) => source.searchPageData != null)
        .toList(growable: false);
    final selected = resolveSelectedSearchSourceKeys(
      configured: config.pageOrder[comicSourceSearchSection] ?? const [],
      available: candidates.map((source) => source.key),
    );
    final order = config.pageOrder[comicSourceSearchSection] ?? const [];
    final filtered = candidates
        .where((source) => selected.contains(source.key))
        .toList();
    // 已配置的按配置顺序；没在配置里的（新装源 / 未配置过）保持注册顺序排在后面。
    filtered.sort((a, b) {
      final ia = order.indexOf(a.key);
      final ib = order.indexOf(b.key);
      if (ia >= 0 && ib >= 0) return ia.compareTo(ib);
      if (ia >= 0) return -1;
      if (ib >= 0) return 1;
      return 0;
    });
    return filtered;
  }
  List<ComicSource> get loggedInSearchableSources =>
      searchableSources.where((s) => !s.requiresLogin || s.isLoggedIn).toList();
  List<String> get searchHistory => appdata.searchHistory.reversed.toList();
  ComicSource? get defaultSource {
    final available = loggedInSearchableSources;
    final key = ComicSourceSettings.fromSettings(appdata.settings)
        .resolveDefaultSearchSource(available.map((s) => s.key));
    return available.where((s) => s.key == key).firstOrNull;
  }

  /// 打开某源时的初始草稿。
  ///
  /// 两组选项各自播种：
  ///   * [SearchPageData.optionGroups] 非空（JS 源多组）→ [jsOptions] 留空，
  ///     由 `resolveJsOptionValue` 在渲染 / 发请求时按源声明的默认值补齐。留空
  ///     而不是预先塞满默认值，是为了让「用户改过哪个组」在草稿里可辨识（将来
  ///     要做「记住上次选择」时不用再区分「默认值」与「用户选的默认值」）。
  ///   * 否则走单值路径（内置源 / 声明式源），与改动之前完全一致。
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
    // 多组选项归一化：下标越界（源升级后少了几组）与不在 options 里的值
    // （源改过可选值）都在这里被收敛成「该组的默认值」，保证界面上高亮的、
    // 历史记录里回放的、实际发给源的是同一个值。
    Map<int, JsOptionValue> jsOptions = const {};
    if (data.optionGroups.isNotEmpty) {
      option = '';
      final next = <int, JsOptionValue>{};
      for (var index = 0; index < data.optionGroups.length; index++) {
        final group = data.optionGroups[index];
        final value = query.jsOptions[index];
        if (value != null) next[index] = resolveJsOptionValue(group, value);
      }
      jsOptions = next;
    }
    final keyword = buildEffectiveSearchKeyword(raw, query.language,
        supportsLanguage: data.supportsLanguage,
        defaultLanguageIndex: int.tryParse(
            appdata.settings.length > 69 ? appdata.settings[69] : '0'));
    return query.copyWith(
        sourceKey: source.key,
        inputKeyword: raw,
        option: option,
        jsOptions: jsOptions,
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
  /// 一次性搜索（无游标语义的兼容入口）。
  ///
  /// 收的是单个 `option` 字符串，拼不出多组实参，所以对声明了
  /// [SearchPageData.optionGroups] 的源明确报错、静默不降级：发一个「只有第一组
  /// 的值、后来几组全空」的请求，用户会以为筛选生效了，实际没有。
  /// 这类源请用 `SearchPageData.openSession(query)`。
  ///
  /// 目前唯一的调用方是「以图搜图」工具，且该工具只对内置源主流程生效，所以
  /// 这条限制不会影响正常搜索。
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
      final data = source.searchPageData!;
      if (data.optionGroups.isNotEmpty) {
        return const Res.error('该源使用多组搜索选项，请从搜索页发起搜索');
      }
      return data.loadPage(query.effectiveKeyword, page, query.option);
    } on FormatException catch (e) {
      return Res.error(e.message);
    }
  }
}
