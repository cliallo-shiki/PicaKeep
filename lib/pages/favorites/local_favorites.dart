import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:picakeep/foundation/cover_motion/cover_motion_entrance.dart';
import 'package:flutter_reorderable_grid_view/widgets/reorderable_builder.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/comic_source/comic_source.dart';
// type ↔ sourceKey 的统一解析（含 JS 源两种落库形态）；页面层不自己维护哈希表。
import 'package:picakeep/foundation/comic_source_type_registry.dart';
// JS 源 key 前缀（`custom_js_`）的唯一定义处。
import 'package:picakeep/comic_source/js_source/lookup.dart';
import 'package:picakeep/network/base_comic.dart';
import 'package:picakeep/network/res.dart';
import 'package:picakeep/foundation/declarative_identity.dart';
import 'package:picakeep/comic_source/declarative/bindings.dart';
import 'package:picakeep/components/animated_segmented_control.dart';
import 'package:picakeep/components/batch_download_operation_queue.dart';
import 'package:picakeep/components/comic_selection_frame.dart';
import 'package:picakeep/components/operation_queue_feedback/operation_queue_feedback.dart';
import 'package:picakeep/foundation/batch_download_session.dart';
import 'package:picakeep/components/comic_tile.dart';
import 'package:picakeep/components/layout.dart';
// 「更多操作」卡片面板复用档位选择器的面板常量与选项行（见
// `_showMoreActionsPanel`）；只读依赖，不改那个文件。
import 'package:picakeep/components/library_view_selector.dart';
import 'package:picakeep/components/local_favorite_update_dialog.dart';
import 'package:picakeep/components/operation_feedback.dart';
import 'package:picakeep/components/scrollable.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/components/work_cover.dart';
import 'package:picakeep/foundation/cover_owner_bindings.dart';
import 'package:picakeep/foundation/cover_lifecycle_store.dart';
import 'package:picakeep/foundation/work_cover_resolver.dart';
import 'package:picakeep/foundation/comic_tile_display_config.dart';
import 'package:picakeep/foundation/download.dart';
import 'package:picakeep/foundation/download_author_resolver.dart';
import 'package:picakeep/foundation/download_model.dart';
import 'package:picakeep/foundation/history.dart';
import 'package:picakeep/foundation/online_download_manager.dart';

import 'package:picakeep/foundation/local_data_source.dart';
import 'package:picakeep/foundation/local_favorites.dart';
import 'package:picakeep/foundation/local_favorites_update.dart';
import 'package:picakeep/foundation/local_library.dart';
import 'package:picakeep/foundation/pixiv_detail_session.dart';
import 'package:picakeep/pages/online_comic/pixiv_detail_pager.dart';
import 'package:picakeep/pages/online_comic/pixiv_comic_page_v2.dart';
import 'package:picakeep/pages/download_page.dart';
import 'package:picakeep/pages/favorites/local_folder_copy_sheet.dart';
import 'package:picakeep/pages/local_comic_detail_page.dart';
import 'package:picakeep/pages/local_search_page.dart';
// 本地收藏也承载"网络来源"条目（网络收藏转存 / 在线详情页收藏），这类条目没有
// 本地文件，点击时必须降级到对应源的在线详情页，故需要这四个页面入口。
import 'package:picakeep/pages/online_comic/eh_comic_page_v2.dart';
import 'package:picakeep/pages/online_comic/jm_comic_page_v2.dart';
import 'package:picakeep/pages/online_comic/komiic_comic_page_v2.dart';
import 'package:picakeep/pages/online_comic/nhentai_comic_page_v2.dart';
import 'package:picakeep/pages/online_comic/picacg_comic_page_v2.dart';
import 'package:picakeep/pages/online_comic/chapter_download_selection.dart';
// 26 号计划 C4：本地收藏多选 → 导出清单。
import 'package:picakeep/foundation/download_export/download_export_page.dart';
import 'package:picakeep/foundation/download_export/download_export_preferences.dart';
import 'package:picakeep/pages/favorites/favorite_export_adapter.dart';

import 'package:picakeep/tools/read_history_helper.dart';
import 'package:picakeep/tools/tags_translation.dart';
import 'package:picakeep/tools/translations.dart';

// ============================================================
// OpenFavoriteComicHelper — reusable comic opener
// ============================================================

/// 收藏 tab 没有 Scaffold：`ScaffoldMessenger` 的 SnackBar 会被根 messenger
/// 丢弃，或被后注册的「已下载」页 Scaffold 领走（用户报的"提示串到已下载页"）。
/// 因此收藏页内所有结果提示统一走项目既有 Overlay 轻提示。
///
/// [context] 必须位于某个 Overlay entry 的子树内（收藏页路由 / 夹详情路由都满足）；
/// 不能用 `App.globalContext`——它是 Navigator 自身 context，祖先链上没有 Overlay。
void _showLocalFavoriteFeedback(BuildContext context, String message,
    {OperationFeedbackStatus status = OperationFeedbackStatus.success}) {
  if (!context.mounted) return;
  showOperationFeedback(context, message,
      kind: OperationFeedbackKind.localFavorite, status: status);
}

/// 打开本地收藏条目的目标解析结果。
///
/// 本地收藏的卡片承载两类条目：①从本地下载加入的（有本地资源）；②从网络收藏
/// 转存 / 在线详情页收藏的（**没有本地资源**）。后者没有可打开的本地文件，
/// 必须降级到对应源的在线详情页，而不是静默失败。
sealed class FavoriteOpenTarget {
  const FavoriteOpenTarget();
}

/// 本地命中：正常打开本地详情页。
class FavoriteOpenLocal extends FavoriteOpenTarget {
  const FavoriteOpenLocal(this.item);
  final DownloadedItem item;
}

/// 本地未命中：降级到在线详情页。
class FavoriteOpenOnline extends FavoriteOpenTarget {
  const FavoriteOpenOnline(this.page);
  final Widget page;
}

/// 既没有本地资源、也无法确定在线来源（无网络层的源 / id 形态不可用）。
class FavoriteOpenUnavailable extends FavoriteOpenTarget {
  const FavoriteOpenUnavailable(this.reason);
  final String reason;
}

/// 可请求的在线目标：源类型 + 该源接口需要的标识。
class OnlineTargetSpec {
  const OnlineTargetSpec(this.kind, this.id);
  final FavoriteType kind;
  final String id;
}

/// 判断 [target]（`FavoriteItem.target`）能否请求对应源的详情。
///
/// 各源 target 的真实形态（真机 `local_favorite.db` 已验证）：
/// jm/nhentai 为纯数字、picacg 为 ObjectId、ehentai 为完整 URL。
/// 返回 null 表示该组合不可用（含无网络层的源）。
/// 纯函数，便于单测覆盖 U03/U04。
OnlineTargetSpec? resolveOnlineTargetSpec(String target, FavoriteType type) {
  final raw = target.trim();
  if (raw.isEmpty) return null;
  if (type == FavoriteType.jm) {
    final numeric = extractJmNumericId(raw);
    return numeric == null ? null : OnlineTargetSpec(type, numeric);
  }
  if (type == FavoriteType.nhentai) {
    final numeric = extractNhentaiNumericId(raw);
    return numeric == null ? null : OnlineTargetSpec(type, numeric);
  }
  if (type == FavoriteType.pixiv) {
    final numeric = raw.startsWith('pixiv') ? raw.substring(5) : raw;
    return RegExp(r'^\d+$').hasMatch(numeric)
        ? OnlineTargetSpec(type, numeric)
        : null;
  }
  if (isSameFavoriteSource(type, FavoriteType.komiic)) {
    // Komiic 收藏的 target 是站内作品 id（裸数字）。历史/下载侧还可能出现
    // `komiic<id>` / `Komiic-<id>` 前缀形态，这里统一剥掉；非纯数字一律
    // 判为不可用，避免拿坏 id 请求服务端。
    final lower = raw.toLowerCase();
    final id = lower.startsWith('komiic')
        ? raw.substring(6).replaceFirst(RegExp(r'^[-_]+'), '').trim()
        : raw;
    return RegExp(r'^\d+$').hasMatch(id)
        ? OnlineTargetSpec(FavoriteType.komiic, id)
        : null;
  }
  if (type == FavoriteType.picacg) {
    return OnlineTargetSpec(type, raw);
  }
  if (type == FavoriteType.ehentai) {
    // 只接受 e-hentai/exhentai 域名下形如 /g/<gid>/<token> 的完整画廊链接；
    // 历史的 `gid-token` 形态无法直接请求，归为"链接不可用"而不是猜测还原。
    // 域名白名单与 local_comic_detail_page.dart 的 resolveEhGalleryLink 保持一致，
    // 避免把任意外站 URL 当成可请求的画廊。
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return null;
    }
    const validHosts = {
      'e-hentai.org',
      'www.e-hentai.org',
      'exhentai.org',
      'www.exhentai.org',
    };
    if (!validHosts.contains(uri.host.toLowerCase()) ||
        !RegExp(r'^/g/\d+/[a-z0-9]+/?$', caseSensitive: false)
            .hasMatch(uri.path)) {
      return null;
    }
    return OnlineTargetSpec(type, raw);
  }
  // hitomi / htmanga / copyManga / komiic / 自定义源：项目内无网络层。
  return null;
}

/// 由在线目标构造对应的详情页。纯函数，便于单测覆盖 U03/U04。
Widget? buildOnlineComicPage(OnlineTargetSpec spec) {
  if (spec.kind == FavoriteType.jm) return JmComicPageV2(spec.id);
  if (spec.kind == FavoriteType.nhentai) return NhentaiComicPageV2(spec.id);
  if (spec.kind == FavoriteType.picacg) return PicacgComicPageV2(spec.id);
  if (spec.kind == FavoriteType.ehentai) return EhentaiComicPageV2(spec.id);
  if (spec.kind == FavoriteType.pixiv) return PixivComicPageV2(spec.id);
  if (isSameFavoriteSource(spec.kind, FavoriteType.komiic)) {
    return KomiicComicPageV2(spec.id);
  }
  return null;
}

class _LocalFavoriteBatchDownloadPlan {
  const _LocalFavoriteBatchDownloadPlan({
    required this.title,
    required this.sourceKey,
    required this.candidateIds,
    required this.chapterNames,
    required this.enqueue,
  });

  final String title;
  final String sourceKey;
  final List<String> candidateIds;
  final List<String> chapterNames;
  final Future<Res<bool>> Function(List<int> indexes) enqueue;
}

OnlineTargetSpec? _resolveLocalFavoriteBatchTarget(FavoriteItem comic) {
  if (isSameFavoriteSource(comic.type, FavoriteType.komiic)) {
    final raw = comic.target.trim();
    final id =
        raw.startsWith('Komiic-') ? raw.substring('Komiic-'.length) : raw;
    return id.isEmpty ? null : OnlineTargetSpec(FavoriteType.komiic, id);
  }
  return resolveOnlineTargetSpec(comic.target, comic.type);
}

Widget? _buildLocalFavoriteBatchPage(OnlineTargetSpec spec) {
  if (isSameFavoriteSource(spec.kind, FavoriteType.komiic)) {
    return KomiicComicPageV2(spec.id);
  }
  return buildOnlineComicPage(spec);
}

class _LocalFavoriteBatchDownloadSkip implements Exception {
  const _LocalFavoriteBatchDownloadSkip(this.message,
      {this.alreadyDownloaded = false});

  final String message;
  final bool alreadyDownloaded;

  @override
  String toString() => message;
}

Future<_LocalFavoriteBatchDownloadPlan> _loadLocalFavoriteBatchDownloadPlan(
  FavoriteItem comic,
) async {
  final target = await OpenFavoriteComicHelper.resolveOpenTarget(comic);
  late final Widget page;
  if (target is FavoriteOpenLocal) {
    // Picacg/JM 的本地记录可能只包含部分章节；仍查详情并由章节状态选择器
    // 逐章筛掉已下载/排队项，不能把“本地存在”误判成“整本已完成”。
    if (comic.type != FavoriteType.picacg &&
        comic.type != FavoriteType.jm &&
        !isSameFavoriteSource(comic.type, FavoriteType.komiic)) {
      throw const _LocalFavoriteBatchDownloadSkip('已下载，已跳过',
          alreadyDownloaded: true);
    }
    final spec = _resolveLocalFavoriteBatchTarget(comic);
    if (spec == null) {
      throw const _LocalFavoriteBatchDownloadSkip('本地作品缺少可用的在线章节标识',
          alreadyDownloaded: true);
    }
    final onlinePage = _buildLocalFavoriteBatchPage(spec);
    if (onlinePage == null) {
      throw const _LocalFavoriteBatchDownloadSkip('该来源暂不支持批量下载');
    }
    page = onlinePage;
  } else if (target is FavoriteOpenUnavailable &&
      isSameFavoriteSource(comic.type, FavoriteType.komiic)) {
    // 兜底：共享解析器已登记 Komiic，但历史 target 形态仍可能被判不可用；
    // 批量下载入口按自身归一规则再试一次，避免旧收藏直接失败。
    final spec = _resolveLocalFavoriteBatchTarget(comic);
    final onlinePage = spec == null ? null : _buildLocalFavoriteBatchPage(spec);
    if (onlinePage == null) {
      throw _LocalFavoriteBatchDownloadSkip(target.reason);
    }
    page = onlinePage;
  } else if (target is FavoriteOpenUnavailable) {
    throw _LocalFavoriteBatchDownloadSkip(target.reason);
  } else if (target is FavoriteOpenOnline) {
    page = target.page;
  } else {
    throw const _LocalFavoriteBatchDownloadSkip('无法识别此收藏来源');
  }

  final sourceKey = switch (page) {
    PicacgComicPageV2 value => value.sourceKey,
    JmComicPageV2 value => value.sourceKey,
    KomiicComicPageV2 value => value.sourceKey,
    EhentaiComicPageV2 value => value.sourceKey,
    NhentaiComicPageV2 value => value.sourceKey,
    PixivComicPageV2 value => value.sourceKey,
    _ => null,
  };
  if (sourceKey == null) {
    throw const _LocalFavoriteBatchDownloadSkip('该来源暂不支持批量下载');
  }
  final source = ComicSource.find(sourceKey);
  if (source == null || !source.isEnabled) {
    throw const _LocalFavoriteBatchDownloadSkip('来源已停用，无法下载');
  }

  _LocalFavoriteBatchDownloadPlan plan;
  if (page is PicacgComicPageV2) {
    final res = await page.loadData();
    if (res.error) {
      throw _LocalFavoriteBatchDownloadSkip(res.errorMessageWithoutNull);
    }
    final data = res.data;
    plan = _LocalFavoriteBatchDownloadPlan(
      title: data.title,
      sourceKey: page.sourceKey,
      candidateIds: page.downloadCandidateIds(data) ?? const [],
      chapterNames: page.extractEpisodes(data) ?? const [],
      enqueue: (indexes) => OnlineDownloadManager.instance
          .enqueuePicacg(data, chapterIndexes: indexes),
    );
  } else if (page is JmComicPageV2) {
    final res = await page.loadData();
    if (res.error) {
      throw _LocalFavoriteBatchDownloadSkip(res.errorMessageWithoutNull);
    }
    final data = res.data;
    plan = _LocalFavoriteBatchDownloadPlan(
      title: data.title,
      sourceKey: page.sourceKey,
      candidateIds: page.downloadCandidateIds(data) ?? const [],
      chapterNames: page.extractEpisodes(data) ?? const [],
      enqueue: (indexes) => OnlineDownloadManager.instance
          .enqueueJm(data, chapterIndexes: indexes),
    );
  } else if (page is KomiicComicPageV2) {
    final res = await page.loadData();
    if (res.error) {
      throw _LocalFavoriteBatchDownloadSkip(res.errorMessageWithoutNull);
    }
    final data = res.data;
    plan = _LocalFavoriteBatchDownloadPlan(
      title: page.extractTitle(data) ?? comic.name,
      sourceKey: page.sourceKey,
      candidateIds: page.downloadCandidateIds(data) ?? const [],
      chapterNames: page.extractEpisodes(data) ?? const [],
      enqueue: (indexes) => OnlineDownloadManager.instance
          .enqueueKomiic(data, chapterIndexes: indexes),
    );
  } else if (page is EhentaiComicPageV2) {
    final res = await page.loadData();
    if (res.error) {
      throw _LocalFavoriteBatchDownloadSkip(res.errorMessageWithoutNull);
    }
    final data = res.data;
    plan = _LocalFavoriteBatchDownloadPlan(
      title: page.extractTitle(data) ?? comic.name,
      sourceKey: page.sourceKey,
      candidateIds: page.downloadCandidateIds(data) ?? const [],
      chapterNames: const [],
      // 批量下载沿用详情页的默认“普通下载”；归档模式仍可在详情页选择。
      enqueue: (_) => OnlineDownloadManager.instance.enqueueEhentai(data),
    );
  } else if (page is NhentaiComicPageV2) {
    final res = await page.loadData();
    if (res.error) {
      throw _LocalFavoriteBatchDownloadSkip(res.errorMessageWithoutNull);
    }
    final data = res.data;
    plan = _LocalFavoriteBatchDownloadPlan(
      title: page.extractTitle(data) ?? comic.name,
      sourceKey: page.sourceKey,
      candidateIds: page.downloadCandidateIds(data) ?? const [],
      chapterNames: const [],
      enqueue: (_) => OnlineDownloadManager.instance.enqueueNhentai(data),
    );
  } else if (page is PixivComicPageV2) {
    final res = await page.loadData();
    if (res.error) {
      throw _LocalFavoriteBatchDownloadSkip(res.errorMessageWithoutNull);
    }
    final data = res.data;
    plan = _LocalFavoriteBatchDownloadPlan(
      title: page.extractTitle(data) ?? comic.name,
      sourceKey: page.sourceKey,
      candidateIds: page.downloadCandidateIds(data) ?? const [],
      chapterNames: const [],
      enqueue: (_) => OnlineDownloadManager.instance.enqueuePixiv(data),
    );
  } else {
    throw const _LocalFavoriteBatchDownloadSkip('该来源暂不支持批量下载');
  }

  if ((plan.sourceKey == 'picacg' ||
          plan.sourceKey == 'jm' ||
          plan.sourceKey == 'komiic') &&
      plan.chapterNames.isEmpty) {
    throw const _LocalFavoriteBatchDownloadSkip('该作品没有可下载的章节');
  }
  if (plan.candidateIds.isEmpty) {
    throw const _LocalFavoriteBatchDownloadSkip('该作品缺少下载标识');
  }
  return plan;
}

/// 单个标签的翻译（带回退）。**顶层纯函数 + 缓存**，便于单测。
///
/// 缓存必要性：原实现对全部翻译表做线性扫描、每条比较调两次 `toLowerCase()`；
/// profile 实测它是收藏页最大的 CPU 热点（`_translateTag` 12~19% +
/// `toLowerCase` 14~24%）。翻译表是静态数据，同一标签结果恒定，可安全缓存。
final Map<String, String> _tagTranslationCache = {};

@visibleForTesting
String translateFavoriteTag(String tag) {
  final cached = _tagTranslationCache[tag];
  if (cached != null) return cached;
  var result = tag;
  try {
    final lower = tag.toLowerCase();
    outer:
    for (final map in tagTranslations.values) {
      for (final entry in map.entries) {
        if (entry.key.toLowerCase() == lower) {
          result = entry.value.isNotEmpty ? entry.value : tag;
          break outer;
        }
      }
    }
  } catch (_) {}
  // 上限保护：正常浏览远达不到，防止异常数据把缓存撑大。
  if (_tagTranslationCache.length >= 4096) {
    _tagTranslationCache.clear();
  }
  _tagTranslationCache[tag] = result;
  return result;
}

@visibleForTesting
void clearFavoriteTagTranslationCache() => _tagTranslationCache.clear();

/// 在线列表（搜索 / 探索）用的标签翻译。
///
/// 与本地收藏共用**同一份缓存实现**（[translateFavoriteTag]）：在线与本地看到
/// 的译名必须一致，分成两套缓存只会让同一标签在两处显示不同文字。
/// 单独暴露这个名字是为了让 `pages/` 下的其它模块能合法调用，而不是去碰
/// 标注为测试专用的符号。
String translateOnlineTag(String tag) => translateFavoriteTag(tag);

/// 整个标签列表的翻译结果缓存（键为原始标签序列）。
final Map<String, List<String>> _generatedTagsCache = {};

@visibleForTesting
void clearGeneratedFavoriteTagsCache() => _generatedTagsCache.clear();

class OpenFavoriteComicHelper {
  /// 当前收藏页宿主的 context：由 [ComicsPageView] 与 [_LocalFavoritesFolderState]
  /// 在 initState 绑定、dispose 清理。收藏 tab 没有 Scaffold，提示必须从路由
  /// 内部的 context 插入 Overlay，不能在全局 context 上取 Overlay/Scaffold。
  static BuildContext? feedbackContext;

  static void bindFeedbackContext(BuildContext context) {
    feedbackContext = context;
  }

  /// `identical` 校验：A 路由清理时不能误清 B 路由后绑定的 context。
  static void clearFeedbackContext(BuildContext context) {
    if (identical(feedbackContext, context)) feedbackContext = null;
  }

  static Future<DownloadedItem?> _resolveDownloadedItem(
      FavoriteItem comic) async {
    final candidates = comic.candidateDownloadIds();
    try {
      final localItem =
          await LocalLibraryManager().findByCandidates(candidates);
      if (localItem != null) {
        return localItem;
      }
    } catch (_) {}

    if (!await LocalLibraryManager().shouldUseDirectCurrentDownloadManager()) {
      return null;
    }

    final dm = DownloadManager();
    await dm.init();
    final resolvedId = dm.resolveExistingId(candidates);
    if (resolvedId == null) {
      return null;
    }
    return await dm.getComicOrNullFromCandidates(candidates);
  }

  /// 把自定义/JS 源的 sourceKey 归一成「裸源 key」。
  ///
  /// 为什么不能直接比：
  /// - venera 导入落库的收藏 type 是 `'custom_<源key>'.hashCode`（`custom_wnacg`），
  ///   而运行期 `ComicSource.key` 是 `custom_js_<源key>`（`custom_js_wnacg`）——
  ///   两者哈希必然不等，直接比 `key.hashCode == type` 会让「绅士漫画」这类
  ///   JS 源收藏全部落进「暂不支持在线打开」；
  /// - 声明式自定义源的 key 形如 `custom_xxx`，本来就相等，归一后同样能匹配。
  ///
  /// 这里用 [jsKeyOfSourceKey] 而不是自己写前缀判断：前缀字面量只在该文件定义，
  /// 两处各写一份迟早分叉。
  static String _normalizeCustomSourceKey(String sourceKey) {
    final jsKey = jsKeyOfSourceKey(sourceKey) ?? sourceKey;
    return ComicSourceTypeRegistry.normalizeSourceKey(jsKey);
  }

  /// 按「收藏条目的 type」找到它所属的自定义/JS 源并构造在线详情页。
  ///
  /// 返回 null 表示这条收藏不属于任何自定义/JS 源（内置源），调用方继续走
  /// 内置源的在线目标解析。返回 [FavoriteOpenUnavailable] 表示找到了源但当前
  /// 不能用（停用 / 安装身份不匹配），原因直接给用户。
  ///
  /// **匹配一律按归一后的「裸源 key」**，不按 hashCode 相等：
  /// - 落库形态是 `'custom_<源key>'.hashCode`（venera 导入），运行期
  ///   `ComicSource.key` 是 `custom_js_<源key>`；两者 hashCode 必然不等，
  ///   按 hashCode 比会让「绅士漫画」这类 JS 源收藏全部落进「暂不支持在线打开」；
  /// - 4 个历史别名（copy_manga / Komiic / ikmmh / baozi）也是同一种情况。
  ///
  /// 归一后仍有歧义时**不猜**：两遍匹配，第二遍要求「hashCode 也对得上」。
  /// 例如导入侧遇到 hashCode 撞上已占用枚举值时会写成 `custom_<key>_2`
  /// （见 `user_data_transfer_venera.dart` 的 `_occupiedRepoTypeKeys`），
  /// 归一后得到 `key_2`，与任何真实源都对不上——那种条目宁可给「未安装」提示，
  /// 也不能打开**别的源**的作品。
  static FavoriteOpenTarget? _resolveCustomSource(FavoriteItem comic) {
    final declaredKey = ComicSourceTypeRegistry.sourceKeyOf(
        SourceTypeDomain.favorite, comic.type.key);
    if (declaredKey == null) return null;
    final wanted = _normalizeCustomSourceKey(declaredKey);
    // 两遍匹配：
    // 1. 归一 key 命中 → 直接用。这是正常路径：声明式 `custom_xxx`、JS 源
    //    `custom_js_xxx`、venera 落库的 `custom_xxx` 哈希归一后都相等。
    // 2. 归一 key 命中但该 type **不是**这个源的落库形态 → 视为「同名的另一个源」，
    //    不打开（导入侧在 hashCode 撞上已占用枚举值时会写成 `custom_<key>_2`，
    //    归一后是 `key_2`，仍可能撞上一个真实源的归一 key）。
    for (final source in ComicSource.sources) {
      if (_normalizeCustomSourceKey(source.key) != wanted) continue;
      if (!_sourceDeclaresType(source, comic.type.key)) continue;
      return _buildCustomSourceTarget(comic, source);
    }
    // 反查到了来源却找不到已注册的源：说明这个源已被卸载。照实说明比落进
    // 内置源的兜底文案（「其来源暂不支持在线打开」）更有用——后者会让用户
    // 以为源不支持，而不是「源被卸掉了」。
    final displayName = ComicSourceTypeRegistry.normalizeSourceKey(declaredKey);
    return FavoriteOpenUnavailable('收藏所属来源「$displayName」未安装或已卸载；本地资料仍可使用');
  }

  /// [type] 是否属于 [source] 的落库形态（`custom_<key>` / `custom_js_<key>` / 裸 key）。
  ///
  /// 只用于消歧，不做主判定：主判定是归一 key 相等。两种 `custom_*` 形态都要认，
  /// 因为导入侧写 `custom_<key>`、运行期注册的是 `custom_js_<key>`。
  static bool _sourceDeclaresType(ComicSource source, int type) {
    const prefix = 'custom_';
    const jsPrefix = 'custom_js_';
    final bare = _normalizeCustomSourceKey(source.key);
    return '$prefix$bare'.hashCode == type ||
        '$jsPrefix$bare'.hashCode == type ||
        source.key.hashCode == type;
  }

  /// 由命中的源构造在线详情页（含停用 / 安装身份 / 无详情构造器三种失败）。
  static FavoriteOpenTarget _buildCustomSourceTarget(
      FavoriteItem comic, ComicSource source) {
    if (!source.isEnabled) {
      return const FavoriteOpenUnavailable('收藏所属源已停用；本地资料仍可使用');
    }
    final declared = parseDeclarativeReference(comic.target);
    if (declared != null &&
        DeclarativeSources.runtimes[source.key]?.installationId !=
            declared.installationId) {
      return const FavoriteOpenUnavailable('原安装身份已不可用；同名新安装不能接管此收藏');
    }
    final builder = source.comicPageBuilder;
    if (builder == null) {
      return const FavoriteOpenUnavailable('该条目没有本地下载，且其来源暂不支持在线打开');
    }
    return FavoriteOpenOnline(builder(CustomComic(
        comic.name,
        comic.author,
        comic.coverPath,
        declared?.comicId ?? comic.target,
        comic.tags,
        '',
        source.key)));
  }

  /// 解析打开目标：本地优先，本地没有则降级到在线详情页。
  ///
  /// **这是本计划的核心分支**：原实现"找不到本地就直接失败"，导致网络来源条目
  /// 点击无反应；现在改为按源打开在线详情页。本地命中时的行为一字未改。
  static Future<FavoriteOpenTarget> resolveOpenTarget(
      FavoriteItem comic) async {
    final local = await _resolveDownloadedItem(comic);
    if (local != null) {
      return FavoriteOpenLocal(local);
    }
    // 自定义/JS 源优先按「归一源 key」匹配（落库的 `custom_<key>` 与运行期的
    // `custom_js_<key>` 哈希不等，直接比 hashCode 会把 JS 源收藏判成「不支持」）。
    // 返回 null 说明这条收藏不属于任何自定义/JS 源，继续按内置源解析。
    final customSource = _resolveCustomSource(comic);
    if (customSource != null) return customSource;
    final spec = resolveOnlineTargetSpec(comic.target, comic.type);
    if (spec == null) {
      return FavoriteOpenUnavailable(
        comic.type == FavoriteType.jm ||
                comic.type == FavoriteType.nhentai ||
                comic.type == FavoriteType.picacg ||
                comic.type == FavoriteType.ehentai ||
                comic.type == FavoriteType.pixiv ||
                isSameFavoriteSource(comic.type, FavoriteType.komiic)
            ? '该条目没有本地下载，且在线标识不可用'
            : '该条目没有本地下载，且其来源暂不支持在线打开',
      );
    }
    final page = buildOnlineComicPage(spec);
    if (page == null) {
      return const FavoriteOpenUnavailable('该条目没有本地下载，且其来源暂不支持在线打开');
    }
    return FavoriteOpenOnline(page);
  }

  /// 显示失败/降级提示。
  ///
  /// 只走 [feedbackContext]（收藏页路由内部 context）→ Overlay 轻提示；
  /// 没有宿主时**直接静默**，绝不回退 `ScaffoldMessenger`——回退就是改造前
  /// 的串页通道（根 messenger 无 Scaffold 承载，已下载页的 Scaffold 会领走队列）。
  static void _notify(String message,
      {OperationFeedbackStatus status = OperationFeedbackStatus.success}) {
    final ctx = feedbackContext;
    if (ctx == null || !ctx.mounted) return;
    _showLocalFavoriteFeedback(ctx, message, status: status);
  }

  /// 供本文件的卡片组件复用（同一套"仍 mounted 的父 context"规则）。
  static void notify(String message,
          {OperationFeedbackStatus status = OperationFeedbackStatus.success}) =>
      _notify(message, status: status);

  /// 打开条目：本地优先；本地未命中则进在线详情页；都不可用才提示。
  static Future<void> open(
    FavoriteItem comic, {
    Iterable<FavoriteItem>? entries,
    String? folderName,
  }) async {
    try {
      final context = App.globalContext;
      if (comic.type == FavoriteType.pixiv &&
          context != null &&
          context.mounted &&
          resolveOnlineTargetSpec(comic.target, comic.type) != null) {
        final session = PixivDetailSession(
          scope: PixivDetailScope.localFavorites,
          localFavoriteFolder: folderName,
          entries: [
            for (final value in entries ?? [comic])
              if (value.type == FavoriteType.pixiv &&
                  resolveOnlineTargetSpec(value.target, value.type) != null)
                PixivDetailEntry(
                  key: 'favorite:${value.target}',
                  comicId: value.target,
                  builder: (_) => _FavoritePixivDetailEntry(comic: value),
                ),
          ],
        );
        try {
          await App.pushInner(() => PixivDetailPager(
                session: session,
                initialKey: 'favorite:${comic.target}',
              ));
        } finally {
          session.dispose();
        }
        return;
      }
      final target = await resolveOpenTarget(comic);
      switch (target) {
        case FavoriteOpenLocal(:final item):
          App.pushInner(() => LocalComicDetailPage(comic: item));
        case FavoriteOpenOnline(:final page):
          App.pushInner(() => page);
        case FavoriteOpenUnavailable(:final reason):
          _notify(reason, status: OperationFeedbackStatus.failed);
      }
    } catch (e) {
      _notify('打开失败: $e', status: OperationFeedbackStatus.failed);
    }
  }

  /// 阅读条目：本地命中则读本地（原行为）；本地未命中时**与点击一致**地进入
  /// 在线详情页（用户可在该页阅读或下载），而不是静默失败。
  static Future<void> read(
    FavoriteItem comic, {
    Iterable<FavoriteItem>? entries,
    String? folderName,
  }) async {
    try {
      final target = await resolveOpenTarget(comic);
      switch (target) {
        case FavoriteOpenLocal(:final item):
          await ensureHistoryBeforeRead(
            item,
            legacyTargets: comic.candidateDownloadIds(),
          );
          await item.read();
        case FavoriteOpenOnline(:final page):
          if (comic.type == FavoriteType.pixiv) {
            await open(comic, entries: entries, folderName: folderName);
          } else {
            App.pushInner(() => page);
          }
        case FavoriteOpenUnavailable(:final reason):
          _notify(reason, status: OperationFeedbackStatus.failed);
      }
    } catch (e) {
      _notify('打开失败: $e', status: OperationFeedbackStatus.failed);
    }
  }
}

class _FavoritePixivDetailEntry extends StatefulWidget {
  const _FavoritePixivDetailEntry({required this.comic});
  final FavoriteItem comic;

  @override
  State<_FavoritePixivDetailEntry> createState() =>
      _FavoritePixivDetailEntryState();
}

class _FavoritePixivDetailEntryState extends State<_FavoritePixivDetailEntry> {
  late Future<FavoriteOpenTarget> _target =
      OpenFavoriteComicHelper.resolveOpenTarget(widget.comic);

  @override
  Widget build(BuildContext context) => FutureBuilder<FavoriteOpenTarget>(
        future: _target,
        builder: (context, snapshot) {
          final target = snapshot.data;
          if (target is FavoriteOpenLocal) {
            return LocalComicDetailPage(comic: target.item);
          }
          if (target is FavoriteOpenOnline) return target.page;
          if (target == null && !snapshot.hasError) {
            return const Scaffold(
                body: Center(child: CircularProgressIndicator()));
          }
          return Scaffold(
            appBar: AppBar(),
            body: Center(
                child: TextButton.icon(
              onPressed: () => setState(() {
                _target =
                    OpenFavoriteComicHelper.resolveOpenTarget(widget.comic);
              }),
              icon: const Icon(Icons.refresh),
              label: Text(target is FavoriteOpenUnavailable
                  ? target.reason
                  : '读取失败，请重试'),
            )),
          );
        },
      );
}

Future<Map<String, History>> _loadFavoriteReadingHistory(
    Iterable<FavoriteItem> comics) async {
  if (appdata.settings[73] != '1') {
    return const <String, History>{};
  }
  final ids = comics
      .map((comic) => comic.toDownloadId().trim())
      .where((id) => id.isNotEmpty)
      .toSet();
  final targetIds = <String, Set<String>>{
    for (final comic in comics)
      comic.toDownloadId(): comic.candidateDownloadIds().toSet(),
  };
  if (ids.isEmpty) {
    return const <String, History>{};
  }
  final manager = HistoryManager();
  if (!manager.isInitialized) {
    await manager.init();
  }
  final found = Map<String, History>.of(manager.findManySync(ids));
  if (found.keys.toSet().containsAll(ids)) return found;
  // 兜底：自定义/JS 源的历史行 target 是下载记录 id（如 `Wnacg123`），而收藏条目的
  // 首选下载 id 只是候选里的第一个（可能是裸作品 id）。候选集合没查全时，用候选
  // 的**全部**再查一次，否则「阅读进度」在自定义源收藏上永远不显示。
  for (final entry in targetIds.entries) {
    if (found.containsKey(entry.key)) continue;
    final extra = manager.findManySync(entry.value);
    for (final hit in extra.entries) {
      found.putIfAbsent(hit.key, () => hit.value);
    }
  }
  return found;
}

// ============================================================
// LocalFavoriteTile — matches PicaComic's LocalFavoriteTile
// ============================================================

class LocalFavoriteTile extends StatelessWidget {
  const LocalFavoriteTile({
    super.key,
    required this.comic,
    required this.folderName,
    required this.onDelete,
    required this.enableLongPressed,
    this.onTap,
    this.onLongPressed,
    this.onBatchDownload,
    this.detailEntries,
    this.readingHistoryOverride,
    this.readingHistoryResolved = false,
  });

  final FavoriteItem comic;
  final String folderName;
  final VoidCallback onDelete;
  final bool enableLongPressed;
  final bool Function()? onTap;
  final VoidCallback? onLongPressed;
  final VoidCallback? onBatchDownload;
  final Iterable<FavoriteItem>? detailEntries;
  final History? readingHistoryOverride;
  final bool readingHistoryResolved;

  static void clearDisplayCaches() {
    clearFavoriteTagTranslationCache();
    clearGeneratedFavoriteTagsCache();
  }

  // ---- badge ----
  bool get _isDownloaded {
    try {
      final candidates = comic.candidateDownloadIds();
      final localItem =
          LocalLibraryManager().findCachedByCandidates(candidates);
      if (localItem != null) {
        return true;
      }
      final dm = DownloadManager();
      return dm.resolveExistingId(candidates) != null;
    } catch (_) {
      return false;
    }
  }

  String? get badge => _isDownloaded ? '已下载'.tl : null;

  String get description => '${comic.time} | ${comic.type.name}';

  String get comicId => comic.toDownloadId();

  // ---- tags (Chinese translation) ----
  /// 标签列表翻译。整体结果也缓存（键为原始标签序列），避免每帧重建列表。
  /// 单标签翻译见顶层 [translateFavoriteTag]（那里是本页最大的 CPU 热点）。
  List<String> _generateTags(List<String> tags) {
    if (App.locale.languageCode != 'zh') return tags;
    final cacheKey = tags.join('\u0001');
    final cached = _generatedTagsCache[cacheKey];
    if (cached != null) return cached;
    final res = <String>[];
    final res2 = <String>[];
    for (var tag in tags) {
      if (tag.contains(':')) {
        final splits = tag.split(':');
        const lowLevelKey = ['character', 'artist', 'cosplayer', 'group'];
        if (lowLevelKey.contains(splits[0])) {
          res2.add(translateFavoriteTag(splits[1]));
        } else {
          res.add(translateFavoriteTag(splits[1]));
        }
      } else {
        var name = tag;
        if (name.contains('♀')) {
          name = '${translateFavoriteTag(name.replaceFirst(' ♀', ''))}♀';
        } else if (name.contains('♂')) {
          name = '${translateFavoriteTag(name.replaceFirst(' ♂', ''))}♂';
        } else {
          name = translateFavoriteTag(name);
        }
        res.add(name);
      }
    }
    final result = res + res2;
    if (_generatedTagsCache.length >= 512) {
      _generatedTagsCache.clear();
    }
    _generatedTagsCache[cacheKey] = result;
    return result;
  }

  // ---- open comic ----
  Future<void> _openComic() => OpenFavoriteComicHelper.open(comic,
      entries: detailEntries, folderName: folderName);

  Future<void> _read() => OpenFavoriteComicHelper.read(comic,
      entries: detailEntries, folderName: folderName);

  // ---- copy to folder ----
  //
  // 复制**条目**到另一个夹（不是复制整个夹）：走批量添加入口，它逐关系提交并
  // 返回真实结果。必须 `await` 到完成再关对话框——先关再写会让失败无处提示。
  Future<void> _copyTo() async {
    final manager = LocalFavoritesManager();
    final folders = List<String>.of(manager.folderNames);
    if (folders.isEmpty) {
      OpenFavoriteComicHelper.notify('还没有收藏夹，请先在收藏页新建');
      return;
    }
    String? folder = folders.first;
    final confirmed = await showDialog<bool>(
      context: App.globalContext!,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setLocalState) => SimpleDialog(
          title: Text('复制到'.tl),
          children: [
            SizedBox(
              width: 320,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: DropdownButtonFormField<String>(
                  initialValue: folder,
                  decoration: const InputDecoration(labelText: '收藏夹'),
                  items: [
                    for (final name in folders)
                      DropdownMenuItem(value: name, child: Text(name)),
                  ],
                  onChanged: (v) => setLocalState(() => folder = v),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text('取消'.tl),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text('确认'.tl),
                ),
                const SizedBox(width: 16),
              ],
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    final target = folder;
    if (confirmed != true || target == null) return;
    final result = await manager.addComicsToFolders([target], [comic]);
    if (!App.globalContext!.mounted) return;
    OpenFavoriteComicHelper.notify(
      result.failedRelations > 0
          ? '复制到「$target」失败，请重试'
          : result.alreadyPresentRelations > 0
              ? '「$target」中已有这本'
              : '已复制到「$target」',
      status: result.failedRelations > 0
          ? OperationFeedbackStatus.failed
          : OperationFeedbackStatus.success,
    );
  }

  // ---- edit tags ----
  void _editTags() {
    showDialog(
      context: App.globalContext!,
      builder: (ctx) {
        var tags = List<String>.from(comic.tags);
        final controller = TextEditingController();
        return StatefulBuilder(
          builder: (context, setState) => SimpleDialog(
            title: Text('编辑标签'.tl),
            children: [
              SizedBox(
                width: 400,
                child: Column(
                  children: [
                    Wrap(
                      children: tags
                          .map((e) => Container(
                                margin: const EdgeInsets.all(4),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 6),
                                decoration: BoxDecoration(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .secondaryContainer,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(e),
                                    const SizedBox(width: 4),
                                    InkWell(
                                      borderRadius: BorderRadius.circular(10),
                                      child: const Icon(Icons.close, size: 20),
                                      onTap: () {
                                        tags.remove(e);
                                        setState(() {});
                                      },
                                    ),
                                  ],
                                ),
                              ))
                          .toList(),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 56,
                      child: TextField(
                        controller: controller,
                        decoration: InputDecoration(
                          border: const UnderlineInputBorder(),
                          suffix: IconButton(
                            icon: const Icon(Icons.add),
                            onPressed: () {
                              final value = controller.text;
                              if (value.isNotEmpty) {
                                controller.clear();
                                tags.add(value);
                                setState(() {});
                              }
                            },
                          ),
                        ),
                        onSubmitted: (value) {
                          if (value.isNotEmpty) {
                            tags.add(value);
                            controller.clear();
                            setState(() {});
                          }
                        },
                      ),
                    ),
                    const SizedBox(height: 16),
                    Center(
                      child: FilledButton(
                        onPressed: () async {
                          // 对话框 route 关闭后它的 context/Overlay 会一并销毁，
                          // 提示改经 feedbackContext 在本页 Overlay 发出。
                          Navigator.pop(ctx);
                          try {
                            // 标签写库是持久完成 Future：await 之后才刷新卡片，
                            // 失败保留原标签并给出原因（不静默吞掉）。
                            await LocalFavoritesManager()
                                .editTags(comic.target, folderName, tags);
                            onDelete();
                          } catch (e) {
                            OpenFavoriteComicHelper.notify(
                              '标签保存失败：$e',
                              status: OperationFeedbackStatus.failed,
                            );
                          }
                        },
                        child: Text('提交'.tl),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  // ---- long-press dialog (matches PicaComic's showMenu) ----
  void _showLongPressMenu() {
    showDialog(
      context: App.globalContext!,
      builder: (ctx) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: SelectableText(
                  comic.name.replaceAll('\n', ''),
                  style: const TextStyle(fontSize: 22),
                ),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.article),
                title: Text('查看详情'.tl),
                onTap: () {
                  Navigator.pop(ctx);
                  _openComic();
                },
              ),
              ListTile(
                leading: const Icon(Icons.bookmark_remove),
                title: Text('取消收藏'.tl),
                onTap: () async {
                  Navigator.pop(ctx);
                  await _removeFromFavorites();
                },
              ),
              ListTile(
                leading: const Icon(Icons.chrome_reader_mode_rounded),
                title: Text('阅读'.tl),
                onTap: () {
                  Navigator.pop(ctx);
                  _read();
                },
              ),
              ListTile(
                leading: const Icon(Icons.copy),
                title: Text('复制到'.tl),
                onTap: () {
                  Navigator.pop(ctx);
                  _copyTo();
                },
              ),
              ListTile(
                leading: const Icon(Icons.edit_note),
                title: Text('编辑标签'.tl),
                onTap: () {
                  Navigator.pop(ctx);
                  _editTags();
                },
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }

  // ---- right-click menu ----
  void _showDesktopMenu(TapDownDetails details) {
    final offset = details.globalPosition;
    showMenu(
      context: App.globalContext!,
      position:
          RelativeRect.fromLTRB(offset.dx, offset.dy, offset.dx, offset.dy),
      items: [
        if (onBatchDownload != null)
          PopupMenuItem(
            onTap: onBatchDownload,
            child: Text('多选下载'.tl),
          ),
        PopupMenuItem(
          onTap: _read,
          child: Text('阅读'.tl),
        ),
        PopupMenuItem(
          onTap: _removeFromFavorites,
          child: Text('取消收藏'.tl),
        ),
        PopupMenuItem(
          onTap: _copyTo,
          child: Text('复制到'.tl),
        ),
        PopupMenuItem(
          onTap: _editTags,
          child: Text('编辑标签'.tl),
        ),
      ],
    );
  }

  /// 从当前收藏夹移除本条目。
  ///
  /// 写库是**持久完成 Future**：`await` 之后才刷新列表并提示，避免"界面已
  /// 消失、库里还在"的假成功。失败时保留条目并给出可重试的提示。
  Future<void> _removeFromFavorites() async {
    try {
      await LocalFavoritesManager().deleteComic(folderName, comic);
    } catch (e) {
      OpenFavoriteComicHelper.notify('取消收藏失败：$e',
          status: OperationFeedbackStatus.failed);
      return;
    }
    onDelete();
  }

  // ---- onTap ----
  void _handleTap() {
    if (onTap != null) {
      final res = onTap!();
      if (res) return;
    }
    if (appdata.settings[52] == '1') {
      _read();
      return;
    }
    _openComic();
  }

  void openMenu() => _showLongPressMenu();

  // ---- build (matches PicaComic's ComicTile rendering) ----
  @override
  Widget build(BuildContext context) {
    final declared = parseDeclarativeReference(comic.target);
    final coverIdentity =
        favoriteCoverOwnerIdentity(comic.type.key, comic.target);
    // 本地收藏只读「local」这一套（不区分源），页面级配置、不随条目变化。
    final displaySettings = readComicTileDisplaySettings();
    final displayConfig = displaySettings.local;
    // 来源标识号（仅 jm / nhentai 有）：受「显示来源 id」开关控制，关闭时
    // 返回 null，不渲染这一行、也不留占位。
    final sourceIdLabel = favoriteSourceIdLabel(
      typeKey: comic.type.key,
      target: comic.target,
      showId: displayConfig.showId,
    );
    return WorkCoverBuilder(
        identity: (comic.type.key, comic.target, comic.coverPath),
        resolve: () => resolveWorkCover(
            identity: coverIdentity,
            candidates: comic.candidateDownloadIds(),
            exactLocalId: comic.target,
            declarativeTarget: comic.target,
            fallbackCover: comic.coverPath,
            requestCategory: CoverOwnerKind.localFavorite,
            headersBuilder: (url) {
              if (declared != null) return null;
              final source = coverIdentity == null
                  ? null
                  : ComicSource.find(coverIdentity.sourceKey);
              if (source != null && !source.isEnabled) return null;
              return source?.imageHeadersBuilder?.call(CustomComic(
                      comic.name,
                      comic.author,
                      url,
                      comic.target,
                      comic.tags,
                      '',
                      source.key)) ??
                  const {};
            }),
        builder: (context, provider) => _LocalFavoriteDownloadedComicTile(
              comicId: comicId,
              cardDisplayConfig: displayConfig,
              // 颜色是整体一份（不按页面/源分），卡片按当前主题解析它。
              idColorKey: displaySettings.idColor,
              name: comic.name,
              author: comic.author,
              imagePath: File(''),
              // 本地已命中时不传网络图源，保持原行为（本地优先）。
              // 未命中时走带磁盘缓存的 provider（而非 NetworkImage），避免每次滚入
              // 都重新下载 + 全尺寸解码。
              imageProvider: provider,
              readingHistoryOverride: readingHistoryOverride,
              readingHistoryResolved: readingHistoryResolved,
              type: badge,
              // 「显示标签」关闭时不白跑一遍整表标签翻译（_generateTags 是本页最大的
              // CPU 热点之一）：卡片侧本就不会渲染标签区，结果等价。
              tag:
                  displayConfig.showTags ? _generateTags(comic.tags) : const [],
              onTap: _handleTap,
              size: description,
              descriptionLeading: sourceIdLabel == null
                  ? null
                  : Text(
                      sourceIdLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
              onLongTap: enableLongPressed
                  ? (onLongPressed ?? _showLongPressMenu)
                  : () {},
              onSecondaryTap: _showDesktopMenu,
            ));
  }
}

class _LocalFavoriteDownloadedComicTile extends DownloadedComicTile {
  const _LocalFavoriteDownloadedComicTile({
    required this.comicId,
    required super.name,
    required super.author,
    required super.imagePath,
    // 来源由共享 resolver 决定，卡片只按目标尺寸解码。
    super.imageProvider,
    super.readingHistoryOverride,
    super.readingHistoryResolved,
    super.cardDisplayConfig,
    super.descriptionLeading,
    super.idColorKey,
    required super.type,
    required super.tag,
    required super.size,
    required super.onTap,
    required super.onLongTap,
    required super.onSecondaryTap,
  }) : super(optimizeCoverDecode: true);

  final String comicId;

  @override
  String? get comicID => comicId;

  @override
  bool get showFavorite => false;
}

/// 「标签显示行数」设为 3 时，卡片需要的高度补偿。
///
/// 基准卡片 164dp 里可用内容高约 148dp；"标题(最多 2 行) + 作者 + 标签 + 来源 id
/// + 日期"在 3 行标签下放不下。实测：164dp 时 3 行档与 2 行档渲染结果**完全相同**
/// （都被可用高度收到 2 行）；190dp 时标签区拿到 `maxHeight = 70.8`，而 3 行需要
/// `3 × 24 = 72`，**只差 1.2dp**。取 30（卡片 194dp）留出余量，避免真机字体
/// 度量略有差异时又差一点。
const localFavoriteThreeTagRowsExtraHeight = 30.0;

/// 本地收藏网格的行高。
///
/// 网格是**定高**的（`childMainAxisExtent`），卡片自己长不高 —— 要让"3 行标签"
/// 生效，只能把行高一起抬上去。其余档位保持基准高度，避免影响观感。
SliverGridDelegateWithComics _localFavoriteGridDelegate() {
  final tagRows = readLocalComicTileDisplayConfig().maxTagRows;
  return SliverGridDelegateWithComics.withExtraHeight(
    tagRows != null && tagRows >= 3 ? localFavoriteThreeTagRowsExtraHeight : 0,
  );
}

// ============================================================
// ComicsPageView — embedded folder content for MainFavoritesPage
// ============================================================

/// 「退出夹内漫画多选」的外部请求通道（宿主页面 → [ComicsPageView] 的**命令**）。
///
/// 与 `PagerSelectionController`（`favorite_group_pager.dart`）**同一套写法**，
/// 别再另造第三种：
/// - 多选状态（`_selecting` + `widget.selectedComics`）住在 [ComicsPageView] 的
///   `State` 里，宿主页面拿不到；
/// - 宿主（收藏页）的 `PopScope` 要能在返回键上**命令**它"退回不选"，而不是
///   自己把某个标志置 false（那样多选栏还在、卡片还带选中框，两份状态不一致）。
///
/// 注意这个组件**没有自己的 `PopScope`**：它被嵌在收藏页内容区里，返回键先被
/// 收藏页的 `PopScope` 接走。所以"夹内漫画多选时按返回先退多选"必须由收藏页
/// 经这里下发 —— 这正是 218 那条 bug（返回直接退出整个夹页）的修法。
class ComicsSelectionController {
  VoidCallback? _exitHandler;
  bool Function()? _isSelecting;

  /// 当前是否处于漫画多选态（未挂载时为 false）。
  bool get isSelecting => _isSelecting?.call() ?? false;

  /// 是否已挂上处理器（未挂时 [requestExit] 是 no-op）。
  bool get isAttached => _exitHandler != null;

  /// 请视图退出多选（清空选中并刷新）。
  void requestExit() => _exitHandler?.call();

  void _attach({
    required VoidCallback onExit,
    required bool Function() onProbe,
  }) {
    _exitHandler = onExit;
    _isSelecting = onProbe;
  }

  void _detach(VoidCallback onExit) {
    if (identical(_exitHandler, onExit)) {
      _exitHandler = null;
      _isSelecting = null;
    }
  }
}

class ComicsPageView extends StatefulWidget {
  const ComicsPageView({
    super.key,
    required this.folder,
    required this.selectedComics,
    this.refreshVersion = 0,
    this.onClick,
    this.onLongPressed,
    this.onRegisterMenu,
    this.selectionController,
  });

  final String folder;
  final List<FavoriteItem> selectedComics;

  /// 内容变化时重新读取收藏，但不替换当前收藏夹的滚动状态。
  final int refreshVersion;
  final bool Function(FavoriteItem comic)? onClick;
  final void Function(FavoriteItem comic)? onLongPressed;
  final void Function(FavoriteItem comic, VoidCallback showMenu)?
      onRegisterMenu;

  /// 宿主页面的"退出漫画多选"通道；null = 宿主不需要（例如独立预览）。
  ///
  /// 见 [ComicsSelectionController]：收藏页的返回键拦截靠它下发，本组件自己
  /// **没有** `PopScope`。
  final ComicsSelectionController? selectionController;

  @override
  State<ComicsPageView> createState() => _ComicsPageViewState();
}

enum _LocalFavoriteSelectionAction { download, update, exportManifest }

// ── 「更多操作」卡片面板（视觉 = 档位选择器面板）────────────────────────────
//
// 面板外壳（宽度算式 / 高度上限 / 圆角 / 底色 / 阴影）、内容排版（标题行）与每行
// （`LibraryViewSelectorTile`）全部复用 `components/library_view_selector.dart`
// 的实现：本文件只提供命令项，不另写一套数值或排版，两个面板因此不会分叉。
// 定位也走同一个 `showMenu` 锚点函数（`showLibraryCommandMenu`），面板贴「更多」
// 按钮下方并水平对齐按钮边。

class _ComicsPageViewState extends State<ComicsPageView> {
  final _scrollController = ScrollController();
  final _batchDownloadSession = BatchDownloadSession();
  List<FavoriteItem> _comics = [];
  Map<String, History> _readingHistoryById = const <String, History>{};
  bool _loading = true;
  bool _selecting = false;
  bool _batchDownloadBusy = false;
  int _loadRequest = 0;

  /// 操作任务队列（53 号计划 C1）：多选准备/提交与导出前置的统一反馈。
  ///
  /// 队列随本页 State 创建/销毁（页面级契约）；桥接层
  /// [BatchDownloadOperationQueueBinding] 只读 [BatchDownloadSession] 的公开
  /// 快照做逐条投影，不改会话语义。
  final _operationQueue = OperationQueueController();
  final _queueHighlight = OperationQueueHighlightController();
  final _queueToast = OperationQueueToastController();

  /// sessionKey -> GlobalKey；供点击通知后判断条目是否已构建并 ensureVisible。
  ///
  /// 键 = `'${comic.type.key}:${comic.target}'`（与 [BatchDownloadSession] 的
  /// key 完全一致）；必须真正挂到网格 item 的
  /// [OperationQueueItemHighlight] 上，否则 `isBuilt` 恒为 false、屏外定位落空。
  final _queueTargetKeys = OperationQueueTargetKeys();

  /// `_buildGrid` 的 `LayoutBuilder` 记录的网格交叉轴宽度（已扣 GridView 左右
  /// 各 4dp 的 padding）。[SliverGridDelegateWithComics.resolveMetrics] 需要
  /// sliver 内部宽度；首帧之前为 null，定位时退化为按 MediaQuery 宽度估算。
  double? _gridCrossAxisExtent;

  /// 移动/复制正在落库：期间两个按钮置灰，避免重复提交。
  bool _placing = false;

  /// 「更多操作」按钮的锚点：面板贴在这颗按钮下方、水平对齐它的边展开。
  ///
  /// 工具条不在页顶，「更多」右边还有「删除」，所以垂直和水平都不能用固定值
  /// （固定 top 会盖住工具条，固定 topRight 会让面板贴屏幕右上角、与按钮横向
  /// 错开，见 [_showMoreActionsPanel]）。
  final _moreActionsAnchorKey = GlobalKey();

  /// 交给 [ComicsSelectionController] 的处理器（存字段而不是每次 tear-off：
  /// `identical` 判据要用它，方法 tear-off 不保证同一对象）。
  late final VoidCallback _exitSelectionHandler = _exitSelectMode;

  @override
  void initState() {
    super.initState();
    OpenFavoriteComicHelper.bindFeedbackContext(context);
    widget.selectionController?._attach(
      onExit: _exitSelectionHandler,
      onProbe: () => _selecting,
    );
    _loadComics();
  }

  @override
  void didUpdateWidget(covariant ComicsPageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.folder != widget.folder) {
      _batchDownloadSession.cancel();
      widget.selectedComics.clear();
      _selecting = false;
      _batchDownloadBusy = false;
      _loading = true;
      _loadComics();
    } else if (oldWidget.refreshVersion != widget.refreshVersion) {
      _loadComics();
    }
  }

  @override
  void dispose() {
    OpenFavoriteComicHelper.clearFeedbackContext(context);
    widget.selectionController?._detach(_exitSelectionHandler);
    // 队列由页面持有，必须先于会话（桥接层在页面树里的 dispose 只退订）。
    _operationQueue.dispose();
    _queueHighlight.dispose();
    _queueToast.dispose();
    _batchDownloadSession.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadComics() async {
    if (!mounted) {
      return;
    }
    final request = ++_loadRequest;
    final folder = widget.folder;
    await LocalLibraryManager().ensureLoaded();
    if (!mounted || request != _loadRequest || folder != widget.folder) return;
    final comics = LocalFavoritesManager().getAllComics(folder);
    final readingHistoryById = await _loadFavoriteReadingHistory(comics);
    if (!mounted || request != _loadRequest || folder != widget.folder) return;
    LocalFavoriteTile.clearDisplayCaches();
    // 刷新/删除/筛选后列表里已不存在的条目，其下载会话与队列通知必须一起清理：
    // 否则通知会指向一个定位不到的旧条目（点击只弹轻提示、永远不闪）。
    final presentKeys = <String>{
      for (final comic in comics) '${comic.type.key}:${comic.target}',
    };
    for (final selection in _batchDownloadSession.selections) {
      if (!presentKeys.contains(selection.key)) {
        _batchDownloadSession.remove(selection.key);
      }
    }
    setState(() {
      _comics = comics;
      _readingHistoryById = readingHistoryById;
      _loading = false;
      widget.selectedComics.removeWhere((comic) => !_comics.contains(comic));
      _selecting = widget.selectedComics.isNotEmpty;
    });
  }

  int get _selectedNum => widget.selectedComics.length;

  void _enterDownloadSelectionMode(FavoriteItem comic) {
    setState(() {
      _selecting = true;
      widget.selectedComics
        ..clear()
        ..add(comic);
    });
    _prepareLocalBatchComic(comic);
  }

  bool _toggleDownloadSelection(FavoriteItem comic) {
    if (!_selecting) return false;
    if (_batchDownloadBusy) return true;
    final key = '${comic.type.key}:${comic.target}';
    if (widget.selectedComics.contains(comic)) {
      _batchDownloadSession.remove(key);
      setState(() => widget.selectedComics.remove(comic));
      return true;
    }
    setState(() => widget.selectedComics.add(comic));
    _prepareLocalBatchComic(comic);
    return true;
  }

  bool _isBatchPageCurrent(String folder) =>
      mounted &&
      _selecting &&
      folder == widget.folder &&
      TickerMode.valuesOf(context).enabled &&
      (ModalRoute.of(context)?.isCurrent ?? true);

  void _prepareLocalBatchComic(FavoriteItem comic) {
    final key = '${comic.type.key}:${comic.target}';
    final folder = widget.folder;
    _batchDownloadSession.select(
      key: key,
      title: comic.name,
      prepare: (isCurrent) async {
        try {
          if (!isCurrent() || !_isBatchPageCurrent(folder)) return null;
          final localPlan = await _loadLocalFavoriteBatchDownloadPlan(comic);
          if (!isCurrent() || !_isBatchPageCurrent(folder)) return null;

          final source = ComicSource.find(localPlan.sourceKey);
          if (source == null ||
              !source.isEnabled ||
              (source.requiresLogin && !source.isLoggedIn)) {
            throw const _LocalFavoriteBatchDownloadSkip('来源已停用，无法下载');
          }
          final sourceGeneration = source.onlineGeneration;
          final sourceToken = source.data['token'];
          bool sourceIsCurrent() =>
              isCurrent() &&
              _isBatchPageCurrent(folder) &&
              identical(ComicSource.find(source.key), source) &&
              source.onlineGeneration == sourceGeneration &&
              source.isEnabled &&
              (!source.requiresLogin || source.isLoggedIn) &&
              source.data['token'] == sourceToken;

          return BatchDownloadPlan(
            key: key,
            title: localPlan.title,
            selectForEnqueue: (pickerContext, isEntryCurrent) async {
              if (!pickerContext.mounted ||
                  !sourceIsCurrent() ||
                  !isEntryCurrent()) {
                return null;
              }

              late final List<int> chapterIndexes;
              if (localPlan.chapterNames.length > 1) {
                final selectedIndexes =
                    await showOnlineChapterDownloadSelectionDeferred(
                  pickerContext,
                  title: localPlan.title,
                  chapterNames: localPlan.chapterNames,
                  sourceKey: localPlan.sourceKey,
                  candidateIds: localPlan.candidateIds,
                );
                if (!pickerContext.mounted ||
                    !sourceIsCurrent() ||
                    !isEntryCurrent()) {
                  return null;
                }
                if (selectedIndexes == null) return null;
                if (selectedIndexes.isEmpty) {
                  OpenFavoriteComicHelper.notify('未选择可下载章节');
                  return null;
                }
                chapterIndexes = selectedIndexes;
              } else if (localPlan.chapterNames.length == 1 &&
                  (localPlan.sourceKey == 'picacg' ||
                      localPlan.sourceKey == 'jm' ||
                      localPlan.sourceKey == 'komiic')) {
                final manager = OnlineDownloadManager.instance;
                var managerVersion = manager.version.value;
                var statuses = await manager.chapterStatuses(
                  sourceKey: localPlan.sourceKey,
                  candidateIds: localPlan.candidateIds,
                  chapterCount: 1,
                );
                if (!pickerContext.mounted ||
                    !sourceIsCurrent() ||
                    !isEntryCurrent()) {
                  return null;
                }
                if (manager.version.value != managerVersion) {
                  managerVersion = manager.version.value;
                  statuses = await manager.chapterStatuses(
                    sourceKey: localPlan.sourceKey,
                    candidateIds: localPlan.candidateIds,
                    chapterCount: 1,
                  );
                  if (!pickerContext.mounted ||
                      !sourceIsCurrent() ||
                      !isEntryCurrent()) {
                    return null;
                  }
                }
                if (statuses.containsKey(0)) {
                  OpenFavoriteComicHelper.notify('该章节已下载或排队，已跳过');
                  return null;
                }
                chapterIndexes = const [0];
              } else {
                if (localPlan.candidateIds
                    .any(OnlineDownloadManager.instance.isDownloading)) {
                  OpenFavoriteComicHelper.notify('该作品已在下载队列，已跳过');
                  return null;
                }
                chapterIndexes = const [0];
              }

              if (!pickerContext.mounted ||
                  !sourceIsCurrent() ||
                  !isEntryCurrent()) {
                return null;
              }
              return BatchDownloadEntry(
                key: key,
                title: localPlan.title,
                enqueue: () => localPlan.enqueue(chapterIndexes),
              );
            },
          );
        } catch (_) {
          // 53 号计划 C1/C6-4：准备失败由桥接层投影为常驻异常项（带条目标题
          // 与原因），页面不再重复弹旧 Overlay 提示。
          rethrow;
        }
      },
    );
  }

  void _exitSelectMode() {
    // **下载准备中也允许退出多选**（2026-11-29 用户实机反馈）：此前 busy 时直接
    // `return`，配合工具栏置灰，读起来像「取消按钮坏了 / 页面卡死」。
    //
    // 这里安全的原因：`cancel()` 只清会话自己的条目 / 准备队列并作废 generation，
    // 不动正在执行的 `enqueueAll` 批次（它持有的是快照副本，`_submitting` 由它
    // 自己的 finally 复位）；已入队的下载任务本来就在下载管理器里，不受影响。
    _batchDownloadSession.cancel();
    setState(() {
      _selecting = false;
      widget.selectedComics.clear();
    });
  }

  Future<void> _downloadSelectedComics() async {
    if (_batchDownloadBusy ||
        widget.selectedComics.isEmpty ||
        _batchDownloadSession.selectedCount == 0) {
      return;
    }
    final session = _batchDownloadSession;
    setState(() => _batchDownloadBusy = true);

    try {
      final results = await session.enqueueAll(context: context);
      final succeeded = results.where((result) => result.succeeded).toList();
      if (!mounted) return;
      final succeededKeys = succeeded.map((result) => result.entry.key).toSet();
      setState(() {
        widget.selectedComics.removeWhere((comic) =>
            succeededKeys.contains('${comic.type.key}:${comic.target}'));
        if (!session.isActive && widget.selectedComics.isEmpty) {
          _selecting = false;
        }
      });
      // 53 号计划 C1/C6-5：提交汇总不再走旧 Overlay；逐条完成/失败由
      // `BatchDownloadOperationQueueBinding` 投影（失败项常驻，成功项 2s 退场）。
    } finally {
      if (mounted) setState(() => _batchDownloadBusy = false);
    }
  }

  void _refreshAfterDelete(FavoriteItem comic) {
    if (!mounted) return;
    LocalFavoriteTile.clearDisplayCaches();
    // 单条删除也要退出该条的下载选择会话：否则队列里会残留指向已消失条目的
    // 通知（点击定位必然落空）。整批删除/换夹走 `cancel()` 覆盖。
    _batchDownloadSession.remove('${comic.type.key}:${comic.target}');
    setState(() {
      _comics = LocalFavoritesManager().getAllComics(widget.folder);
    });
    widget.selectedComics.remove(comic);
  }

  Future<void> _removeSelected() async {
    final toRemove = List<FavoriteItem>.from(widget.selectedComics);
    if (toRemove.isEmpty) {
      return;
    }
    _batchDownloadSession.cancel();
    final failures = <FavoriteItem>[];
    for (final comic in toRemove) {
      try {
        await LocalFavoritesManager().deleteComic(widget.folder, comic);
      } catch (_) {
        failures.add(comic);
      }
    }
    if (!mounted) return;
    LocalFavoriteTile.clearDisplayCaches();
    setState(() {
      _comics = LocalFavoritesManager().getAllComics(widget.folder);
      widget.selectedComics.clear();
      _selecting = false;
    });
    if (failures.isNotEmpty) {
      OpenFavoriteComicHelper.notify(
        '有 ${failures.length} 部漫画未能取消收藏，请重试',
        status: OperationFeedbackStatus.partial,
      );
    }
  }

  void _showRemoveSelectedDialog() {
    if (_selectedNum == 0) {
      return;
    }
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除'.tl),
        content: Text(
            '确定要删除选中的 @num 部漫画吗？'.tlParams({'num': _selectedNum.toString()})),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('取消'.tl),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              unawaited(_removeSelected());
            },
            child: Text('删除'.tl),
          ),
        ],
      ),
    );
  }

  /// 更新选中的条目（长按多选后的入口，复用「更新卡片信息」的同一套流程）。
  Future<void> _updateSelectedComics() async {
    if (_selectedNum == 0) return;
    _batchDownloadSession.cancel();
    final report = await showDialog<LocalFavoriteUpdateReport>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: LocalFavoriteUpdateDialog(
          folder: widget.folder,
          comics: List<FavoriteItem>.of(widget.selectedComics),
        ),
      ),
    );
    if (!mounted) return;
    if (report != null) {
      _showLocalFavoriteFeedback(
        context,
        buildLocalFavoriteUpdateSummary(report).tl,
        status: report.failed > 0
            ? OperationFeedbackStatus.failed
            : OperationFeedbackStatus.success,
      );
    }
    // 已更新条目要立即显示新值；同时退出多选（更新完成即这项操作结束）。
    setState(() {
      _comics = LocalFavoritesManager().getAllComics(widget.folder);
      widget.selectedComics.clear();
      _selecting = false;
    });
  }

  /// 26 号计划 C4：把当前多选的本地收藏导出成清单。
  ///
  /// 先快照 `widget.selectedComics` 再 `await`（准备期间列表可能变化）；
  /// `_selectedNum == 0` 时菜单项本就被禁用；导出**不退出**多选。
  ///
  /// 53 号计划 C6-12：导出前置只包一层聚合任务（等待→完成/失败常驻），
  /// 不接管导出页内部进度/复制/分享；失败原因经轻提示展示。
  Future<void> _exportSelectedManifest() async {
    final items = List<FavoriteItem>.of(widget.selectedComics);
    if (items.isEmpty) return;
    final taskId = _operationQueue.begin(text: '正在准备导出清单…');
    try {
      final requests = await buildLocalFavoriteExportRequests(
        items,
        translateTag: translateFavoriteTag,
      );
      final prefs = await readDownloadExportPreferences();
      if (!mounted) {
        _operationQueue.dismiss(taskId);
        return;
      }
      _operationQueue.complete(taskId, text: '导出清单已准备');
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => DownloadExportFieldConfigPage(
          requests: requests,
          initialFields: prefs.defaultFields,
          style: prefs.style,
        ),
      ));
    } catch (error) {
      _operationQueue.fail(taskId, text: '导出清单准备失败', detail: '$error');
    }
  }

  /// 点击队列条目：先弹轻提示（失败带原因），再做页内定位 + 呼吸闪烁。
  ///
  /// 轻提示与定位都只是增强体验：定位失败（条目已不在当前列表/换夹）不弹错、
  /// 不改变选中态；胶囊内没有按钮，重试 = 取消选中再重新选中。
  void _handleQueueTaskTap(OperationQueueTask task) {
    final detail = task.detail;
    _queueToast.show(
      detail == null || detail.isEmpty ? task.text : '${task.text} · $detail',
      task.status,
    );
    final key = task.targetKey;
    if (key == null) return;
    unawaited(_revealBatchItem(key));
  }

  /// 把会话 key 定位到本地收藏网格的条目（53 号计划 D3）。
  ///
  /// 本地收藏是**定高网格**：`_comics` 反查 index，按 delegate 的
  /// `resolveMetrics` 算「行号 × 行高 + GridView 顶部 padding 4」的精确偏移；
  /// 无论是否确认构建都 `flash`——2.4s 窗口内目标一旦构建仍可起播。
  Future<bool> _revealBatchItem(String sessionKey) async {
    if (!mounted) return false;
    final index = _comics.indexWhere(
        (comic) => '${comic.type.key}:${comic.target}' == sessionKey);
    if (index < 0) return false;
    final crossAxisExtent = _gridCrossAxisExtent ??
        (MediaQuery.sizeOf(context).width - 8);
    final metrics =
        _localFavoriteGridDelegate().resolveMetrics(crossAxisExtent);
    final row = index ~/ metrics.crossAxisCount;
    final exactOffset = 4.0 + row * metrics.mainAxisStride;
    final revealed = await revealLazyItem(
      controller: _scrollController,
      index: index,
      itemCount: _comics.length,
      exactOffset: exactOffset,
      targetKey: sessionKey,
      isVisible: () => _queueTargetKeys.isBuilt(sessionKey),
      contextOf: () => _queueTargetKeys.contextFor(sessionKey),
    );
    _queueHighlight.flash(sessionKey);
    return revealed;
  }

  /// 把选中的漫画放进目标收藏夹（`move` 决定写完后是否从本夹删掉）。
  ///
  /// ## 两条路径
  ///
  /// - **复制（`move: false`）**：目标夹**可多选**。面板逐夹串行写入并带回每夹的
  ///   真实结果，这里只把结果汇总成一条提示（`buildLocalFolderCopySummary`），
  ///   没有"从来源夹删除"这一步。
  /// - **移动（`move: true`）**：**只能单选**（一本漫画同时"移"到多个夹语义矛盾）。
  ///   写入仍由面板完成，这里负责"先加后删"的删除后置步骤。
  ///
  /// ## 为什么"先加后删"
  ///
  /// 数据层的 `addComicsToFolders` 逐关系提交并且会分块让出事件循环，**不是**一个
  /// 事务。若先删后加，中途失败就会出现"两边都没有"——数据真丢了。
  /// 先加后删的最坏情况是"两边都有"：用户看得见、能再删一次，不会丢。
  /// 而且删除只对**真的进了目标夹**的那些关系做：`failedRelations` 对应的漫画
  /// 留在原夹，不会有"移动了一半"的静默丢失。
  ///
  /// 删除逐条 await（`deleteComic` 是持久完成 Future），失败计数后汇总提示。
  Future<void> _placeSelectedTo({required bool move}) async {
    final selected = List<FavoriteItem>.of(widget.selectedComics);
    if (selected.isEmpty || _placing) return;
    final manager = LocalFavoritesManager();
    // `multiSelect` 只对**复制**开：一份内容进多个夹是自然语义；移动把一本漫画
    // 同时"移"到多个夹语义矛盾，所以移动保持单选，后续删除逻辑也仍是单目标判据。
    final outcome = await showLocalFolderCopySheet(
      context,
      sourceFolder: widget.folder,
      comics: selected,
      verb: move ? '移动' : '复制',
      multiSelect: !move,
    );
    if (outcome == null || !mounted) return;
    _batchDownloadSession.cancel();
    if (!move) {
      // 复制：写入已经由面板完成（多目标时逐夹串行 + 失败隔离），这里只汇总提示
      // —— 没有"从来源夹删掉"这一步，所以与下面的移动分支完全分开。
      setState(() {
        _placing = false;
        _comics = LocalFavoritesManager().getAllComics(widget.folder);
        widget.selectedComics.clear();
        _selecting = false;
      });
      LocalFavoriteTile.clearDisplayCaches();
      final copyFailed = outcome.targetFailures.isNotEmpty ||
          outcome.results.values.any((result) => result.failedRelations > 0);
      OpenFavoriteComicHelper.notify(
        buildLocalFolderCopySummary(outcome),
        status: copyFailed
            ? OperationFeedbackStatus.failed
            : OperationFeedbackStatus.success,
      );
      return;
    }

    // ── 移动：单选目标，先加后删 ──────────────────────────────────────────
    final target = outcome.target;
    final result = outcome.result;
    var removed = 0;
    var removeFailed = 0;
    // 只删"确实进了目标夹"的那些。判据是**逐关系结果**，不是自己重算身份：
    // `LocalFavoriteRelationResult.status` 已经把 added / alreadyPresent /
    // failed 分好了，用它最准（`comicIdentity` 的规范化口径属数据层私有）。
    final landed = <LocalFavoriteRelationResult>[
      for (final relation in result.relations)
        if (relation.status != LocalFavoriteAddStatus.failed) relation,
    ];
    final landedKeys = <String>{
      for (final relation in landed)
        '${relation.target}|${relation.type.key}',
    };
    setState(() => _placing = true);
    for (final comic in outcome.comics) {
      // 目标夹里没有它（失败）→ 留在原夹，绝不删。
      if (!landedKeys.contains('${comic.target}|${comic.type.key}')) continue;
      try {
        await manager.deleteComic(widget.folder, comic);
        removed++;
      } catch (_) {
        removeFailed++;
      }
    }
    if (!mounted) return;
    setState(() {
      _placing = false;
      _comics = LocalFavoritesManager().getAllComics(widget.folder);
      widget.selectedComics.clear();
      _selecting = false;
    });
    LocalFavoriteTile.clearDisplayCaches();
    if (result.failedRelations > 0) {
      OpenFavoriteComicHelper.notify(
        '有 ${result.failedRelations} 本移动到「$target」失败，请重试',
        status: OperationFeedbackStatus.failed,
      );
    } else if (removeFailed > 0) {
      OpenFavoriteComicHelper.notify(
        '已移动 ${result.addedRelations + result.alreadyPresentRelations} 本到'
        '「$target」，但有 $removeFailed 本未能从本夹移除，请重试',
        status: OperationFeedbackStatus.partial,
      );
    } else if (result.alreadyPresentRelations > 0 &&
        result.addedRelations == 0) {
      OpenFavoriteComicHelper.notify(
        '「$target」中已有这 ${result.alreadyPresentRelations} 本，已从本夹移除',
      );
    } else {
      OpenFavoriteComicHelper.notify(
        '已移动 ${result.addedRelations} 本到「$target」'
        '${removed > 0 ? '，并从本夹移除 $removed 本' : ''}',
      );
    }
  }

  Widget _buildSelectionBar() {
    return AnimatedBuilder(
      animation: _batchDownloadSession,
      builder: (context, _) {
        if (!_selecting) return const SizedBox.shrink();
        return Material(
          color: Theme.of(context).colorScheme.primaryContainer,
          // 高度**不写死**：`Row` 里 5 个操作按钮（关闭 + 移动 + 复制 + 更多 + 删除）
          // 各 48 dp = 240 dp，320 dp 窄屏仍放得下，剩下的宽度
          // 由 `Expanded` 里的计数文字吃（`maxLines: 1` + 省略号），因此不会溢出。
          // 一旦将来再加按钮，请改成 `Wrap`（参考 `favorite_group_pager`
          // 的 `_buildSelectionBar`），不要靠压缩字号硬塞。
          //
          // **下载准备/排队中不禁用任何操作**（2026-11-29 用户实机反馈）：
          // 此前这套工具栏在多选下载的 `enqueueAll` 期间把「取消 / 移动 / 复制 /
          // 下载选中 / 更新信息 / 导出清单 / 删除」全部置灰——下载只是个后台任务，
          // 却把同页所有本地收藏操作一起锁死，用户读成「整个页面坏了」。
          // 现在 UI 一律可点：重复点「下载选中」由 `_downloadSelectedComics` 内部
          // 的 `_batchDownloadBusy` 早退兜住（点了没反应，但不再装作功能不可用）；
          // 其余操作本来就与该会话无关，不需要任何门禁。
          child: Row(
            children: [
              IconButton(
                tooltip: '取消'.tl,
                onPressed: _exitSelectMode,
                icon: const Icon(Icons.close),
              ),
              Expanded(
                child: Text(
                  '已选择 @num 个项目'.tlParams({'num': _selectedNum.toString()}),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                tooltip: '移动到收藏夹'.tl,
                onPressed: _selectedNum == 0 || _placing
                    ? null
                    : () => _placeSelectedTo(move: true),
                icon: const Icon(Icons.drive_file_move_outline),
              ),
              IconButton(
                tooltip: '复制到收藏夹'.tl,
                onPressed: _selectedNum == 0 || _placing
                    ? null
                    : () => _placeSelectedTo(move: false),
                icon: const Icon(Icons.copy_all_outlined),
              ),
              IconButton(
                key: _moreActionsAnchorKey,
                tooltip: '更多操作'.tl,
                onPressed: _showMoreActionsPanel,
                icon: const Icon(Icons.more_horiz),
              ),
              IconButton(
                tooltip: '删除选中'.tl,
                onPressed: _selectedNum == 0 ? null : _showRemoveSelectedDialog,
                icon: const Icon(Icons.delete_forever_outlined),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 弹出「更多操作」卡片面板。
  ///
  /// 为什么不再用 `PopupMenuButton`：本项目的多选/档位操作在引导页主题弹窗、
  /// 回收站与图集页的档位面板里已经是同一套「圆角 18 / 宽 280 的卡片面板」
  /// （`components/library_view_selector.dart`），只有这里还是系统尖角下拉菜单
  /// —— 同一件事两套视觉，用户点名要求统一。
  ///
  /// 为什么是命令菜单（[showLibraryCommandMenu]）而不是 [showLibraryViewSelector]：
  /// 后者是**单选器**形态（`selected` 必填、当前档铺 `secondaryContainer` 并打
  /// 勾），而本面板是一次性命令菜单、没有「当前选中项」；两者共用同一套外壳、
  /// 行渲染与锚点定位，只是语义不混。
  ///
  /// 为什么改走 `showMenu` 锚点路径，而不是早先自建的透明 `Dialog`：`Dialog` 只有
  /// `alignment` + `insetPadding`，水平方向只能贴屏幕边（`Alignment.topRight` +
  /// 固定 right inset = 面板永远在屏幕右上角）。本工具条里「更多」不在最右
  /// （右边还有「删除」按钮），所以旧实现的面板与按钮横向错开一大截（用户
  /// 2026-11-30 真机截图反馈）。现在把按钮 `GlobalKey` 的 context 交给
  /// [showLibraryCommandMenu]：面板顶边贴按钮底边 +4、右边缘对齐按钮右边缘，
  /// 靠近屏幕边缘时由 `showMenu` 夹进安全区。
  ///
  /// 三项的 `enabled` 条件与改版前的菜单逐条一致（见下方 `entries`）：工具栏本身
  /// 始终可点，依赖「作品详细信息」的下载/导出两项在准备未完成时置灰。
  Future<void> _showMoreActionsPanel() async {
    final entries = <LibraryViewSelectorEntry<_LocalFavoriteSelectionAction>>[
      LibraryViewSelectorEntry(
        value: _LocalFavoriteSelectionAction.download,
        label: '下载选中',
        icon: Icons.download_outlined,
        // 只有「需要作品详细信息」的操作才受准备状态约束（用户 2026-11-29 澄清：
        // 某本还没准备好时，该灰的是下载选中 / 导出清单这类依赖详情的操作，而
        // 不是整条工具栏）。`isPreparing` = 任意一项还在拉作品信息，此时入队或
        // 导出会缺数据，置灰并等它准备完。
        enabled: _batchDownloadSession.selectedCount > 0 &&
            !_batchDownloadSession.isPreparing,
      ),
      LibraryViewSelectorEntry(
        value: _LocalFavoriteSelectionAction.update,
        label: '更新信息',
        icon: Icons.cloud_sync_outlined,
        enabled: _selectedNum > 0,
      ),
      // 26 号计划 C3：导出清单入口（只做面板行，不加工具栏按钮——该栏 5 个
      // 48dp 按钮已接近窄屏上限，见 `_buildSelectionBar`）。
      //
      // 导出清单要读每本的完整作品信息（标题/作者/标签/来源），所以和「下载选中」
      // 同一口径：有项还在准备时置灰。
      LibraryViewSelectorEntry(
        value: _LocalFavoriteSelectionAction.exportManifest,
        label: '导出清单',
        icon: Icons.assignment_outlined,
        enabled: _selectedNum > 0 && !_batchDownloadSession.isPreparing,
      ),
    ];

    // 面板宽度按内容实测（2026-11-30 用户真机反馈：固定 280 对三个四字命令太宽，
    // 原话「宽度减少一半」）。140 放不下四字标签——行固定件 112 已占掉大半，只剩
    // 28，连两个字都勉强；所以取「能放下四字 + 呼吸」的实测值：默认字号下
    // 4 字标签 56 + 固定件 112 + 呼吸 8 = 176（约 280 的 63%，再窄就要折行）。
    // 走与档位面板同一条公共算式，字号/翻译变化时面板会跟着长，不会挤坏文字。
    final panelWidth = libraryViewSelectorPanelWidthForLabels(
      context: context,
      title: '更多操作',
      labels: <String>[for (final entry in entries) entry.label],
    );

    // 锚点必须是「更多」按钮自己：工具条不在页顶、按钮也不在屏幕最右，所以
    // 垂直与水平都不能用固定值。`GlobalKey` 挂在工具栏那颗 IconButton 上，
    // 点击时 `currentContext` 就是它的 `BuildContext`（非空：本方法只能由这颗
    // 按钮触发，为空说明按钮已被卸载，此时没有可贴的位置）。
    final anchorContext = _moreActionsAnchorKey.currentContext;
    if (anchorContext == null) {
      return;
    }
    final action = await showLibraryCommandMenu<_LocalFavoriteSelectionAction>(
      context: context,
      anchorContext: anchorContext,
      title: '更多操作',
      entries: entries,
      panelWidth: panelWidth,
    );
    if (!mounted || action == null) return;
    _runMoreActionsPanelAction(action);
  }

  /// 执行「更多操作」面板里选中的命令。
  ///
  /// 顺序是硬约束：面板先 `pop`（`showLibraryCommandMenu` 返回）再执行——
  /// `_exportSelectedManifest` 会 push 导出字段配置页，若面板还开着，被关掉的
  /// 可能是新页面而不是面板。
  ///
  /// 三个命令都是「发起后台任务」语义（不阻塞 UI），与改版前的
  /// `PopupMenuButton.onSelected` 一致；`unawaited` 只是把"故意不等待"写明。
  void _runMoreActionsPanelAction(_LocalFavoriteSelectionAction action) {
    switch (action) {
      case _LocalFavoriteSelectionAction.download:
        unawaited(_downloadSelectedComics());
        break;
      case _LocalFavoriteSelectionAction.update:
        unawaited(_updateSelectedComics());
        break;
      case _LocalFavoriteSelectionAction.exportManifest:
        unawaited(_exportSelectedManifest());
        break;
    }
  }

  Widget _buildGrid() {
    return CoverMotionPageHost(
      itemScopeKey: Object.hash(
        widget.folder,
        Object.hashAll(
            _comics.map((comic) => '${comic.type.key}:${comic.target}')),
      ),
      child: DesktopScrollbarDragBehavior(
        child: Scrollbar(
          controller: _scrollController,
          interactive: true,
          child: LayoutBuilder(
            builder: (context, constraints) {
              // `resolveMetrics` 需要的是 GridView **内部 sliver** 的交叉轴宽度：
              // GridView 自己的左右各 4dp padding 会从这个宽度里扣掉。
              final extent = constraints.maxWidth - 8;
              _gridCrossAxisExtent = extent > 0 ? extent : 0;
              return GridView.builder(
                key: PageStorageKey(('local-favorites', widget.folder)),
                controller: _scrollController,
                physics: const ClampingScrollPhysics(),
                gridDelegate: _localFavoriteGridDelegate(),
                itemCount: _comics.length,
                padding: const EdgeInsets.only(
                    bottom: 80, left: 4, right: 4, top: 4),
                itemBuilder: (context, index) {
                  final comic = _comics[index];
                  final targetKey = '${comic.type.key}:${comic.target}';
                  final selected = widget.selectedComics.contains(comic);
                  final tile = LocalFavoriteTile(
                    detailEntries: _comics,
                    key: ValueKey('${comic.type.key}_${comic.target}'),
                    comic: comic,
                    folderName: widget.folder,
                    onDelete: () => _refreshAfterDelete(comic),
                    readingHistoryOverride:
                        _readingHistoryById[comic.toDownloadId()],
                    readingHistoryResolved: true,
                    enableLongPressed: true,
                    onBatchDownload: () => _enterDownloadSelectionMode(comic),
                    onTap: () {
                      if (_selecting) {
                        return _toggleDownloadSelection(comic);
                      }
                      return widget.onClick?.call(comic) ?? false;
                    },
                    onLongPressed: () {
                      if (_selecting) {
                        _toggleDownloadSelection(comic);
                      } else {
                        _enterDownloadSelectionMode(comic);
                      }
                      widget.onLongPressed?.call(comic);
                    },
                  );
                  if (!_selecting) {
                    widget.onRegisterMenu?.call(comic, tile.openMenu);
                  }

                  // 065：抽成 `ComicSelectionFrame`（与已下载/管理器同一套配方）。
                  // 53 号计划 C1/D3：高亮层包在选中框**内部**、卡片外层
                  // （frame → highlight → tile），零几何变化；GlobalKey 必须
                  // 真正挂进 item 树，否则 `isBuilt` 恒 false、屏外定位落空。
                  return ComicSelectionFrame(
                    selected: selected,
                    radius: 12,
                    child: OperationQueueItemHighlight(
                      key: _queueTargetKeys.keyFor(targetKey),
                      controller: _queueHighlight,
                      targetKey: targetKey,
                      radius: 12,
                      inset: EdgeInsets.zero,
                      child: tile,
                    ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    late final Widget content;
    if (_loading) {
      content = const Center(child: CircularProgressIndicator());
    } else if (_comics.isEmpty) {
      content = Center(child: Text('这里什么都没有'.tl));
    } else {
      content = Column(
        children: [
          _buildSelectionBar(),
          Expanded(child: _buildGrid()),
        ],
      );
    }

    // 53 号计划 C1：用通用操作任务队列替换旧的 `BatchDownloadFeedbackBinding`
    // （旧组件只按「准备中/提交中」出整批 Overlay 提示，无法逐条定位）。
    // 本页多选栏在**顶部**、页面自身无底部操作栏；宿主铺满内容区，
    // 按「底部安全区 + 24dp」定位（§7 C1 / §9-18），不写死 92。
    return BatchDownloadOperationQueueBinding(
      session: _batchDownloadSession,
      queue: _operationQueue,
      child: OperationQueueFeedbackHostFromApp(
        controller: _operationQueue,
        toastController: _queueToast,
        bottomOffset: 24,
        includeSafeArea: true,
        avoidViewInsets: true,
        onTapTask: _handleQueueTaskTap,
        child: content,
      ),
    );
  }
}

// ============================================================
// LocalFavoritesFolder — matches PicaComic's LocalFavoritesFolder
// ============================================================

class LocalFavoritesFolder extends StatefulWidget {
  final String folderName;
  const LocalFavoritesFolder({super.key, required this.folderName});

  @override
  State<LocalFavoritesFolder> createState() => _LocalFavoritesFolderState();
}

enum _SortMode { name, author, time }

class _LocalFavoritesFolderState extends State<LocalFavoritesFolder> {
  final _favManager = LocalFavoritesManager();
  final _scrollController = ScrollController();
  List<FavoriteItem> _comics = [];
  Map<String, History> _readingHistoryById = const <String, History>{};
  bool _loading = true;
  bool _orderDirty = false;
  Future<bool>? _orderSaveInFlight;
  bool _handlingBack = false;
  bool _selecting = false;
  var _selected = <bool>[];
  _SortMode _sortMode = _SortMode.time;

  @override
  void initState() {
    super.initState();
    OpenFavoriteComicHelper.bindFeedbackContext(context);
    App.localDataVersion.addListener(_handleLocalDataRefresh);
    _loadComics();
  }

  @override
  void dispose() {
    OpenFavoriteComicHelper.clearFeedbackContext(context);
    App.localDataVersion.removeListener(_handleLocalDataRefresh);
    // 排序保存**不放在 dispose 里**：页面已销毁时既无法 await 持久完成，
    // 也无法提示失败，用户会以为已保存。改为离开页面时显式保存（见 build 的
    // PopScope），dispose 只做资源释放。
    _scrollController.dispose();
    super.dispose();
  }

  /// 把用户拖出的顺序写回（仅在有改动时）。
  ///
  /// 返回 true 表示已保存或本来就没有改动。失败时保留页面，让用户看到原因。
  Future<bool> _saveOrderIfNeeded() {
    if (!_orderDirty) return Future.value(true);
    final inFlight = _orderSaveInFlight;
    if (inFlight != null) return inFlight;
    final save = _persistOrder();
    _orderSaveInFlight = save;
    return save.whenComplete(() {
      if (identical(_orderSaveInFlight, save)) _orderSaveInFlight = null;
    });
  }

  Future<bool> _persistOrder() async {
    final order = List<FavoriteItem>.of(_comics);
    try {
      await _favManager.reorder(order, widget.folderName);
      _orderDirty = false;
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('排序保存失败：$e')),
        );
      }
      return false;
    }
  }

  Future<void> _handleBack() async {
    // 返回键优先级：**多选中 > 正常退出**。
    //
    // 用户原话「选中状态下返回一次应该是退出多选状态」：多选态下按一次返回只
    // 退出多选（`_exitSelectMode` 就是顶栏 ✕ 那个动作），页面**不 pop**；
    // 再按一次才走下面的保存并退出。
    //
    // 放在 `_handlingBack` 单飞闸**之前**：退多选是纯本地状态变更、不涉及
    // 持久化，不该被"保存中"卡住，也不该占用这个闸（否则退多选会顺带把
    // 后续真返回锁在 `_handlingBack = true` 上）。
    if (_selecting) {
      _exitSelectMode();
      return;
    }
    if (_handlingBack) return;
    _handlingBack = true;
    if (!await _saveOrderIfNeeded()) {
      _handlingBack = false;
      return;
    }
    if (!mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) {
      _handlingBack = false;
      return;
    }
    Navigator.of(context).pop();
  }

  void _handleLocalDataRefresh() {
    _loadComics();
  }

  Future<void> _loadComics() async {
    await _favManager.init();
    final localLibraryManager = LocalLibraryManager();
    if (await localLibraryManager.shouldUseDirectCurrentDownloadManager()) {
      await DownloadManager().init();
    }
    await localLibraryManager.ensureLoaded();
    final comics = _favManager.getAllComics(widget.folderName);
    _applySort(comics);
    final readingHistoryById = await _loadFavoriteReadingHistory(comics);
    if (!mounted) return;
    LocalFavoriteTile.clearDisplayCaches();
    setState(() {
      _comics = comics;
      _readingHistoryById = readingHistoryById;
      _loading = false;
      if (_selecting) {
        _selected = List.filled(comics.length, false);
        _selecting = false;
      }
    });
  }

  int get _selectedNum => _selected.where((e) => e).length;

  void _enterSelectMode(int index) {
    setState(() {
      _selecting = true;
      _selected = List.filled(_comics.length, false);
      if (index >= 0 && index < _selected.length) {
        _selected[index] = true;
      }
    });
  }

  void _toggleSelected(int index) {
    if (!_selecting || index < 0 || index >= _selected.length) {
      return;
    }
    setState(() {
      _selected[index] = !_selected[index];
      if (!_selected.any((e) => e)) {
        _selecting = false;
        _selected = [];
      }
    });
  }

  void _exitSelectMode() {
    setState(() {
      _selecting = false;
      _selected = [];
    });
  }

  void _showRemoveSelectedDialog() {
    if (_selectedNum == 0) {
      return;
    }
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除'.tl),
        content: Text(
            '确定要删除选中的 @num 部漫画吗？'.tlParams({'num': _selectedNum.toString()})),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('取消'.tl),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              unawaited(_removeSelected());
            },
            child: Text('删除'.tl),
          ),
        ],
      ),
    );
  }

  void _applySort(List<FavoriteItem> comics) {
    switch (_sortMode) {
      case _SortMode.name:
        comics.sort((a, b) => a.name.compareTo(b.name));
      case _SortMode.author:
        comics.sort((a, b) => a.author.compareTo(b.author));
      case _SortMode.time:
        break; // keep DB order (time-descending)
    }
  }

  Future<void> _removeSelected() async {
    final toRemove = <FavoriteItem>[];
    for (var i = 0; i < _comics.length && i < _selected.length; i++) {
      if (_selected[i]) toRemove.add(_comics[i]);
    }
    if (toRemove.isEmpty) {
      return;
    }
    var failed = 0;
    for (final comic in toRemove) {
      try {
        await _favManager.deleteComic(widget.folderName, comic);
      } catch (_) {
        failed++;
      }
    }
    if (!mounted) return;
    _orderDirty = true;
    await _loadComics();
    if (!mounted) return;
    setState(() {
      _selecting = false;
      _selected = [];
    });
    if (failed > 0) {
      OpenFavoriteComicHelper.notify(
        '有 $failed 部漫画未能取消收藏，请重试',
        status: OperationFeedbackStatus.partial,
      );
    }
  }

  void _toggleSelectMode() {
    setState(() {
      _selecting = !_selecting;
      if (!_selecting) {
        _selected = [];
      } else {
        _selected = List.filled(_comics.length, false);
      }
    });
  }

  void _onDeleteOne() {
    if (!mounted) return;
    LocalFavoriteTile.clearDisplayCaches();
    setState(() {
      _comics = _favManager.getAllComics(widget.folderName);
      _orderDirty = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // 显式返回与系统返回都进入同一个单飞保存流程，避免保存未完成时重复 pop。
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        unawaited(_handleBack());
      },
      child: _buildScaffold(context),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: _selecting
            ? Text('已选择 @num 个项目'.tlParams({'num': _selectedNum.toString()}))
            : Text(widget.folderName),
        leading: _selecting
            ? IconButton(
                onPressed: _exitSelectMode,
                icon: const Icon(Icons.close),
              )
            : IconButton(
                tooltip: '返回'.tl,
                onPressed: () => unawaited(_handleBack()),
                icon: const Icon(Icons.arrow_back),
              ),
        actions: [
          if (_selecting)
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: '删除选中'.tl,
              onPressed: _selectedNum == 0 ? null : _showRemoveSelectedDialog,
            ),
          if (!_selecting)
            PopupMenuButton<_SortMode>(
              icon: const Icon(Icons.sort),
              tooltip: '排序'.tl,
              onSelected: (mode) {
                setState(() => _sortMode = mode);
                _loadComics();
              },
              itemBuilder: (context) => [
                const PopupMenuItem(value: _SortMode.time, child: Text('按时间')),
                const PopupMenuItem(value: _SortMode.name, child: Text('按标题')),
                const PopupMenuItem(
                    value: _SortMode.author, child: Text('按作者')),
              ],
            ),
          if (!_selecting)
            IconButton(
              icon: const Icon(Icons.search),
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const LocalSearchPage(
                      searchType: LocalSearchType.favoritesOnly,
                    ),
                  ),
                );
              },
            ),
        ],
      ),
      floatingActionButton: _comics.isNotEmpty
          ? FloatingActionButton.small(
              heroTag: 'fav_select',
              onPressed: _toggleSelectMode,
              child: Icon(_selecting ? Icons.close : Icons.checklist),
            )
          : null,
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _comics.isEmpty
              ? const Center(child: Text('暂无漫画'))
              : ReorderableBuilder(
                  scrollController: _scrollController,
                  longPressDelay: const Duration(days: 365),
                  enableDraggable: false,
                  onReorder: (reorderFunc) {
                    if (_selecting || _orderSaveInFlight != null) return;
                    setState(() {
                      _orderDirty = true;
                      _comics = reorderFunc(_comics) as List<FavoriteItem>;
                    });
                  },
                  dragChildBoxDecoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    color: Theme.of(context).colorScheme.surfaceContainerHigh,
                  ),
                  builder: (children) {
                    return DesktopScrollbarDragBehavior(
                      child: Scrollbar(
                        controller: _scrollController,
                        interactive: true,
                        child: GridView(
                          controller: _scrollController,
                          physics: const ClampingScrollPhysics(),
                          padding: const EdgeInsets.only(
                              bottom: 80, left: 4, right: 4, top: 4),
                          gridDelegate: _localFavoriteGridDelegate(),
                          children: children,
                        ),
                      ),
                    );
                  },
                  children: List.generate(
                    _comics.length,
                    (index) {
                      final selected =
                          index < _selected.length && _selected[index];
                      return ComicSelectionFrame(
                        // 这个 Key 必须留在最外层 item 上：`ReorderableBuilder`
                        // 把 children 的 key 强转 `ValueKey`
                        // （`reorderable_builder.dart` 的 `_wrapChildren`），
                        // 丢了会运行期 TypeError。
                        key: Key(
                            '${_comics[index].type.key}_${_comics[index].target}'),
                        selected: selected,
                        radius: 12,
                        child: LocalFavoriteTile(
                          detailEntries: _comics,
                          comic: _comics[index],
                          folderName: widget.folderName,
                          onDelete: _onDeleteOne,
                          readingHistoryOverride: _readingHistoryById[
                              _comics[index].toDownloadId()],
                          readingHistoryResolved: true,
                          enableLongPressed: true,
                          onTap: _selecting
                              ? () {
                                  _toggleSelected(index);
                                  return true;
                                }
                              : null,
                          onLongPressed: () => _enterSelectMode(index),
                        ),
                      );
                    },
                  ),
                ),
    );
  }
}

// ============================================================
// Folder management dialogs
// ============================================================

class CreateFolderDialog extends StatefulWidget {
  final ValueChanged<String> onCreated;
  const CreateFolderDialog({super.key, required this.onCreated});

  @override
  State<CreateFolderDialog> createState() => _CreateFolderDialogState();
}

class _CreateFolderDialogState extends State<CreateFolderDialog> {
  final controller = TextEditingController();
  FavoriteFolderCreateTarget _target = FavoriteFolderCreateTarget.current;

  bool get _showTargetSelector =>
      normalizeManagedDataSourceMode(
            appdata.settings[managedDataSourceModeSettingIndex],
          ) ==
          managedDataSourceModeCurrentAndOriginal &&
      LocalFavoritesManager().canCreateInOriginalDatabase;

  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    final name = controller.text.trim();
    if (name.isEmpty || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // 建夹是持久完成 Future：先 await 再关对话框，失败留在原地显示原因。
      //
      // 这里直接调 manager：它的 `createFolder` 已由数据层转成
      // `LocalFavoriteGroupService.instance.createFolder`，binding 由服务建立。
      // 再包一层 bridge 只会多一次转发，不改变语义（也避免重复 create）。
      // `_target` 必须原样保留：它是「新建位置（本应用/原应用）」的用户选择。
      await LocalFavoritesManager().createFolder(name, _target);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString();
      });
      return;
    }
    if (!mounted) return;
    Navigator.pop(context);
    widget.onCreated(name);
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SimpleDialog(
      title: Text('新建文件夹'.tl),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
          child: TextField(
            controller: controller,
            autofocus: true,
            enabled: !_busy,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: '名称'.tl,
              errorText: _error,
            ),
            onSubmitted: (_) => _submit(),
          ),
        ),
        if (_showTargetSelector) ...[
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '新建位置'.tl,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 8),
                AnimatedSegmentedControl<FavoriteFolderCreateTarget>(
                  segments: [
                    AnimatedSegment(
                      value: FavoriteFolderCreateTarget.current,
                      label: '本应用'.tl,
                    ),
                    AnimatedSegment(
                      value: FavoriteFolderCreateTarget.original,
                      label: '原应用'.tl,
                    ),
                  ],
                  selected: _target,
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _target = value),
                  height: 34,
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        Center(
          child: FilledButton(
            onPressed: _busy ? null : _submit,
            child: Text('确定'.tl),
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

class RenameFolderDialog extends StatefulWidget {
  final String oldName;
  final ValueChanged<String> onRenamed;
  const RenameFolderDialog(
      {super.key, required this.oldName, required this.onRenamed});

  @override
  State<RenameFolderDialog> createState() => _RenameFolderDialogState();
}

class _RenameFolderDialogState extends State<RenameFolderDialog> {
  late final _controller = TextEditingController(text: widget.oldName);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _controller.text.trim();
    if (name.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // 改名同样走 manager：它已转发到组服务，由服务同时维护 legacy 表、
      // folder_sync 与组库 binding（只改表名会丢归属并退回默认组）。
      await LocalFavoritesManager().rename(widget.oldName, name);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString();
      });
      return;
    }
    if (!mounted) return;
    Navigator.pop(context);
    widget.onRenamed(name);
  }

  @override
  Widget build(BuildContext context) {
    return SimpleDialog(
      title: Text('重命名'.tl),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
          child: TextField(
            controller: _controller,
            autofocus: true,
            enabled: !_busy,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: '名称'.tl,
              errorText: _error,
            ),
            onSubmitted: (_) => _submit(),
          ),
        ),
        const SizedBox(height: 16),
        Center(
          child: FilledButton(
            onPressed: _busy ? null : _submit,
            child: Text('确定'.tl),
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// 把一批条目复制到用户选择的收藏夹（旧入口，保留签名）。
///
/// 逐关系提交并 `await` 整批结果；关闭对话框之后才提示，且提示来自
/// `App.globalContext`（对话框已销毁，不能再用它的 context）。
Future<void> copyAllTo(String source, List<FavoriteItem> comics) async {
  final manager = LocalFavoritesManager();
  final folders = List<String>.of(manager.folderNames);
  if (folders.isEmpty) {
    OpenFavoriteComicHelper.notify('还没有收藏夹，请先在收藏页新建');
    return;
  }
  String? folder = folders.first;
  final confirmed = await showDialog<bool>(
    context: App.globalContext!,
    builder: (ctx) => StatefulBuilder(
      builder: (context, setLocalState) => SimpleDialog(
        title: Text('复制到'.tl),
        children: [
          SizedBox(
            width: 320,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: DropdownButtonFormField<String>(
                initialValue: folder,
                decoration: const InputDecoration(labelText: '收藏夹'),
                items: [
                  for (final name in folders)
                    DropdownMenuItem(value: name, child: Text(name)),
                ],
                onChanged: (v) => setLocalState(() => folder = v),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text('取消'.tl),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text('确认'.tl),
              ),
              const SizedBox(width: 16),
            ],
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  final target = folder;
  if (confirmed != true || target == null) return;
  final result = await manager.addComicsToFolders([target], comics);
  if (!(App.globalContext?.mounted ?? false)) return;
  OpenFavoriteComicHelper.notify(
    result.failedRelations > 0
        ? '有 ${result.failedRelations} 项复制失败，请重试'
        : '已复制 ${result.addedComics} 本到「$target」',
    status: result.failedRelations > 0
        ? OperationFeedbackStatus.failed
        : OperationFeedbackStatus.success,
  );
}
