/// 通用导入指引页（70 号计划）。
///
/// ## 这个页面在解决什么
///
/// 设置页里「导入用户数据」只有一个文件选择框：用户不知道原项目怎么导出、
/// 原项目的 `.picadata` 与 venera 的 `.venera` 有什么区别、已经下载的漫画要不要
/// 一起处理。本页把这件事组织成一条整页分步引导：
///
/// ```text
/// 0 欢迎 → 1 选导入类型 → 2 选数据包
///   ├─ 原项目：3 有没有旧已下载 →（有）4 去设置本应用下载目录
///   └─ venera：5 仅导入数据 / 连同下载目录
///                →（连同）6 venera 下载根 → 7 本应用下载目录
/// → 8 执行中 → 9 结果
/// ```
///
/// 可见步骤由 [_ImportGuidePageState._visibleSteps] 依当前选择动态生成（不做
/// 固定下标判断），四条路径的步骤序列见 [_ImportGuidePageState._visibleSteps]。
///
/// ## 「执行中」「结果」为什么不用 [GuidePageScaffold] 渲染
///
/// 骨架的返回按钮只在 `onFinish` 提交期间禁用，无法表达「导入执行中整屏不可
/// 返回」；结果页也只需要一个「完成」。因此这两步各自换成独立的整页 [Scaffold]：
/// 执行中那页用 `PopScope(canPop: false)` 锁住系统返回，结果页只保留完成按钮。
/// 选择阶段的步骤数、圆点、导航仍全部交给骨架。
///
/// ## 完成语义
///
/// 不写 `settings[223]`、不 `App.offAll`：这是**普通路由**（可反复重看），
/// 结果页按「完成」后 `Navigator.pop()` 回设置页。首步返回直接 pop（不弹
/// 「退出引导？」确认）—— 本页是用户主动进来查看操作的，没有会被覆盖的
/// 在线数据，退出成本只是重进。
///
/// ## 为什么本文件反向 import `settings_page.dart`
///
/// [DownloadDirectoryGuidePage]、`applyDownloadRootFromGuide`、
/// `browseDownloadDirectory`、`openInternalDirectoryBrowser` 都是
/// `settings_page.dart` 的 part 符号，Dart **不能** import 单个 part 文件，只能
/// 经由库根拿。而设置页入口又已经 import 本文件 → 两个库互相 import。Dart
/// 允许库级循环 import，本文件没有跨库的顶层初始化依赖，分析器也不会因此报错。
/// 之所以没有把本页也做成 part：part 声明要改 `settings_page.dart` 的 part
/// 列表，超出本任务的允许修改范围；入口任务也已按独立库接好线。若以后要消掉
/// 循环，正确方向是把「应用下载目录」「内置浏览器」下沉到独立小库，而不是继续
/// 加反向依赖。
///
/// ## 测试注入
///
/// 所有真实 IO（文件/目录选择、两种导入、venera 解码、暂存库构建、应用下载
/// 目录）都收敛成可空构造参数：生产全部为空走真实实现，widget 测试注入替身
/// 即可在桌面上覆盖四条路径，不会真的写用户数据。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:picakeep/base.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/components/guide_page_scaffold.dart';
import 'package:picakeep/foundation/app.dart' show App;
import 'package:picakeep/foundation/user_data_transfer.dart'
    show UserDataTransfer, UserDataTransferResult, downloadDirectorySettingIndex;
import 'package:picakeep/foundation/user_data_transfer_venera.dart'
    show VeneraPackage, decodeVeneraPackage;
import 'package:picakeep/foundation/venera_import_marker.dart'
    show kVeneraStagingRootPrefsKey;
import 'package:picakeep/foundation/venera_import_matcher.dart'
    show VeneraCoveredItem, buildVeneraCoverageIndex;
import 'package:picakeep/foundation/venera_import_staging.dart'
    show VeneraImportStaging, VeneraStagingResult;
import 'package:picakeep/pages/settings/settings_page.dart'
    show
        DirectoryBrowserPurpose,
        DownloadDirectoryGuidePage,
        UserDataImportMode,
        applyDownloadRootFromGuide,
        browseDownloadDirectory,
        openInternalDirectoryBrowser,
        resolveUserDataImportMode;
import 'package:picakeep/tools/translations.dart';

/// 要导入的数据包类型。
enum ImportPackageKind {
  /// 原项目 PicaComic / 本应用导出的 `.picadata`。
  originalProject,

  /// venera 导出的 `.venera`。
  venera,
}

/// venera 的导入方式（第 5 步）。
enum VeneraImportMode {
  /// 只导入包内数据，不碰磁盘上已下载的漫画。
  dataOnly,

  /// 包内数据 + 把 venera 下载根登记成暂存库，并设置本应用下载目录。
  withDownloadDir,
}

/// 引导内部的步骤编号（0 起，与 70 号计划 §6.2 的编号一致）。
enum _ImportGuideStep {
  welcome,
  packageKind,
  packageFile,
  hasOldDownloads,
  setupDownloadDir,
  veneraMode,
  veneraSource,
  veneraTarget,
  running,
  result,
}

/// 选数据包文件（测试注入用；为空走平台选择器）。
typedef ImportPackageFilePicker = Future<String?> Function(
  BuildContext context,
  ImportPackageKind kind,
);

/// 选目录（测试注入用；为空走平台选择器）。
typedef ImportDirectoryPicker = Future<String?> Function(
  BuildContext context, {
  required String title,
  String? initialPath,
});

/// `.picadata` 导入（测试注入用；为空调 [UserDataTransfer.import]）。
typedef OriginalProjectImporter = Future<UserDataTransferResult> Function(
  String packagePath,
);

/// `.venera` 包内数据导入（测试注入用；为空调 [UserDataTransfer.importVenera]）。
typedef VeneraPackageImporter = Future<UserDataTransferResult> Function(
  String packagePath,
);

/// `.venera` 解码（测试注入用；为空调 [decodeVeneraPackage]）。
typedef VeneraPackageDecoder = Future<VeneraPackage> Function(Uint8List bytes);

/// 读取数据包字节（测试注入用；为空调 `File(path).readAsBytes()`）。
///
/// 之所以也设注入点：widget 测试的 fake async 推不动真实文件 IO，但没有
/// 字节就无法走到 venera 的「解码 → 覆盖判定 → 暂存库」链路。
typedef ImportPackageBytesReader = Future<Uint8List> Function(String path);

/// venera 暂存库构建（测试注入用；为空调 [VeneraImportStaging.build]）。
typedef VeneraStagingBuilder = Future<VeneraStagingResult> Function({
  required String rootPath,
  required Map<String, VeneraCoveredItem> coverageIndex,
  void Function(int done, int total)? onProgress,
});

/// 应用本应用下载目录（测试注入用；为空调 [applyDownloadRootFromGuide]）。
typedef DownloadRootApplier = Future<bool> Function(
  BuildContext context,
  String path,
);

/// 通用导入指引页（普通路由，可反复进入）。
class ImportGuidePage extends StatefulWidget {
  const ImportGuidePage({
    super.key,
    this.pickPackageFile,
    this.pickDirectory,
    this.importOriginalProject,
    this.importVeneraPackage,
    this.readPackageBytes,
    this.decodeVenera,
    this.buildVeneraStaging,
    this.applyDownloadRoot,
  });

  /// 选数据包文件；为空时按平台走内置浏览器 / 系统选择器。
  final ImportPackageFilePicker? pickPackageFile;

  /// 选目录；为空时按平台走内置浏览器 / 系统选择器。
  final ImportDirectoryPicker? pickDirectory;

  /// `.picadata` 导入；为空时调 [UserDataTransfer.import]。
  final OriginalProjectImporter? importOriginalProject;

  /// `.venera` 包内数据导入；为空时调 [UserDataTransfer.importVenera]。
  final VeneraPackageImporter? importVeneraPackage;

  /// 读取数据包字节；为空时调 `File(path).readAsBytes()`。
  final ImportPackageBytesReader? readPackageBytes;

  /// `.venera` 解码；为空时调 [decodeVeneraPackage]。
  final VeneraPackageDecoder? decodeVenera;

  /// venera 暂存库构建；为空时调 [VeneraImportStaging.build]。
  final VeneraStagingBuilder? buildVeneraStaging;

  /// 应用本应用下载目录；为空时调 [applyDownloadRootFromGuide]。
  final DownloadRootApplier? applyDownloadRoot;

  @override
  State<ImportGuidePage> createState() => _ImportGuidePageState();
}

class _ImportGuidePageState extends State<ImportGuidePage> {
  // ── 选择阶段 ─────────────────────────────────────────────────────────────

  ImportPackageKind? _kind;
  VeneraImportMode? _mode;
  String? _packagePath;

  /// venera 下载根（第 6 步；暂存区，文件不移动）。
  String? _sourceDir;

  /// 本应用下载目录（第 7 步；最终归宿）。
  String? _targetDir;

  /// 第 3 步的回答：null = 还没选。
  bool? _hasOldDownloads;

  // ── 执行 / 结果 ──────────────────────────────────────────────────────────

  bool _running = false;
  bool _completed = false;
  int _done = 0;
  int _total = 0;
  String _stage = '';
  UserDataTransferResult? _result;

  /// venera 分支的覆盖统计（只在暂存库构建成功时有意义）。
  int _covered = 0;
  int _uncovered = 0;
  bool _stagingBuilt = false;

  /// 执行期自己捕获的降级信息（单步失败不中断，汇总到结果页）。
  List<String> _runWarnings = const <String>[];

  /// 底栏上方的错误提示。
  ///
  /// 为什么需要它：骨架的 `canAdvance` 只控制「继续」，最后一步的「开始导入」
  /// 按钮**始终可点**（与「下载目录选择引导」的「完成」一致）。所以最后的
  /// 前置条件（选模式 / 选目标目录 / 回答已下载问题）必须在 [_beginRun] 里再
  /// 校验一次，不满足就用这个提示拦在原地，而不是带着空必填项进入执行。
  String? _errorText;

  /// 完整可见步骤路径（动态生成，绝不按固定下标判断）。
  ///
  /// 尚未做出选择时按「最常见的默认」兜底，这样步骤总数不会缩成只剩欢迎页
  /// （骨架的最后一步会显示「开始导入」，只有一步时没法继续）：
  ///
  /// - 原项目 · 无已下载：0 → 1 → 2 → 3 → 8 → 9
  /// - 原项目 · 有已下载：0 → 1 → 2 → 3 → 4 → 8 → 9
  /// - venera · 仅数据：0 → 1 → 2 → 5 → 8 → 9
  /// - venera · 连同目录：0 → 1 → 2 → 5 → 6 → 7 → 8 → 9
  List<_ImportGuideStep> get _visibleSteps {
    if ((_kind ?? ImportPackageKind.originalProject) ==
        ImportPackageKind.originalProject) {
      return <_ImportGuideStep>[
        _ImportGuideStep.welcome,
        _ImportGuideStep.packageKind,
        _ImportGuideStep.packageFile,
        _ImportGuideStep.hasOldDownloads,
        if (_hasOldDownloads ?? false) _ImportGuideStep.setupDownloadDir,
        _ImportGuideStep.running,
        _ImportGuideStep.result,
      ];
    }
    return <_ImportGuideStep>[
      _ImportGuideStep.welcome,
      _ImportGuideStep.packageKind,
      _ImportGuideStep.packageFile,
      _ImportGuideStep.veneraMode,
      if ((_mode ?? VeneraImportMode.dataOnly) ==
          VeneraImportMode.withDownloadDir) ...<_ImportGuideStep>[
        _ImportGuideStep.veneraSource,
        _ImportGuideStep.veneraTarget,
      ],
      _ImportGuideStep.running,
      _ImportGuideStep.result,
    ];
  }

  /// 交给 [GuidePageScaffold] 的步骤：去掉「执行中」「结果」（它们各自整页渲染）。
  List<_ImportGuideStep> get _selectionSteps => _visibleSteps
      .where(
        (step) =>
            step != _ImportGuideStep.running &&
            step != _ImportGuideStep.result,
      )
      .toList(growable: false);

  /// 当前生效的本应用下载目录（空串 = 应用默认位置）。
  String get _currentDownloadDir {
    final value = appdata.settings[downloadDirectorySettingIndex].trim();
    return value.isEmpty ? '默认位置（应用私有目录）' : value;
  }

  /// 目标目录是否与 venera 下载根撞在同一位置（归一化后比较）。
  bool get _targetDirConflictsWithSource {
    final source = _normalizeDir(_sourceDir ?? '');
    final target = _normalizeDir(_targetDir ?? '');
    return source.isNotEmpty && target.isNotEmpty && source == target;
  }

  bool get _canUseTargetDir =>
      _normalizeDir(_targetDir ?? '').isNotEmpty && !_targetDirConflictsWithSource;

  /// 每一步能否继续（index 是 [_selectionSteps] 的可见下标）。
  bool _canAdvance(int index) {
    final steps = _selectionSteps;
    if (index < 0 || index >= steps.length) return false;
    return switch (steps[index]) {
      _ImportGuideStep.welcome => true,
      _ImportGuideStep.packageKind => _kind != null,
      _ImportGuideStep.packageFile =>
        (_packagePath ?? '').trim().isNotEmpty,
      _ImportGuideStep.hasOldDownloads => _hasOldDownloads != null,
      _ImportGuideStep.setupDownloadDir => true,
      _ImportGuideStep.veneraMode => _mode != null,
      _ImportGuideStep.veneraSource => (_sourceDir ?? '').trim().isNotEmpty,
      _ImportGuideStep.veneraTarget => _canUseTargetDir,
      _ImportGuideStep.running || _ImportGuideStep.result => false,
    };
  }

  /// 「开始导入」的前置条件；null = 可以开始。
  ///
  /// 骨架最后一步的按钮不受 [GuidePageScaffold.canAdvance] 控制（见
  /// [_errorText] 的说明），所以这里必须把所有必填项再核一遍。
  String? _blockingReason() {
    final kind = _kind;
    if (kind == null) {
      return '请先选择要导入的数据类型';
    }
    if ((_packagePath ?? '').trim().isEmpty) {
      return '请先选择要导入的数据包';
    }
    if (kind == ImportPackageKind.originalProject) {
      if (_hasOldDownloads == null) {
        return '请先回答「有没有以前需要导入的已下载漫画」';
      }
      return null;
    }
    final mode = _mode;
    if (mode == null) {
      return '请先选择导入模式';
    }
    if (mode == VeneraImportMode.withDownloadDir) {
      if ((_sourceDir ?? '').trim().isEmpty) {
        return '请先选择 venera 的下载根';
      }
      if ((_targetDir ?? '').trim().isEmpty) {
        return '请先选择本应用下载目录';
      }
      if (_targetDirConflictsWithSource) {
        return '不能和 venera 下载目录选同一个位置';
      }
    }
    return null;
  }

  /// 用户做出新的选择后清掉上一次的拦截提示。
  void _clearError() {
    if (_errorText != null) {
      _errorText = null;
    }
  }

  String _stepLabel(_ImportGuideStep step) => switch (step) {
        _ImportGuideStep.welcome => '欢迎',
        _ImportGuideStep.packageKind => '选择导入类型',
        _ImportGuideStep.packageFile => '选择数据包',
        _ImportGuideStep.hasOldDownloads => '是否有已下载漫画',
        _ImportGuideStep.setupDownloadDir => '设置下载目录',
        _ImportGuideStep.veneraMode => '选择导入模式',
        _ImportGuideStep.veneraSource => '选择 venera 下载目录',
        _ImportGuideStep.veneraTarget => '选择本应用下载目录',
        _ImportGuideStep.running => '执行中',
        _ImportGuideStep.result => '结果',
      };

  /// 把路径归一化后比较：统一分隔符、去掉末尾多余斜杠。
  String _normalizeDir(String path) {
    var normalized = path.trim().replaceAll('\\', '/');
    while (normalized.length > 1 && normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  /// 取路径最后一段（展示已选文件名用）。
  String _fileName(String path) {
    final normalized = path.trim().replaceAll('\\', '/');
    final index = normalized.lastIndexOf('/');
    return index < 0 ? normalized : normalized.substring(index + 1);
  }

  @override
  Widget build(BuildContext context) {
    if (_running) {
      return _buildRunningPage(context);
    }
    if (_completed) {
      return _buildResultPage(context);
    }
    final steps = _selectionSteps;
    return GuidePageScaffold(
      stepCount: steps.length,
      stepLabels: <String>[for (final step in steps) _stepLabel(step)],
      buildStep: _buildSelectionStep,
      canAdvance: _canAdvance,
      onFinish: _beginRun,
      finishLabel: '开始导入',
      errorText: _errorText,
      // 首步返回 = 直接退出（本页是普通路由，可随时重进）。
      onBackPressed: () => Navigator.of(context).pop(),
    );
  }

  // ── 占位实现（后续批次填充） ──────────────────────────────────────────────

  Widget _buildSelectionStep(BuildContext context, int index) {
    final steps = _selectionSteps;
    if (index < 0 || index >= steps.length) {
      // 动态步骤数刚变短时骨架可能先重建一帧再钳位；这一帧给空内容而不是
      // 越界取下标（骨架自己的 didUpdateWidget 会立刻把当前步钳到合法范围）。
      return const SizedBox.shrink();
    }
    return switch (steps[index]) {
      _ImportGuideStep.welcome => _buildWelcomeStep(context),
      _ImportGuideStep.packageKind => _buildKindStep(context),
      _ImportGuideStep.packageFile => _buildPackageStep(context),
      _ImportGuideStep.hasOldDownloads => _buildHasDownloadsStep(context),
      _ImportGuideStep.setupDownloadDir =>
        _buildSetupDownloadDirStep(context),
      _ImportGuideStep.veneraMode => _buildModeStep(context),
      _ImportGuideStep.veneraSource => _buildSourceStep(context),
      _ImportGuideStep.veneraTarget => _buildTargetStep(context),
      // 「执行中」「结果」已从 _selectionSteps 里排除，走不到这里。
      _ImportGuideStep.running || _ImportGuideStep.result =>
        const SizedBox.shrink(),
    };
  }

  // ── 选择阶段的交互 ──────────────────────────────────────────────────────

  void _selectKind(ImportPackageKind kind) {
    if (_kind == kind) return;
    setState(() {
      _clearError();
      _kind = kind;
      // 扩展名随类型变，已选包必须重选；另一分支专属的选择也一起清掉，
      // 避免用户看到「上次选的 venera 目录」误以为已对当前类型生效。
      _packagePath = null;
      if (kind == ImportPackageKind.originalProject) {
        _mode = null;
        _sourceDir = null;
        _targetDir = null;
      } else {
        _hasOldDownloads = null;
      }
    });
  }

  void _selectMode(VeneraImportMode mode) {
    if (_mode == mode) return;
    setState(() {
      _clearError();
      _mode = mode;
    });
  }

  void _selectHasOldDownloads(bool value) {
    if (_hasOldDownloads == value) return;
    setState(() {
      _clearError();
      _hasOldDownloads = value;
    });
  }

  Future<void> _choosePackage() async {
    final picked = await _pickPackageFile();
    if (!mounted || picked == null) return;
    setState(() {
      _clearError();
      _packagePath = picked;
    });
  }

  Future<void> _chooseSourceDir() async {
    final picked = await _pickDirectory(
      title: '选择 venera 的下载根'.tl,
      initialPath: _sourceDir,
    );
    if (!mounted || picked == null) return;
    setState(() {
      _clearError();
      _sourceDir = picked;
    });
  }

  Future<void> _chooseTargetDir() async {
    // 起点用当前生效值，用户通常只是在它附近改一层。
    final current = appdata.settings[downloadDirectorySettingIndex].trim();
    final picked = await _pickDirectory(
      title: '选择本应用下载目录'.tl,
      initialPath: current.isEmpty ? _targetDir : current,
    );
    if (!mounted || picked == null) return;
    setState(() {
      _clearError();
      _targetDir = picked;
    });
  }

  /// 打开 71 号的下载目录选择引导（复用同一页，不复制它的文案）。
  Future<void> _openDownloadDirectoryGuide(int initialStep) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => DownloadDirectoryGuidePage(initialStep: initialStep),
      ),
    );
  }

  /// 选数据包：Android 走内置文件浏览器（按类型过滤扩展名），其它平台回退
  /// 系统文件选择器 —— 与既有「导入用户数据」对话框完全同一套平台策略。
  Future<String?> _pickPackageFile() async {
    final kind = _kind ?? ImportPackageKind.originalProject;
    final custom = widget.pickPackageFile;
    if (custom != null) {
      return custom(context, kind);
    }
    final extensions = <String>[
      kind == ImportPackageKind.originalProject ? 'picadata' : 'venera',
    ];
    switch (resolveUserDataImportMode()) {
      case UserDataImportMode.internalFileBrowser:
        return openInternalDirectoryBrowser(
          context,
          title: '选择要导入的数据包'.tl,
          purpose: DirectoryBrowserPurpose.pickFile,
          fileExtensions: extensions,
        );
      case UserDataImportMode.systemFilePicker:
        try {
          final picked = await FilePicker.platform.pickFiles();
          final files = picked?.files ?? const <PlatformFile>[];
          return files.isEmpty ? null : files.first.path;
        } catch (error) {
          if (mounted) {
            _showHint('打开文件选择器失败：$error');
          }
          return null;
        }
    }
  }

  /// 选目录：与 71 号「浏览」按钮同一条 `browseDownloadDirectory`
  /// （Android 内置浏览器 / 桌面平台选择器）。
  Future<String?> _pickDirectory({
    required String title,
    String? initialPath,
  }) async {
    final custom = widget.pickDirectory;
    if (custom != null) {
      return custom(context, title: title, initialPath: initialPath);
    }
    return browseDownloadDirectory(
      context,
      title: title,
      purpose: DirectoryBrowserPurpose.downloadDestination,
      initialPath: initialPath,
      fallbackPicker: _pickDirectoryFromSystem,
    );
  }

  Future<String?> _pickDirectoryFromSystem() async {
    try {
      return await FilePicker.platform.getDirectoryPath();
    } catch (_) {
      return null;
    }
  }

  void _showHint(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  // ── 选择阶段的步骤内容 ──────────────────────────────────────────────────

  Widget _buildWelcomeStep(BuildContext context) {
    final theme = Theme.of(context);
    return _stepColumn(context, <Widget>[
      Center(
        child: Icon(
          Icons.move_to_inbox_outlined,
          size: 56,
          color: theme.colorScheme.primary,
        ),
      ),
      const SizedBox(height: 16),
      _stepTitle(context, '把你在别处积累的数据搬进来'),
      _paragraph(
        context,
        '这个引导会带你走完一次导入：先选数据包，再决定要不要把已经下载的漫画'
            '也接过来，最后确认写入。选中文件之前不会改动任何数据。',
      ),
      _panel(
        context,
        icon: Icons.folder_copy_outlined,
        title: '两条来源',
        children: <Widget>[
          _bullet(
            context,
            '原项目 PicaComic / 本应用导出的 .picadata：设置、账号、历史、本地收藏',
          ),
          _bullet(context, 'venera 导出的 .venera：收藏、历史、图片收藏、Cookie、账号'),
          _bullet(context, 'venera 还能把已下载的漫画按原位置接进本应用的已下载页'),
        ],
      ),
      _paragraph(
        context,
        '导入是合并写库，不会删除本应用已有的记录；原数据包也不会被改动。'
            '账号与登录凭据通常要在重启应用后才完整生效。',
      ),
      _paragraph(context, '准备好之后点「继续」。'),
    ]);
  }

  Widget _buildKindStep(BuildContext context) {
    return _stepColumn(context, <Widget>[
      _stepTitle(context, '你要导入哪种数据？'),
      _paragraph(context, '两种包的来源和能带过来的内容不同，先选一个。'),
      _optionCard(
        context,
        key: const ValueKey('import-guide-kind-original'),
        icon: Icons.archive_outlined,
        title: '原项目数据（.picadata）',
        subtitle: '设置、账号与登录凭据、历史记录、本地收藏。'
            '兼容原项目 PicaComic 的导出包，也兼容本应用自己的备份。',
        selected: _kind == ImportPackageKind.originalProject,
        onTap: () => _selectKind(ImportPackageKind.originalProject),
      ),
      const SizedBox(height: 8),
      _optionCard(
        context,
        key: const ValueKey('import-guide-kind-venera'),
        icon: Icons.swap_horiz,
        title: 'venera 数据（.venera）',
        subtitle: '收藏、历史、图片收藏、Cookie、账号；'
            '还可以把 venera 已下载的漫画按原位置登记过来。',
        selected: _kind == ImportPackageKind.venera,
        onTap: () => _selectKind(ImportPackageKind.venera),
      ),
      const SizedBox(height: 12),
      _paragraph(context, '选好后点「继续」。'),
    ]);
  }

  Widget _buildPackageStep(BuildContext context) {
    final theme = Theme.of(context);
    final isOriginal = (_kind ?? ImportPackageKind.originalProject) ==
        ImportPackageKind.originalProject;
    final picked = _packagePath?.trim() ?? '';
    return _stepColumn(context, <Widget>[
      _stepTitle(context, '选择数据包'),
      _paragraph(
        context,
        isOriginal
            ? '选原项目导出的 .picadata 文件（本应用自己备份的也可以）。'
            : '选 venera 导出的 .venera 文件。',
      ),
      _panel(
        context,
        icon: Icons.upload_file_outlined,
        title: '怎么拿到这个文件',
        children: <Widget>[
          _paragraph(
            context,
            isOriginal
                ? '在原项目（或本应用）里打开「设置 → 数据管理 → 导出用户数据」，'
                    '把导出的 .picadata 文件放到手机里好找的位置。'
                : '在 venera 里打开「设置 → 导出数据」，'
                    '把导出的 .venera 文件放到手机里好找的位置。',
          ),
        ],
      ),
      if (picked.isNotEmpty) ...<Widget>[
        _paragraph(context, '已选择：', secondary: false),
        Text(
          _fileName(picked),
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        _pathExample(context, picked),
        const SizedBox(height: 12),
      ],
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          key: const ValueKey('import-guide-pick-package'),
          onPressed: _choosePackage,
          icon: const Icon(Icons.folder_open, size: 18),
          label: Text(picked.isEmpty ? '选择文件'.tl : '重新选择'.tl),
        ),
      ),
      const SizedBox(height: 12),
      _paragraph(
        context,
        isOriginal
            ? '只支持 .picadata 文件；选的是文件本身，不是它所在的文件夹。'
            : '只支持 .venera 文件；选的是文件本身，不是它所在的文件夹。',
      ),
    ]);
  }

  Widget _buildHasDownloadsStep(BuildContext context) {
    return _stepColumn(context, <Widget>[
      _stepTitle(context, '你有原来 app 或本 app 以前需要导入的已下载漫画吗？'),
      _paragraph(
        context,
        '这个问题只决定下一步要不要先设置下载目录。数据包里不含已下载的图片，'
            '所以「有」也只是带你把目录设好，不会扫描或移动任何文件。',
      ),
      _optionCard(
        context,
        key: const ValueKey('import-guide-has-downloads-yes'),
        icon: Icons.download_done_outlined,
        title: '有',
        subtitle: '下一步先带你把本应用的下载目录设好，'
            '导入完成后就能在「已下载」里看到。',
        selected: _hasOldDownloads == true,
        onTap: () => _selectHasOldDownloads(true),
      ),
      const SizedBox(height: 8),
      _optionCard(
        context,
        key: const ValueKey('import-guide-has-downloads-no'),
        icon: Icons.skip_next_outlined,
        title: '没有',
        subtitle: '只导入列表、历史与收藏，不处理已下载文件。',
        selected: _hasOldDownloads == false,
        onTap: () => _selectHasOldDownloads(false),
      ),
    ]);
  }

  Widget _buildSetupDownloadDirStep(BuildContext context) {
    return _stepColumn(context, <Widget>[
      _stepTitle(context, '去设置本应用下载目录'),
      _paragraph(context, '先把目录设好，导入完成后就能在「已下载」里看到你的漫画。'),
      _panel(
        context,
        icon: Icons.sd_storage_outlined,
        title: '如果你的旧 app 把漫画存在应用内部目录',
        children: <Widget>[
          _paragraph(
            context,
            '应用内部目录（/Android/data/<包名>/...）在卸载 app 后会一起消失，'
                '别的应用和电脑也读不到。',
          ),
          _paragraph(
            context,
            '点下面的按钮进入下载目录引导：它会先问「你的漫画现在在哪」；'
                '如果还在旧 app 的私有目录，它会教你在旧 app 里改下载目录，'
                '让它自己迁移到公共目录。',
          ),
        ],
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.tonalIcon(
          key: const ValueKey('import-guide-open-download-guide'),
          onPressed: () => _openDownloadDirectoryGuide(1),
          icon: const Icon(Icons.arrow_forward, size: 18),
          label: Text('去设置本应用下载目录'.tl),
        ),
      ),
      const SizedBox(height: 12),
      _paragraph(
        context,
        '看完返回本页即可继续；也可以先跳过，导入完成后再去设置里补。',
      ),
    ]);
  }

  Widget _buildModeStep(BuildContext context) {
    return _stepColumn(context, <Widget>[
      _stepTitle(context, '要连同 venera 的下载目录一起接过来吗？'),
      _paragraph(
        context,
        '包内数据和磁盘上已经下载的漫画是分开的：前者一定能导入，后者需要本应用'
            '知道 venera 把作品放在哪。',
      ),
      _optionCard(
        context,
        key: const ValueKey('import-guide-mode-data-only'),
        icon: Icons.dataset_outlined,
        title: '仅导入数据',
        subtitle: '收藏、历史、图片收藏、Cookie、账号。'
            '立即完成，不碰磁盘上的漫画文件。',
        selected: _mode == VeneraImportMode.dataOnly,
        onTap: () => _selectMode(VeneraImportMode.dataOnly),
      ),
      const SizedBox(height: 8),
      _optionCard(
        context,
        key: const ValueKey('import-guide-mode-with-dir'),
        icon: Icons.drive_file_move_outline,
        title: '连同下载目录',
        subtitle: '在 venera 的下载根生成暂存库，再把本应用的下载目录指向最终归宿。',
        selected: _mode == VeneraImportMode.withDownloadDir,
        onTap: () => _selectMode(VeneraImportMode.withDownloadDir),
      ),
      const SizedBox(height: 12),
      _paragraph(
        context,
        '「连同下载目录」不会移动、改名或删除任何漫画文件：它只在 venera 原目录'
            '写一个 download.db，文件仍留在原处。',
      ),
    ]);
  }

  Widget _buildSourceStep(BuildContext context) {
    final source = _sourceDir?.trim() ?? '';
    return _stepColumn(context, <Widget>[
      _stepTitle(context, 'venera 的下载根在哪里？'),
      _paragraph(
        context,
        '选 venera 设置里显示的下载目录（作品文件夹直接摆在它下面）。'
            '这里只作暂存区：导入会在里面写一个 download.db，'
            '文件本身不会移动、不会改名。',
      ),
      if (source.isEmpty)
        _paragraph(context, '还没有选择目录。', secondary: false)
      else
        _pathExample(context, source),
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          key: const ValueKey('import-guide-browse-source'),
          onPressed: _chooseSourceDir,
          icon: const Icon(Icons.folder_open, size: 18),
          label: Text(source.isEmpty ? '浏览选择'.tl : '重新选择'.tl),
        ),
      ),
      const SizedBox(height: 12),
      _panel(
        context,
        icon: Icons.info_outline,
        title: '选之前确认',
        children: <Widget>[
          _bullet(context, '这个目录里应该直接能看到一个个作品文件夹'),
          _bullet(context, '本应用会在里面新增 download.db（以及 SQLite 日志文件）'),
          _bullet(context, '选错只会让暂存库建不起来，不会丢失原始文件'),
        ],
      ),
    ]);
  }

  Widget _buildTargetStep(BuildContext context) {
    final target = _targetDir?.trim() ?? '';
    final conflicts = _targetDirConflictsWithSource;
    return _stepColumn(context, <Widget>[
      _stepTitle(context, '本应用的下载目录设哪里？'),
      _paragraph(
        context,
        '这是最终归宿：匹配完成之后，漫画才会移到这里。'
            '暂存区只负责让已下载页先看到条目。',
      ),
      _panel(
        context,
        icon: Icons.compare_arrows,
        title: '当前 → 新位置',
        children: <Widget>[
          _paragraph(context, '当前本应用下载目录：', secondary: false),
          _pathExample(context, _currentDownloadDir),
          const SizedBox(height: 6),
          Center(
            child: Icon(
              Icons.arrow_downward,
              size: 18,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          const SizedBox(height: 6),
          _paragraph(context, '新的下载目录：', secondary: false),
          if (target.isEmpty)
            _paragraph(context, '尚未选择。', secondary: false)
          else
            _pathExample(context, target),
        ],
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          key: const ValueKey('import-guide-browse-target'),
          onPressed: _chooseTargetDir,
          icon: const Icon(Icons.folder_open, size: 18),
          label: Text(target.isEmpty ? '浏览选择'.tl : '重新选择'.tl),
        ),
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: const ValueKey('import-guide-open-download-guide-tutorial'),
          onPressed: () => _openDownloadDirectoryGuide(4),
          icon: const Icon(Icons.help_outline, size: 18),
          label: Text('看不懂？看选择指引'.tl),
        ),
      ),
      if (conflicts)
        _notice(
          context,
          '不能和 venera 下载目录选同一个位置，请换一个目录。',
          error: true,
        )
      else if (target.isEmpty)
        _notice(context, '必须选一个与 venera 下载根不同的目录。')
      else
        _notice(context, '与 venera 下载根不同，可以继续。', positive: true),
      const SizedBox(height: 4),
      _paragraph(
        context,
        '设置失败时本流程不会中断：结果页会给出提示，你可以稍后再到设置里改。',
      ),
    ]);
  }

  // ── 执行 ────────────────────────────────────────────────────────────────

  Future<void> _beginRun() async {
    // 最后一步的「开始导入」不受 canAdvance 控制（见 [_errorText]），
    // 必填项缺失时拦在原地并给出提示，绝不带着空数据进入执行。
    final blocked = _blockingReason();
    if (blocked != null) {
      setState(() => _errorText = blocked);
      return;
    }
    setState(() {
      _errorText = null;
      _running = true;
      _completed = false;
      _result = null;
      _runWarnings = const <String>[];
      _stage = '准备中…';
      _done = 0;
      _total = 0;
      _covered = 0;
      _uncovered = 0;
      _stagingBuilt = false;
    });
    try {
      await _executeImport();
    } catch (error) {
      // 正常路径由 _executeImport 逐步降级；这里兜底它自身抛出的意外，
      // 保证结果页一定出现，不会把用户永远卡在「执行中」整屏。
      if (mounted) {
        setState(() {
          _runWarnings = <String>[
            ..._runWarnings,
            '导入流程异常中止：$error',
          ];
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _completed = true;
        });
      }
    }
  }

  /// 按类型执行导入。每一步独立降级：单步失败只记 warning，其余步骤照做。
  Future<void> _executeImport() async {
    final packagePath = _packagePath?.trim() ?? '';
    if (packagePath.isEmpty) {
      _runWarnings = const <String>['没有选择数据包，未执行导入'];
      return;
    }

    final kind = _kind ?? ImportPackageKind.originalProject;
    final warnings = <String>[];
    UserDataTransferResult? result;

    if (kind == ImportPackageKind.originalProject) {
      _setStage('导入数据…');
      try {
        final importer =
            widget.importOriginalProject ?? UserDataTransfer.import;
        result = await importer(packagePath);
      } catch (error) {
        warnings.add('导入数据失败：$error');
      }
    } else {
      // 1. 解码包（只服务「连同下载目录」的覆盖判定；失败仍继续导入包内数据）。
      VeneraPackage? package;
      _setStage('读取数据包…');
      try {
        final reader = widget.readPackageBytes ?? _readPackageBytes;
        final bytes = await reader(packagePath);
        final decoder = widget.decodeVenera ?? decodeVeneraPackage;
        final decoded = await decoder(bytes);
        package = decoded;
        warnings.addAll(decoded.warnings);
      } catch (error) {
        warnings.add('读取数据包失败（包内数据仍会尝试导入）：$error');
      }

      // 2. 包内数据（收藏 / 历史 / 图片收藏 / Cookie / 账号）。
      _setStage('导入包内数据…');
      try {
        final importer =
            widget.importVeneraPackage ?? UserDataTransfer.importVenera;
        result = await importer(packagePath);
      } catch (error) {
        warnings.add('导入包内数据失败：$error');
      }

      // 3. 连同下载目录。
      if ((_mode ?? VeneraImportMode.dataOnly) ==
          VeneraImportMode.withDownloadDir) {
        warnings.addAll(await _importDownloadDirectory(package: package));
      }
    }

    // 导入内容已经落库：先刷新应用级监听者，设置页 / 来源列表不该等用户手动
    // 重进才更新。刷新失败不改变导入结果。
    if (result?.ok ?? false) {
      _notifyImportApplied(kind);
    }

    if (!mounted) return;
    setState(() {
      _result = result;
      _runWarnings = List<String>.unmodifiable(warnings);
    });
  }

  /// 生产实现的「读包字节」。
  Future<Uint8List> _readPackageBytes(String path) =>
      File(path).readAsBytes();

  /// 「连同下载目录」分支：暂存库 → 记住暂存位置 → 应用本应用下载目录。
  ///
  /// 返回需要展示的降级信息。每一步独立 try/catch：导入类操作不该因为单个
  /// 环节失败把用户拦在半路，失败记 warning，其余步骤照做，结果页统一展示。
  ///
  /// 硬前提只有「解码出 package」：没有它无法判定覆盖，跳过暂存库但仍会尝试
  /// 设置本应用下载目录（用户选的归宿不该跟着一起放弃）。
  Future<List<String>> _importDownloadDirectory({
    required VeneraPackage? package,
  }) async {
    final warnings = <String>[];
    final sourceDir = _sourceDir?.trim() ?? '';
    final targetDir = _targetDir?.trim() ?? '';

    if (sourceDir.isEmpty) {
      warnings.add('没有选择 venera 下载目录，已跳过暂存库构建');
    } else if (package == null) {
      warnings.add('数据包解码失败，无法判定覆盖情况，已跳过暂存库构建');
    } else {
      _setStage('匹配已下载作品…');
      Map<String, VeneraCoveredItem> coverageIndex =
          const <String, VeneraCoveredItem>{};
      try {
        coverageIndex = buildVeneraCoverageIndex(package);
      } catch (error) {
        warnings.add('匹配已下载作品失败：$error');
      }

      _setStage('生成暂存库…');
      try {
        final builder = widget.buildVeneraStaging ?? VeneraImportStaging.build;
        final staging = await builder(
          rootPath: sourceDir,
          coverageIndex: coverageIndex,
          onProgress: (done, total) {
            if (!mounted) return;
            setState(() {
              _done = done;
              _total = total;
            });
          },
        );
        if (!mounted) return warnings;
        setState(() {
          _covered = staging.covered;
          _uncovered = staging.uncovered;
          _stagingBuilt = true;
          _done = staging.total;
          _total = staging.total;
        });
        warnings.addAll(staging.warnings);
      } catch (error) {
        warnings.add('生成暂存库失败：$error');
      }

      if (_stagingBuilt) {
        _setStage('记住暂存位置…');
        try {
          final preferences = await SharedPreferences.getInstance();
          await preferences.setString(kVeneraStagingRootPrefsKey, sourceDir);
        } catch (error) {
          warnings.add('记录暂存位置失败：$error');
        }
      }
    }

    if (targetDir.isEmpty) {
      warnings.add('没有选择本应用下载目录，已跳过设置');
    } else if (_normalizeDir(targetDir) != _normalizeDir(sourceDir)) {
      _setStage('设置本应用下载目录…');
      // 下面要把 State 的 context 交给「应用下载目录」链路（它内部会弹权限
      // 对话框）。显式守卫一次，既满足 lint，也避免页面已被用户离开后仍拿
      // 失效 context 去弹对话框。
      if (!mounted) return warnings;
      try {
        final applier = widget.applyDownloadRoot ??
            (BuildContext context, String path) =>
                applyDownloadRootFromGuide(context, path);
        final applied = await applier(context, targetDir);
        if (!applied) {
          warnings.add('本应用下载目录设置失败；可稍后到设置里重试');
        }
      } catch (error) {
        warnings.add('设置本应用下载目录失败：$error');
      }
    }

    return warnings;
  }

  /// 切换阶段文案，并把上一阶段的确定进度收回（0 / 0 = 不确定进度条）。
  void _setStage(String stage) {
    if (!mounted) return;
    setState(() {
      _stage = stage;
      _done = 0;
      _total = 0;
    });
  }

  /// 导入成功后的应用级刷新（与既有「导入用户数据」对话框同一套收尾语义）。
  void _notifyImportApplied(ImportPackageKind kind) {
    try {
      if (kind == ImportPackageKind.originalProject) {
        // `.picadata` 会写设置；`.venera` 只写收藏 / 历史 / 凭据，不广播设置变更。
        App.notifyDisplaySettingsChanged();
      }
      ComicSource.notifyAvailabilityChanged();
      App.updater?.call();
    } catch (_) {
      // 通知只是显示刷新；失败不能把已经成功的导入标成失败。
    }
  }

  // ── 执行中 / 结果（整页，不复用引导骨架） ───────────────────────────────

  Widget _buildRunningPage(BuildContext context) {
    final theme = Theme.of(context);
    final total = _total;
    final progress = total > 0 ? (_done / total).clamp(0.0, 1.0) : null;
    final stage = _stage.trim().isEmpty ? '准备中…' : _stage;
    return PopScope(
      // 导入是写库操作：执行中不允许用系统返回离开，避免看起来「取消了」
      // 而实际还在后台写。
      canPop: false,
      child: Scaffold(
        backgroundColor: theme.colorScheme.surfaceContainerLow,
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  key: const ValueKey('import-guide-running'),
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Icon(
                      Icons.cloud_sync_outlined,
                      size: 56,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      '正在导入…'.tl,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      stage.tl,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 20),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        key: const ValueKey('import-guide-progress'),
                        value: progress,
                        minHeight: 8,
                      ),
                    ),
                    if (total > 0) ...<Widget>[
                      const SizedBox(height: 8),
                      Text(
                        '已完成 $_done / $total',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    Text(
                      '导入过程中请不要退出应用。'.tl,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildResultPage(BuildContext context) {
    final theme = Theme.of(context);
    final result = _result;
    final ok = result?.ok ?? false;
    final rawMessage = result?.message.trim() ?? '';
    final message = rawMessage.isNotEmpty
        ? rawMessage
        : (ok ? '导入已完成' : '导入没有完成');

    // result.warnings 与执行期自己记的 warning 合并去重：两处可能重复同一条
    //（例如导入器已经回报「分组元数据缺失」）。
    final warnings = <String>[];
    for (final line in <String>[...?result?.warnings, ..._runWarnings]) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || warnings.contains(trimmed)) continue;
      warnings.add(trimmed);
    }
    final details = result?.details ?? const <String>[];

    return Scaffold(
      backgroundColor: theme.colorScheme.surfaceContainerLow,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560, maxHeight: 620),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 20),
              child: Material(
                color: theme.colorScheme.surface,
                elevation: 1,
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  key: const ValueKey('import-guide-result'),
                  children: <Widget>[
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Center(
                              child: Icon(
                                ok
                                    ? Icons.check_circle_outline
                                    : Icons.error_outline,
                                size: 48,
                                color: ok
                                    ? theme.colorScheme.primary
                                    : theme.colorScheme.error,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Center(
                              child: Text(
                                (ok ? '导入完成' : '导入失败').tl,
                                style: theme.textTheme.headlineSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Center(
                              child: Text(
                                message.tl,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyLarge?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            if (_stagingBuilt) ...<Widget>[
                              const SizedBox(height: 16),
                              _panel(
                                context,
                                icon: Icons.inventory_2_outlined,
                                title: '已下载',
                                children: <Widget>[
                                  Text(
                                    '已覆盖 $_covered 条'
                                            '（会显示在已下载页，来源带「-缺」）'
                                        .tl,
                                    key: const ValueKey(
                                      'import-guide-result-covered',
                                    ),
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      height: 1.5,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    '未覆盖 $_uncovered 条'
                                            '（在工具页「venera 导入管理」里查看）'
                                        .tl,
                                    key: const ValueKey(
                                      'import-guide-result-uncovered',
                                    ),
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      height: 1.5,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                ],
                              ),
                            ],
                            if (details.isNotEmpty) ...<Widget>[
                              const SizedBox(height: 4),
                              _panel(
                                context,
                                icon: Icons.receipt_long_outlined,
                                title: '导入明细',
                                children: <Widget>[
                                  for (final line in details)
                                    _bullet(context, line),
                                ],
                              ),
                            ],
                            if (warnings.isNotEmpty) ...<Widget>[
                              _panel(
                                context,
                                icon: Icons.warning_amber_rounded,
                                title: '需要注意',
                                children: <Widget>[
                                  for (final line in warnings)
                                    _bullet(context, line),
                                ],
                              ),
                            ],
                            const SizedBox(height: 8),
                          ],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                      child: SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          key: const ValueKey('import-guide-result-finish'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 48),
                          ),
                          onPressed: () => Navigator.of(context).pop(),
                          child: Text('完成'.tl),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── 布局小工具（与 71 号引导同一套排版语言） ─────────────────────────────

  Widget _stepColumn(BuildContext context, List<Widget> children) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget _stepTitle(BuildContext context, String title) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(
        title.tl,
        style: theme.textTheme.headlineSmall?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _paragraph(
    BuildContext context,
    String text, {
    bool secondary = true,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(
        text.tl,
        style: theme.textTheme.bodyLarge?.copyWith(
          height: 1.6,
          color: secondary ? theme.colorScheme.onSurfaceVariant : null,
        ),
      ),
    );
  }

  Widget _bullet(BuildContext context, String text) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 6, right: 8),
            child: Icon(Icons.circle, size: 6, color: theme.colorScheme.primary),
          ),
          Expanded(
            child: Text(
              text.tl,
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
            ),
          ),
        ],
      ),
    );
  }

  /// 带底色的说明块（图标 + 标题 + 内容）。
  Widget _panel(
    BuildContext context, {
    required IconData icon,
    required String title,
    required List<Widget> children,
  }) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 18, color: theme.colorScheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title.tl,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }

  /// 路径展示：长路径不折行，横向可滚动（小屏 + 大字号时不会撑破布局）。
  Widget _pathExample(BuildContext context, String path) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Text(
          path,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontFamily: 'monospace',
            color: theme.colorScheme.onSurface,
          ),
        ),
      ),
    );
  }

  /// 二选一的大卡片：左侧单选圈 + 图标 + 标题 + 说明。
  Widget _optionCard(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required String title,
    required String subtitle,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    return Material(
      key: key,
      color: selected
          ? theme.colorScheme.secondaryContainer
          : theme.colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                selected
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                size: 20,
                color: selected
                    ? theme.colorScheme.primary
                    : theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 10),
              Padding(
                padding: const EdgeInsets.only(top: 1, right: 8),
                child: Icon(icon, size: 20, color: theme.colorScheme.primary),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title.tl,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle.tl,
                      style: theme.textTheme.bodySmall?.copyWith(height: 1.4),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 一行状态提示：错误 / 中性信息 / 正向确认三种色。
  Widget _notice(
    BuildContext context,
    String text, {
    bool error = false,
    bool positive = false,
  }) {
    final theme = Theme.of(context);
    final color = error
        ? theme.colorScheme.error
        : positive
            ? theme.colorScheme.primary
            : theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              error
                  ? Icons.error_outline
                  : positive
                      ? Icons.check_circle_outline
                      : Icons.info_outline,
              size: 18,
              color: color,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text.tl,
              style: theme.textTheme.bodySmall?.copyWith(
                height: 1.4,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}