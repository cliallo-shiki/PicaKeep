// venera 下载目录的暂存库构建：在 venera 原路径写 `download.db` 与覆盖标记表。
//
// 解决什么问题：venera 的下载根是「根下直接摆作品目录」，本仓的下载库读的是
// `根/download.db`。把每个作品目录登记成一条 `CustomDownloadedItem` 之后，
// 这个 venera 根在原位置就可被已下载页识别，用户不必先搬文件再看结果。
//
// 本文件**只写**两样东西，都在 venera 原路径下：
//   1. `download.db`：`PixivLibrary` 的标准表结构（本仓读下载库的唯一口径）；
//   2. `download.db` 里的 [VeneraImportStaging.marksTable]：每个目录是否覆盖、
//      以及覆盖项的真实来源（给已下载页 / 工具页读，见 venera_import_marker.dart）。
//
// 边界：不搬文件、不改目录名、不碰任何其它数据库；重复运行按主键覆盖，幂等。
//
// ⚠️ 与 venera_import_service.dart 的分工：那边把 `.venera` 包里的**内容**
// （收藏 / 历史 / cookie）写进本仓库；本文件只把 venera 的**磁盘目录**登记成
// 下载记录。两者互不引用。

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart' as sqlite_open;

import 'package:picakeep/foundation/pixiv_library.dart';
import 'package:picakeep/foundation/venera_import_matcher.dart';

/// 暂存库构建结果。
class VeneraStagingResult {
  /// 扫描到的作品目录总数（已排除隐藏目录与库文件同名目录）。
  final int total;

  /// 判定为「覆盖」的数量。
  final int covered;

  /// 判定为「未覆盖」的数量；恒等于 `total - covered`。
  final int uncovered;

  /// 扫描期的降级信息（大小统计失败等），不阻断构建。
  final List<String> warnings;

  const VeneraStagingResult({
    required this.total,
    required this.covered,
    required this.uncovered,
    this.warnings = const <String>[],
  });
}

/// 在 venera 原路径生成暂存 `download.db` + 标记表。
///
/// 调用方职责：本方法内部是同步目录遍历 + 同步 SQLite 写入（只有 `exists` /
/// `list` 是异步的）。作品目录上千时会占住当前 isolate，调用侧应放在有加载态
/// 的流程里，或自行改到后台上下文执行（若改到新 isolate，记得在那边重新做
/// Windows `sqlite3.dll` 注入 —— 见 `ensureVeneraStagingSqliteLibrary` 的说明）。
class VeneraImportStaging {
  // 工具类，不允许实例化。
  VeneraImportStaging._();

  /// 标记表名。读取方（`venera_import_marker.dart`）复用这个常量，
  /// 避免两处字符串漂移。
  static const String marksTable = 'venera_import_marks';

  /// 标记表结构。
  ///
  /// ⚠️ `CREATE TABLE IF NOT EXISTS` 不会改已存在的表：将来列有变化必须另写
  /// 迁移（`ALTER TABLE ... ADD COLUMN`），否则插入会整批失败并回滚。
  static const String _marksSchema = '''
CREATE TABLE IF NOT EXISTS $marksTable (
  id TEXT PRIMARY KEY,
  covered INTEGER NOT NULL,
  source_key TEXT,
  comic_id TEXT,
  title TEXT
)''';

  /// 写下载记录。列顺序与 `pixiv_library.dart` 的 `download` 表一致，
  /// 用显式列名而不是 `VALUES` 省略列，避免将来加列时错位。
  static const String _downloadInsert = 'INSERT OR REPLACE INTO download'
      '(id, title, subtitle, time, directory, size, json) '
      'VALUES(?, ?, ?, ?, ?, ?, ?)';

  /// 写覆盖标记。
  static const String _marksInsert = 'INSERT OR REPLACE INTO $marksTable'
      '(id, covered, source_key, comic_id, title) '
      'VALUES(?, ?, ?, ?, ?)';

  /// 构建暂存库。
  ///
  /// [rootPath]：venera 的下载根。不存在时抛 [ArgumentError] —— 不存在的根
  /// 通常是用户路径写错，不能悄悄建一个空目录当成功。
  ///
  /// [coverageIndex]：由 [buildVeneraCoverageIndex] 产出。
  ///
  /// [onProgress]：每处理完一个目录回调一次，参数是「已完成 / 总数」。
  /// 开头会额外回调一次 `0 / total`，让 UI 在 0 个目录时也有终态。
  static Future<VeneraStagingResult> build({
    required String rootPath,
    required Map<String, VeneraCoveredItem> coverageIndex,
    void Function(int done, int total)? onProgress,
  }) async {
    final root = Directory(rootPath);
    if (!await root.exists()) {
      throw ArgumentError('venera 下载目录不存在');
    }

    final warnings = <String>[];
    final directories = await _listWorkDirectories(root);
    final total = directories.length;
    final sizeFailures = <String>[];
    var covered = 0;

    _notifyProgress(onProgress, 0, total);

    // 目录已经存在，但 sqlite 首次建库仍需写权限；失败让异常如实上抛，
    // 由调用方提示用户（这里不吞，否则会返回一个「成功但没写任何记录」的结果）。
    ensureVeneraStagingSqliteLibrary();
    final db = PixivLibrary.openDownloads(rootPath);
    try {
      db.execute(_marksSchema);
      db.execute('BEGIN IMMEDIATE');
      try {
        var done = 0;
        for (final directory in directories) {
          final title = p.basename(directory.path);
          final id = _workId(title);
          final hit = matchVeneraDirectory(title, coverageIndex);
          if (hit != null) covered += 1;

          final sizeMb = _directorySizeMb(directory);
          if (sizeMb == null) sizeFailures.add(title);

          db.execute(_downloadInsert, <Object?>[
            id,
            title,
            '',
            _modifiedMs(directory),
            // 相对 venera 下载根的单段名：该根整体当一份下载根用时可直接拼接。
            title,
            sizeMb ?? 0,
            _downloadJson(
              id: id,
              title: title,
              sourceKey: hit?.sourceKey,
              comicId: hit?.comicId,
              sizeMb: sizeMb ?? 0,
            ),
          ]);
          db.execute(_marksInsert, <Object?>[
            id,
            hit != null ? 1 : 0,
            hit?.sourceKey,
            hit?.comicId,
            title,
          ]);

          done += 1;
          _notifyProgress(onProgress, done, total);
        }
        db.execute('COMMIT');
      } catch (_) {
        try {
          db.execute('ROLLBACK');
        } catch (_) {
          // 回滚失败说明事务已不在活动状态（连接被系统收走）。保留并上抛
          // 原始异常 —— 那才是调用方需要看到的原因。
        }
        rethrow;
      }
    } finally {
      db.dispose();
    }

    if (sizeFailures.isNotEmpty) {
      warnings.add(
        '${sizeFailures.length} 个目录的大小统计失败，已按 0 记录'
        '（多为权限不足或文件被占用）：${_previewList(sizeFailures)}',
      );
    }

    return VeneraStagingResult(
      total: total,
      covered: covered,
      uncovered: total - covered,
      warnings: List<String>.unmodifiable(warnings),
    );
  }

  /// 作品目录在 `download` 表里的主键。
  ///
  /// 为什么不用 venera 的 target：它可能是纯数字（如 PicACG 的作品 id），会与
  /// 本仓其它来源的 `id` 撞上；（`fromJson` 按 json 里的 `sourceKey` 分流能
  /// 认出类型，但 `id` 是 download 表主键，必须全局唯一）。
  ///
  /// 用目录名取 sha1 前 16 个 hex 字符：同名目录在同一根下不可能并存，因此
  /// 同一目录重复构建得到同一个 id（幂等）；16 个 hex = 64 bit，碰撞概率可忽略。
  static String _workId(String directoryName) {
    final digest = sha1.convert(utf8.encode(directoryName)).toString();
    return 'venera_${digest.substring(0, 16)}';
  }

  /// 下载记录的 json 负载。
  ///
  /// ⚠️ 三个必须对齐的点（都来自 `download_model.dart` 的解析规则）：
  /// 1. `sourceKey` 决定 `fromJson` 走 `CustomDownloadedItem` 分支，必须写；
  /// 2. json 里的 `id` 必须与 `id` 列一致，否则 UI 选中项与库主键对不上；
  /// 3. `comicSize` 只从 json 读（`download_model.dart:1243`），不读 `size` 列，
  ///    漏写会让列表显示「大小未知」。
  static String _downloadJson({
    required String id,
    required String title,
    required String? sourceKey,
    required String? comicId,
    required double sizeMb,
  }) {
    return jsonEncode(<String, dynamic>{
      'sourceKey': sourceKey ?? 'venera_import',
      'id': id,
      'name': title,
      'subTitle': '',
      'tags': <String>[],
      'downloadedEps': <int>[],
      'chapters': <String, String>{},
      // 已覆盖时用真实来源 key（与 sourceKey 一致），否则标明是导入产物。
      'sourceName': sourceKey ?? 'Venera 导入',
      'comicId': comicId ?? '',
      'comicSize': sizeMb,
    });
  }

  /// 目录的最后修改时间（毫秒）。stat 失败（刚被删除 / 无权限）按 0：
  /// 下载列表按时间倒序，0 会排到最后，不会冒充「刚下载」。
  static int _modifiedMs(Directory directory) {
    try {
      return directory.statSync().modified.millisecondsSinceEpoch;
    } catch (_) {
      return 0;
    }
  }

  /// 目录下所有文件的总字节数（MB）。遍历失败返回 null，由调用方按 0 记录
  /// 并汇总成一条 warning（不在这里逐目录刷日志）。
  static double? _directorySizeMb(Directory directory) {
    try {
      var bytes = 0;
      for (final entity in directory.listSync(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        try {
          bytes += entity.statSync().size;
        } catch (_) {
          // 单个文件 stat 失败（同时被删除 / 被占用）不影响其它文件求和。
        }
      }
      return bytes / (1024 * 1024);
    } catch (_) {
      return null;
    }
  }

  /// 列出下载根下的一级作品目录。
  ///
  /// - 只取 `Directory` 实体；`download.db` / `-wal` / `-shm` / `-journal` 是
  ///   文件，本来进不来，但仍按名字挡一道，防止有人把同名目录放进根里；
  /// - `followLinks: false`：符号链接目录返回的是 `Link`，会被上一条过滤掉，
  ///   顺带避免链接环把遍历带出下载根；
  /// - 隐藏目录（`.` 开头）跳过；
  /// - 结果按目录名排序：让重复构建的插入顺序与进度回调可预期。
  static Future<List<Directory>> _listWorkDirectories(Directory root) async {
    final result = <Directory>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final name = p.basename(entity.path);
      if (name.isEmpty || name.startsWith('.')) continue;
      if (_reservedDirectoryNames.contains(name)) continue;
      result.add(entity);
    }
    result.sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
    return result;
  }

  /// 上报进度。回调来自 UI，其异常不能回滚已写入的数据，所以这里吞掉。
  static void _notifyProgress(
    void Function(int done, int total)? callback,
    int done,
    int total,
  ) {
    if (callback == null) return;
    try {
      callback(done, total);
    } catch (_) {
      // 见函数文档：进度是旁路信息，坏掉不影响落库结果。
    }
  }

  /// 预览列表：最多 5 项，超出时补「等 N 个」，避免 warning 过长。
  static String _previewList(List<String> values) {
    const limit = 5;
    if (values.length <= limit) return values.join('、');
    return '${values.take(limit).join('、')} 等 ${values.length} 个';
  }
}

/// 与下载库文件同名的目录：不是作品目录，跳过。
const Set<String> _reservedDirectoryNames = <String>{
  'download.db',
  'download.db-wal',
  'download.db-shm',
  'download.db-journal',
};

/// Windows 上 sqlite3 动态库默认解析不到：与项目其它 SQLite 入口保持一致，
/// 优先使用仓库 / 运行目录旁的 `windows/sqlite3.dll`；没有该目录（安装产物）
/// 时保留 sqlite3 包的默认解析，不强行指定路径。
///
/// 为什么每个入口各带一份：`open.overrideFor` 是进程级的一次性注入，本仓却
/// 没有集中的初始化点，而各入口可能在不同 isolate 里先跑（注入不会跨 isolate
/// 继承，见 `user_data_transfer_sqlite.dart` 的说明）。现有
/// `download_list_reader.dart` / `download_snapshot_reader.dart` /
/// `local_favorite_group_worker.dart` / `migration_metadata_reader.dart` /
/// `migration_background_io.dart` / `user_data_transfer_venera.dart` 都是这样做的。
void ensureVeneraStagingSqliteLibrary() {
  if (!Platform.isWindows) return;
  final library = File(
    p.join(Directory.current.path, 'windows', 'sqlite3.dll'),
  );
  if (!library.existsSync()) return;
  final libraryPath = library.absolute.path;
  sqlite_open.open.overrideFor(
    sqlite_open.OperatingSystem.windows,
    () => DynamicLibrary.open(libraryPath),
  );
}
