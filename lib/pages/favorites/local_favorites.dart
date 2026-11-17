import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_reorderable_grid_view/widgets/reorderable_builder.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/network/base_comic.dart';
import 'package:picakeep/foundation/declarative_identity.dart';
import 'package:picakeep/comic_source/declarative/bindings.dart';
import 'package:picakeep/components/comic_selection_frame.dart';
import 'package:picakeep/components/comic_tile.dart';
import 'package:picakeep/components/layout.dart';
import 'package:picakeep/components/local_favorite_update_dialog.dart';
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
import 'package:picakeep/pages/online_comic/nhentai_comic_page_v2.dart';
import 'package:picakeep/pages/online_comic/picacg_comic_page_v2.dart';

import 'package:picakeep/tools/read_history_helper.dart';
import 'package:picakeep/tools/tags_translation.dart';
import 'package:picakeep/tools/translations.dart';

// ============================================================
// OpenFavoriteComicHelper — reusable comic opener
// ============================================================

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
  return null;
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
    for (final source in ComicSource.sources) {
      if (source.key.startsWith('custom_') &&
          source.key.hashCode == comic.type.key) {
        if (!source.isEnabled) {
          return const FavoriteOpenUnavailable('收藏所属源已停用；本地资料仍可使用');
        }
        final builder = source.comicPageBuilder;
        final declared = parseDeclarativeReference(comic.target);
        if (declared != null &&
            DeclarativeSources.runtimes[source.key]?.installationId !=
                declared.installationId) {
          return const FavoriteOpenUnavailable('原安装身份已不可用；同名新安装不能接管此收藏');
        }
        if (builder != null) {
          return FavoriteOpenOnline(builder(CustomComic(
              comic.name,
              comic.author,
              comic.coverPath,
              declared?.comicId ?? comic.target,
              comic.tags,
              '',
              source.key)));
        }
      }
    }
    final spec = resolveOnlineTargetSpec(comic.target, comic.type);
    if (spec == null) {
      return FavoriteOpenUnavailable(
        comic.type == FavoriteType.jm ||
                comic.type == FavoriteType.nhentai ||
                comic.type == FavoriteType.picacg ||
                comic.type == FavoriteType.ehentai ||
                comic.type == FavoriteType.pixiv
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
  /// 走 [App.globalContext]：收藏页与它在同一棵 MaterialApp 下，解析到的是
  /// **同一个** ScaffoldMessenger，因此提示会显示在当前页面上，与传页面
  /// context 行为一致；同时避免 `use_build_context_synchronously`
  /// （本类方法都在 await 之后调用它，传页面 context 必然触发该 lint）。
  static void _notify(String message) {
    final ctx = App.globalContext;
    if (ctx == null || !ctx.mounted) return;
    ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  /// 供本文件的卡片组件复用（同一套"仍 mounted 的父 context"规则）。
  static void notify(String message) => _notify(message);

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
          _notify(reason);
      }
    } catch (e) {
      _notify('打开失败: $e');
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
          _notify(reason);
      }
    } catch (e) {
      _notify('打开失败: $e');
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
    this.detailEntries,
  });

  final FavoriteItem comic;
  final String folderName;
  final VoidCallback onDelete;
  final bool enableLongPressed;
  final bool Function()? onTap;
  final VoidCallback? onLongPressed;
  final Iterable<FavoriteItem>? detailEntries;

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
                          // 先取 messenger 再关对话框：对话框销毁后它的 context
                          // 不再可用，提示会随之一并消失。
                          final messenger = ScaffoldMessenger.maybeOf(ctx);
                          Navigator.pop(ctx);
                          try {
                            // 标签写库是持久完成 Future：await 之后才刷新卡片，
                            // 失败保留原标签并给出原因（不静默吞掉）。
                            await LocalFavoritesManager()
                                .editTags(comic.target, folderName, tags);
                            onDelete();
                          } catch (e) {
                            messenger?.showSnackBar(
                              SnackBar(content: Text('标签保存失败：$e')),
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
      OpenFavoriteComicHelper.notify('取消收藏失败：$e');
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

class _ComicsPageViewState extends State<ComicsPageView> {
  final _scrollController = ScrollController();
  List<FavoriteItem> _comics = [];
  bool _loading = true;
  bool _selecting = false;
  int _loadRequest = 0;

  /// 移动/复制正在落库：期间两个按钮置灰，避免重复提交。
  bool _placing = false;

  /// 交给 [ComicsSelectionController] 的处理器（存字段而不是每次 tear-off：
  /// `identical` 判据要用它，方法 tear-off 不保证同一对象）。
  late final VoidCallback _exitSelectionHandler = _exitSelectMode;

  @override
  void initState() {
    super.initState();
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
      widget.selectedComics.clear();
      _selecting = false;
      _loading = true;
      _loadComics();
    } else if (oldWidget.refreshVersion != widget.refreshVersion) {
      _loadComics();
    }
  }

  @override
  void dispose() {
    widget.selectionController?._detach(_exitSelectionHandler);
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
    LocalFavoriteTile.clearDisplayCaches();
    setState(() {
      _comics = LocalFavoritesManager().getAllComics(folder);
      _loading = false;
      widget.selectedComics.removeWhere((comic) => !_comics.contains(comic));
      _selecting = widget.selectedComics.isNotEmpty;
    });
  }

  int get _selectedNum => widget.selectedComics.length;

  void _enterSelectMode(FavoriteItem comic) {
    setState(() {
      _selecting = true;
      widget.selectedComics
        ..clear()
        ..add(comic);
    });
  }

  bool _toggleSelected(FavoriteItem comic) {
    if (!_selecting) {
      return false;
    }
    setState(() {
      if (widget.selectedComics.contains(comic)) {
        widget.selectedComics.remove(comic);
      } else {
        widget.selectedComics.add(comic);
      }
      if (widget.selectedComics.isEmpty) {
        _selecting = false;
      }
    });
    return true;
  }

  void _exitSelectMode() {
    setState(() {
      _selecting = false;
      widget.selectedComics.clear();
    });
  }

  void _refreshAfterDelete(FavoriteItem comic) {
    if (!mounted) return;
    LocalFavoriteTile.clearDisplayCaches();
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(buildLocalFavoriteUpdateSummary(report).tl)),
      );
    }
    // 已更新条目要立即显示新值；同时退出多选（更新完成即这项操作结束）。
    setState(() {
      _comics = LocalFavoritesManager().getAllComics(widget.folder);
      widget.selectedComics.clear();
      _selecting = false;
    });
  }

  /// 把选中的漫画放进目标收藏夹（`move` 决定写完后是否从本夹删掉）。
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
    final outcome = await showLocalFolderCopySheet(
      context,
      sourceFolder: widget.folder,
      comics: selected,
      verb: move ? '移动' : '复制',
    );
    if (outcome == null || !mounted) return;
    final target = outcome.target;
    final result = outcome.result;
    var removed = 0;
    var removeFailed = 0;
    if (move) {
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
    }
    if (!mounted) return;
    setState(() {
      _placing = false;
      _comics = LocalFavoritesManager().getAllComics(widget.folder);
      widget.selectedComics.clear();
      _selecting = false;
    });
    LocalFavoriteTile.clearDisplayCaches();
    final action = move ? '移动' : '复制';
    if (result.failedRelations > 0) {
      OpenFavoriteComicHelper.notify(
        '有 ${result.failedRelations} 本$action到「$target」失败，请重试',
      );
    } else if (removeFailed > 0) {
      OpenFavoriteComicHelper.notify(
        '已$action ${result.addedRelations + result.alreadyPresentRelations} 本到'
        '「$target」，但有 $removeFailed 本未能从本夹移除，请重试',
      );
    } else if (result.alreadyPresentRelations > 0 &&
        result.addedRelations == 0) {
      OpenFavoriteComicHelper.notify(
        '「$target」中已有这 ${result.alreadyPresentRelations} 本'
        '${move ? '，已从本夹移除' : ''}',
      );
    } else {
      OpenFavoriteComicHelper.notify(
        '已$action ${result.addedRelations} 本到「$target」'
        '${removed > 0 ? '，并从本夹移除 $removed 本' : ''}',
      );
    }
  }

  Widget _buildSelectionBar() {
    if (!_selecting) {
      return const SizedBox.shrink();
    }
    return Material(
      color: Theme.of(context).colorScheme.primaryContainer,
      // 高度**不写死**：`Row` 里 5 枚 `IconButton`（关闭 + 移动 + 复制 +
      // 更新信息 + 删除）各 48 dp = 240 dp，320 dp 窄屏仍放得下，剩下的宽度
      // 由 `Expanded` 里的计数文字吃（`maxLines: 1` + 省略号），因此不会溢出。
      // 一旦将来再加按钮，请改成 `Wrap`（参考 `favorite_group_pager`
      // 的 `_buildSelectionBar`），不要靠压缩字号硬塞。
      child: Row(
        children: [
          IconButton(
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
            tooltip: '更新信息'.tl,
            onPressed: _selectedNum == 0 ? null : _updateSelectedComics,
            icon: const Icon(Icons.cloud_sync_outlined),
          ),
          IconButton(
            tooltip: '删除选中'.tl,
            onPressed: _selectedNum == 0 ? null : _showRemoveSelectedDialog,
            icon: const Icon(Icons.delete_forever_outlined),
          ),
        ],
      ),
    );
  }

  Widget _buildGrid() {
    return DesktopScrollbarDragBehavior(
      child: Scrollbar(
        controller: _scrollController,
        interactive: true,
        child: GridView.builder(
          key: PageStorageKey(('local-favorites', widget.folder)),
          controller: _scrollController,
          physics: const ClampingScrollPhysics(),
          gridDelegate: _localFavoriteGridDelegate(),
          itemCount: _comics.length,
          padding: const EdgeInsets.only(bottom: 80, left: 4, right: 4, top: 4),
          itemBuilder: (context, index) {
            final comic = _comics[index];
            final selected = widget.selectedComics.contains(comic);
            final tile = LocalFavoriteTile(
              detailEntries: _comics,
              key: ValueKey('${comic.type.key}_${comic.target}'),
              comic: comic,
              folderName: widget.folder,
              onDelete: () => _refreshAfterDelete(comic),
              enableLongPressed: true,
              onTap: () =>
                  _toggleSelected(comic) ||
                  (widget.onClick?.call(comic) ?? false),
              onLongPressed: () {
                if (_selecting) {
                  _toggleSelected(comic);
                } else {
                  _enterSelectMode(comic);
                }
                widget.onLongPressed?.call(comic);
              },
            );
            if (!_selecting) {
              widget.onRegisterMenu?.call(comic, tile.openMenu);
            }

            // 065：抽成 `ComicSelectionFrame`（与已下载/管理器同一套配方）。
            return ComicSelectionFrame(
              selected: selected,
              radius: 12,
              child: tile,
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_comics.isEmpty) {
      return Center(child: Text('这里什么都没有'.tl));
    }

    return Column(
      children: [
        _buildSelectionBar(),
        Expanded(child: _buildGrid()),
      ],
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
    App.localDataVersion.addListener(_handleLocalDataRefresh);
    _loadComics();
  }

  @override
  void dispose() {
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
    LocalFavoriteTile.clearDisplayCaches();
    setState(() {
      _comics = comics;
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
      OpenFavoriteComicHelper.notify('有 $failed 部漫画未能取消收藏，请重试');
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
                SegmentedButton<FavoriteFolderCreateTarget>(
                  segments: [
                    ButtonSegment(
                      value: FavoriteFolderCreateTarget.current,
                      label: Text('本应用'.tl),
                    ),
                    ButtonSegment(
                      value: FavoriteFolderCreateTarget.original,
                      label: Text('原应用'.tl),
                    ),
                  ],
                  selected: {_target},
                  showSelectedIcon: false,
                  onSelectionChanged: (selection) {
                    setState(() {
                      _target = selection.first;
                    });
                  },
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
  );
}
