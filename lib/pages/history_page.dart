import 'dart:io';
import 'package:picakeep/comic_source/declarative/bindings.dart';
import 'package:picakeep/pages/online_comic/declarative_comic_page.dart';
import 'package:picakeep/pages/reader/comic_reading_page.dart';

import 'package:flutter/material.dart';
import 'package:picakeep/components/comic_tile.dart';
import 'package:picakeep/components/components.dart';
import 'package:picakeep/components/layout.dart';
import 'package:picakeep/components/scrollable.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/download.dart';
import 'package:picakeep/foundation/download_author_resolver.dart';
import 'package:picakeep/foundation/download_model.dart';
import 'package:picakeep/foundation/history.dart';
import 'package:picakeep/foundation/local_library.dart';
import 'package:picakeep/foundation/remote_library_data_source.dart';
import 'package:picakeep/foundation/trash.dart';
import 'package:picakeep/pages/online_common/online_comic_list_item.dart';
import 'package:picakeep/tools/history_cover.dart';
import 'package:picakeep/tools/read_history_helper.dart';
import 'package:picakeep/tools/translations.dart';

class _HistoryDownloadedComicTile extends DownloadedComicTile {
  const _HistoryDownloadedComicTile({
    required this.comicId,
    required super.name,
    required super.author,
    required super.imagePath,
    super.imageProvider,
    required super.type,
    required super.tag,
    required super.size,
    required super.onTap,
    required super.onLongTap,
    required super.onSecondaryTap,
  });

  final String comicId;

  @override
  String? get comicID => comicId.isEmpty ? null : comicId;

  @override
  bool get showFavorite => false;

  @override
  bool get showReadingPosition => false;
}

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  final comics = <History>[];
  final _coverCache = <String, File>{};
  bool searchInit = false;
  bool searchMode = false;
  String keyword = "";
  final results = <History>[];

  /// 多选态：长按卡片进入，顶部切 `primaryContainer` 选择条（对齐本地收藏夹）。
  bool _selecting = false;

  /// 选中集合用 `Set<String>` 装 `target`，**不用按索引的 `List<bool>`**。
  ///
  /// `history` 表主键就是 `target`（`history.dart` 的 `target text primary key`），
  /// 天然唯一，适合做集合键。用索引会在切搜索时错位：`build` 里
  /// `if (searchMode) { find(); ... }`，而 `find()` **每次 build 都 clear 并重填**
  /// `results`，`list` 又在 `results` / `comics` 之间切换 —— 同一个索引在两份
  /// 列表里指向不同条目。
  final _selectedTargets = <String>{};

  @override
  void initState() {
    super.initState();
    _loadHistoryItems();
    final localLibraryManager = LocalLibraryManager();
    () async {
      if (await localLibraryManager.shouldUseDirectCurrentDownloadManager()) {
        await DownloadManager().init();
      }
      await localLibraryManager.ensureLoaded();
      if (mounted) {
        setState(() {});
      }
    }();
  }

  Future<void> _loadHistoryItems() async {
    final manager = HistoryManager();
    if (!manager.isInitialized) {
      await manager.init();
    }
    if (!mounted) {
      return;
    }
    setState(() {
      comics
        ..clear()
        ..addAll(manager.getAll());
    });
  }

  String _cacheKey(History item) => '${item.type.value}|${item.target}';

  String _typeLabel(History item) {
    if (item.type == HistoryType.localAlbum ||
        item.target.startsWith('local_album::')) {
      return '图集';
    }
    final cover = item.cover.trim();
    if (item.type == HistoryType.other &&
        (cover.startsWith('http://') || cover.startsWith('https://'))) {
      return '远程资源';
    }
    return item.type.name;
  }

  Widget buildTitle() {
    if (searchMode && !_selecting) {
      return TextField(
        autofocus: searchInit,
        decoration:
            InputDecoration(border: InputBorder.none, hintText: "搜索".tl),
        onChanged: (s) {
          setState(() {
            keyword = s.toLowerCase();
          });
        },
      );
    }
    return Text("${"历史记录".tl}(${comics.length})");
  }

  void find() {
    results.clear();
    if (keyword.isEmpty) {
      results.addAll(comics);
    } else {
      for (final element in comics) {
        if (element.title.toLowerCase().contains(keyword) ||
            element.subtitle.toLowerCase().contains(keyword)) {
          results.add(element);
        }
      }
    }
  }

  ImageProvider<Object>? _coverImageProvider(History item) {
    final cover = item.cover.trim();
    if (cover.startsWith('http://') || cover.startsWith('https://')) {
      // 必须按源补鉴权头并走 OnlineImageManager 缓存：Pixiv 的 i.pximg.net
      // 缺 Referer 会直接 403（真机表现为只有占位图），而裸 NetworkImage
      // 既没有请求头也没有磁盘缓存。见 tools/history_cover.dart。
      return onlineCoverProvider(
        url: cover,
        headers: historyCoverHeaders(item),
      );
    }
    if (cover.isNotEmpty && (cover.startsWith('/') || cover.contains(':\\'))) {
      return FileImage(File(cover));
    }
    final localComic = LocalLibraryManager()
        .findCachedByCandidates(item.candidateDownloadIds());
    if (localComic != null) {
      final coverPath = resolveLocalComicCoverPath(
        localComic,
        legacyTargets: item.candidateDownloadIds(),
      );
      if (coverPath.isNotEmpty) {
        return FileImage(File(coverPath));
      }
    }
    return null;
  }

  File _coverFile(History item) {
    final key = _cacheKey(item);
    final cached = _coverCache[key];
    if (cached != null) {
      return cached;
    }

    final c = item.cover.trim();
    if (c.isNotEmpty && (c.startsWith('/') || c.contains(':\\'))) {
      final f = File(c);
      _coverCache[key] = f;
      return f;
    }
    try {
      final file =
          DownloadManager().getCoverFromCandidates(item.candidateDownloadIds());
      if (file.existsSync()) {
        _coverCache[key] = file;
        return file;
      }
    } catch (_) {}

    final localComic = LocalLibraryManager()
        .findCachedByCandidates(item.candidateDownloadIds());
    if (localComic != null) {
      final coverPath = resolveLocalComicCoverPath(
        localComic,
        legacyTargets: item.candidateDownloadIds(),
      );
      if (coverPath.isNotEmpty) {
        final file = File(coverPath);
        _coverCache[key] = file;
        return file;
      }
    }

    return File('');
  }

  String _formatTime(DateTime time) {
    final now = DateTime.now();
    final diff = now.difference(time);
    if (diff.inMinutes < 1) return "刚刚";
    if (diff.inMinutes < 60) return "${diff.inMinutes}分钟前";
    if (diff.inHours < 24) return "${diff.inHours}小时前";
    if (diff.inDays < 30) return "${diff.inDays}天前";
    if (diff.inDays < 365) return "${(diff.inDays / 30).floor()}个月前";
    return "${time.year}-${time.month.toString().padLeft(2, '0')}-${time.day.toString().padLeft(2, '0')}";
  }

  void _clearAll() {
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text("清除记录".tl),
        content: Text("要清除历史记录吗?".tl),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text("取消".tl),
          ),
          TextButton(
            onPressed: () {
              HistoryManager().clearHistory();
              setState(() {
                comics.clear();
                results.clear();
              });
              Navigator.of(dialogContext).pop();
            },
            child: Text("清除".tl),
          ),
        ],
      ),
    );
  }

  /// 进入多选态，并把长按的那一条加入选中。
  void _enterSelectMode(History item) {
    setState(() {
      _selecting = true;
      _selectedTargets
        ..clear()
        ..add(item.target);
    });
  }

  void _exitSelectMode() {
    setState(() {
      _selecting = false;
      _selectedTargets.clear();
    });
  }

  /// 多选态下点卡片 = 切换选中；返回 `true` 表示已消费这次点击。
  bool _toggleSelected(History item) {
    if (!_selecting) {
      return false;
    }
    setState(() {
      if (!_selectedTargets.remove(item.target)) {
        _selectedTargets.add(item.target);
      }
    });
    return true;
  }

  /// 真正落库的那一步：把每个选中条目的**全部候选 target** 一次性交给
  /// [HistoryManager.removeMany]（它自己遍历 `databases` 两库）。
  ///
  /// 为什么要展开候选而不只删界面上那个 `target`：
  /// `History.candidateDownloadIds()` 会额外产出历史遗留形态（`jm<id>` /
  /// `<sourceKey>-<id>` / e-hentai 的 `/g/<id>` 等）。`_openComic` 走
  /// `ensureHistoryBeforeRead` → `History.ensureForLocalRead` 时，只要目标
  /// 已存在就直接返回、**不做迁移**，于是库里可能同时留着「界面 target 行」
  /// 与「legacy 行」。只删前者会在某些来源模式下让这条记录换个 id 复活。
  /// 全部候选一起删，语义与用户看到的「这条记录没了」一致。
  void _removeSelected() {
    if (_selectedTargets.isEmpty) {
      return;
    }
    final toRemove = <String>{};
    for (final item in comics) {
      if (_selectedTargets.contains(item.target)) {
        toRemove.addAll(item.candidateDownloadIds());
      }
    }
    // 搜索态下 `results` 是 `comics` 的子集，这里只兜底选中项不在 `comics`
    // 里的情况（理论上不会发生，界面条目都来自 `comics`）。
    for (final item in results) {
      if (_selectedTargets.contains(item.target)) {
        toRemove.addAll(item.candidateDownloadIds());
      }
    }
    if (toRemove.isEmpty) {
      return;
    }
    HistoryManager().removeMany(toRemove);
    _exitSelectMode();
    _refreshAfterDelete();
  }

  /// 删除后刷新列表。
  ///
  /// 历史页**不监听** `App.localDataVersion`，也不监听 `me_page` 的
  /// `SimpleController`（`_notifyHistoryChanged` 只更新 `me_page`），所以
  /// 这里必须由页面自己重查 —— 否则界面还留着已删条目。
  /// 直接走 `_loadHistoryItems()` 重查 db：`_openComic` 会在内存里改写
  /// `item.target`，纯内存移除会留下与 db 不一致的残留。
  void _refreshAfterDelete() {
    _coverCache.clear();
    _loadHistoryItems();
  }

  void _showRemoveSelectedDialog() {
    if (_selectedTargets.isEmpty) {
      return;
    }
    final texts = buildDeleteActionTexts(
      itemLabel: '历史记录',
      count: _selectedTargets.length,
    );
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(texts.title.tl),
        content: Text(texts.content.tl),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text("取消".tl),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              _removeSelected();
            },
            child: Text(texts.confirmLabel.tl),
          ),
        ],
      ),
    );
  }

  /// 选择条：只在多选态出现，紧贴在 [SliverAppbar] 下方。
  ///
  /// 形态照搬 `local_favorites.dart` 的 `_buildSelectionBar()`：56dp、
  /// `colorScheme.primaryContainer`、中「已选择 N 个项目」+ 右删除。
  ///
  /// 这里返回 sliver 而不是普通 widget，因为历史页的顶部是
  /// `SmoothCustomScrollView`：底色与**退出多选的关闭按钮**由 [SliverAppbar]
  /// 的 `color` / `leading` 承担（`SliverAppbar` 已支持这两个参数，见
  /// `local_library_page.dart` 的用法），所以这条 bar 里**不再重复放一个
  /// 关闭按钮** —— 否则同一屏会出现两个 `Icons.close`。
  Widget _buildSelectionBar() {
    if (!_selecting) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    final colorScheme = Theme.of(context).colorScheme;
    return SliverToBoxAdapter(
      child: Material(
        color: colorScheme.primaryContainer,
        child: SizedBox(
          height: 56,
          child: Row(
            children: [
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  '已选择 @num 个项目'
                      .tlParams({'num': _selectedTargets.length.toString()}),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                tooltip: '删除选中'.tl,
                onPressed: _selectedTargets.isEmpty
                    ? null
                    : _showRemoveSelectedDialog,
                icon: const Icon(Icons.delete_forever_outlined),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openComic(History item) async {
    final localLibraryManager = LocalLibraryManager();
    DownloadedItem? comic =
        await localLibraryManager.findByCandidates(item.candidateDownloadIds());
    if (comic == null &&
        await localLibraryManager.shouldUseDirectCurrentDownloadManager()) {
      final dm = DownloadManager();
      await dm.init();
      comic =
          await dm.getComicOrNullFromCandidates(item.candidateDownloadIds());
    }
    comic ??= await const RemoteLibraryDataSource()
        .findByCandidates(item.candidateDownloadIds());
    if (comic != null) {
      if (!mounted) return;
      await ensureHistoryBeforeRead(
        comic,
        legacyTargets: item.candidateDownloadIds(),
      );
      final coverPath = resolveLocalComicCoverPath(
        comic,
        legacyTargets: item.candidateDownloadIds(),
      );
      final remoteCover =
          comic is RemoteLibraryComicItem ? comic.coverUrl.trim() : '';
      if (!mounted) return;
      setState(() {
        item.target = comic!.id;
        item.title = comic.name;
        item.subtitle = resolveDownloadedAuthors(comic).join(', ');
        if (comic is RemoteLibraryComicItem && comic.isCustomLibraryRoot) {
          item.type = HistoryType.localAlbum;
        }
        if (remoteCover.isNotEmpty) {
          item.cover = remoteCover;
        } else if (coverPath.isNotEmpty) {
          item.cover = coverPath;
        }
      });
      await App.pushInner(
          () => comic!.createReadingPage(ep: item.ep, page: item.page));
    } else {
      if(item.target.startsWith('declarative:')) {
        final parts=item.target.split(':');
        if(parts.length>=3) {
          final runtime=DeclarativeSources.runtimes.values.where((r)=>r.installationId==parts[1]).firstOrNull;
          if(runtime!=null) {
            try {
              final detail=await runtime.detail(parts.skip(2).join(':'));
              if(!mounted)return;
              await App.pushInner(()=>ComicReadingPage(DeclarativeReadingData(runtime,detail),item.page>0?item.page:1,item.ep>0?item.ep:1));
              return;
            }catch(_){ /* Show the ordinary unavailable state below. */ }
          }
        }
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("未找到该漫画".tl)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (searchMode) {
      find();
      if (searchInit) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => searchInit = false);
        });
      }
    }
    final list = searchMode ? results : comics;
    final colorScheme = Theme.of(context).colorScheme;
    final page = Scaffold(
      body: SmoothCustomScrollView(
        slivers: [
          SliverAppbar(
            title: buildTitle(),
            // 多选态的顶部：`SliverAppbar` 已支持 `leading` 与 `color`
            // （`components/appbar.dart`），照 `local_library_page.dart` 的
            // 用法接管返回箭头并换底色，**不另造一条选择条**。
            color: _selecting ? colorScheme.primaryContainer : null,
            leading: _selecting
                ? IconButton(
                    onPressed: _exitSelectMode,
                    icon: const Icon(Icons.close),
                  )
                : null,
            // 多选态下隐藏「清除」与「搜索」：更要紧的是**不能让用户在多选态
            // 误触「清除全部」**（那会清掉未选中的记录）。
            actions: _selecting
                ? const []
                : [
                    Tooltip(
                      message: "清除".tl,
                      child: IconButton(
                        icon: const Icon(Icons.delete_forever),
                        onPressed: comics.isEmpty ? null : _clearAll,
                      ),
                    ),
                    Tooltip(
                      message: "搜索".tl,
                      child: IconButton(
                        icon: const Icon(Icons.search),
                        onPressed: () {
                          setState(() {
                            searchMode = !searchMode;
                            searchInit = true;
                            if (!searchMode) {
                              keyword = "";
                            }
                          });
                        },
                      ),
                    ),
                  ],
          ),
          _buildSelectionBar(),
          if (list.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Center(child: Text("暂无历史记录".tl)),
              ),
            )
          else
            SliverGrid(
              delegate: SliverChildBuilderDelegate(
                childCount: list.length,
                (context, i) {
                  final comic = list[i];
                  final cover = _coverFile(comic);
                  final selected = _selectedTargets.contains(comic.target);
                  final tile = Padding(
                    padding: const EdgeInsets.all(2),
                    child: _HistoryDownloadedComicTile(
                      comicId: comic.target,
                      name: comic.title,
                      author: comic.subtitle,
                      imagePath: cover,
                      imageProvider: _coverImageProvider(comic),
                      type: _typeLabel(comic),
                      tag: const [],
                      size: _formatTime(comic.time),
                      onTap: () {
                        if (_toggleSelected(comic)) {
                          return;
                        }
                        _openComic(comic);
                      },
                      // 长按：已在多选态 = 切换选中；不在多选态 = 进入多选
                      // 并把该条选中。状态机照 `local_favorites.dart` 的
                      // `if (_selecting) _toggleSelected else _enterSelectMode`。
                      onLongTap: () {
                        if (_selecting) {
                          _toggleSelected(comic);
                          return;
                        }
                        _enterSelectMode(comic);
                      },
                      onSecondaryTap: (_) {},
                    ),
                  );
                  // 选中态视觉照搬 `local_favorites.dart` 的
                  // `AnimatedContainer`：160ms、2/4 外边距、`primary`
                  // 0.14 浅底 + 0.75 描边、圆角 12。
                  //
                  // 历史页卡片外层是 `Padding(all: 2)`、**没有** `ClipRRect`，
                  // 所以直接包 `AnimatedContainer` 不会撞上裁切问题
                  //（已下载页那边覆盖层必须贴进 `ClipRRect(16)`，是另一回事）。
                  return AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    margin:
                        const EdgeInsets.symmetric(vertical: 2, horizontal: 4),
                    decoration: BoxDecoration(
                      color: selected
                          ? colorScheme.primary.withValues(alpha: 0.14)
                          : null,
                      border: selected
                          ? Border.all(
                              color:
                                  colorScheme.primary.withValues(alpha: 0.75),
                              width: 1.2,
                            )
                          : null,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: tile,
                  );
                },
              ),
              gridDelegate: SliverGridDelegateWithComics(),
            ),
          SliverPadding(
            padding:
                EdgeInsets.only(top: MediaQuery.of(context).padding.bottom),
          ),
        ],
      ),
    );
    // 多选态拦截返回键：先退出多选，而不是退出页面。
    //
    // 照抄 `local_library_page.dart` 的 `PopScope`（`download_page.dart` 同族）。
    // **不要**抄 `local_favorites.dart` 里那个 `PopScope(canPop: false)` ——
    // 它包的是「更新信息」对话框，不是多选态。
    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _exitSelectMode();
      },
      child: page,
    );
  }
}
