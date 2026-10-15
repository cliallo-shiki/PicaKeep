import 'dart:async';
import 'dart:convert';
import 'package:picakeep/foundation/query_collections.dart';
import 'package:picakeep/pages/online_common/blocked_comic_placeholder.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/app.dart';
import 'search_options_form.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/foundation/untranslated_tags/untranslated_tag_coordinator.dart';
import 'package:picakeep/network/base_comic.dart';
import 'package:picakeep/network/res.dart';
import 'package:picakeep/foundation/pixiv_detail_session.dart';
import 'package:uuid/uuid.dart';
import 'package:picakeep/network/eh_network/eh_models.dart';
import 'package:picakeep/network/nhentai_network/models.dart';
import 'package:picakeep/pages/online_common/online_comic_list_item.dart';
import 'package:picakeep/tools/tags_translation.dart';

import 'online_search_logic.dart';

/// Converts only the tags already present in a search brief into observations.
/// Search must not issue detail requests just to fill the untranslated-tag
/// store, and pagination must reuse the caller's operation id.
@visibleForTesting
List<UntranslatedTagObservation> buildOnlineSearchTagObservations({
  required String sourceKey,
  required Iterable<BaseComic> items,
  required String operationId,
}) {
  final source = sourceKey.trim().toLowerCase();
  if (source != 'ehentai' && source != 'nhentai') {
    return const <UntranslatedTagObservation>[];
  }
  final observations = <UntranslatedTagObservation>[];
  for (final item in items) {
    final tags = item.tags;
    if (tags.isEmpty) continue;
    if (source == 'ehentai' && item is! EhGalleryBrief) continue;
    if (source == 'nhentai' && item is! NhentaiComicBrief) continue;
    observations.add(
      UntranslatedTagObservation(
        source: source,
        comicId: item.id,
        flat: tags,
        operationId: operationId,
        context: 'online-search',
      ),
    );
  }
  return observations;
}

/// 首次请求前把调用方传入的 option 规范化到该源声明的合法取值。
///
/// - 源没有搜索声明、或声明了空选项列表:原样保留传入值,不臆造选项;
/// - 传入值精确命中某个 [SearchOption.value]:原样保留(空串是 EH/NH 的合法值,
///   不能用 `isEmpty` 当成"未选择");
/// - 未命中:回落到该源 [SearchPageData.defaultOption]。
///
/// 结果页的请求与弹窗高亮共用这一个值,因此不存在"界面正确但请求仍在用旧值"的
/// 分叉;详情页标签直跳等传入空串的调用点也在这里被统一纠正。
@visibleForTesting
String resolveSearchOptionForSource(ComicSource source, String option) {
  final data = source.searchPageData;
  if (source.key == 'nhentai') {
    option = const {
          'date': '',
          'recent': '',
          'popular-today': '&sort=popular-today',
          'popular-week': '&sort=popular-week',
          'popular-month': '&sort=popular-month',
          'popular': '&sort=popular'
        }[option] ??
        option;
  }
  if (data == null || data.searchOptions.isEmpty) {
    return option;
  }
  for (final item in data.searchOptions) {
    if (item.value == option) {
      return option;
    }
  }
  return data.defaultOption;
}

class OnlineSearchResultPage extends StatefulWidget {
  const OnlineSearchResultPage({
    super.key,
    required this.source,
    required this.keyword,
    required this.option,
    this.query,
  });

  final ComicSource source;
  final String keyword;
  final String option;
  final SearchQuery? query;

  @override
  State<OnlineSearchResultPage> createState() => _OnlineSearchResultPageState();
}

class _OnlineSearchResultPageState extends State<OnlineSearchResultPage> {
  /// 宽屏阈值:>=400dp 显示两个图标,<400dp 折叠为"更多"菜单。
  /// 依据原项目 search_result_page.dart 的同一阈值。
  static const double _wideLayoutThreshold = 400;

  final _logic = OnlineSearchLogic();
  final _scrollController = ScrollController();
  late final _keywordController = TextEditingController(text: widget.keyword);
  final _items = <BaseComic>[];

  /// 已提交查询(与输入框草稿 [_keywordController] 有意分离)。
  late String _keyword = widget.keyword;
  late ComicSource _source;
  late String _option;
  late SearchQuery _query;
  late SearchQuerySession _session;
  final _rawPages = <int, List<BaseComic>>{};
  final _pageOffsets = <int, double>{};
  int _furthestPage = 0;
  int _segmentStart = 1;
  int _segmentEnd = 1;
  int? _failedPage;
  int? _navigationPage;
  List<BaseComic> _lastRenderedItems = const [];
  ({String id, double inset})? _captureAnchor() {
    if (!_scrollController.hasClients || _lastRenderedItems.isEmpty) {
      return null;
    }
    var offset = _scrollController.offset;
    for (final comic in _lastRenderedItems) {
      final height = _itemHeight(comic);
      if (offset < height) return (id: comic.id, inset: offset);
      offset -= height;
    }
    return (id: _lastRenderedItems.last.id, inset: 0);
  }

  void _restoreAnchor(({String id, double inset})? anchor,
      {double fallback = 0}) {
    final generation = _searchGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _searchGeneration ||
          !_scrollController.hasClients) {
        return;
      }
      var offset = fallback;
      if (anchor != null) {
        var sum = 0.0;
        for (final comic in _visibleItems) {
          if (comic.id == anchor.id) {
            offset = sum + anchor.inset;
            break;
          }
          sum += _itemHeight(comic);
        }
      }
      _scrollController
          .jumpTo(offset.clamp(0, _scrollController.position.maxScrollExtent));
    });
  }

  int _identity = 0;
  bool get _paginated => appdata.settings[25] == '1';
  int _sourceIdentity(ComicSource source) => Object.hash(
      source.key,
      identical(ComicSource.find(source.key), source),
      source.onlineGeneration,
      source.isEnabled,
      jsonEncode(source.data).hashCode,
      source.key == 'ehentai' ? appdata.settings[20] : '');

  int _page = 1;
  int? _maxPage;
  bool _loading = false;
  String? _error;
  int _searchGeneration = 0;
  String _searchOperationId = '';

  /// 弹窗进行中标记:只用于避免桌面连击叠开,不参与请求串行。
  bool _dialogOpen = false;
  bool _modeSaving = false;

  @override
  void initState() {
    super.initState();
    _source = widget.source;
    _option = resolveSearchOptionForSource(_source, widget.option);
    _query = widget.query ??
        SearchQuery(
            sourceKey: _source.key, inputKeyword: _keyword, option: _option);
    _identity = _sourceIdentity(_source);
    _scrollController.addListener(_handleScroll);
    QueryCollections.changes.addListener(_displayChanged);
    ComicSource.availabilityChanges.addListener(_availabilityChanged);
    App.displaySettingsVersion.addListener(_displayChanged);
    tagTranslationChanges.addListener(_displayChanged);
    _search();
  }

  @override
  void dispose() {
    QueryCollections.changes.removeListener(_displayChanged);
    ComicSource.availabilityChanges.removeListener(_availabilityChanged);
    App.displaySettingsVersion.removeListener(_displayChanged);
    tagTranslationChanges.removeListener(_displayChanged);
    _rawPages.clear();
    _pageOffsets.clear();
    _scrollController.removeListener(_handleScroll);
    _scrollController.dispose();
    _keywordController.dispose();
    super.dispose();
  }

  void _displayChanged() {
    final anchor = _captureAnchor();
    if (mounted) {
      setState(() {
        _rebuildItems();
      });
      _restoreAnchor(anchor);
    }
  }

  void _availabilityChanged() {
    if (!mounted || _identity == _sourceIdentity(_source)) return;
    _searchGeneration++;
    final registered = ComicSource.find(_source.key);
    if (registered == null ||
        !registered.isEnabled ||
        (registered.requiresLogin && !registered.isLoggedIn)) {
      setState(() {
        _loading = false;
        _items.clear();
        _rawPages.clear();
        _error = '该源已停用或登录状态已改变';
      });
    } else {
      _source = registered;
      unawaited(_search());
    }
  }

  String? _blocking(BaseComic comic) => findBlockingKeyword(comic,
      keywords: readBlockingKeywords(),
      translateTag: (tag) => lookupTagTranslation(tag, 'tags').displayText);
  List<BaseComic> get _allowedItems => _items
      .where((c) => !needsBlockingTranslation(c) && _blocking(c) == null)
      .toList();
  List<BaseComic> get _visibleItems => readHideBlockedComics()
      ? _items
          .where((c) => needsBlockingTranslation(c) || _blocking(c) == null)
          .toList()
      : _items;
  double _itemHeight(BaseComic comic) => onlineComicHeight(context, comic);
  Future<void> _checkIdentityAfterNavigation() async {
    if (mounted && _identity != _sourceIdentity(_source)) {
      _availabilityChanged();
    } else if (mounted) {
      setState(() {});
    }
  }

  bool get _canChangeOption {
    final data = _source.searchPageData;
    return data != null &&
        (data.searchOptions.isNotEmpty ||
            data.supportsLanguage ||
            data.supportsEhFilters);
  }

  void _handleScroll() {
    if (_paginated || _loading || _allowedItems.isEmpty) return;
    if (_maxPage != null && _segmentEnd >= _maxPage!) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 420) {
      _search(loadMore: true);
    }
  }

  /// 新一次查询回到列表顶部。
  ///
  /// 调用点已经处于 loading 状态、且 items 已清空,滚动监听不会因此触发加载
  /// 下一页;不依赖 post-frame 回调,避免旧回调重置较新查询的滚动位置。
  void _resetScrollToTop() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels == 0) return;
    _scrollController.jumpTo(0);
  }

  Future<void> _search({bool loadMore = false, int? targetPage}) async {
    if (loadMore && _loading) return;

    // 快照本次请求的全部归属,await 之后不再读取可变的页面配置。
    final source = _source;
    final identity = _sourceIdentity(source);
    final oldPage = _page;
    if (loadMore && identity != _identity) {
      await _search();
      return;
    }
    if (!loadMore) {
      try {
        _query = _logic.prepare(
            source, _query.copyWith(inputKeyword: _keyword, option: _option));
      } on FormatException catch (e) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
        return;
      }
      _option = _query.option;
      _identity = identity;
      _session = source.searchPageData!.openSession(_query);
      _rawPages.clear();
      _pageOffsets.clear();
      _furthestPage = 0;
      _segmentStart = 1;
      _segmentEnd = 1;
    }

    final int generation;
    final String operationId;
    final int nextPage;
    if (loadMore) {
      generation = _searchGeneration;
      operationId = _searchOperationId;
      nextPage = targetPage ?? (_paginated ? _furthestPage : _segmentEnd) + 1;
    } else {
      _searchGeneration++;
      _searchOperationId = 'online-search-${const Uuid().v4()}';
      generation = _searchGeneration;
      operationId = _searchOperationId;
      nextPage = 1;
    }

    setState(() {
      _loading = true;
      _error = null;
      _failedPage = null;
      if (!loadMore) {
        _items.clear();
        _maxPage = null;
        _page = 1;
      }
    });
    if (!loadMore) {
      _resetScrollToTop();
    }

    final Res<List<BaseComic>> res;
    try {
      res = await _session(nextPage);
    } catch (error) {
      if (!mounted || generation != _searchGeneration) return;
      if (identity != _sourceIdentity(source)) {
        _availabilityChanged();
        return;
      }
      setState(() {
        _loading = false;
        _error = error.toString();
        _failedPage = nextPage;
        _page = oldPage;
      });
      return;
    }

    if (!mounted || generation != _searchGeneration) return;
    if (identity != _sourceIdentity(source)) {
      _availabilityChanged();
      return;
    }

    if (res.error) {
      // 错误必须在外层终止:失败 Res 的 data getter 会抛异常。
      setState(() {
        _loading = false;
        _error = res.errorMessageWithoutNull;
        _failedPage = nextPage;
        _page = oldPage;
      });
      return;
    }

    final items = res.dataOrNull ?? const <BaseComic>[];
    setState(() {
      _loading = false;
      _page = nextPage;
      final sub = res.subData;
      final total = sub is int ? sub : int.tryParse('$sub');
      if (total != null) _maxPage = total;
      _rawPages.remove(nextPage);
      _rawPages[nextPage] = List<BaseComic>.unmodifiable(items);
      if (nextPage > _furthestPage) _furthestPage = nextPage;
      if (items.isEmpty && (source.searchPageData?.stopsOnEmptyPage ?? true)) {
        _maxPage = _page;
      }
      _rebuildItems();
      _prunePages();
    });
    unawaited(
      _observeSearchResults(
        items,
        sourceKey: source.key,
        operationId: operationId,
      ),
    );
  }

  Future<void> _openComic(BaseComic comic) async {
    final returnPage = _page;
    _navigationPage = returnPage;
    if (_source.key != 'pixiv') {
      await openOnlineComic(context, _source, comic);
      _navigationPage = null;
      await _checkIdentityAfterNavigation();
      return;
    }
    final source = _source;
    final generation = _searchGeneration;
    final account = pixivDetailAccountIdentity(source);
    bool isCurrent() =>
        mounted &&
        generation == _searchGeneration &&
        source == _source &&
        account == pixivDetailAccountIdentity(source);
    final session = PixivDetailSession(
      scope: PixivDetailScope.search,
      continuationPosition: _furthestPage,
      entries:
          _allowedItems.map((item) => onlinePixivDetailEntry(source, item)),
      hasMore: _maxPage == null || _page < _maxPage!,
      ownerIsCurrent: isCurrent,
      loadMore: () async {
        if (_loading) throw StateError('入口正在加载');
        await _search(loadMore: true);
        if (_error != null) throw StateError(_error!);
        return PixivDetailBatch(
          _allowedItems.map((item) => onlinePixivDetailEntry(source, item)),
          hasMore: _maxPage == null || _furthestPage < _maxPage!,
          continuationPosition: _furthestPage,
          allowEmptyContinuation: true,
        );
      },
    );
    await openOnlineComic(context, source, comic, detailSession: session);
    if (isCurrent() && _paginated && _rawPages.containsKey(returnPage)) {
      setState(() {
        _page = returnPage;
        _rebuildItems();
      });
    }
    _navigationPage = null;
    if (isCurrent()) setState(() {});
    await _checkIdentityAfterNavigation();
  }

  void _rebuildItems() {
    _items.clear();
    if (_paginated) {
      _items.addAll(_rawPages[_page] ?? const []);
      return;
    }
    var start = _page, end = _page;
    while (_rawPages.containsKey(start - 1)) {
      start--;
    }
    while (_rawPages.containsKey(end + 1)) {
      end++;
    }
    _segmentStart = start;
    _segmentEnd = end;
    for (var p = start; p <= end; p++) {
      _items.addAll(_rawPages[p] ?? const []);
    }
  }

  void _prunePages() {
    if (!_paginated) return;
    while (_rawPages.length > 8) {
      final victim =
          _rawPages.keys.firstWhere((p) => p != _page && p != _navigationPage);
      _rawPages.remove(victim);
      _pageOffsets.remove(victim);
    }
  }

  Future<void> _goPage(int page) async {
    if (_loading || page < 1 || (_maxPage != null && page > _maxPage!)) return;
    if (_scrollController.hasClients) {
      _pageOffsets[_page] = _scrollController.offset;
    }
    final cached = _rawPages.remove(page);
    if (cached != null) {
      setState(() {
        _rawPages[page] = cached;
        _page = page;
        _error = null;
        _rebuildItems();
      });
    } else {
      await _search(loadMore: true, targetPage: page);
    }
    if (!mounted || _page != page || !_scrollController.hasClients) return;
    _restoreAnchor(null, fallback: _pageOffsets[page] ?? 0);
  }

  Future<void> _toggleMode() async {
    if (_loading || _modeSaving) return;
    _modeSaving = true;
    final beforeMode = appdata.settings[25];
    final beforePage = _page;
    final beforeRaw = Map<int, List<BaseComic>>.of(_rawPages);
    final beforeOffsets = Map<int, double>.of(_pageOffsets);
    final wasPaginated = _paginated;
    final anchor = _captureAnchor();
    if (wasPaginated && _scrollController.hasClients) {
      _pageOffsets[_page] = _scrollController.offset;
    }
    if (!wasPaginated && anchor != null) {
      final keys = _rawPages.keys.toList()..sort();
      for (final p in keys) {
        if (_rawPages[p]!.any((c) => c.id == anchor.id)) {
          _page = p;
          break;
        }
      }
    }
    appdata.settings[25] = wasPaginated ? '0' : '1';
    App.notifyDisplaySettingsChanged();
    setState(() {
      _rebuildItems();
      _prunePages();
    });
    _restoreAnchor(anchor, fallback: _pageOffsets[_page] ?? 0);
    try {
      await appdata.writeData();
      final stored =
          (await SharedPreferences.getInstance()).getStringList('settings');
      if (stored == null ||
          stored.length <= 25 ||
          stored[25] != appdata.settings[25]) {
        throw StateError('浏览模式未保存');
      }
    } catch (_) {
      appdata.settings[25] = beforeMode;
      try {
        await appdata.writeData();
      } catch (_) {}
      if (mounted) {
        setState(() {
          _page = beforePage;
          _rawPages
            ..clear()
            ..addAll(beforeRaw);
          _pageOffsets
            ..clear()
            ..addAll(beforeOffsets);
          _rebuildItems();
        });
        App.notifyDisplaySettingsChanged();
        _restoreAnchor(anchor);
        _showMessage('浏览模式保存失败，已恢复原模式');
      }
    } finally {
      _modeSaving = false;
    }
  }

  Future<void> _jumpPage() async {
    var pageText = '';
    final page = await showDialog<int>(
        context: context,
        builder: (context) => AlertDialog(
                title: const Text('跳到页码'),
                content: TextField(
                    onChanged: (value) => pageText = value,
                    keyboardType: TextInputType.number),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () {
                        final p = int.tryParse(pageText);
                        if (p != null && p >= 1 && p <= _maxPage!) {
                          Navigator.pop(context, p);
                        }
                      },
                      child: const Text('确认'))
                ]));
    if (page != null) await _goPage(page);
  }

  Future<void> _submitSearch(String keyword) async {
    SearchQuery query;
    try {
      query = _logic.prepare(_source, _query.copyWith(inputKeyword: keyword));
    } on FormatException catch (e) {
      _showMessage(e.message);
      return;
    }
    if (query == _query) return;
    try {
      await _logic.addSearchHistory(query.inputKeyword);
    } catch (_) {
      if (mounted) _showMessage('搜索历史保存失败，本次搜索仍继续');
    }
    if (!mounted) return;
    setState(() {
      _keyword = query.inputKeyword;
      _query = query;
    });
    unawaited(_search());
  }

  Future<void> _observeSearchResults(
    Iterable<BaseComic> items, {
    required String sourceKey,
    required String operationId,
  }) async {
    final observations = buildOnlineSearchTagObservations(
      sourceKey: sourceKey,
      items: items,
      operationId: operationId,
    );
    try {
      if (!tagTranslationsReady) {
        try {
          await loadTagTranslations();
        } catch (_) {
          // The coordinator retains observations while the table is unavailable.
        }
      }
      if (tagTranslationsReady) {
        await UntranslatedTagCoordinator.instance.flushPending();
      }
      if (observations.isEmpty) return;
      await UntranslatedTagCoordinator.instance.observeBatch(observations);
    } catch (_) {
      // Tag collection is side data and must not affect search rendering.
    }
  }

  /// 切换源:弹窗只改临时选择,确认后原地应用新源并按同一已提交关键词重搜。
  Future<void> _changeSource() async {
    if (_dialogOpen) return;
    _dialogOpen = true;
    try {
      FocusScope.of(context).unfocus();
      final keys = _logic.searchableSources.map((e) => e.key).toList();
      final picked = await showDialog<String>(
        context: context,
        builder: (_) => _SourcePickerDialog(
          sourceKeys: keys,
          currentKey: _source.key,
        ),
      );
      if (!mounted || picked == null) return;

      // 弹窗关闭后重新校验:期间源可能被移除或登录态失效。
      final target = ComicSource.find(picked);
      if (target == null || target.searchPageData == null) {
        _showMessage('该源当前不可搜索');
        return;
      }
      if (!target.isEnabled || (target.requiresLogin && !target.isLoggedIn)) {
        _showMessage('该源未登录');
        return;
      }
      if (target.key == _source.key) return;

      setState(() {
        _source = target;
        _query = _logic.initialQuery(target, keyword: _keyword);
        _option = resolveSearchOptionForSource(
          target,
          target.searchPageData!.defaultOption,
        );
      });
      unawaited(_search());
    } finally {
      _dialogOpen = false;
    }
  }

  /// 搜索选项:弹窗内只改临时选择,确认且值变化才重搜。
  Future<void> _changeOption() async {
    if (_dialogOpen) return;
    final data = _source.searchPageData;
    if (data == null || !_canChangeOption) return;
    _dialogOpen = true;
    try {
      FocusScope.of(context).unfocus();
      var draft = _query;
      String? draftError;
      final formKey = GlobalKey<FormState>();
      final picked = await showDialog<SearchQuery>(
          context: context,
          builder: (context) => StatefulBuilder(
              builder: (context, update) => AlertDialog(
                      title: const Text('搜索选项'),
                      content: SizedBox(
                          width: 480,
                          child: SingleChildScrollView(
                              child: Form(
                                  key: formKey,
                                  child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (draftError != null)
                                          Padding(
                                              padding: const EdgeInsets.only(
                                                  bottom: 12),
                                              child: Semantics(
                                                  liveRegion: true,
                                                  child: Text(draftError!,
                                                      style: TextStyle(
                                                          color:
                                                              Theme.of(context)
                                                                  .colorScheme
                                                                  .error)))),
                                        SearchOptionsForm(
                                            data: data,
                                            query: draft,
                                            onChanged: (v) => update(() {
                                                  draft = v;
                                                  draftError = null;
                                                }))
                                      ])))),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(context),
                            child: const Text('取消')),
                        FilledButton(
                            onPressed: () {
                              if (!(formKey.currentState?.validate() ??
                                  false)) {
                                return;
                              }
                              try {
                                final q = _logic.prepare(_source, draft);
                                draftError = null;
                                Navigator.pop(context, q);
                              } on FormatException catch (e) {
                                update(() => draftError = e.message);
                              }
                            },
                            child: const Text('确认'))
                      ])));
      if (!mounted ||
          picked == null ||
          picked == _query ||
          picked.sourceKey != _source.key) {
        return;
      }
      setState(() {
        _query = picked;
        _option = picked.option;
      });
      unawaited(_search());
    } finally {
      _dialogOpen = false;
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  List<Widget> _buildActions(bool wideLayout) {
    final canChangeOption = _canChangeOption;
    if (wideLayout) {
      return [
        IconButton(
            icon: Icon(_paginated
                ? Icons.view_day_outlined
                : Icons.auto_awesome_motion),
            tooltip: _paginated ? '切换连续浏览' : '切换分页浏览',
            onPressed: _toggleMode),
        IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '刷新搜索',
            onPressed: () => _search()),
        IconButton(
          icon: const Icon(Icons.dataset_outlined),
          tooltip: '切换源',
          onPressed: _changeSource,
        ),
        IconButton(
          icon: const Icon(Icons.tune),
          tooltip: '搜索选项',
          onPressed: canChangeOption ? _changeOption : null,
        ),
      ];
    }
    return [
      PopupMenuButton<int>(
        icon: const Icon(Icons.more_horiz),
        tooltip: '更多',
        onSelected: (value) {
          if (value == 0) {
            unawaited(_changeSource());
          } else if (value == 1) {
            unawaited(_changeOption());
          } else if (value == 2) {
            unawaited(_toggleMode());
          } else {
            unawaited(_search());
          }
        },
        itemBuilder: (context) => [
          PopupMenuItem<int>(
              value: 2, child: Text(_paginated ? '切换连续浏览' : '切换分页浏览')),
          const PopupMenuItem<int>(value: 3, child: Text('刷新搜索')),
          const PopupMenuItem<int>(
            value: 0,
            child: Row(
              children: [
                Icon(Icons.dataset_outlined, size: 20),
                SizedBox(width: 12),
                Flexible(child: Text('切换源')),
              ],
            ),
          ),
          PopupMenuItem<int>(
            value: 1,
            enabled: canChangeOption,
            child: const Row(
              children: [
                Icon(Icons.tune, size: 20),
                SizedBox(width: 12),
                Flexible(child: Text('搜索选项')),
              ],
            ),
          ),
        ],
      ),
    ];
  }

  Widget _buildPageControls({bool side = false}) {
    final controls = Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          IconButton(
              tooltip: '上一页',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              onPressed:
                  !_loading && _page > 1 ? () => _goPage(_page - 1) : null,
              icon: const Icon(Icons.chevron_left)),
          Text(_maxPage == null ? '第 $_page 页' : '$_page / $_maxPage 页'),
          if (_maxPage != null &&
              (_source.searchPageData?.supportsRandomAccess ?? false))
            TextButton(
                onPressed: _loading ? null : _jumpPage,
                child: const Text('跳页')),
          IconButton(
              tooltip: '下一页',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              onPressed: !_loading && (_maxPage == null || _page < _maxPage!)
                  ? () => _goPage(_page + 1)
                  : null,
              icon: const Icon(Icons.chevron_right))
        ]);
    return SafeArea(
        top: false,
        child: side
            ? SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 16), child: controls)
            : controls);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final visibleItems = _visibleItems;
    final searchBarHeight =
        (MediaQuery.textScalerOf(context).scale(20) + 24).clamp(56.0, 112.0);
    _lastRenderedItems = List<BaseComic>.of(visibleItems);
    return LayoutBuilder(
      builder: (context, constraints) {
        final wideLayout = constraints.maxWidth >= _wideLayoutThreshold;
        return Scaffold(
          appBar: AppBar(
            toolbarHeight: searchBarHeight,
            titleSpacing: 0,
            title: Container(
              height: searchBarHeight - 8,
              margin: const EdgeInsets.only(right: 4),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(20),
              ),
              child: TextField(
                controller: _keywordController,
                textInputAction: TextInputAction.search,
                onSubmitted: _submitSearch,
                decoration: InputDecoration(
                  hintText: '关键词',
                  border: InputBorder.none,
                  // 框内不再放装饰性搜索图标:顶栏已有提交按钮与切源/选项入口,
                  // 重复的放大镜只会挤占输入区。
                  contentPadding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                  suffixIcon: IconButton(
                    tooltip: '搜索',
                    icon: const Icon(Icons.search, size: 20),
                    onPressed: () => _submitSearch(_keywordController.text),
                  ),
                ),
              ),
            ),
            actions: _buildActions(wideLayout),
          ),
          body: Column(
            children: [
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Semantics(
                            label: _error!,
                            child: InkWell(
                                onTap: () => showDialog<void>(
                                    context: context,
                                    builder: (context) => AlertDialog(
                                            title: const Text('搜索错误'),
                                            scrollable: true,
                                            content: SelectableText(_error!),
                                            actions: [
                                              TextButton(
                                                  onPressed: () =>
                                                      Navigator.pop(context),
                                                  child: const Text('关闭'))
                                            ])),
                                child: Text(
                                  _error!,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: colorScheme.error),
                                ))),
                      ),
                      TextButton.icon(
                        onPressed: () => _failedPage == null
                            ? _search()
                            : _search(loadMore: true, targetPage: _failedPage),
                        icon: const Icon(Icons.refresh),
                        label: const Text('重试'),
                      ),
                    ],
                  ),
                ),
              if (!_paginated && _segmentStart > 1)
                Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text('当前连续内容从第 $_segmentStart 页开始')),
              Expanded(
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                          child: visibleItems.isEmpty &&
                                  !_loading &&
                                  _error == null
                              ? Center(
                                  child: Text(
                                      _items.isNotEmpty ? '本页结果已被屏蔽' : '无结果'))
                              : ListView.builder(
                                  controller: _scrollController,
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 8),
                                  itemCount:
                                      visibleItems.length + (_loading ? 1 : 0),
                                  itemBuilder: (context, index) {
                                    if (index >= visibleItems.length) {
                                      return const Padding(
                                        padding: EdgeInsets.all(16),
                                        child: Center(
                                            child: CircularProgressIndicator()),
                                      );
                                    }
                                    final comic = visibleItems[index];
                                    if (_blocking(comic) != null) {
                                      return BlockedComicPlaceholder(
                                          height: _itemHeight(comic));
                                    }
                                    // 卡片由公共组件渲染：它内部按当前源取配置
                                    // （readSearchComicTileDisplayConfig(source.key)），
                                    // 切源后当前 build 立即用新值，无需额外监听
                                    // （_source 变化一定伴随 setState）。
                                    return OnlineComicListItem(
                                      source: _source,
                                      comic: comic,
                                      onTap: () => _openComic(comic),
                                    );
                                  },
                                )),
                      if (_paginated && appdata.settings[64] == '1')
                        SizedBox(
                            width: 72, child: _buildPageControls(side: true)),
                    ]),
              ),
              if (_paginated && appdata.settings[64] != '1')
                _buildPageControls(),
              if (!_paginated &&
                  !_loading &&
                  (_maxPage == null || _segmentEnd < _maxPage!))
                TextButton.icon(
                    onPressed: () => _search(loadMore: true),
                    icon: const Icon(Icons.expand_more),
                    label: const Text('继续加载')),
            ],
          ),
        );
      },
    );
  }
}

/// 切换源弹窗:列出 registry 全部可搜索源,未登录项置灰不可选。
///
/// 弹窗只持有候选 key 与临时选择;登录态与可搜索性在每次 build 和确认时通过
/// [ComicSource.find] 重新解析,因此弹窗打开期间发生的登录失效不会被快照掩盖。
class _SourcePickerDialog extends StatefulWidget {
  const _SourcePickerDialog({
    required this.sourceKeys,
    required this.currentKey,
  });

  final List<String> sourceKeys;
  final String currentKey;

  @override
  State<_SourcePickerDialog> createState() => _SourcePickerDialogState();
}

class _SourcePickerDialogState extends State<_SourcePickerDialog> {
  late String? _selected = widget.currentKey;
  String? _error;

  ComicSource? _resolve(String key) {
    final source = ComicSource.find(key);
    if (source == null || !source.isEnabled || source.searchPageData == null) {
      return null;
    }
    return source;
  }

  bool _selectable(String key) {
    final s = _resolve(key);
    return s != null && (!s.requiresLogin || s.isLoggedIn);
  }

  void _confirm() {
    final key = _selected;
    if (key == null) return;
    final source = _resolve(key);
    if (source == null) {
      setState(() => _error = '该源当前不可搜索');
      return;
    }
    if (source.requiresLogin && !source.isLoggedIn) {
      setState(() => _error = '该源未登录');
      return;
    }
    Navigator.of(context).pop(key);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final anySelectable = widget.sourceKeys.any(_selectable);
    return AlertDialog(
      title: const Text('切换源'),
      contentPadding: const EdgeInsets.symmetric(vertical: 8),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RadioGroup<String>(
                groupValue: _selected,
                onChanged: (value) {
                  setState(() {
                    _selected = value;
                    _error = null;
                  });
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final key in widget.sourceKeys) _buildSourceTile(key),
                  ],
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                  child: Text(
                    _error!,
                    style: TextStyle(color: colorScheme.error),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: anySelectable ? _confirm : null,
          child: const Text('确认'),
        ),
      ],
    );
  }

  Widget _buildSourceTile(String key) {
    final source = _resolve(key);
    final loggedIn =
        source != null && (!source.requiresLogin || source.isLoggedIn);
    return RadioListTile<String>(
      value: key,
      enabled: source != null && loggedIn,
      title: Text(source?.name ?? key),
      subtitle: loggedIn ? null : Text(source == null ? '该源当前不可搜索' : '未登录'),
      selected: _selected == key,
    );
  }
}

/// 搜索选项弹窗:当前源的单值选项(四源均为"排序"语义)。
///
/// 空串是 EH/NH 的合法选项,返回 `null` 才表示取消。
class _SearchOptionPickerDialog extends StatefulWidget {
  const _SearchOptionPickerDialog({
    required this.options,
    required this.current,
  });

  final List<SearchOption> options;
  final String current;

  @override
  State<_SearchOptionPickerDialog> createState() =>
      _SearchOptionPickerDialogState();
}

class _SearchOptionPickerDialogState extends State<_SearchOptionPickerDialog> {
  late String _selected = widget.current;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('搜索选项'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('排序', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final option in widget.options)
                    ChoiceChip(
                      label: Text(option.label),
                      selected: _selected == option.value,
                      onSelected: (_) =>
                          setState(() => _selected = option.value),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_selected),
          child: const Text('确认'),
        ),
      ],
    );
  }
}
