/// 用户数据导入 / 导出，**格式与原项目 PicaComic 的 `.picadata` 互通**。
///
/// ## 包格式
///
/// `.picadata` 就是一个 zip，内含（不含下载时）：
///
/// ```text
/// appdata                      设置的 JSON —— 磁盘上叫 `settings`，打包时改名（与原项目一致）
/// history.db                   阅读历史
/// local_favorite.db            本地收藏（含自定义收藏夹，每个收藏夹是一张表）
/// local_favorite_groups.json   收藏分组元数据（本应用扩展；旧包/原项目包没有这一项）
/// cookies.db                   共用 cookie 库（nhentai 等走 SingleInstanceCookieJar）
/// query_collections.json       查询收藏与全局屏蔽词
/// comic_source/<name>          各源账号数据与各源独立 cookie 库
/// ```
///
/// ## 与原项目的差异（导入时必须转换，否则"数据在但显示未登录"）
///
/// 1. **cookie 库布局**
///    原项目共用一个 `cookies.db`；PicaKeep 各源独立。导入时要把那一份分发到：
///    `eh_cookies.db`、`jm_cookies.db`、`komiic/cookies.db`，以及共用的
///    `cookies.db`。分发是安全的 —— `loadForRequest(Uri)` 按域过滤，
///    某个库里多存了别的域的 cookie 不会被发出去。
///
/// 2. **账号字段**
///    - JM：原项目写 `id`，PicaKeep 要 `uid`，并需要 `token: 'logged_in'`
///      这个字面量标记（`ComicSource.isLoggedIn` 只看 `token` 非空）。
///    - nhentai：原数据常常只有 `{"account":"ok"}`，需要补 `token` 与 `name`。
///    - Komiic：文件名大小写不同（原项目 `Komiic.data` → `komiic.data`）。
///
/// 3. **settings 数组**
///    两边都是按索引存值的数组。实测前 95 项**含义一一对应**（PicaKeep 从原项目
///    派生，之后纯追加），所以导入只覆盖 `0..94` 的前缀外加下表的高号白名单，
///    **保留 PicaKeep 自己新增的那些**，避免把新功能的设置抹掉。
///
/// 4. **不含下载**
///    按需求不打包 `download.db` 与漫画文件。导入时若包里意外带了下载数据，
///    也只取其中的 `comic_source/`（原项目的打包逻辑会把非源目录塞进 download/）。
///
/// ## 备份范围（本文件的核心不变量）
///
/// 所有 mode（currentOnly / currentAndOriginal / originalOnly）与任何 service
/// override 下，导出的收藏内容**只有** `App.dataPath/local_favorite.db` 这一份
/// 物理库（文件存在才导）。不因 `currentAndOriginal` 增加原应用次库，不因
/// `originalOnly` 换成原库，也不因 override 改投别的根。
///
/// 与它配对的分组元数据只取**同一物理根**的上下文 sidecar；拿不到匹配 sidecar
/// 就按旧无分组格式导出并明确提示，绝不拿 ambient override 侧的组库顶替。
/// 导入的目标同样是固定的 `App.dataPath` 与匹配 sidecar，不写原库、不改全局 mode。
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart' as sqlite_open;
import 'package:sqlite3/sqlite3.dart';

import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/ai/ai_settings.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/comic_source_settings.dart';
import 'package:picakeep/foundation/favorite_query_display.dart';
import 'package:picakeep/foundation/jm_download_image_encoding.dart';
import 'package:picakeep/foundation/local_data_source.dart';
import 'package:picakeep/foundation/local_favorite_group_service.dart';
import 'package:picakeep/foundation/local_favorite_group_models.dart'
    show asciiLowerFavoriteGroupName, localFavoriteReservedFolderNames;
import 'package:picakeep/foundation/local_favorite_groups_transfer.dart';
import 'package:picakeep/foundation/log.dart';
import 'package:picakeep/foundation/query_collections.dart';
import 'package:picakeep/foundation/user_data_transfer_sqlite.dart';

/// 原项目 settings 数组里与 PicaKeep **含义一致**的前缀长度。
///
/// 实测依据：原项目 settings 默认 95 项且带含义注释，PicaKeep 121 项；
/// 抽查 index 8（代理）、22（下载目录）、27（颜色）、32（深色模式）、
/// 45/46（webdav）、50（语言）用法完全一致，说明是纯追加关系。
/// 导入时只覆盖这个前缀，PicaKeep 新增的设置项保持不动。
const int kPicacomicSettingsPrefixLength = 95;

/// 导出包名（与原项目一致）。
const String kUserDataFileExtension = 'picadata';
const String kUserDataDefaultFileName = 'userData.$kUserDataFileExtension';

/// 备份范围内唯一的收藏物理库文件名。
const String kFavoriteDatabaseFileName = 'local_favorite.db';

/// 高号设置里**允许被导入**的槽位。
///
/// 这些是"同版本显式字段"：包里真有这一项才覆盖，旧包没有就保留本机值。
/// 不在表里的高号槽（含 132/137/180 三个 AI 标签槽、133/134/…、175/176/178/179）
/// 一律**只保留本机值**：
///
/// - 132/137/180 是标签专用受保护 patch，导入不得取得写权限（§5.2.5）；
///   这也自然满足"不能只恢复 180 却不恢复 132" —— 三个槽一起保本机。
/// - 其余高号槽是各功能的私有状态（缓存策略、日志开关、打开方式、内存上限…），
///   旧备份没有权威，跨设备搬运还可能把不合适的值抄过去。
const Map<int, String> kUserDataImportableHighSettings = <int, String>{
  jmDownloadImageEncodingSettingIndex: 'JM 下载图片编码',
  favoriteQueryDisplayOrderSettingIndex: '收藏查询显示字段顺序',
  aiChineseReasoningSettingIndex: '请求中文 AI 思考',
};

/// 永久保留在本机、导入时**绝不写**的设置槽。
///
/// 与 [kUserDataImportableHighSettings] 互补：这里列的是"明确禁止"，注释说明原因，
/// 便于以后有人想顺手加回来时先看到理由。
const Map<int, String> kUserDataImportProtectedSettings = <int, String>{
  aiPromptTemplatesSettingIndex: 'AI 提示词标签（受保护 patch，导入不取得写权限）',
  aiPromptTemplatesInitializedSettingIndex: 'AI 标签一次性初始化标记（同上）',
  180: 'AI 默认标签迁移版本（同上）',
};

/// 导入 / 导出的结果。
class UserDataTransferResult {
  const UserDataTransferResult({
    required this.ok,
    required this.message,
    this.details = const <String>[],
    this.warnings = const <String>[],
  });

  final bool ok;
  final String message;

  /// 逐项结果，用于让用户看清到底搬了什么、跳过了什么。
  final List<String> details;

  /// 需要用户注意但不构成失败的情况（例如分组元数据缺失已降级、组名冲突已改名）。
  final List<String> warnings;

  UserDataTransferResult copyWith({
    List<String>? details,
    List<String>? warnings,
  }) =>
      UserDataTransferResult(
        ok: ok,
        message: message,
        details: details ?? this.details,
        warnings: warnings ?? this.warnings,
      );
}

// ── 与 I / F2 的接缝 ────────────────────────────────────────────────────────
//
// 本文件**不**自建串行锁、**不**自建 op 状态机、**不**直接 `writeAsString`、
// **不**直接写 SharedPreferences、**不**自己 `setManagedDataSourceMode`。
// 设置提交一律走 I 的 `SettingsCommitCoordinator`（经 `Appdata.settingsCommit`
// 取得进程级唯一队列）；组结构与根切换一律走 F2 的 `LocalFavoriteGroupService`。

/// 导出侧：按**显式物理根**取已提交的组元数据。
///
/// 生产实现直接调 F2 的 `LocalFavoriteGroupService.instance.exportCommittedBackup`
/// （它自己 settle/recover 该根 pending、冲突抛错不导出）。保留这层间接是为了
/// 让单测能注入"该根没有 sidecar"这类确定性返回，而不必伪造整个组库。
typedef FavoriteGroupsSnapshotProvider = Future<FavoriteGroupsPortableSnapshot?>
    Function({
  required String dataRootPath,
  required String legacyDatabasePath,
});

/// 导入侧：F2 的 durable import op。
///
/// 生产实现调 `runImportOperation`（阶段固定为
/// `prepared → legacyApplied → metadataCommitted → committed`，同 [opId] 重入
/// 即续跑）。本文件只提供不可变输入与预校验，阶段/恢复/pending 归 F2。
/// [onDurableOwnership] 仅在输入、索引与 journal 已持久后通知；通知前失败由 T 清理。
/// [transferredInputDirectoryPath] 是已有 op 记录负责终态清理的 T 输入目录。
typedef FavoriteGroupsImportCommitter = Future<FavoriteGroupsCommitOutcome>
    Function({
  required String dataRootPath,
  required FavoriteGroupsImportInputs inputs,
  void Function()? onDurableOwnership,
  String? transferredInputDirectoryPath,
});

/// F2 提交后的结果。
class FavoriteGroupsCommitOutcome {
  const FavoriteGroupsCommitOutcome({
    this.warnings = const <String>[],
    this.defaultGroupNameChanged = false,
    this.committedGroupCount = 0,
    this.createdGroups = const <String>[],
  });

  /// 组名冲突改名等需要告知用户的情况。
  final List<String> warnings;

  /// 是否采用了包内默认组名/序（仅"全新空目标"会为真）。
  final bool defaultGroupNameChanged;

  /// 本次实际提交的组数量（含被复用的本机组），仅用于结果摘要。
  final int committedGroupCount;

  /// F2 本次实际新建的组 ID（用于结果摘要）。
  final List<String> createdGroups;
}

/// 用户数据导入 / 导出。
///
/// 所有路径都基于 [App.dataPath]，与 `ComicSource.filePath`、各 manager 的
/// 存放位置保持一致。
class UserDataTransfer {
  UserDataTransfer._();

  static String get _dataPath => App.dataPath;
  static String get _comicSourceDir => p.join(_dataPath, 'comic_source');
  static String get _favoriteDatabasePath =>
      p.join(_dataPath, kFavoriteDatabaseFileName);

  /// 导出侧接缝（**仅测试**用；生产直接走 F2 组服务）。
  ///
  /// 之所以留这个，是因为"该物理根没有 sidecar"这类分支无法用真实组库低成本
  /// 构造；正常导入导出**不**经过它。
  static FavoriteGroupsSnapshotProvider? favoriteGroupsSnapshotProvider;

  /// 导入侧接缝（**仅测试**用；生产直接走 F2 组服务）。
  static FavoriteGroupsImportCommitter? favoriteGroupsImportCommitter;

  /// durable import 记录目录（默认在 `App.dataPath` 下的私有目录）。
  ///
  /// 生产上应指向 F2 的 context 目录；未注入时用本文件自己的子目录，
  /// 二者语义相同（都只是"按 op_id 取回同一份输入"的被动仓库）。
  static String? favoriteGroupsImportDirectoryOverride;

  /// 测试专用：注入带真实文件 IO 故障点的输入仓库。
  static FavoriteGroupsImportInputStore Function(String directoryPath)?
      favoriteGroupsImportInputStoreFactory;

  /// 测试专用：把 SQLite 临时输入的 IO 故障点透传给 helper（生产恒为 null）。
  ///
  /// 生产没有"删除失败"的可控入口，而"提交后清理失败仍算成功、解除故障后同 op
  /// 收敛"正是必须验证的契约，所以只开放这一个故障点，不改变任何真实路径。
  static Future<void> Function(String path, String point)? debugSqliteIoHook;

  /// 清空测试接缝。生产代码不调用它。
  static void resetIntegrationHooks() {
    favoriteGroupsSnapshotProvider = null;
    favoriteGroupsImportCommitter = null;
    favoriteGroupsImportDirectoryOverride = null;
    favoriteGroupsImportInputStoreFactory = null;
    debugSqliteIoHook = null;
  }

  /// 需要打进包里的**共用**文件（相对 [App.dataPath]）。
  static const List<String> _sharedFiles = <String>[
    'settings',
    'history.db',
    kFavoriteDatabaseFileName,
    'cookies.db',
  ];

  // ── 导出 ─────────────────────────────────────────────────────────────────

  /// 打包用户数据到 [outFile]。
  ///
  /// [includeDownloads] 目前恒为 false 的效果（按需求不含下载）；保留参数是为了
  /// 与原项目的两个导出选项对齐，将来若要支持下载数据可直接复用。
  static Future<UserDataTransferResult> export({
    required String outFile,
    bool includeDownloads = false,
  }) async {
    final details = <String>[];
    final warnings = <String>[];
    try {
      // 名字 → 字节。分组与数据库都以字节形式先在内存里就位，随后整包交给
      // worker 压缩：编码本身是纯 Dart，放到后台 isolate 不会卡住界面。
      final files = <String, Uint8List>{};

      files['query_collections.json'] = Uint8List.fromList(
        utf8.encode(jsonEncode(await QueryCollections.exportSnapshot())),
      );
      details.add('查询收藏与全局屏蔽词（版本2，含标签显示信息，独立于账号数据）');

      // ── 收藏库 + 分组元数据：**同一份**已提交快照 ──
      //
      // 关键不变量：包里的 `local_favorite.db` 与 `local_favorite_groups.json`
      // 必须来自**同一次**协调窗口。F2 的 `exportCommittedBackup` 在 settle
      // pending 后产出一份 closed 快照（`databasePath`）与配套元数据
      // （`groupsJson`），本文件只读那份快照，**绝不**在租约释放后再取第二份
      // —— 那时库可能已被改动，两份字节就会失配。
      final favoriteFile = File(p.join(_dataPath, kFavoriteDatabaseFileName));
      final hasFavoriteDb = await favoriteFile.exists();
      FavoriteGroupsPortableSnapshot? groupsSnapshot;
      String? ownedSnapshotPath;
      try {
        if (hasFavoriteDb) {
          final bundle = await _exportBundle();
          if (bundle != null) {
            // bundle 的快照归 T 所有：读完即删。
            ownedSnapshotPath = bundle.databasePath;
            warnings.addAll(bundle.warnings);
            final bytes = await File(bundle.databasePath).readAsBytes();
            files[kFavoriteDatabaseFileName] = bytes;
            details.add('$kFavoriteDatabaseFileName（已提交快照 '
                '${_kb(bytes.length)}）');
            final json = bundle.groupsJson;
            groupsSnapshot = json == null
                ? null
                : FavoriteGroupsPortableSnapshot.decode(json);
          } else {
            // 显式测试 provider：使用本文件自己的快照与注入 metadata。
            groupsSnapshot = await _captureFavoriteGroupsSnapshot(warnings);
            final bytes = await _snapshotFavoriteDatabase(details);
            files[kFavoriteDatabaseFileName] = bytes;
            details.add('$kFavoriteDatabaseFileName（${_kb(bytes.length)}）');
          }
        } else {
          details.add('跳过 $kFavoriteDatabaseFileName（不存在）');
        }

        if (groupsSnapshot == null) {
          details.add(hasFavoriteDb
              ? '分组元数据：无匹配的收藏分组元数据，按旧无分组格式导出'
                  '（导入后所有收藏夹归默认组）'
              : '跳过分组元数据（本次没有导出 local_favorite.db）');
        } else {
          final encoded = groupsSnapshot.encode();
          if (encoded.length > kFavoriteGroupsPortableMaxBytes) {
            throw FavoriteGroupsPortableException('分组元数据超过 4 MiB，无法导出');
          }
          files[kFavoriteGroupsPortableEntryName] = encoded;
          details.add('${groupsSnapshot.groups.length} 个组 / '
              '${groupsSnapshot.folders.length} 个夹的归属与顺序');
        }

        // settings 打包时**改名为 appdata**，与原项目导出一致 ——
        // 这样产出的文件能被原项目直接导入，反之亦然。
        for (final relative in _sharedFiles) {
          if (relative == kFavoriteDatabaseFileName) continue;
          final file = File(p.join(_dataPath, relative));
          if (!await file.exists()) {
            details.add('跳过 $relative（不存在）');
            continue;
          }
          final bytes = await file.readAsBytes();
          final entryName = relative == 'settings' ? 'appdata' : relative;
          files[entryName] = bytes;
          details.add('$entryName（${_kb(bytes.length)}）');
        }

        // 各源账号数据 + 各源独立 cookie 库，保持 comic_source/ 下的相对结构。
        final sourceDir = Directory(_comicSourceDir);
        if (await sourceDir.exists()) {
          await for (final entity in sourceDir.list(recursive: true)) {
            if (entity is! File) continue;
            final relative =
                p.relative(entity.path, from: _dataPath).replaceAll('\\', '/');
            // 日志与缓存不属于用户数据。
            if (relative.contains('/logs/') || relative.contains('/cache/')) {
              continue;
            }
            final bytes = await entity.readAsBytes();
            files[relative] = bytes;
            details.add('$relative（${_kb(bytes.length)}）');
          }
        }

        if (includeDownloads) {
          // 明确不做：下载数据量大（实测原始库 507 MB），且按需求排除。
          details.add('已按设置排除下载数据');
        }

        final encoded = await _encodeArchive(files);
        final out = File(outFile);
        await out.parent.create(recursive: true);
        await out.writeAsBytes(encoded, flush: true);
        details.add('输出：${out.path}（${_kb(encoded.length)}）');
        return UserDataTransferResult(
          ok: true,
          message: '已导出 ${details.length - 1} 项',
          details: details,
          warnings: warnings,
        );
      } finally {
        // 只清理**本文件拥有**的临时快照；F2 的目录/文件不碰。
        if (ownedSnapshotPath != null) {
          try {
            await _deleteOwnedSnapshot(ownedSnapshotPath);
          } catch (cleanupError) {
            warnings.add('导出已结束，临时快照清理待重试（$ownedSnapshotPath）：$cleanupError');
          }
        }
      }
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, 'UserDataTransfer', 'export failed: $e\n$s');
      return UserDataTransferResult(
        ok: false,
        message: '导出失败：$e',
        details: details,
        warnings: warnings,
      );
    }
  }

  /// 取 F2 的导出包（closed 快照 + 配套元数据）。
  ///
  /// 只有显式测试 provider 才走 helper 快照；生产的协调错误必须拒绝导出。
  static Future<LocalFavoriteExportBundle?> _exportBundle() async {
    if (favoriteGroupsSnapshotProvider != null) return null;
    return LocalFavoriteGroupService.instance
        .exportCommittedBackup(dataRoot: _dataPath);
  }

  /// 删除本文件自己那次导出的临时快照文件（连同其伴生文件）。
  static Future<void> _deleteOwnedSnapshot(String path) async {
    for (final candidate in <String>[
      path,
      '$path-journal',
      '$path-wal',
      '$path-shm',
    ]) {
      final type = await FileSystemEntity.type(candidate, followLinks: false);
      if (type == FileSystemEntityType.notFound) continue;
      if (type != FileSystemEntityType.file) {
        throw FileSystemException('导出快照清理对象不是普通文件', candidate);
      }
      await File(candidate).delete();
    }
  }

  /// 取 `App.dataPath/local_favorite.db` 的一致快照字节。
  ///
  /// 快照文件写在临时目录里，导出结束后即可丢弃；这里把它读成字节是为了让整包
  /// 一次性交给 worker 压缩（快照生成本身已释放对源库的持有）。
  static Future<Uint8List> _snapshotFavoriteDatabase(
      List<String> details) async {
    final sourcePath = _favoriteDatabasePath;
    final length = await File(sourcePath).length();
    if (length == 0) {
      details.add('$kFavoriteDatabaseFileName（空库，按空快照导出）');
    }
    final tempDir = await Directory.systemTemp.createTemp('pk_udt_export_');
    try {
      final snapshotPath = p.join(tempDir.path, kFavoriteDatabaseFileName);
      final snapshot = await createSqliteConsistentSnapshot(
        sourcePath: sourcePath,
        destinationPath: snapshotPath,
      );
      details.add('$kFavoriteDatabaseFileName（一致性快照 '
          '${_kb(snapshot.byteLength)}，${snapshot.mode.name}）');
      return await File(snapshotPath).readAsBytes();
    } finally {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// 取匹配当前物理根的分组元数据；没有匹配就返回 null（调用方降级为旧格式）。
  static Future<FavoriteGroupsPortableSnapshot?> _captureFavoriteGroupsSnapshot(
    List<String> warnings,
  ) async {
    final provider = favoriteGroupsSnapshotProvider;
    if (provider == null) return null;
    try {
      return await provider(
        dataRootPath: _dataPath,
        legacyDatabasePath: _favoriteDatabasePath,
      );
    } catch (e) {
      // 协调冲突（pending 未 settle）必须让导出明确失败，而不是悄悄降级。
      warnings.add('收藏分组元数据不可用：$e');
      rethrow;
    }
  }

  // ── 导入 ─────────────────────────────────────────────────────────────────

  /// 从 `.picadata` 导入。
  ///
  /// 策略：**账号 / cookie / 设置按包内内容覆盖，历史与本地收藏合并**。
  /// 合并而不是覆盖，是因为这两份数据里"多"比"少"好 —— 覆盖会把用户在本应用
  /// 里积累的记录抹掉，而合并最坏只是留下一条重复的阅读记录。
  ///
  /// 收藏分组走 **durable import op**：
  /// 预校验 → 持久不可变输入（DB 副本 + 组快照 + 目标 + 映射意图）→
  /// 目标库单事务 merge → 组元数据提交 → 收据清理。每个窗口失败后重放同一 op
  /// 都得到同一结果（`INSERT OR REPLACE` + `(origin_id, source_group_id)` 映射）。
  /// ## 并发
  ///
  /// 整个导入窗口（预检回收 → 写入/合并 → 收尾）在**同一把进程级锁**内执行，见
  /// [runWithOwnedSqliteInputLock]。没有它，两个并发导入会互相破坏固定槽证据：
  /// A 的预检可能正好落在 B 的"owner 已发布、payload 未 rename"窗口，把 B 的证据
  /// 当残留删掉，B 的 rename 随之失败并留下无 owner、永久 blocked 的槽。内部对
  /// [recoverOwnedSqliteTempInputs] / merge / writeVerified 的调用可重入，不会自死锁。
  static Future<UserDataTransferResult> import(String picadataPath) {
    return runWithOwnedSqliteInputLock(() => _importLocked(picadataPath));
  }

  static Future<UserDataTransferResult> _importLocked(
      String picadataPath) async {
    final details = <String>[];
    final warnings = <String>[];
    FavoriteGroupsImportInputStore? preparedStore;
    FavoriteGroupsImportInputs? preparedInputs;
    var handedToGroupsCommitter = false;
    try {
      final file = File(picadataPath);
      if (!await file.exists()) {
        return const UserDataTransferResult(
          ok: false,
          message: '文件不存在',
        );
      }
      final entries = await _decodeArchive(await file.readAsBytes());
      if (entries.isEmpty) {
        return const UserDataTransferResult(
          ok: false,
          message: '压缩包是空的',
        );
      }

      // ── 0. 预检：回收上一次导入**可验证为自有**的临时 SQLite 输入 ──
      //
      // 上一次导入可能已经提交、但 finally 删除失败（Windows 句柄/杀毒常见）。
      // 那种残留由 owner sidecar 证明归属后在这里清掉；**本包字节不同也不影响**
      // ——归属不靠"字节和这次一样"。
      //
      // 预检结果分三档，只有第一档会动文件：
      // 1. 可证明自有 → 清掉；
      // 2. 证据明确不可信（外来同名/owner 非法/不符）→ 保留 + warning，硬冲突仍由
      //    后续 `_claimOwnedSqliteInput` 明确失败；
      // 3. 读不出来（占用/权限/瞬断/非 UTF-8）→ 保留 + warning，业务改走 nonce
      //    旁路，**不让有效包失败**。
      //
      // 兜底 catch 只为"预检自身崩了"兜底；它不承担业务正确性——写/合并的失败照旧
      // 让导入返回 ok:false。
      try {
        final recovery = await recoverOwnedSqliteTempInputs(
          dataPath: _dataPath,
          databaseFileNames: const <String>[
            'history.db',
            kFavoriteDatabaseFileName,
          ],
          debugIoHook: debugSqliteIoHook,
        );
        if (recovery.cleanedSlots.isNotEmpty) {
          details.add('已回收上次导入的临时 SQLite 输入（'
              '${recovery.cleanedSlots.length} 处）');
        }
        for (final blocked in recovery.blockedSlots) {
          warnings.add('临时 SQLite 输入无法证明归属，已保留未删：$blocked');
        }
        for (final unreadable in recovery.unreadableSlots) {
          warnings.add('临时 SQLite 输入暂不可读，已保留未删并改用一次性临时文件：'
              '$unreadable');
        }
      } catch (error) {
        // 兜底：预检自身异常不得中断本次导入。
        warnings.add('临时 SQLite 输入预检未能完成，已跳过（不影响本次导入）：$error');
      }

      // ── 1. 预校验分组元数据（在动任何库之前）──
      final favoriteBytes = entries[kFavoriteDatabaseFileName];
      final groupsBytes = entries[kFavoriteGroupsPortableEntryName];
      if (groupsBytes != null && favoriteBytes == null) {
        throw FavoriteGroupsPortableException(
            '分组元数据存在，但包内缺少 $kFavoriteDatabaseFileName');
      }
      final knownFolderNames = groupsBytes == null
          ? null
          : await _legacyFolderNamesIn(favoriteBytes!);
      final groupsSnapshot = groupsBytes == null
          ? null
          : FavoriteGroupsPortableSnapshot.decode(
              groupsBytes,
              knownLegacyFolderNames: knownFolderNames,
            );
      if (groupsBytes != null && groupsSnapshot == null) {
        throw FavoriteGroupsPortableException('分组元数据解析失败');
      }

      // ── 2. 没有分组元数据的包：旧格式，全部归默认组 ──
      // 有分组元数据则必须由组服务提交；见第 4 步。

      // ── 3. durable prepare：先把不可变输入落盘（**未动任何库**）──
      //
      // 映射的最终决策归 F2：只有它知道本机现有组、既有 `(origin_id,
      // source_group_id)` 映射与"是否全新空目标"。T 不预判本机状态，
      // 只把"输入 + 固定目标"落盘；F2 在同一次提交里算出并持久化映射。
      FavoriteGroupsImportInputs? inputs;
      FavoriteGroupsImportInputStore? store;
      if (groupsSnapshot != null && favoriteBytes != null) {
        store = (favoriteGroupsImportInputStoreFactory ??
            FavoriteGroupsImportInputStore.new)(_importDirectory());
        final candidate = FavoriteGroupsImportInputs(
          opId: _newImportOpId(),
          targetRootPath: Directory(_dataPath).absolute.path,
          targetLegacyDatabasePath: _favoriteDatabasePath,
          snapshot: groupsSnapshot,
          portableGroupsBytes: groupsBytes,
          createdAtIso: DateTime.now().toIso8601String(),
        );
        inputs = await store.prepare(
          candidate,
          legacyDatabaseBytes: favoriteBytes,
          portableGroupsBytes: groupsBytes,
        );
        preparedStore = store;
        preparedInputs = inputs;
        details.add('收藏分组：已保存不可变输入（${groupsSnapshot.groups.length} 组 / '
            '${groupsSnapshot.folders.length} 夹）');
      }

      await _importSettings(entries, details);
      if (entries['query_collections.json'] case final Uint8List bytes) {
        if (bytes.length > 1024 * 1024) {
          throw const FormatException('查询收藏备份超过上限');
        }
        await QueryCollections.importSnapshot(
            jsonDecode(utf8.decode(bytes)) as Map);
        details.add('查询收藏与全局屏蔽词（已合并并保存）');
      }
      await _importCookies(entries, details);
      await _importComicSources(entries, details);
      await _importDatabase(entries, 'history.db', details, warnings: warnings);

      // ── 4. 收藏库与分组由 F2 在同一 durable op 内提交 ──
      // 带分组的包不得先由 T 合并目标库：F2 必须先 prepare，再合并与提交元数据。
      if (inputs != null && store != null) {
        final outcome = await _commitGroups(
          inputs,
          transferredInputDirectoryPath:
              p.normalize(p.absolute(store.directoryPath)),
          onDurableOwnership: () => handedToGroupsCommitter = true,
        );
        details.add('$kFavoriteDatabaseFileName（已合并）');
        warnings.addAll(outcome.warnings);
        if (outcome.defaultGroupNameChanged) {
          details.add('默认组采用了备份包内的名称与顺序（本次目标为新空库）');
        }
        if (outcome.createdGroups.isNotEmpty) {
          details.add('新建组：${outcome.createdGroups.join('、')}');
        }
        // F2 已返回提交成功；清理引用由它的 durable receipt/index 保留并重试。
        try {
          await store.discard(inputs.opId);
        } catch (cleanupError) {
          warnings.add('收藏分组已提交，输入清理待重试（op_id=${inputs.opId}，'
              '目录=${store.directoryPath}）：$cleanupError');
        }
        details.add('收藏分组：已按 ${outcome.committedGroupCount} 个组提交');
      } else {
        await _importDatabase(entries, kFavoriteDatabaseFileName, details,
            warnings: warnings);
        if (favoriteBytes != null) {
          details.add('收藏分组：备份包不含分组信息，所有收藏夹归默认组');
        }
      }

      return UserDataTransferResult(
        ok: true,
        message: '导入完成（${details.length} 项）',
        details: details,
        warnings: warnings,
      );
    } catch (e, s) {
      if (preparedStore != null &&
          preparedInputs != null &&
          !handedToGroupsCommitter) {
        try {
          await preparedStore.discard(preparedInputs.opId);
        } catch (cleanupError) {
          warnings.add('未交接给收藏分组服务的输入清理失败，需重试'
              '（op_id=${preparedInputs.opId}，目录=${preparedStore.directoryPath}）：'
              '$cleanupError');
        }
      }
      LogManager.addLog(
          LogLevel.error, 'UserDataTransfer', 'import failed: $e\n$s');
      return UserDataTransferResult(
        ok: false,
        message: '导入失败：$e',
        details: details,
        warnings: warnings,
      );
    }
  }

  /// 提交组结构：生产直接调 F2 的 durable import op；测试可注入替身。
  ///
  /// 生产路径**不**要求任何注册/装配：`LocalFavoriteGroupService.instance` 在
  /// 组库 context 打开后即可用，`runImportOperation` 自己 ensureReady。
  static Future<FavoriteGroupsCommitOutcome> _commitGroups(
    FavoriteGroupsImportInputs inputs, {
    required void Function() onDurableOwnership,
    required String transferredInputDirectoryPath,
  }) async {
    final hook = favoriteGroupsImportCommitter;
    if (hook != null) {
      return hook(
        dataRootPath: inputs.targetRootPath,
        inputs: inputs,
        onDurableOwnership: onDurableOwnership,
        transferredInputDirectoryPath: transferredInputDirectoryPath,
      );
    }
    final result = await LocalFavoriteGroupService.instance.runImportOperation(
      opId: inputs.opId,
      targetRoot: inputs.targetRootPath,
      sourceDatabase: inputs.packageLegacyBytes ?? Uint8List(0),
      // F2 的入口收便携 JSON 字节（它内部 decode + 预校验），不收模型对象。
      groupsJson: inputs.portableGroupsBytes ?? inputs.snapshot.encode(),
      onDurableOwnership: onDurableOwnership,
      transferredInputDirectoryPath: transferredInputDirectoryPath,
    );
    return FavoriteGroupsCommitOutcome(
      committedGroupCount: result.groupMapping.length,
      defaultGroupNameChanged: result.adoptedDefaultName,
      createdGroups: result.createdGroups,
    );
  }

  static String _importDirectory() {
    final override = favoriteGroupsImportDirectoryOverride;
    if (override != null && override.trim().isNotEmpty) return override;
    return p.join(_dataPath, 'user_data_import');
  }

  static String _newImportOpId() {
    final now = DateTime.now();
    final stamp = '${now.microsecondsSinceEpoch}';
    final random = now.hashCode.toUnsigned(32).toRadixString(16);
    return 'op-$stamp-$random';
  }

  /// 读出包内 legacy 库的用户表名（“表即夹”），用于 source token 完整性校验。
  ///
  /// 分组包必须同时携带有效收藏库；探针失败即拒绝，不能跳过夹表引用验证后继续
  /// 写设置、账号或其它数据库。
  static Future<Set<String>> _legacyFolderNamesIn(Uint8List bytes) {
    return Isolate.run(
      () => _probeLegacyFolderNames(bytes),
      debugName: 'picakeep-user-data-preflight',
    );
  }

  static Set<String> _probeLegacyFolderNames(Uint8List bytes) {
    if (bytes.isEmpty) {
      throw FavoriteGroupsPortableException('分组元数据对应的收藏库为空');
    }
    if (Platform.isWindows) {
      // 与现有收藏 worker 相同：测试使用仓库 DLL，安装产物走默认解析。
      final library =
          File(p.join(Directory.current.path, 'windows', 'sqlite3.dll'));
      if (library.existsSync()) {
        final libraryPath = library.absolute.path;
        sqlite_open.open.overrideFor(sqlite_open.OperatingSystem.windows,
            () => DynamicLibrary.open(libraryPath));
      }
    }
    final tempDir = Directory.systemTemp.createTempSync('pk_udt_probe_');
    Database? db;
    try {
      final probePath = p.join(tempDir.path, 'probe.db');
      File(probePath).writeAsBytesSync(bytes, flush: true);
      if (!_isSqliteFileSync(probePath)) {
        throw FavoriteGroupsPortableException(
            '分组元数据对应的 $kFavoriteDatabaseFileName 不是有效 SQLite');
      }
      db = sqlite3.open(probePath, mode: OpenMode.readOnly);
      final check = db.select('PRAGMA quick_check');
      if (check.isEmpty ||
          check.any((row) =>
              (row.values.first?.toString() ?? '').toLowerCase() != 'ok')) {
        throw FavoriteGroupsPortableException('分组元数据对应的收藏库完整性校验失败');
      }
      final names = <String>{};
      final rows = db.select(
        "select name from sqlite_master where type='table'",
      );
      for (final row in rows) {
        final name = row['name'] as String? ?? '';
        final comparisonName = asciiLowerFavoriteGroupName(name);
        if (name.isEmpty || comparisonName.startsWith('sqlite_')) continue;
        // 保留表仅参与 ASCII 比较；物理夹名称必须逐字保留。
        if (localFavoriteReservedFolderNames.contains(comparisonName)) {
          continue;
        }
        names.add(name);
      }
      return names;
    } on FavoriteGroupsPortableException {
      rethrow;
    } catch (error) {
      throw FavoriteGroupsPortableException('分组元数据对应的收藏库无法验证：$error');
    } finally {
      db?.dispose();
      tempDir.deleteSync(recursive: true);
    }
  }

  /// 同步版 SQLite 头部判断（探针在同步上下文里用）。
  static bool _isSqliteFileSync(String path) {
    RandomAccessFile? handle;
    try {
      handle = File(path).openSync();
      final bytes = handle.readSync(16);
      return bytes.length == 16 &&
          bytes[15] == 0 &&
          String.fromCharCodes(bytes.take(15)) == 'SQLite format 3';
    } catch (_) {
      return false;
    } finally {
      try {
        handle?.closeSync();
      } catch (_) {}
    }
  }

  /// settings：只覆盖与原项目含义一致的前缀 + 显式高号白名单。
  ///
  /// 本文件只表达需要变化的槽位；实际持久化统一交给
  /// [Appdata.settingsCommit] 的共享提交协调器。
  static Future<void> _importSettings(
    Map<String, Uint8List> entries,
    List<String> details,
  ) async {
    // 原项目打包时把 settings 改名为 appdata；两种名字都认。
    final raw = entries['appdata'] ?? entries['settings'];
    if (raw == null) {
      details.add('跳过 设置（包里没有 appdata/settings）');
      return;
    }
    final decoded = jsonDecode(utf8.decode(raw));
    if (decoded is! List) {
      details.add('跳过 设置（内容不是数组）');
      return;
    }
    final imported = decoded.map((e) => e?.toString() ?? '').toList();

    // 只取前缀长度内的项；包比前缀短就取包的整个长度。
    final take = imported.length < kPicacomicSettingsPrefixLength
        ? imported.length
        : kPicacomicSettingsPrefixLength;

    final patch = <int, String>{};
    for (var i = 0; i < take; i++) {
      patch[i] = imported[i];
    }

    // **171 不进 patch**（口径见下方 `_normalizeImportedHighSlots`）。
    // 172/173/174 才显式取包内 raw 值 + 归一化。
    if (imported.length > jmDownloadImageEncodingSettingIndex) {
      patch[jmDownloadImageEncodingSettingIndex] =
          normalizeJmDownloadImageEncoding(
              imported[jmDownloadImageEncodingSettingIndex]);
    }
    if (imported.length > favoriteQueryDisplayOrderSettingIndex) {
      patch[favoriteQueryDisplayOrderSettingIndex] =
          FavoriteQueryDisplayOrder.fromValue(
                  imported[favoriteQueryDisplayOrderSettingIndex])
              .value;
    }
    if (imported.length > aiChineseReasoningSettingIndex) {
      patch[aiChineseReasoningSettingIndex] =
          normalizeAiChineseReasoningEnabled(
              imported[aiChineseReasoningSettingIndex]);
    }

    // 132/137/180 与其余高号槽一律不出现于 patch —— 见常量注释。
    for (final index in kUserDataImportProtectedSettings.keys) {
      if (patch.containsKey(index)) {
        throw StateError('内部错误：受保护设置槽 $index 不应进入导入 patch');
      }
    }

    await _commitSettingsPatch(
      patch,
      reason: 'userDataImport',
      imported: imported,
      targetMode: patch.containsKey(managedDataSourceModeSettingIndex)
          ? normalizeManagedDataSourceMode(
              patch[managedDataSourceModeSettingIndex])
          : null,
    );

    final protectedKept = kUserDataImportProtectedSettings.keys.length;
    details.add('设置（覆盖前 $take 项与 ${patch.length - take} 个同版本高号项，'
        '保留本机 $protectedKept 个受保护槽及其余新增项）');
  }

  /// 提交设置 patch；[targetMode] 非空表示这次导入改变了数据源模式（settings[75]）。
  ///
  /// ## 顺序（§5.4.4 + 主会话 75 归属裁决）
  ///
  /// 1. 解析"目标 mode / 保留当前 override"—— 只**读** ambient，不改全局状态；
  /// 2. 用 F2 的两阶段根租约冻结结构写并 settle 相关 pending（忙时明确失败，
  ///    而不是先把 75 存下去、回头才发现旧根还有未完成操作）；
  /// 3. 租约的 `persistConfiguration` 里才 `await commitPatch(...)`，
  ///    真正把含 75 的 patch 落到 disk 权威；
  /// 4. F2 在租约内应用 runtime（切 mode/override、重开句柄），然后返回。
  ///
  /// 不改 mode 时直接 commitPatch，不走租约（不无谓冻结组结构）。
  static Future<void> _commitSettingsPatch(
    Map<int, String> patch, {
    required String reason,
    required List<String> imported,
    String? targetMode,
  }) async {
    void normalize(List<String> merged) =>
        _normalizeImportedHighSlots(merged, imported: imported);

    if (targetMode == null) {
      await appdata.settingsCommit.commitPatch(
        patch,
        reason: reason,
        normalizeMerged: normalize,
      );
      return;
    }

    // override 必须传**真实当前值**：null 在 F2 的租约里表示"清除 override"，
    // 与"我不想改它"不是一回事。猜成 null 会悄悄把用户的数据源清掉。
    //
    // `getManagedDataRootOverride()` 是 `local_data_source.dart` 的只读 getter；
    // 本文件不自造 reader 注入、不复制 ambient 状态。
    await LocalFavoriteGroupService.instance.requestManagedDataRootSwitch(
      nextMode: targetMode,
      nextOverridePath: getManagedDataRootOverride(),
      persistConfiguration: () => appdata.settingsCommit.commitPatch(
        patch,
        reason: reason,
        normalizeMerged: normalize,
      ),
    );
  }

  /// 合并后的**纯值归一化**：只重算派生槽，不碰文件、不 await、不持锁回调。
  ///
  /// ## 171 的口径（按 B 对 HEAD 原实现的逐项核对）
  ///
  /// 原实现里 171 **从来不是**"包内 raw 值直接覆盖"的槽：
  /// `sourceConfig.writeTo(current)` 是把**派生结果**写回 171。派生输入有两路：
  /// - 包内长包（≥172）走 `ComicSourceSettings.fromSettings(imported)`，即包内 171
  ///   本身可以参与解析 —— 这条**现代长包兼容分支必须保留**；
  /// - 包内短包则按缺失字段回落到 `previous`（本机既有配置）：enabled（含 82 的四个
  ///   旧源特殊处理）、defaultSearchSource（63）、三个 section 的 pageOrder/
  ///   pageVisibility（67/68/77）、以及不足 95 时的 automaticCheckIn。
  ///
  /// 关键差别在**基线**：原实现拿的是函数开头那次 `readAuthoritative`（早快照），
  /// 而现在这段跑在协调器队列内、`merged` 是**最新权威 + 本次 patch** 的结果。
  /// 所以这里用 `merged` 当 previous，才能保证并发提交的成功字段不被回滚
  /// —— 这正是"patch/normalize 在共同队列最新权威基础上保短包未授权字段"。
  ///
  /// 172/173/174 只做值域归一化（它们的 raw 值已由 patch 带进来）。
  ///
  /// **受保护三槽（132/137/180）在这里一字节都不动**；协调器另外保证普通补丁
  /// 拿不到这三槽的写权限。这里再断言一次，是为了防止有人往 patch 里偷偷加。
  static void _normalizeImportedHighSlots(
    List<String> merged, {
    required List<String> imported,
  }) {
    void ensureLength(int index) {
      while (merged.length <= index) {
        merged.add('');
      }
    }

    // previous = 合并后（= 最新权威 + 本次前缀 patch）的数组。
    final previousSourceConfig = ComicSourceSettings.fromSettings(merged);
    final sourceConfig = ComicSourceSettings.fromSettings(imported,
        preferLegacy: imported.length <= comicSourceSettingsIndex);
    if (imported.length <= comicSourceSettingsIndex) {
      // 短包对"它根本没有的字段"没有权威：一律保合并后的本机值。
      // 即使是完整旧包也不能重新启用后来才有的 custom/Pixiv/Komiic 源。
      for (final entry in previousSourceConfig.enabled.entries) {
        if (imported.length <= 82 ||
            !{'picacg', 'ehentai', 'jm', 'nhentai'}.contains(entry.key)) {
          sourceConfig.enabled[entry.key] = entry.value;
        }
      }
      if (imported.length <= 63) {
        sourceConfig.defaultSearchSource =
            previousSourceConfig.defaultSearchSource;
      }
      for (final section
          in {'category': 67, 'favorites': 68, 'explore': 77}.entries) {
        if (imported.length <= section.value) {
          if (previousSourceConfig.pageOrder[section.key] != null) {
            sourceConfig.pageOrder[section.key] =
                List.of(previousSourceConfig.pageOrder[section.key]!);
          }
          sourceConfig.pageVisibility.addEntries(previousSourceConfig
              .pageVisibility.entries
              .where((entry) => entry.key.startsWith('${section.key}/')));
        }
      }
      if (imported.length < kPicacomicSettingsPrefixLength) {
        sourceConfig.automaticCheckIn
            .addAll(previousSourceConfig.automaticCheckIn);
      }
    }
    ensureLength(comicSourceSettingsIndex);
    merged[comicSourceSettingsIndex] = sourceConfig.encode();

    ensureLength(jmDownloadImageEncodingSettingIndex);
    merged[jmDownloadImageEncodingSettingIndex] =
        normalizeJmDownloadImageEncoding(
            merged[jmDownloadImageEncodingSettingIndex]);
    ensureLength(favoriteQueryDisplayOrderSettingIndex);
    merged[favoriteQueryDisplayOrderSettingIndex] =
        FavoriteQueryDisplayOrder.fromSettings(merged).value;
    ensureLength(aiChineseReasoningSettingIndex);
    merged[aiChineseReasoningSettingIndex] = normalizeAiChineseReasoningEnabled(
        merged[aiChineseReasoningSettingIndex]);
  }

  /// 共用 cookie 库分发到各源独立库。
  static Future<void> _importCookies(
    Map<String, Uint8List> entries,
    List<String> details,
  ) async {
    final raw = entries['cookies.db'];
    if (raw == null) {
      details.add('跳过 cookie（包里没有 cookies.db）');
      return;
    }
    // 目标位置见各源的 CookieJarSql 构造：EH / JM / Komiic 各自独立，
    // nhentai 走共用库。分发是安全的：loadForRequest 按域过滤。
    final targets = <String>[
      p.join(_comicSourceDir, 'eh_cookies.db'),
      p.join(_comicSourceDir, 'jm_cookies.db'),
      p.join(_comicSourceDir, 'komiic', 'cookies.db'),
      p.join(_dataPath, 'cookies.db'),
    ];
    for (final target in targets) {
      final out = File(target);
      await out.parent.create(recursive: true);
      await out.writeAsBytes(raw, flush: true);
    }
    details.add('cookie（分发到 ${targets.length} 个源库）');
  }

  /// 各源账号数据：按目标源的字段要求做适配后写入。
  static Future<void> _importComicSources(
    Map<String, Uint8List> entries,
    List<String> details,
  ) async {
    // 源文件名映射：包里的名字 -> 本应用的文件名。
    // Komiic 在原项目里是自定义 JS 源（`Komiic.data` 大写 K），
    // 本应用是内置源（`komiic`），文件名必须改。
    const rename = <String, String>{
      'comic_source/Komiic.data': 'comic_source/komiic.data',
    };

    var count = 0;
    for (final entry in entries.entries) {
      final name = entry.key;
      if (!name.startsWith('comic_source/')) continue;
      // 只处理账号数据；cookie 库已经在上一步分发过了。
      if (!name.endsWith('.data')) continue;

      final targetName = rename[name] ?? name;
      final targetPath = p.join(_dataPath, targetName);
      final sourceKey = p.basenameWithoutExtension(targetName);

      Map<String, dynamic> data;
      try {
        final decoded = jsonDecode(utf8.decode(entry.value));
        if (decoded is! Map) {
          details.add('跳过 $targetName（不是 JSON 对象）');
          continue;
        }
        data = decoded.map((k, v) => MapEntry(k.toString(), v));
      } catch (e) {
        details.add('跳过 $targetName（解析失败）');
        continue;
      }

      data = _adaptSourceData(sourceKey, data);
      final out = File(targetPath);
      await out.parent.create(recursive: true);
      await out.writeAsString(jsonEncode(data), flush: true);
      count++;
    }
    details.add('账号数据（$count 个源）');
  }

  /// 按目标源的字段约定补齐 / 改名。
  ///
  /// 不做这步的后果是"数据明明搬过来了，界面却显示未登录" ——
  /// 因为 `ComicSource.isLoggedIn` 只看 `token` 是否非空。
  static Map<String, dynamic> _adaptSourceData(
    String sourceKey,
    Map<String, dynamic> data,
  ) {
    switch (sourceKey) {
      case 'jm':
        // 原项目：{account, name, id} → 本应用：{account, name, uid, token}
        final result = Map<String, dynamic>.of(data);
        if (!result.containsKey('uid') && result.containsKey('id')) {
          result['uid'] = result['id'];
        }
        result['token'] = 'logged_in';
        return result;
      case 'nhentai':
        // 原数据常常只有 {account:"ok"}；token 判登录、name 供显示。
        final result = Map<String, dynamic>.of(data);
        result['token'] = 'logged_in';
        final name = result['name']?.toString() ?? '';
        if (name.isEmpty) {
          // 'Nhentai' 是该源登录流程写入的固定占位（见 nhentai.dart 注释），
          // 不是真实用户名。
          result['name'] = 'Nhentai';
        }
        return result;
      default:
        return data;
    }
  }

  /// 数据库类数据（历史 / 本地收藏）：在目标库的**单个事务**里合并。
  ///
  /// 合并而不是替换：这两份数据里"多"比"少"好。用 `INSERT OR REPLACE` 让
  /// 同名主键以导入包为准，其余保留，最坏只是留下重复记录。
  ///
  /// [snapshotPath] 是 durable import 事先落盘的那份**不可变输入副本**；给了它
  /// 就只读那份（包内字节与之一致），否则用包内字节当输入。
  ///
  /// 临时输入的清理失败**不撤销**已经落地的业务结果：helper 用
  /// [SqliteInputCleanupException.committed] 区分"已发布/已提交、只剩收尾"与
  /// "本次没有业务效果"。前者按成功处理（写 [warnings]，由调用方保留重试入口），
  /// 后者照常失败，不做"清理失败就假装成功"。
  static Future<void> _importDatabase(
    Map<String, Uint8List> entries,
    String fileName,
    List<String> details, {
    String? snapshotPath,
    List<String>? warnings,
  }) async {
    final raw = entries[fileName];
    if (raw == null) {
      details.add('跳过 $fileName（包里没有）');
      return;
    }
    final target = File(p.join(_dataPath, fileName));
    if (!await target.exists() || await target.length() == 0) {
      // 目标为空：仍要证明包内字节是可打开的 SQLite 库，再原子替换到位。
      // 直接 writeAsBytes 会把损坏包伪装成"导入成功"。
      try {
        await writeVerifiedSqliteDatabase(
          destinationPath: target.path,
          bytes: raw,
          debugIoHook: debugSqliteIoHook,
        );
      } on SqliteInputCleanupException catch (error) {
        if (!error.committed) rethrow;
        warnings?.add('$fileName 已写入，临时输入清理待重试'
            '（${error.path}）：${error.message}');
      }
      details.add('$fileName（目标为空，直接写入）');
      return;
    }
    final bool merged;
    try {
      merged = snapshotPath != null
          ? await mergeSqliteDatabase(
              targetPath: target.path,
              sourcePath: snapshotPath,
            )
          : await mergeSqliteDatabases(
              targetPath: target.path,
              sourceBytes: raw,
              debugIoHook: debugSqliteIoHook,
            );
    } on SqliteInputCleanupException catch (error) {
      if (!error.committed) rethrow;
      // 合并已 COMMIT：业务结果确定，清理失败只留待重试，不改判导入失败。
      // 下次导入的预检会按 owner sidecar 回收它，即使包内容已经不同。
      warnings?.add('$fileName 已合并，临时输入清理待重试'
          '（${error.path}）：${error.message}');
      details.add('$fileName（已合并）');
      return;
    }
    details.add(merged ? '$fileName（已合并）' : '$fileName（目标为空，已写入）');
  }

  // ── zip ──────────────────────────────────────────────────────────────────

  /// 整包压缩。纯 Dart 编码放到后台 isolate，避免大库把界面卡住。
  static Future<Uint8List> _encodeArchive(Map<String, Uint8List> files) {
    return Isolate.run(() {
      final archive = Archive();
      for (final entry in files.entries) {
        archive
            .addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
      }
      return Uint8List.fromList(ZipEncoder().encode(archive));
    });
  }

  /// 整包解压。同样放到后台 isolate。
  static Future<Map<String, Uint8List>> _decodeArchive(Uint8List bytes) {
    return Isolate.run(() {
      final archive = ZipDecoder().decodeBytes(bytes);
      final entries = <String, Uint8List>{};
      for (final item in archive) {
        if (!item.isFile) continue;
        final name = item.name.replaceAll('\\', '/');
        entries[name] = Uint8List.fromList(item.content as List<int>);
      }
      return entries;
    });
  }

  static String _kb(int bytes) =>
      bytes < 1024 ? '$bytes B' : '${(bytes / 1024).toStringAsFixed(1)} KB';
}
