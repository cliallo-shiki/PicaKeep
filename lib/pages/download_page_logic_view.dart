part of 'download_page.dart';

extension DownloadPageLogicView on DownloadPageLogic {
  /// 绑定中文标签翻译表（简/繁）：已下载页的中文搜索建议与别名反查依赖它。
  ///
  /// 45 号第二批真机反馈：`LocalSearchController._tagTranslationsReady` 初始为
  /// false——不置真时控制器不做中文翻译逆查、`tagAliasesForTag` 也只在表已加载
  /// 时才有结果，于是「伊落玛丽」只能做标题字面匹配、中文输入没有建议。
  ///
  /// `DownloadPageLogic` 是 `StateController` 不是 `State`，没有 `mounted`；
  /// 用 [_searchTagTranslationListener] 是否为 null 判断页面是否还活着。
  void ensureSearchTagTranslationsLoaded() {
    if (_searchTagTranslationListener != null) return;
    _searchTagTranslationListener = _applySearchTagTablesReady;
    tagTranslationChanges.addListener(_searchTagTranslationListener!);
    // 简体表：就绪后置 ready 并重放（对齐 LocalSearchPage.initState）。
    loadTagTranslations().then((_) {
      if (_searchTagTranslationListener == null) return; // 页面已销毁
      _applySearchTagTablesReady();
    }).catchError((_) {});
    // 繁体表用于繁体译名反查；不阻塞首帧，就绪后由监听重放。
    unawaited(loadTagTranslationsTW().catchError((_) {}));
  }

  /// 标签表就绪/替换后的统一收口：置 ready、重算建议、按当前关键词强制重放。
  void _applySearchTagTablesReady() {
    if (_searchTagTranslationListener == null) return;
    _searchController.setTagTranslationsReady(
      tagTranslationsReady,
      recomputeSuggestions: searchMode,
    );
    // TW 表晚到不改变 ready（已为 true），但翻译逆查结果会变，必须显式重算。
    if (searchMode) _searchController.updateSuggestions();
    try {
      update();
    } catch (_) {
      // 页面销毁后 StateController 的 updater 可能已移除；忽略。
    }
    if (keyword_.isEmpty) return;
    // `find()` 对相同关键词会短路，这里必须强制按新表重算别名后重放。
    keyword = keyword_;
    find(force: true);
  }

  void bindLocalDataRefresh() {
    if (_localDataListener != null) return;
    _localDataListener ??= _refreshFromNotifier;
    _serviceStateListener ??= _refreshFromNotifier;
    App.localDataVersion.addListener(_localDataListener!);
    App.serviceConfigVersion.addListener(_serviceStateListener!);
    App.serviceRuntimeVersion.addListener(_serviceStateListener!);
    ensureSearchTagTranslationsLoaded();
    final generation = ++_favoriteBindingGeneration;
    _favoriteSubscription =
        LocalFavoritesManager().allFoldersStream.listen((_) {
      if (generation != _favoriteBindingGeneration) return;
      _favoriteRefreshPending = true;
      _scheduleFavoriteRefresh();
    });
  }

  void unbindLocalDataRefresh() {
    _favoriteBindingGeneration++;
    _favoriteSubscription?.cancel();
    _favoriteSubscription = null;
    _favoriteRefreshTimer?.cancel();
    _favoriteRefreshTimer = null;
    _favoriteRefreshPending = false;
    final localListener = _localDataListener;
    if (localListener != null) {
      App.localDataVersion.removeListener(localListener);
      _localDataListener = null;
    }

    final serviceListener = _serviceStateListener;
    if (serviceListener != null) {
      App.serviceConfigVersion.removeListener(serviceListener);
      App.serviceRuntimeVersion.removeListener(serviceListener);
      _serviceStateListener = null;
    }

    final tagListener = _searchTagTranslationListener;
    if (tagListener != null) {
      tagTranslationChanges.removeListener(tagListener);
      _searchTagTranslationListener = null;
    }
  }

  bool get _usesManagedDownloadSources =>
      normalizeManagedDataSourceMode(
          appdata.settings[managedDataSourceModeSettingIndex]) !=
      managedDataSourceModeCurrentOnly;

  bool get _hasConfiguredRemoteServer => normalizeRemoteServerAddressValue(
        appdata.settings[remoteServerAddressSettingIndex],
      ).isNotEmpty;

  bool get _isRemoteRootPage => remoteRootId?.trim().isNotEmpty == true;

  bool get _shouldStrictlyUseRemoteData => _isRemoteRootPage;

  bool get showSourceSelector =>
      !_isRemoteRootPage && (remoteAvailable || _hasConfiguredRemoteServer);

  bool get shouldAutoRefreshOnResume => _view != _DownloadedLibraryView.local;

  void forceRemoteRefresh() {
    _forceRemoteRefreshOnNextReload = true;
    if (_isDeletingItems) {
      return;
    }
    refresh();
  }

  bool get showManualRemoteRefreshButton =>
      !selecting &&
      !searchMode &&
      (_view == _DownloadedLibraryView.remote ||
          _view == _DownloadedLibraryView.aggregate);

  void triggerManualRemoteRefresh() {
    final now = DateTime.now();
    final lastTriggeredAt = _lastManualRemoteRefreshAt;
    if (lastTriggeredAt != null &&
        now.difference(lastTriggeredAt) < const Duration(milliseconds: 1500)) {
      return;
    }
    _lastManualRemoteRefreshAt = now;
    _forceRemoteRefreshOnNextReload = true;
    refresh();
  }

  Future<void> _setView(_DownloadedLibraryView nextView) async {
    if (_view == nextView) {
      return;
    }
    _view = nextView;
    appdata.settings[downloadedLibraryViewSettingIndex] =
        _downloadedLibraryViewToSetting(nextView);
    await appdata.updateSettings();
    refresh();
  }

  void change() {
    loading = !loading;
    try {
      update();
    } catch (e) {
      // ignore
    }
  }

  /// 执行搜索过滤。
  ///
  /// 匹配统一走 `local_search_core.matchesLocalDownloadedItem`（本地与远程
  /// item 共用），关键词先按本地搜索语法规范化（剥引号、namespace 单复数
  /// 归一），再反查标签别名。过滤遍历大量条目时不应占住当前帧，因此先让出
  /// 一次事件队列；每次调用递增 `_searchRevision`，任务返回后若已不是最新请求
  /// 就丢弃，避免连续输入时旧结果覆盖新结果（同 `LocalSearchPage._search`）。
  ///
  /// [aliases] 由共享 [LocalSearchController] 按关键词推导；不传时保持旧入口
  /// 语义，在方法内用 `tagAliasesForTag` 现算（供 reload / 单测直接调用）。
  /// 空关键词仍同步恢复 `baseComics`，保证 reload 后首帧就有完整列表。
  void find({List<String>? aliases, bool force = false}) {
    final normalizedKeyword =
        normalizeLocalSearchKeyword(keyword).trim().toLowerCase();
    if (!force && normalizedKeyword == keyword_) {
      return;
    }
    final revision = ++_searchRevision;
    keyword = normalizedKeyword;
    keyword_ = normalizedKeyword;
    if (searchMode) {
      // reload 换过 baseComics 时补建建议数据源；同一批数据直接命中缓存。
      _refreshSearchChips();
    }
    if (normalizedKeyword.isEmpty) {
      comics = List<DownloadedItem>.from(baseComics);
      resetSelected(comics.length);
      return;
    }
    final effectiveAliases = aliases ?? tagAliasesForTag(normalizedKeyword);
    unawaited(_applyDownloadedSearchFilter(
      normalizedKeyword,
      effectiveAliases,
      revision,
    ));
  }

  /// 共享搜索控制器回调：关键词/别名已由控制器规范化与推导。
  void _applySharedSearch(LocalSearchQuery query) {
    keyword = query.keyword;
    find(aliases: query.aliases);
    update();
  }

  /// 切换搜索框显隐；打开时重建建议 chips，关闭时清空搜索恢复完整列表。
  void toggleSearchMode() {
    searchMode = !searchMode;
    searchInit = searchMode;
    if (searchMode) {
      _searchController.reset();
      _refreshSearchChips();
    } else {
      _searchController.reset();
      keyword = '';
      find();
    }
    update();
  }

  /// 按当前 `baseComics` 重建建议数据源（仅搜索框打开时调用）。
  void _refreshSearchChips() {
    final source = baseComics;
    if (identical(source, _searchChipsSource) && _searchController.chipsReady) {
      return;
    }
    _searchChipsSource = source;
    _searchController.setChips(
      _collectDownloadedSearchChips(source),
      recomputeSuggestions: searchMode,
    );
  }

  /// 从本地 + 远程已下载条目收集标签/作者 chips（按出现频次降序）。
  ///
  /// 与 `LocalSearchPage` 的 `collectChips` 同一口径（作者条目 `作者: 名字`，
  /// 标签条目原样）。只读 `item.tags`，不触发 `toJson()`——远程漫画的
  /// `toJson()` 会序列化全部剧集，逐个收集会卡住搜索框打开。
  List<String> _collectDownloadedSearchChips(List<DownloadedItem> items) {
    final tagFreq = <String, int>{};
    final authorFreq = <String, int>{};
    for (final item in items) {
      for (final tag in item.tags) {
        final value = tag.trim();
        if (value.isNotEmpty) {
          tagFreq[value] = (tagFreq[value] ?? 0) + 1;
        }
      }
      final author = _downloadedItemAuthor(item).trim();
      if (author.isNotEmpty) {
        authorFreq[author] = (authorFreq[author] ?? 0) + 1;
      }
    }
    final authors = authorFreq.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final tags = tagFreq.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return <String>[
      for (final entry in authors.take(200)) '作者: ${entry.key}',
      for (final entry in tags.take(400)) entry.key,
    ];
  }

  Future<void> _applyDownloadedSearchFilter(
    String normalizedKeyword,
    List<String> aliases,
    int revision,
  ) async {
    // reload 会整体替换 baseComics；快照用于判断过滤期间列表是否已被换掉。
    final source = baseComics;
    await Future<void>.delayed(Duration.zero);
    if (revision != _searchRevision || !identical(source, baseComics)) {
      return;
    }
    final results = source
        .where((element) => _matchesDownloadedItemForSearch(
              element,
              normalizedKeyword,
              aliases,
            ))
        .toList(growable: false);
    // 过滤期间可能又输入了新关键词（或 reload 换了 baseComics），丢弃旧结果。
    if (revision != _searchRevision || !identical(source, baseComics)) {
      return;
    }
    comics = results;
    resetSelected(comics.length);
    update();
  }

  bool get showRemoteDisconnectedHint =>
      _view == _DownloadedLibraryView.remote &&
      _hasConfiguredRemoteServer &&
      !remoteAvailable;

  bool get hasLoadIssue => _loadIssue != null;

  String? get loadIssueTitle => _loadIssue?.title;

  String? get loadIssueDetail => _loadIssue?.detail;

  bool get loadIssueTimedOut => _loadIssue?.timedOut ?? false;

  String get remoteServerAddressText => normalizeRemoteServerAddressValue(
        appdata.settings[remoteServerAddressSettingIndex],
      );

  String emptyStatePathText() {
    if (_view == _DownloadedLibraryView.remote) {
      return '远程服务'.tl;
    }
    final mode = normalizeManagedDataSourceMode(
      appdata.settings[managedDataSourceModeSettingIndex],
    );
    final currentPath = (DownloadManager().path ?? appdata.settings[22]).trim();
    final originalPath =
        appdata.settings[originalDownloadDirSettingIndex].trim();
    final localText = switch (mode) {
      managedDataSourceModeCurrentAndOriginal => [
          if (currentPath.isNotEmpty) currentPath,
          if (originalPath.isNotEmpty && originalPath != currentPath)
            originalPath,
        ].join(' / '),
      managedDataSourceModeOriginalOnly => originalPath,
      _ => currentPath,
    };
    if (_view == _DownloadedLibraryView.aggregate && remoteAvailable) {
      return [
        if (localText.isNotEmpty) localText,
        '远程服务'.tl,
      ].join(' / ');
    }
    return localText;
  }
}
