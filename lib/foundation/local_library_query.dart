part of 'local_library.dart';

extension LocalLibraryQuery on LocalLibraryManager {
  Future<void> refresh() {
    invalidateManagedDownloads();
    final activeTask = _refreshTask;
    if (activeTask != null) {
      return activeTask;
    }

    late final Future<void> task;
    task = _refreshInternal().whenComplete(() {
      if (identical(_refreshTask, task)) {
        _refreshTask = null;
      }
    });
    _refreshTask = task;
    return task;
  }

  Future<void> ensureLoaded() async {
    if (_loaded) {
      return;
    }
    await refresh();
  }

  /// 资料变更后需要新快照时，先等旧扫描退出，再读取当前来源。
  /// 普通 refresh 仍合并进行中的扫描；这里不能把旧扫描标成新代资料就绪。
  Future<void> refreshAfterCurrent() async {
    final active = _refreshTask;
    if (active != null) {
      try {
        await active;
      } catch (_) {
        // 旧扫描失败仍允许重新读取；新扫描的异常交给调用方处理。
      }
    }
    await refresh();
  }

  Future<List<LocalLibrarySource>> getSources() async {
    return List<LocalLibrarySource>.from(await _buildSources());
  }

  void invalidateManagedDownloads() {
    _managedDownloadsGeneration++;
    _managedDownloadsSnapshot = null;
    _managedDownloadsVersion = null;
    _managedDownloadsLoadTask = null;
  }

  Future<List<LocalLibraryComicItem>> getManagedDownloads(
      {bool forceRefresh = false, bool cacheSnapshot = false}) {
    // Existing callers expect a fresh read after direct library mutations.
    // Only the version-aware illustration page opts into retained snapshots.
    if (!cacheSnapshot && _managedDownloadsLoadTask == null) {
      invalidateManagedDownloads();
    }
    // Settings are small strings; no file/DB probes belong in the cache key.
    final version =
        '${App.dataPath}|$managedDataSourceMode|${App.localDataVersion.value}|'
        '${App.serviceConfigVersion.value}|${jsonEncode(appdata.settings)}';
    if (forceRefresh || _managedDownloadsVersion != version) {
      invalidateManagedDownloads();
      _managedDownloadsVersion = version;
    }
    final snapshot = _managedDownloadsSnapshot;
    if (snapshot != null) return Future.value(List.of(snapshot));
    final activeTask = _managedDownloadsLoadTask;
    if (activeTask != null) {
      return activeTask;
    }

    late final Future<List<LocalLibraryComicItem>> task;
    final generation = _managedDownloadsGeneration;
    task = _loadManagedDownloadsInternal().then((items) {
      if (generation == _managedDownloadsGeneration) {
        _managedDownloadsSnapshot = List.of(items);
        _queueChangedCovers(items);
      }
      return items;
    }).whenComplete(() {
      if (identical(_managedDownloadsLoadTask, task)) {
        _managedDownloadsLoadTask = null;
      }
    });
    _managedDownloadsLoadTask = task;
    return task;
  }

  Future<int> get downloadCount async {
    await ensureLoaded();
    return cachedDownloadCount;
  }

  int get cachedDownloadCount =>
      _items.where((item) => item.isManagedDownloadItem).length;

  int get cachedAlbumCount => _items.where((item) => item.isAlbum).length;

  /// 图集列表页每个源卡片点进去展示的就是 `entry.children`，此处对所有作为
  /// 卡片出现的源（`supportsCollectionShell`）的子项数求和，使「我」页面计数
  /// 与列表卡片子项之和一致（例如 `.qq` 合集源算它的 8 个子项，而非算 1 个源）。
  int get cachedAlbumChildrenCount => _storageEntries
      .where((entry) => entry.source.supportsCollectionShell)
      .fold<int>(0, (sum, entry) => sum + entry.comicCount);

  int get cachedVisibleCount {
    final albumOnly =
        appdata.settings[localLibraryAlbumOnlySettingIndex] != '0';
    return albumOnly ? cachedAlbumChildrenCount : cachedCount;
  }

  Future<List<LocalLibraryStorageEntry>> getStorageEntries() async {
    await ensureLoaded();
    return List<LocalLibraryStorageEntry>.from(_storageEntries);
  }

  LocalLibraryComicItem? findCachedById(String id) {
    final identity = localCoverIdentityForAlias(id);
    if (identity != null) {
      final currentPath = localCoverCurrentPath(identity);
      if (currentPath == null) return null;
      final item = _idIndex[localCoverReference(identity)];
      return item != null &&
              _sameLocalReaderPath(item.fileSystemPath!, currentPath)
          ? item
          : null;
    }
    if (id.startsWith('local_work::')) return null;
    return _idIndex[id] ?? _aliasIndex[id];
  }

  LocalLibraryComicItem? findCachedByCandidates(Iterable<String> candidates) {
    for (final candidate in candidates) {
      final normalized = candidate.trim();
      if (normalized.isEmpty) {
        continue;
      }
      final item = findCachedById(normalized);
      if (item != null) {
        return item;
      }
    }
    return null;
  }

  /// 同作品可能存在于多个根，封面按已有候选索引尝试，不逐卡扫描全库。
  Iterable<LocalLibraryComicItem> findCachedCoverCandidates(Iterable<String> ids) sync* {
    final seen = <LocalLibraryComicItem>{};
    for (final id in ids) {
      if (localCoverIdentityForAlias(id) != null || id.startsWith('local_work::')) {
        final local = findCachedById(id);
        if (local != null && seen.add(local)) yield local;
        continue;
      }
      for (final item in _coverCandidateIndex[id]?.reversed ?? const <LocalLibraryComicItem>[]) {
        if (seen.add(item)) yield item;
      }
    }
  }

  /// 立即从内存缓存中驱逐与 [candidates] 匹配的条目。
  ///
  /// 用于删除操作完成后立即使旧缓存失效，避免 [checkDownloadedState]
  /// 在 [LocalLibraryManager.refresh] 完成前读到旧数据。
  /// 下一次 [refresh] 或 [ensureLoaded] 后缓存会被完整重建，无需额外处理。
  void evictCachedCandidates(Iterable<String> candidates) {
    LocalLibraryComicItem? found;
    for (final candidate in candidates) {
      final normalized = candidate.trim();
      if (normalized.isEmpty) continue;
      found = findCachedById(normalized);
      if (found != null) break;
    }
    if (found == null) return;
    _items.remove(found);
    _idIndex.removeWhere((_, item) => identical(item, found));
    _aliasIndex.removeWhere((_, item) => identical(item, found));
    for (final entries in _coverCandidateIndex.values) {
      entries.removeWhere((item) => identical(item, found));
    }
  }

  Future<LocalLibraryComicItem?> findById(String id) async {
    await ensureLoaded();
    return findCachedById(id);
  }

  Future<LocalLibraryComicItem?> findByCandidates(
      Iterable<String> candidates) async {
    await ensureLoaded();
    return findCachedByCandidates(candidates);
  }

  Future<int> get totalCount async => (await getAll()).length;

  int get cachedCount => _items.length;

  bool get isLoaded => _loaded;
}
