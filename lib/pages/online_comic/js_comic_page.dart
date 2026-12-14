import 'dart:async';

import 'package:flutter/material.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/comic_source/js_source/models.dart';
import 'package:picakeep/comic_source/js_source/runtime_ops.dart';
import 'package:picakeep/comic_source/js_source/sources.dart';
import 'package:picakeep/components/grouped_episode_list.dart';
import 'package:picakeep/components/js_comic_detail_sections.dart';
import 'package:picakeep/foundation/app_page_route.dart';
import 'package:picakeep/foundation/history.dart';
import 'package:picakeep/foundation/image_loader/stream_image_provider.dart';
import 'package:picakeep/foundation/local_favorites.dart';
import 'package:picakeep/foundation/online_download_manager.dart';
import 'package:picakeep/network/res.dart';
import 'package:picakeep/pages/online_comic/chapter_download_selection.dart';
import 'package:picakeep/pages/online_comic/download_feedback.dart';
import 'package:picakeep/pages/online_comic/local_favorite_actions.dart';
import 'package:picakeep/pages/online_comic/online_comic_page_components.dart';
import 'package:picakeep/pages/online_comic/online_comic_page_logic.dart';
import 'package:picakeep/pages/online_search/online_search_result_page.dart';
import 'package:picakeep/pages/reader/comic_reading_page.dart';

import 'base_online_comic_page.dart';

/// JS 源的通用详情页。
///
/// ## 这一页负责什么
///
/// 把 venera 式 `ComicDetails`（[JsComicDetail]）的全部可用字段渲染成与内置源
/// 同等的详情页。页面本体只做三件事：
///
/// 1. **数据适配**：实现 [BaseOnlineComicPage] 的 `extractXxx()`，把 JS 模型的
///    字段翻译成基类认识的普通值；
/// 2. **能力接线**：阅读 / 下载 / 收藏 / 标签搜索分别接到哪些现有设施
///    （阅读器、本地收藏、搜索页）；
/// 3. **区块插槽**：分组章节、补充信息行、作者/更新时间、统计项、标签分组，
///    这些在基类里没有固定位置的区块，通过钩子挂进去。
///
/// ## 为什么不写源分支
///
/// 任何「这个源才有的东西」都只能由**数据是否为空**决定：`chapterGroups` 空 →
/// 平铺章节；`tagCategories` 空 → 用平铺 `tags`；`recommendation` 空 → 不渲染
/// 推荐区。源之间没有 `if (sourceKey == ...)`，新装的源自动获得全部能力。
///
/// ## 字段为空时的降级口径
///
/// | 字段 | 为空时 |
/// |---|---|
/// | `uploader` / `updateTime` | 整行不渲染（`JsUploaderRow` 返回 0 尺寸） |
/// | `likesCount` / `commentCount` | 不出现在统计行 |
/// | `chapterGroups` | 退回 `chapters` 平铺网格 |
/// | `recommendation` | 推荐区整块不出现 |
/// | `tagCategories` | 用平铺 `tags`（归一成空分类名的一条） |
///
/// 「为空」一律按 `null` 或空串/空集合处理，页面里不出现「未知」「暂无」占位。
class JsComicPage extends BaseOnlineComicPage<JsComicDetail> {
  const JsComicPage(this.runtime, this.comicId, {super.key});

  final JsSourceRuntime runtime;
  final String comicId;

  @override
  Future<Res<JsComicDetail>> loadData() async {
    try {
      final detail = await runtime.detail(comicId);
      if (detail == null) return const Res.error('JS 源详情为空，请检查源配置');
      return Res(detail);
    } catch (_) {
      return const Res.error('JS 源详情加载失败，请检查源配置或启用状态');
    }
  }

  /// 同源同作品共用一个状态，避免多开详情页时互相覆盖。
  @override
  String get tag => '${runtime.prefixedSourceKey}:$comicId';

  @override
  String get id => comicId;

  /// 必须用带 `custom_js_` 前缀的 key：搜索、图片与收藏都按 SourceKey 归档。
  @override
  String get sourceKey => runtime.prefixedSourceKey;

  @override
  String get source => runtime.record.name;

  // ==========================================================
  // 数据适配
  // ==========================================================

  @override
  String? extractTitle(JsComicDetail data) => data.title;

  @override
  String? extractCover(JsComicDetail data) => data.cover;

  @override
  String? extractSubTitle(JsComicDetail data) => data.subTitle;

  @override
  String? extractDescription(JsComicDetail data) => data.description;

  @override
  int? extractPages(JsComicDetail data) => data.maxPage;

  @override
  int? extractLikes(JsComicDetail data) => data.likesCount;

  @override
  int? extractComments(JsComicDetail data) => data.commentCount;

  /// 分组标签；分组为空时退到平铺 `tags`。
  ///
  /// 空分类名（平铺标签）刻意保留成 `''` 而不是折成「标签」：分组标签区会跳过
  /// 空分类名的标题 chip，折成中文名会让「平铺标签」看起来像一个源给出的分组名。
  @override
  Map<String, List<String>>? extractTags(JsComicDetail data) {
    if (data.tagCategories.isNotEmpty) return data.tagCategories;
    if (data.tags.isNotEmpty) return {'': List<String>.of(data.tags)};
    return null;
  }

  /// 章节显示名（1-based 序号 → 名字），**顺序即 `chapters` 的顺序**。
  ///
  /// ⚠️ 这是阅读链路的索引基准：`JsReadingData.loadEpNetwork(ep)` 取
  /// `chapters.keys.elementAt(ep - 1)`。任何「按分组重排」的做法都会让本列表与
  /// `chapters` 的顺序错位，从而打开错的章节。分组只改**展示**，见
  /// [buildEpisodesSectionOverride]。
  @override
  List<String>? extractEpisodes(JsComicDetail data) {
    if (data.chapters.isEmpty) return null;
    // 与下载落库 / 阅读器章节标题同一口径（[jsChapterDisplayName]）：空标题
    // 退化成序号名。若这里留「未命名章节」，用户在选择下载面板里看到的名字
    // 会与下载完成后列表里的名字对不上。
    return [
      for (var index = 0; index < data.chapters.length; index++)
        jsChapterDisplayName(data.chapters.values.elementAt(index), index + 1),
    ];
  }

  /// 剥隐藏链接的实现放在 `models.dart` 的 [stripJsHiddenLinks]。
  ///
  /// 为什么上移：下载队列落库的章节名、阅读器里的章节标题与本章节格子用的是
  /// 同一批 `chapters` 值，剥法一旦在两处各写一份，用户会在三个地方看到三种
  /// 标题。这里保留薄封装只是为了让本页的调用点读起来仍然表达「显示名」。
  static String _stripHiddenLinks(String raw) => stripJsHiddenLinks(raw);

  /// 分组章节 → 组内章节的**全局** 1-based 序号。
  ///
  /// 返回 null 表示「不需要分组视图」：
  /// - `chapterGroups` 为空 → 源本来就没有分组；
  /// - 只有一个非空组 → 分组标题毫无信息量，不如直接平铺。
  ///
  /// 组的呈现顺序：先按 `chapterGroups` 的顺序输出各组，再补给「没有出现在任何
  /// 组里」的章节（源只分了部分章节时）。补出来的章节单独成一组排在最后，
  /// 否则它们会从页面上凭空消失——看起来像章节丢了。
  List<EpisodeGroup>? _episodeGroups(JsComicDetail data) {
    if (data.chapterGroups.isEmpty) return null;
    final globalIndex = <String, int>{};
    var next = 1;
    for (final chapterId in data.chapters.keys) {
      globalIndex[chapterId] = next++;
    }
    if (globalIndex.isEmpty) return null;

    final groups = <EpisodeGroup>[];
    final seen = <int>{};
    for (final entry in data.chapterGroups.entries) {
      final episodes = <int>[];
      for (final chapterId in entry.value) {
        final ep = globalIndex[chapterId];
        // 组里出现了 chapters 里不存在的 id：跳过。这类脏数据在源解析失败时可能
        // 出现，画出来只会得到一个点了没反应的空格子。
        if (ep == null || !seen.add(ep)) continue;
        episodes.add(ep);
      }
      if (episodes.isNotEmpty) {
        groups.add(EpisodeGroup(name: entry.key, episodes: episodes));
      }
    }
    final ungrouped = [
      for (final ep in globalIndex.values)
        if (!seen.contains(ep)) ep
    ];
    if (ungrouped.isNotEmpty) {
      groups.add(EpisodeGroup(name: '', episodes: ungrouped));
    }
    // 只有一个组时分组没有意义（组名 + 一整个列表 = 平铺列表多一行标题）。
    if (groups.length <= 1) return null;
    return groups;
  }

  // ==========================================================
  // 区块插槽
  // ==========================================================

  /// 信息区的补充行：作者 / 更新时间。
  ///
  /// 放在标题正下方（信息区内部），而不是标签区：这两项是「这作品是谁的、
  /// 什么时候更新」这类与标题同级的识别信息，用户扫一眼标题就应该看到。
  /// 点赞/评论/页数走统计行（[buildInfoStats]），带图标排在一行里，视觉上更轻。
  @override
  Widget? buildInfoDetails(BuildContext context, JsComicDetail data) {
    final row = JsUploaderRow(
      uploader: data.uploader,
      updateTime: data.updateTime,
    );
    // 两项都为空时组件自己也不画，但返回 null 能让基类连 SizedBox 都不占，
    // 避免标题下多出一段空白间距。
    final hasAny = (data.uploader?.trim().isNotEmpty ?? false) ||
        (data.updateTime?.trim().isNotEmpty ?? false);
    return hasAny ? row : null;
  }

  /// 信息区统计行的补充项：页数与点赞/评论的**精确值**。
  ///
  /// 页数基类已自带（`extractPages`），这里**不重复加**：重复会让同一行出现
  /// 两个「12 页」。点赞/评论基类只用于操作栏的点赞按钮标签与评论入口，
  /// 信息区没有展示，所以在这里补。
  @override
  List<OnlineComicStat>? buildInfoStats(BuildContext context, JsComicDetail data) {
    final likes = data.likesCount;
    final comments = data.commentCount;
    final stats = <OnlineComicStat>[
      if (likes != null && likes >= 0)
        OnlineComicStat(
          icon: Icons.thumb_up_outlined,
          displayText: formatJsCount(likes),
          // 显示值被缩写成「1.2万」时，长按/悬停给出精确值；
          // 一万以下显示值就是精确值，不该再套一层 tooltip（等于什么都没说）。
          tooltip: likes >= 10000 ? '点赞 $likes' : null,
        ),
      if (comments != null && comments >= 0)
        OnlineComicStat(
          icon: Icons.chat_bubble_outline,
          displayText: formatJsCount(comments),
          tooltip: comments >= 10000 ? '评论 $comments' : null,
        ),
    ];
    if (stats.isEmpty) return null;
    return stats;
  }

  /// 标签区：分组标签 + 平铺兜底（详见 [extractTags]）。
  @override
  Widget? buildTagsSectionOverride(
    BuildContext context,
    JsComicDetail data,
    Map<String, List<String>> tags,
  ) {
    return JsTagsSection(
      tags: tags,
      // 源没实现 search.load 时不能给回调：给了就是一个点了没反应的标签，
      // 比不能点更糟（用户会以为搜索失败）。能力探测走运行时，不写源名分支。
      onTagTap: _canSearch() ? (tag, category) => onTagTap(context, tag, category) : null,
    );
  }

  /// 章节区：有分组用分组视图，没有则交给基类的平铺网格。
  ///
  /// ⚠️ 分组视图**不改变** `extractEpisodes` 的顺序，只改变分组边界：
  /// 每个组的 `episodes` 存的是全局 1-based 序号，点击原样回传 `onEpisodeTap(ep)`，
  /// 阅读器仍按 `chapters.keys.elementAt(ep - 1)` 取章节。
  @override
  Widget? buildEpisodesSectionOverride(
    BuildContext context,
    JsComicDetail data, {
    required List<String> episodes,
    required void Function(int ep) onEpisodeTap,
  }) {
    final groups = _episodeGroups(data);
    if (groups == null) return null;
    return GroupedEpisodeList(
      groups: groups,
      // 全局序号是 1-based：episodes[ep-1]。这里越界兜底成「第 N 章」而不是
      // 抛错——数据层与展示层短暂不一致时页面必须还能看。
      labelOf: (ep) =>
          ep >= 1 && ep <= episodes.length ? episodes[ep - 1] : '第 $ep 话',
      subtitle: '按源提供的分组展示；点击进入对应章节',
      onEpisodeTap: onEpisodeTap,
    );
  }

  /// 「继续阅读」快捷条：本地历史里有进度且不是第 1 话时才出现。
  ///
  /// 为什么放在操作栏上方而不是替换主按钮：见 `JsContinueReadingBar` 的注释
  /// （主按钮语义必须稳定）。历史读取失败一律当作「没有进度」，不弹错：
  /// 这只是锦上添花的入口，不能因为它让整页进入错误态。
  @override
  Widget? buildSecondaryActions(
    BuildContext context,
    OnlineComicPageLogic<JsComicDetail> logic,
    JsComicDetail data,
  ) {
    if (data.chapters.length < 2) return null;
    return _ContinueReadingBar(
      readingTarget: JsReadingData(runtime, data).id,
      chapterCount: data.chapters.length,
      chapterLabel: (ep) =>
          ep >= 1 && ep <= data.chapters.length
              ? _stripHiddenLinks(data.chapters.values.elementAt(ep - 1))
              : '',
      onRead: (ep) => onRead(context, data, ep: ep),
    );
  }

  // ==========================================================
  // 推荐（数据结构未定，保守处理）
  // ==========================================================

  /// 推荐项。
  ///
  /// ⚠️ **不直接使用 `data.recommendation`**：它的类型是
  /// `List<Map<String, dynamic>>`，`jsDetailFromMap` 只做了「只保留 Map 项、
  /// 键统一为字符串」，**没有规定键名**（venera 文档里 `recommend` 的条目形状
  /// 是自由 Map）。没有键名契约就写死的 `['id']` / `['cover']` 取值，在源实际
  /// 用了别的键名时会渲染出一格空格子，而且看起来像「加载失败」。
  ///
  /// 因此这里只在**能从数据里确认**一个条目同时带 id 与标题时才转成基类认识的
  /// 推荐项；确认不了就当没有推荐（整块不渲染）。键名候选覆盖常见写法
  /// （`id` / `comicId` / `comic_id`，`title` / `name`，`cover` / `coverUrl` /
  /// `image`），并且全部走字符串容错——不假设值是 String。
  @override
  List<OnlineComicRecommendation>? extractRecommendation(JsComicDetail data) {
    if (data.recommendation.isEmpty) return null;
    final items = <OnlineComicRecommendation>[];
    for (final raw in data.recommendation) {
      final id = _firstNonEmpty(raw, const ['id', 'comicId', 'comic_id', 'target']);
      final title =
          _firstNonEmpty(raw, const ['title', 'name', 'comicTitle', 'comic_title']);
      // id 与标题缺一不可：只有 id 的格子点了能进详情但看不出是什么作品；
      // 只有标题的格子点了没地方去。两种都不该占位。
      if (id == null || title == null) continue;
      items.add(OnlineComicRecommendation(
        id: id,
        title: title,
        cover: _firstNonEmpty(
              raw,
              const ['cover', 'coverUrl', 'cover_url', 'image', 'imageUrl'],
            ) ??
            '',
        subTitle: _firstNonEmpty(raw, const ['subTitle', 'subtitle', 'author']),
      ));
    }
    return items.isEmpty ? null : items;
  }

  @override
  void onRecommendationTap(
      BuildContext context, JsComicDetail data, int index) {
    final items = extractRecommendation(data);
    if (items == null || index < 0 || index >= items.length) return;
    final target = items[index].id;
    // 用同一个源打开推荐作品：推荐是「同源相关内容」，跳到别的源既没有数据
    // 依据（ID 空间不同），也违反用户对「这是本源的推荐」的预期。
    Navigator.of(context).push(AppPageRoute(
      builder: (_) => JsComicPage(runtime, target),
    ));
  }

  static String? _firstNonEmpty(Map<String, dynamic> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value == null) continue;
      final text = '$value'.trim();
      if (text.isNotEmpty) return text;
    }
    return null;
  }

  // ==========================================================
  // 交互
  // ==========================================================

  /// 源是否声明了搜索能力（用于决定标签能否点击）。
  ///
  /// 能力探测走运行时路径表而不是源名：`search.load` 不存在时标签只可复制。
  /// 探测本身是引擎内的一次 `typeof` 求值，开销可忽略。
  bool _canSearch() {
    try {
      return runtime.host.hasPath('__jsSource', 'search.load');
    } catch (_) {
      // 引擎已释放等极端情况：当作没有搜索，宁可标签不可点也不抛到 build 里。
      return false;
    }
  }

  @override
  void onTagTap(BuildContext context, String tag, String category) {
    final keyword = tag.trim();
    if (keyword.isEmpty) return;
    final source = ComicSource.find(sourceKey);
    if (source == null) return;
    Navigator.of(context).push(AppPageRoute(
      builder: (_) => OnlineSearchResultPageBuilder.build(
        source: source,
        keyword: keyword,
        option: source.searchPageData?.defaultOption ?? '',
      ),
    ));
  }

  @override
  void onRead(BuildContext context, JsComicDetail data, {int ep = 1}) async {
    final readingData = JsReadingData(runtime, data);
    await History.ensureForLocalRead(
      target: readingData.id,
      type: HistoryType(sourceKey.hashCode),
      title: data.title,
      subtitle: data.subTitle,
      cover: data.cover,
      ep: ep,
    );
    if (!context.mounted) return;
    Navigator.of(context).push(AppPageRoute(
      builder: (_) => ComicReadingPage(readingData, 1, ep),
    ));
  }

  /// 下载入口：走与内置/声明式源同一个章节选择面板 → `OnlineDownloadManager`
  /// 队列。
  ///
  /// 三条口径：
  /// - **候选 id 与队列任务 id 必须同形**（[OnlineDownloadManager.jsDownloadId]）：
  ///   章节状态（哪些章已下载/已排队）按候选 id 反查队列与下载库，不一致会
  ///   显示成「全部可下载」并允许重复入队。
  /// - **章节名与详情页章节格子同一口径**（[jsChapterDisplayName]）：落库/阅读器
  ///   里的章节名就是这里传下去的名字。
  /// - **只有一章时不弹选择面板**，直接下载该章并给入队回执：与 jm / Komiic 的
  ///   既有交互一致；给单章作品弹一个只有一个选项的面板是多余的一步。
  @override
  void onDownload(BuildContext context, JsComicDetail data) async {
    if (data.chapters.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('该作品没有可下载的章节')),
      );
      return;
    }
    if (supportsChapterDownloads(data)) {
      await showOnlineChapterDownloadSelection(
        context,
        title: data.title,
        chapterNames: extractEpisodes(data) ?? const <String>[],
        sourceKey: runtime.prefixedSourceKey,
        candidateIds: downloadCandidateIds(data) ?? const <String>[],
        onSubmit: (indexes) => OnlineDownloadManager.instance
            .enqueueJsSource(runtime, data, chapterIndexes: indexes),
      );
      return;
    }
    final result = await OnlineDownloadManager.instance
        .enqueueJsSource(runtime, data, chapterIndexes: [0]);
    if (!context.mounted) return;
    showDownloadEnqueueFeedback(context, result);
  }

  /// 是否支持「选择章节下载」：与 jm / Komiic 同口径，多章才给选择面板。
  ///
  /// 支持后基类在「已下载」状态下仍允许点下载（补充缺的章节），并显示删除下载
  /// 入口 —— 这与 jm / 声明式源的既有交互一致。
  @override
  bool supportsChapterDownloads(JsComicDetail data) => data.chapters.length > 1;

  /// 下载状态反查候选 id（见 [onDownload] 的口径说明）。
  @override
  List<String>? downloadCandidateIds(JsComicDetail data) => [
        OnlineDownloadManager.jsDownloadId(runtime.prefixedSourceKey, data.id),
      ];

  /// 本地收藏条目（收藏面板与长按轮盘共用同一份构造，避免字段漂移）。
  ///
  /// 三个口径不能改，否则会与收藏页/本地资料对不上：
  /// - `target` 与 [JsReadingData.id] **完全同形**（`js:<带前缀 sourceKey>:<作品 id>`）：
  ///   收藏页反查下载与历史时，`_normalizeJsFavoriteTarget` 依赖 `js:` 这层包装
  ///   剥出裸作品 id 再拼候选；
  /// - `type` 用**带 `custom_js_` 前缀**的 key 哈希：`ComicSourceTypeRegistry`
  ///   的 JS 源反查只认 `custom_<key>` / `custom_js_<key>` 两种哈希形态，
  ///   用裸 key（`runtime.jsKey.hashCode`）会反查不到来源名、也匹配不上导入的收藏；
  /// - 标签用平铺 `tags`，拿不到时退回分组标签的并集（收藏页按标签筛选要用）。
  static FavoriteItem _favoriteItem(
      JsSourceRuntime runtime, JsComicDetail data) {
    return FavoriteItem(
      target: 'js:${runtime.prefixedSourceKey}:${data.id}',
      name: data.title,
      coverPath: data.cover,
      author: data.uploader ?? data.subTitle,
      type: FavoriteType(runtime.prefixedSourceKey.hashCode),
      tags: data.tags.isNotEmpty
          ? List<String>.of(data.tags)
          : [
              for (final group in data.tagCategories.values) ...group
            ],
    );
  }

  @override
  FavoriteItem? buildLocalFavoriteItem(JsComicDetail data) =>
      _favoriteItem(runtime, data);

  @override
  Future<bool> loadFavoriteState(JsComicDetail data) async =>
      isLocallyFavorited(_favoriteItem(runtime, data));

  /// 收藏按钮：JS 源没有统一的平台收藏能力，所以只做**本地收藏**。
  ///
  /// 本地收藏是真实可用的（写 SQLite、与收藏页互通），而平台收藏需要源自己暴露
  /// `favorites.*` 且各源语义不一，盲做会给出「提示收藏成功但服务器没变」的假交互。
  /// 因此这里直接打开本地收藏夹面板，不弹「本地 / 平台」二选一——
  /// 只有一个选项的选择框是纯负担。
  @override
  void onFavorite(BuildContext context, JsComicDetail data) async {
    final item = _favoriteItem(runtime, data);
    await showLocalFavoriteFoldersWithFeedback(context, item);
    if (!context.mounted) return;
    refreshFavorite(isLocallyFavorited(item));
  }
}

/// 「继续阅读」条的异步状态宿主。
///
/// 为什么要单独一个 `StatefulWidget`：详情页本体是 `StatelessWidget`（基类要求），
/// 而「上次读到第几话」要读本地历史——既不能同步拿到，也不该塞进基类的
/// `OnlineComicPageLogic`（那是所有源共用的逻辑对象，JS 源独有的进度查询不该进去）。
/// 放在区块自己的 State 里，失败/未就绪时静默不渲染，对整页零影响。
class _ContinueReadingBar extends StatefulWidget {
  const _ContinueReadingBar({
    required this.readingTarget,
    required this.chapterCount,
    required this.chapterLabel,
    required this.onRead,
  });

  /// 历史表里的 target（= `JsReadingData.id`）。
  final String readingTarget;

  /// 总章节数：用于判断历史里的 ep 是否仍有效（源更新章节后旧进度可能越界）。
  final int chapterCount;

  /// 章节序号 → 显示名。
  final String Function(int ep) chapterLabel;

  final void Function(int ep) onRead;

  @override
  State<_ContinueReadingBar> createState() => _ContinueReadingBarState();
}

class _ContinueReadingBarState extends State<_ContinueReadingBar> {
  int? _episode;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    try {
      final history = HistoryManager().findSync(widget.readingTarget);
      if (history == null) return;
      // 历史里 ep 是 1-based；0 表示「还没开始读」，没有继续的意义。
      final last = history.ep;
      if (last < 2 || last > widget.chapterCount) return;
      if (!mounted) return;
      setState(() => _episode = last);
    } catch (_) {
      // 历史库未初始化 / 读失败：不显示继续阅读，不影响页面其余部分。
    }
  }

  @override
  Widget build(BuildContext context) {
    final ep = _episode;
    if (ep == null) return const SizedBox.shrink();
    return JsContinueReadingBar(
      episodeNumber: ep,
      episodeName: widget.chapterLabel(ep),
      onTap: () => widget.onRead(ep),
    );
  }
}

/// 只为了让 `onTagTap` 里的搜索页构造保持单行：`OnlineSearchResultPage` 的
/// 构造参数较多（还带 `@visibleForTesting` 注入点），内联会把方法体撑得难读。
///
/// 把它收在这一处也是为了将来统一改「标签点击怎么搜」：JS 源的搜索能力与选项
/// 都由源自己声明，别的页面不该各自拼 keyword/option。
abstract final class OnlineSearchResultPageBuilder {
  static Widget build({
    required ComicSource source,
    required String keyword,
    required String option,
  }) =>
      OnlineSearchResultPage(source: source, keyword: keyword, option: option);
}

/// JS 源的阅读数据：把 [JsComicDetail] 的章节与图片交给阅读器。
///
/// 章节以 `comic.chapters` 的顺序为准；阅读器传入的 `ep` 是 1-based（1..N），
/// 所以取第 `ep - 1` 个 key（真实 chapterId，如 `9832`）。图片必须走
/// `runtime.loadImageBytes`：防盗链站点需要源 `comic.onImageLoad` 给的
/// headers（通常是 Referer），裸 URL 会 403。
///
/// ⚠️ 章节的**顺序**必须与 `comic.chapters` 完全一致，**不要**为了展示分组而
/// 调整它：`loadEpNetwork(ep)` 用 `keys.elementAt(ep - 1)` 定位章节，顺序变了
/// 就会打开别的章节。`eps` 的 key 保持源给的章节 id，只有 value（展示名）会被
/// 换成剥掉隐藏链接后的文本，见下面 `eps` 的注释。
class JsReadingData extends ReadingData {
  JsReadingData(this.runtime, this.comic);

  final JsSourceRuntime runtime;
  final JsComicDetail comic;

  @override
  String get title => comic.title;

  @override
  String get id => 'js:${runtime.prefixedSourceKey}:${comic.id}';

  @override
  String get sourceKey => runtime.prefixedSourceKey;

  /// 下载记录 id，**必须与队列任务 id 完全同形**（`js_<哈希>`）。
  ///
  /// 为什么不能沿用裸 `comic.id`：这个 getter 是阅读器的「是否已下载」判据
  /// （`ReadingData.downloaded = downloadManager.isExists(downloadId)`）。下完
  /// 之后用裸 id 查不到记录 → 详情页永远显示未下载、在线阅读也永远走网络。
  /// 改成与队列同形后：详情页按钮状态正确，已下载作品在在线阅读时自动读本地图
  /// （`ReadingData.loadImage` 的 downloaded 分支），断网也能看。
  @override
  String get downloadId =>
      OnlineDownloadManager.jsDownloadId(runtime.prefixedSourceKey, comic.id);

  @override
  ComicType get comicType => ComicType.other;

  @override
  FavoriteType get favoriteType => FavoriteType(sourceKey.hashCode);

  @override
  bool get hasEp => true;

  /// 章节映射：**key 仍是源给的章节 id，value 换成展示名**。
  ///
  /// 为什么只换 value：`eps` 的 key 被阅读器当作稳定的「章节标识」用（如收藏
  /// 图片时记下第几话），必须保持源值；value 只服务展示（章节列表标题、
  /// `epDisplayName`）。源值可能是 `[第1话](https://...?onClick)` 这种带隐藏
  /// 链接的 Markdown，原样显示会让阅读器章节列表出现一条 URL。
  ///
  /// 与详情页章节格子、下载落库共用 [jsChapterDisplayName]，三处名字一致。
  /// 顺序仍由 `comic.chapters` 的插入顺序保证（下载序号/`loadEpNetwork` 都按它）。
  @override
  Map<String, String> get eps => _displayChapters;

  late final Map<String, String> _displayChapters = {
    for (var index = 0; index < comic.chapters.length; index++)
      comic.chapters.keys.elementAt(index): jsChapterDisplayName(
          comic.chapters.values.elementAt(index), index + 1),
  };

  /// 图片缓存作用域：用带前缀的 sourceKey，保证 JS 源与内置/声明式源不串。
  @override
  String get imageAccessScope => runtime.prefixedSourceKey;

  @override
  String buildImageKey(int ep, int page, String url) =>
      '$imageAccessScope:$id:$ep:$page:$url';

  @override
  Future<List<String>> loadEpNetwork(int ep) {
    ComicSource.requireOnline(sourceKey);
    // ep 是 1-based（阅读器传 1..N），chapters 是有序 Map，取第 ep-1 个的 key。
    final chapterId = comic.chapters.keys.elementAt(ep - 1);
    return runtime.chapterImages(comic.id, chapterId);
  }

  @override
  Stream<List<int>> loadImageNetwork(int ep, int page, String url) async* {
    final chapterId = comic.chapters.keys.elementAt(ep - 1);
    yield await runtime.loadImageBytes(url,
        comicId: comic.id, chapterId: chapterId);
  }

  @override
  Future<StreamImageLoadResult> loadOriginalNetworkWithProgress(
    int ep,
    int page,
    String url, {
    StreamImageAbortSignal? abortSignal,
  }) async {
    final chapterId = comic.chapters.keys.elementAt(ep - 1);
    final bytes = await runtime.loadImageBytes(url,
        comicId: comic.id, chapterId: chapterId);
    return StreamImageLoadResult(
      stream: Stream<List<int>>.value(bytes),
      expectedTotalBytes: bytes.length,
    );
  }
}