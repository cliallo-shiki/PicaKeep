part of 'local_favorites.dart';

/// 条目写入（新增 / 删除 / 改信息 / 排序）。
///
/// 公开入口全部返回**持久完成 Future**并排进同一串行队列；`WithoutNotification`
/// 版本只给 `LocalFavoriteGroupService` 在队列内调用（它负责统一 emit 与属主同步）。
extension LocalFavoritesManagerComics on LocalFavoritesManager {
  void _insertComic(Database db, String folder, FavoriteItem comic, int order) {
    _favoritedTargetsDirty = true;
    final tableName = _folderTableNameInDb(folder, db);
    if (tableName == null) {
      throw Exception('Folder does not exist');
    }
    final storageTypeKey = ComicSourceTypeRegistry.storageTypeOf(
        SourceTypeDomain.favorite, comic.type.key);
    db.execute("""
        insert into "$tableName" (target, name, author, type, tags, cover_path, time, display_order)
        values (?, ?, ?, ?, ?, ?, ?, ?);
      """, [
      comic.target,
      comic.name,
      comic.author,
      storageTypeKey,
      comic.tags.join(','),
      comic.coverPath,
      comic.time,
      order,
    ]);
    _coverOwnersDirty = true;
  }

  bool _hasComicInDb(
    Database db,
    String folder,
    String target,
    Iterable<int> typeKeys,
  ) {
    final keys = typeKeys.toList(growable: false);
    final tableName = _folderTableNameInDb(folder, db);
    if (target.isEmpty || keys.isEmpty || tableName == null) {
      return false;
    }
    final placeholders = List.filled(keys.length, '?').join(', ');
    final res = db.select("""
        select 1 from "$tableName"
        where target == ? and type in ($placeholders)
        limit 1;
      """, [target, ...keys]);
    return res.isNotEmpty;
  }

  bool _deleteComicInDb(
    Database db,
    String folder,
    String target,
    Iterable<int> typeKeys,
  ) {
    final keys = typeKeys.toList(growable: false);
    final tableName = _folderTableNameInDb(folder, db);
    if (target.isEmpty || keys.isEmpty || tableName == null) return false;
    final placeholders = List.filled(keys.length, '?').join(', ');
    final matching = db.select(
      'select 1 from "$tableName" where target == ? '
      'and type in ($placeholders) limit 1;',
      [target, ...keys],
    );
    if (matching.isEmpty) return false;
    db.execute(
      'delete from "$tableName" where target == ? '
      'and type in ($placeholders);',
      [target, ...keys],
    );
    _favoritedTargetsDirty = true;
    _coverOwnersDirty = true;
    return true;
  }

  bool comicExists(String folder, String target, int type) {
    if (_isPendingFolder(folder)) {
      return false;
    }
    final typeKeys = _equivalentTypeList(type);
    for (final db in _dbsForFolder(folder)) {
      if (_hasComicInDb(db, folder, target, typeKeys)) {
        return true;
      }
    }
    return false;
  }

  /// 添加条目；返回真实状态（added / alreadyPresent / failed 不会出现在这里）。
  Future<LocalFavoriteAddStatus> addComic(
    String folder,
    FavoriteItem comic, [
    int? order,
  ]) =>
      LocalFavoriteGroupService.instance.addComicAsync(folder, comic, order);

  Future<LocalFavoriteAddStatus> addComicWithResult(
    String folder,
    FavoriteItem comic, [
    int? order,
  ]) =>
      LocalFavoriteGroupService.instance.addComicAsync(folder, comic, order);

  /// 队列内版本：不做 emit、不同步属主；由服务统一补齐。
  LocalFavoriteAddStatus addComicWithoutNotification(
    String folder,
    FavoriteItem comic, [
    int? order,
  ]) {
    if (!_getFolderNameStrings().contains(folder)) {
      throw Exception("Folder does not exists");
    }
    final db = _dbForFolderWrite(folder);
    final typeKeys = _equivalentTypeList(comic.type.key);
    if (_hasComicInDb(db, folder, comic.target, typeKeys)) {
      return LocalFavoriteAddStatus.alreadyPresent;
    }
    _insertComic(db, folder, comic, order ?? (_maxValueInDb(db, folder) + 1));
    return LocalFavoriteAddStatus.added;
  }

  /// Each relation commits independently; yielding never changes its target store.
  Future<LocalFavoriteBatchResult> addComicsToFolders(
    Iterable<String> folders,
    Iterable<FavoriteItem> comics, {
    Iterable<String> createdFolders = const [],
    Map<String, String> folderCreationFailures = const {},
    void Function(int completed, int total)? onProgress,
  }) =>
      LocalFavoriteGroupService.instance.addComicsToFoldersAsync(
        folders,
        comics,
        createdFolders: createdFolders,
        folderCreationFailures: folderCreationFailures,
        onProgress: onProgress,
      );

  /// 队列内版本；emit 与属主同步由服务统一负责。
  Future<LocalFavoriteBatchResult> addComicsToFoldersWithoutNotification(
    Iterable<String> folders,
    Iterable<FavoriteItem> comics, {
    Iterable<String> createdFolders = const [],
    Map<String, String> folderCreationFailures = const {},
    void Function(int completed, int total)? onProgress,
  }) async {
    final targets = folders.toSet();
    final unique = <(String, String), FavoriteItem>{};
    for (final item in comics) {
      unique.putIfAbsent(
          (
            item.target,
            ComicSourceTypeRegistry.canonicalIdentityOf(
                SourceTypeDomain.favorite, item.type.key)
          ),
          () => item);
    }
    final generation = _storageGeneration;
    final mode = managedDataSourceMode;
    final results = <LocalFavoriteRelationResult>[];
    final total = targets.length * unique.length;
    var storageChanged = !_storageReady;
    for (final folder in targets) {
      for (final item in unique.values) {
        storageChanged |= generation != _storageGeneration ||
            mode != managedDataSourceMode ||
            !_storageReady;
        var status = LocalFavoriteAddStatus.failed;
        String? error =
            storageChanged ? '收藏数据源已变化，请重试' : folderCreationFailures[folder];
        if (error == null) {
          try {
            status = addComicWithoutNotification(folder, item);
          } catch (e) {
            error = e.toString();
          }
        }
        results.add(LocalFavoriteRelationResult(
            folder, item.target, item.type, status,
            error: error));
        if (results.length % 32 == 0 && results.length < total) {
          onProgress?.call(results.length, total);
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
      }
    }
    onProgress?.call(total, total);
    return LocalFavoriteBatchResult(results,
        createdFolders: createdFolders,
        folderCreationFailures: folderCreationFailures);
  }

  Future<void> deleteComic(String folder, FavoriteItem comic) =>
      LocalFavoriteGroupService.instance.deleteComicAsync(folder, comic);

  /// 删除条目。[type] 是 `FavoriteType`（保持旧签名）。
  Future<void> deleteComicWithTarget(
    String folder,
    String target,
    FavoriteType type,
  ) =>
      LocalFavoriteGroupService.instance
          .deleteComicWithTargetAsync(folder, target, type.key);

  bool deleteComicWithoutNotification(String folder, FavoriteItem comic) {
    final typeKeys = _equivalentTypeList(comic.type.key);
    var changed = false;
    for (final db in _dbsForFolder(folder)) {
      if (_deleteComicInDb(db, folder, comic.target, typeKeys)) changed = true;
    }
    return changed;
  }

  bool deleteComicWithTargetWithoutNotification(
    String folder,
    String target,
    int type,
  ) {
    final typeKeys = _equivalentTypeList(type);
    var changed = false;
    for (final db in _dbsForFolder(folder)) {
      if (_deleteComicInDb(db, folder, target, typeKeys)) changed = true;
    }
    return changed;
  }

  /// 按 target 批量改标签（跨主/次库）。**只按 target 过滤**，多源同 ID 会串改；
  /// 按来源更新请用 [updateComicInfo]。
  Future<void> editTags(
    String target,
    String folder,
    List<String> tags,
  ) =>
      LocalFavoriteGroupService.instance.editTagsAsync(folder, target, tags);

  /// 队列内版本；返回是否至少一条记录实际变化。
  bool editTagsWithoutNotification(
    String target,
    String folder,
    List<String> tags,
  ) {
    var changed = false;
    final nextTags = tags.join(',');
    for (final db in _dbsForFolder(folder)) {
      final tableName = _folderTableNameInDb(folder, db);
      if (tableName == null) continue;
      final quoted = tableName.replaceAll('"', '""');
      final differs = db.select(
        'select 1 from "$quoted" where target == ? and tags is not ? limit 1;',
        [target, nextTags],
      );
      if (differs.isEmpty) continue;
      db.execute(
        'update "$quoted" set tags = ? where target == ?;',
        [nextTags, target],
      );
      changed = true;
    }
    return changed;
  }

  /// 按 `(target, type)` 把网络详情回写进本地收藏记录。
  ///
  /// 与 [editTags] 的关键区别：**`where` 必须同时匹配 target 与 type**。
  /// `editTags` 只按 target 过滤，同一 id 存在于多个源（例如 picacg 与 jm 都有
  /// 该 id）时会串改另一条记录；本方法用于"按来源更新"，必须带上 type。
  ///
  /// 只更新来源元数据（name / author / tags / cover_path）：
  /// - **不碰 `time`**（收藏时间语义，不能被在线的上传时间覆盖）；
  /// - **不碰 `display_order`**（用户手动排序）；
  /// - 找不到记录时返回 false，**不静默新建**（新建会让"更新"变成"加条目"）。
  ///
  /// [tags] 为 null 表示本次没拿到该源的列表口径标签 → **保留原值**
  /// （详情接口的全量标签口径不同，写进去会把卡片填满并稀释搜索命中）。
  Future<bool> updateComicInfo(
    String folder,
    String target,
    int type, {
    String? name,
    String? author,
    List<String>? tags,
    String? coverPath,
  }) =>
      LocalFavoriteGroupService.instance.updateComicInfoAsync(
        folder,
        target,
        type,
        name: name,
        author: author,
        tags: tags,
        coverPath: coverPath,
      );

  /// 队列内版本；emit 与属主同步由服务统一负责。
  bool updateComicInfoWithoutNotification(
    String folder,
    String target,
    int type, {
    String? name,
    String? author,
    List<String>? tags,
    String? coverPath,
  }) {
    if (target.isEmpty) return false;
    final db = _dbForFolderWrite(folder);
    final tableName = _folderTableNameInDb(folder, db);
    if (tableName == null) return false;
    final typeKeys = _equivalentTypeList(type);
    if (typeKeys.isEmpty) return false;
    final placeholders = List.filled(typeKeys.length, '?').join(', ');

    final row = db.select(
      'select name, author, tags, cover_path from "$tableName" '
      'where target == ? and type in ($placeholders) limit 1;',
      [target, ...typeKeys],
    );
    if (row.isEmpty) return false;
    final current = row.first;
    final sets = <String>[];
    final args = <Object?>[];
    final nextName = name?.trim();
    if (nextName != null &&
        nextName.isNotEmpty &&
        current['name']?.toString() != nextName) {
      sets.add('name = ?');
      args.add(nextName);
    }
    final nextAuthor = author?.trim();
    if (nextAuthor != null &&
        nextAuthor.isNotEmpty &&
        current['author']?.toString() != nextAuthor) {
      sets.add('author = ?');
      args.add(nextAuthor);
    }
    final nextTags = tags == null || tags.isEmpty ? null : tags.join(',');
    if (nextTags != null && current['tags']?.toString() != nextTags) {
      sets.add('tags = ?');
      args.add(nextTags);
    }
    final nextCoverPath = coverPath?.trim();
    if (nextCoverPath != null &&
        nextCoverPath.isNotEmpty &&
        current['cover_path']?.toString() != nextCoverPath) {
      sets.add('cover_path = ?');
      args.add(nextCoverPath);
    }
    if (sets.isEmpty) return false;

    db.execute(
      'update "$tableName" set ${sets.join(', ')} '
      'where target == ? and type in ($placeholders);',
      [...args, target, ...typeKeys],
    );
    return true;
  }

  Future<void> clearAll() => LocalFavoriteGroupService.instance.clearAll();

  /// 夹内漫画排序：`_dropFolder` 只是重建物理表，**不是语义删除**（06 §5.3.8）。
  Future<void> reorder(List<FavoriteItem> newFolder, String folder) =>
      LocalFavoriteGroupService.instance.reorder(newFolder, folder);

  void reorderWithoutNotification(List<FavoriteItem> newFolder, String folder) {
    if (!_getFolderNameStrings().contains(folder)) {
      throw Exception("Failed to reorder: folder not found");
    }
    final targetDb = _dbForFolderWrite(folder);
    final tableName = _folderTableNameInDb(folder, targetDb);
    if (tableName == null) {
      throw Exception("Failed to reorder: folder storage not found");
    }
    for (final db in _dbsForFolder(folder)) {
      _dropFolder(db, folder);
    }
    _createFolderTable(targetDb, tableName);
    for (int i = 0; i < newFolder.length; i++) {
      _insertComic(targetDb, folder, newFolder[i], i);
    }
  }

  Future<void> updateOrder(Map<String, int> order) =>
      LocalFavoriteGroupService.instance.updateOrder(order);

  void updateOrderWithoutNotification(Map<String, int> order) {
    for (final folder in order.keys) {
      final targetDbs = _dbsForFolder(folder);
      if (targetDbs.isEmpty) {
        _activeDb.execute("""
            insert or replace into folder_order (folder_name, order_value)
            values (?, ?);
          """, [folder, order[folder]]);
        continue;
      }
      for (final db in targetDbs) {
        db.execute("""
            insert or replace into folder_order (folder_name, order_value)
            values (?, ?);
          """, [folder, order[folder]]);
      }
    }
  }

  void onReadEnd(String favoriteId, FavoriteType favoriteType) {}
}
