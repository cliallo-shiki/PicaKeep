import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:picakeep/components/animated_check_icon.dart';
import 'package:picakeep/components/operation_feedback.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/foundation/local_favorites.dart';

/// 平台收藏夹的一项。
///
/// [id] 由各源自己定义语义：JM 是 FID（空串 = 默认夹）、EH 是 0-9 的下标字符串、
/// Picacg / NH 无夹概念（单夹，id 自己定一个即可）。面板只负责原样回传。
class FavoriteFolderOption {
  const FavoriteFolderOption({required this.id, required this.name});

  final String id;
  final String name;
}

/// 提交结果。[ok] 为 false 时 [message] 是给用户看的错误文案。
class PlatformFavoriteSubmitResult {
  const PlatformFavoriteSubmitResult.ok()
      : ok = true,
        message = null;
  const PlatformFavoriteSubmitResult.failed(this.message) : ok = false;
  const PlatformFavoriteSubmitResult.partial(this.message) : ok = true;

  final bool ok;
  final String? message;
}

/// 单侧提交结果。
///
/// 双侧面板一次可以提交两侧，因此返回值里每一侧各带一个 outcome：
/// `null` = 该侧**未被触碰**（没有变更，或变更已在上一轮提交完成），
/// `submitted` = 该侧本轮确实提交成功。
///
/// 保留下 `PlatformFavoriteAction` 这个名字，是为了让调用点读起来仍是
/// 「这一侧怎么了」；但字段从「单值二选一」变成「每侧各一个」，语义与
/// 改造前不同 —— 改造前两侧互斥，改造后可以同时为 `submitted`。
enum PlatformFavoriteAction { platformSubmitted, localSubmitted }

/// 平台收藏面板的返回值。
///
/// 只表示**成功**的提交；提交失败时面板自己弹提示并留在原地，调用方拿不到结果。
/// 用户直接关闭面板时返回 null。
class PlatformFavoritePanelResult {
  const PlatformFavoritePanelResult({
    this.platformOutcome,
    this.platformTarget,
    this.localOutcome,
    this.localResult,
    this.message,
    this.partial = false,
  });

  /// 网络侧本轮是否提交成功；null = 本轮未触碰网络侧。
  final PlatformFavoriteAction? platformOutcome;

  /// 网络侧提交后的目标态（true = 已收藏）；未触碰时为 null。
  ///
  /// 调用方据此刷新图标，不必再猜用户是收藏还是取消。
  final bool? platformTarget;

  /// 本地侧本轮是否提交成功；null = 本轮未触碰本地侧。
  final PlatformFavoriteAction? localOutcome;

  /// 本地侧提交的明细；调用方用它生成提示文案（与本地收藏对话框同一套文案）。
  final LocalFavoriteBatchResult? localResult;
  final String? message;
  final bool partial;

  bool get platformSubmitted =>
      platformOutcome == PlatformFavoriteAction.platformSubmitted;
  bool get localSubmitted =>
      localOutcome == PlatformFavoriteAction.localSubmitted;

  /// 兼容旧调用点的写法：`favoriteTarget` 现名为 [platformTarget]。
  bool? get favoriteTarget => platformTarget;
}

/// 显示「网络 / 本地」选项卡式收藏面板（对齐原项目 `FavoriteComicWidget` 形态）。
///
/// - 网络页：夹列表 + 文件夹图标 + 选中打勾，**单选**，底部按钮提交；
/// - 本地页：复用 PicaKeep 的复选框多选语义（含新建夹），点面板底部按钮提交；
/// - 关掉面板（点外部 / 返回）零副作用。
///
/// [onSubmitPlatform] 的 `favorite` 表示目标态；面板**只在目标态与初始态不同时**
/// 调用它 —— 因为 Picacg / NH 的接口是「翻转」而非置位，无变化也调用会把
/// "保持收藏"翻成"取消收藏"。
Future<PlatformFavoritePanelResult?> showPlatformFavoritePanel(
  BuildContext context, {
  required String sourceTitle,
  required FavoriteItem localItem,
  required bool isFavorite,
  required bool canFavorite,
  List<FavoriteFolderOption>? folders,
  Future<List<FavoriteFolderOption>> Function()? foldersLoader,
  String? foldersErrorText,
  bool Function()? additionalIdentityIsCurrent,
  required Future<PlatformFavoriteSubmitResult> Function({
    String? folderId,
    required bool favorite,
  }) onSubmitPlatform,
}) {
  final sourceKey = switch (localItem.type.key) {
    0 => 'picacg',
    1 => 'ehentai',
    2 => 'jm',
    6 => 'nhentai',
    8 => 'komiic',
    9 => 'pixiv',
    _ => ''
  };
  final source = ComicSource.find(sourceKey);
  final account = source?.data['token'];
  return showModalBottomSheet<PlatformFavoritePanelResult>(
    context: context,
    // 面板内有 TabBar + 列表 + 底部按钮，必须放开高度限制。
    isScrollControlled: true,
    builder: (_) => PlatformFavoritePanel(
      sourceTitle: sourceTitle,
      localItem: localItem,
      isFavorite: isFavorite,
      canFavorite: canFavorite,
      folders: folders,
      foldersLoader: foldersLoader,
      foldersErrorText: foldersErrorText,
      onSubmitPlatform: onSubmitPlatform,
      identityIsCurrent: () =>
          identical(ComicSource.find(sourceKey), source) &&
          source?.data['token'] == account &&
          (additionalIdentityIsCurrent?.call() ?? true),
    ),
  );
}

class PlatformFavoritePanel extends StatefulWidget {
  const PlatformFavoritePanel({
    super.key,
    required this.sourceTitle,
    required this.localItem,
    required this.isFavorite,
    required this.canFavorite,
    this.folders,
    this.foldersLoader,
    this.foldersErrorText,
    required this.onSubmitPlatform,
    this.identityIsCurrent,
  });

  final String sourceTitle;
  final FavoriteItem localItem;

  /// 面板打开时的平台收藏态。已收藏时底部按钮直接是「取消收藏」。
  final bool isFavorite;
  final bool canFavorite;
  final List<FavoriteFolderOption>? folders;
  final Future<List<FavoriteFolderOption>> Function()? foldersLoader;
  final String? foldersErrorText;
  final Future<PlatformFavoriteSubmitResult> Function({
    String? folderId,
    required bool favorite,
  }) onSubmitPlatform;
  final bool Function()? identityIsCurrent;

  @override
  State<PlatformFavoritePanel> createState() => _PlatformFavoritePanelState();
}

class _PlatformFavoritePanelState extends State<PlatformFavoritePanel>
    with SingleTickerProviderStateMixin {
  late final TabController _tab = TabController(length: 2, vsync: this)
    ..addListener(() => setState(() {}));

  // ── 网络页状态 ──────────────────────────────────────────────────────────
  List<FavoriteFolderOption>? _folders;
  String? _foldersError;
  bool _loadingFolders = false;

  /// 选中的平台夹 id；null = 未选（面板打开时不预选，与原项目一致）。
  String? _selectedFolderId;

  /// 用户是否显式取消勾选（表达"取消收藏"的意图）。
  bool _platformCleared = false;

  /// 网络侧是否已在**前一轮提交**里成功落地。
  ///
  /// 一次提交同时落地两侧时，可能出现「网络成功、本地失败」——此时面板留在原地
  /// 让用户重试；置位后 [effectivePlatformTarget] 返回 null，再次点击**只重跑本地侧**，
  /// 不会把同一笔网络变更重复写第二遍。
  bool _platformCommitted = false;

  /// 网络侧失败**不**在面板内另起一行文案：它由既有的反馈条呈现
  /// （`favorite` kind），与本地侧的反馈条（`localFavorite` kind + [_localError]）
  /// 天然分开，不会把两侧失败压成一句「收藏失败」。
  ///
  /// 网络侧已落地的目标态 / 提示文案 / 是否部分成功 —— 记下来等本地侧一起回报。
  bool? _pendingPlatformTarget;
  String? _platformMessage;
  bool _platformPartial = false;

  // ── 本地页状态（与 _LocalFavoriteFolders 的语义保持一致）──────────────
  final _localName = TextEditingController();
  final _localManager = LocalFavoritesManager();
  final _localSelected = <String>{};
  final _localPending = <String>{};
  late final Set<String> _localInitial = _favoritedFoldersNow();

  /// 本次面板会话里已建成的夹。重试时不再重复下发变更，但仍要计入结果明细。
  final _localCreated = <String>{};
  String? _localError;

  // ── 公共 ────────────────────────────────────────────────────────────────
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // 预选"这本当前已在哪些本地夹"：否则用户看不出本地收藏状态，
    // 也无法通过取消勾选来表达"从该夹移除"（提交是暂存差异语义）。
    _localSelected.addAll(_localInitial);
    _folders = widget.folders;
    if (_folders == null && widget.foldersLoader != null) {
      _loadFolders();
    }
  }

  @override
  void dispose() {
    _tab.dispose();
    _localName.dispose();
    super.dispose();
  }

  Set<String> _favoritedFoldersNow() {
    final item = widget.localItem;
    return _localManager.folderNames
        .where((folder) =>
            _localManager.comicExists(folder, item.target, item.type.key))
        .toSet();
  }

  Future<void> _loadFolders() async {
    setState(() {
      _loadingFolders = true;
      _foldersError = null;
    });
    try {
      final list = await widget.foldersLoader!.call();
      if (!mounted) return;
      setState(() {
        _folders = list;
        _loadingFolders = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingFolders = false;
        _foldersError = widget.foldersErrorText ?? '收藏夹加载失败';
      });
    }
  }

  /// 用户在网络页**表达**的目标态：勾选了夹 → true；显式取消勾选 → false；未动 → null。
  bool? get _platformTarget {
    if (_selectedFolderId != null) return true;
    if (_platformCleared) return false;
    // 已收藏且没动任何东西：底部按钮是「取消收藏」，点它即表达取消意图。
    return widget.isFavorite ? false : null;
  }

  /// 本轮**待提交**的网络目标态。
  ///
  /// - 网络侧已在前一轮落地 → null（不再重复写第二遍）；
  /// - 用户没在网络页动过、但本地页有变更 → null。
  ///   这条是防回归的关键：只勾本地夹时**不得**顺手把平台收藏取消掉
  ///   （「已收藏且没动」的隐式取消只在网络页是唯一动作时才生效）。
  bool? get effectivePlatformTarget {
    if (_platformCommitted) return null;
    if (_selectedFolderId == null && !_platformCleared && _localDiff) {
      return null;
    }
    return _platformTarget;
  }

  /// 该按什么动作提交：已收藏且没选新夹 = 取消；否则按目标态。
  bool get _submitFavoriteValue => _selectedFolderId != null;

  // ── 本地侧 diff（以「打开时状态」为基线，沿用第十七轮 11 号的语义）────────

  List<String> get _localToAdd =>
      _localSelected.where((f) => !_localInitial.contains(f)).toList();
  List<String> get _localToRemove =>
      _localInitial.where((f) => !_localSelected.contains(f)).toList();
  bool get _localDiff => _localToAdd.isNotEmpty || _localToRemove.isNotEmpty;

  bool get _canSubmit {
    if (_busy) return false;
    if (widget.canFavorite && effectivePlatformTarget != null) return true;
    return _localDiff;
  }

  void _selectFolder(String id) {
    setState(() {
      if (_selectedFolderId == id) {
        // 再点一次 = 取消勾选：表达"取消平台收藏"。
        _selectedFolderId = null;
        _platformCleared = widget.isFavorite;
      } else {
        _selectedFolderId = id;
        _platformCleared = false;
      }
    });
  }

  /// 网络侧提交。[committed] 为 true 表示已在上一轮成功落地，不再重复执行。
  ///
  /// 返回 true = 本轮网络侧已（或已是）落地；false = 失败，已弹提示并留在面板。
  Future<bool> _submitPlatformSide({required bool committed}) async {
    if (committed) return true;
    final target = _platformTarget;
    if (target == null) return true;

    final wantFavorite = _submitFavoriteValue;
    if (widget.identityIsCurrent?.call() == false) {
      showOperationFeedback(context, '账号或来源已改变，请重新确认',
          status: OperationFeedbackStatus.failed);
      return false;
    }
    setState(() => _busy = true);
    final ticket = beginOperationFeedback(context, '正在提交网络收藏…',
        identityIsCurrent: widget.identityIsCurrent);
    try {
      final res = await widget.onSubmitPlatform(
        folderId: _selectedFolderId,
        favorite: wantFavorite,
      );
      if (!mounted || widget.identityIsCurrent?.call() == false) {
        ticket.cancel();
        return false;
      }
      if (!res.ok) {
        if (mounted) setState(() => _busy = false);
        ticket.finish(res.message ?? '操作失败',
            status: OperationFeedbackStatus.failed);
        return false;
      }
      setState(() {
        _platformCommitted = true;
        _pendingPlatformTarget = wantFavorite;
        _platformMessage = res.message;
        _platformPartial = res.message != null;
      });
      return true;
    } catch (_) {
      if (mounted) {
        setState(() => _busy = false);
        ticket.finish('提交失败，未能确认网络收藏结果',
            status: OperationFeedbackStatus.failed);
      }
      return false;
    } finally {
      ticket.cancel();
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toggleLocal(String folder, bool selected) {
    setState(() {
      if (selected) {
        _localSelected.add(folder);
      } else {
        _localSelected.remove(folder);
      }
      _localError = null;
    });
  }

  void _createLocal() {
    final name = _localName.text.trim();
    if (name.isEmpty || name.contains('"')) {
      setState(() => _localError = name.isEmpty ? '请输入收藏夹名称' : '收藏夹名称不合法');
      return;
    }
    setState(() {
      if (!_localManager.folderNames.contains(name)) _localPending.add(name);
      _localSelected.add(name);
      _localName.clear();
      _localError = null;
    });
  }

  /// 本地提交：与 `_LocalFavoriteFolders._submit` 同语义（暂存差异 → 写库），
  /// 但**不**自己写 UI 框架（面板已有底部按钮），逻辑独立维护以免动到对话框。
  ///
  /// 返回值区分「全部落地」与「有失败/无差异需留下」——**失败不等于没有结果**，
  /// 部分失败时明细要能回传给调用方，同时面板必须留在原地，所以不能用
  /// `null` 表示失败。
  Future<_LocalSideOutcome> _submitLocalSide() async {
    final item = widget.localItem;

    final toAdd = _localToAdd;
    final toRemove = _localToRemove;
    if (toAdd.isEmpty && toRemove.isEmpty) return const _LocalSideOutcome.idle();

    setState(() {
      _busy = true;
      _localError = null;
    });

    final ticket = beginOperationFeedback(context, '正在更新本地收藏…',
        kind: OperationFeedbackKind.localFavorite);
    try {
      var removed = 0;
      final removalFailures = <String>[];
      for (final folder in toRemove) {
        try {
          _localManager.deleteComicWithTarget(folder, item.target, item.type);
          if (_localManager.comicExists(folder, item.target, item.type.key)) {
            removalFailures.add(folder);
          }
        } catch (_) {
          removalFailures.add(folder);
        }
        removed++;
      }
      assert(removed == toRemove.length, '移除计数应与待移除夹数一致');
      if (removalFailures.isNotEmpty) {
        if (!mounted) return const _LocalSideOutcome.idle();
        setState(() {
          _busy = false;
          _localError = '部分收藏取消失败，请重试';
        });
        ticket.finish('部分收藏取消失败，已取消的关系保留',
            status: OperationFeedbackStatus.partial);
        return const _LocalSideOutcome.idle();
      }

      // 已在本会话建成的夹不重复创建（也不重复计入「已创建」明细）；
      // 但**不**因此跳过写入 —— 若上一轮只是"建了夹、加书失败"，
      // 重试必须能补写这本书，否则用户会永远卡在失败态。
      final created = <String>[..._localCreated];
      final failures = <String, String>{};
      for (final folder in toAdd.where(_localPending.contains)) {
        if (_localCreated.contains(folder)) continue;
        try {
          if (!_localManager.folderNames.contains(folder)) {
            _localManager.createFolder(folder);
            created.add(folder);
          }
          _localCreated.add(folder);
        } catch (e) {
          failures[folder] = '无法创建「$folder」：$e';
        }
      }

      final result = await _localManager.addComicsToFolders(
        toAdd,
        [item],
        createdFolders: created,
        folderCreationFailures: failures,
      );
      if (!mounted) return const _LocalSideOutcome.idle();
      ticket.cancel();
      final batch = LocalFavoriteBatchResult(result.relations,
          createdFolders: result.createdFolders,
          folderCreationFailures: result.folderCreationFailures,
          removedRelations: removed);
      // 本地侧有失败 → 留在面板让用户重试（网络侧已置位，重试不会重写）。
      final hasFailure =
          batch.failedRelations > 0 || batch.folderCreationFailures.isNotEmpty;
      if (hasFailure) {
        setState(() {
          _busy = false;
          _localError = '部分本地收藏失败，请重试';
        });
      }
      return _LocalSideOutcome(batch, ok: !hasFailure);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _localError = '本地收藏保存失败，请重试';
        });
        ticket.finish('本地收藏保存失败，请重试', status: OperationFeedbackStatus.failed);
      }
      return const _LocalSideOutcome.idle();
    } finally {
      ticket.cancel();
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 统一提交：**网络侧先写、本地侧后写**（网络请求慢、失败面大，先做可使失败时本地零副作用）。
  Future<void> _submit() async {
    if (_busy) return;

    final platformTarget = effectivePlatformTarget;
    final hasPlatformWork =
        widget.canFavorite && platformTarget != null && !_platformCommitted;
    final hasLocalWork = _localDiff;
    if (!hasPlatformWork && !hasLocalWork && !_platformCommitted) return;

    // 1) 网络侧。
    if (hasPlatformWork) {
      final ok = await _submitPlatformSide(committed: false);
      if (!mounted) return;
      // 网络失败 → 本地**不执行**，留在面板（避免「网络失败但本地加进去了」的半态）。
      if (!ok) return;
    }

    // 2) 本地侧。已完成时不再触碰。
    LocalFavoriteBatchResult? localBatch;
    if (hasLocalWork) {
      final local = await _submitLocalSide();
      if (!mounted) return;
      // 本地无差异（例如全是待新建但建夹失败）：不回传本地结果，也不因此关面板。
      if (local.idle) return;
      localBatch = local.batch;
      // 本地失败（明细已写进 _localError）→ 留在面板；网络侧已置位，重试只跑本地。
      if (!local.ok) return;
    }

    // 3) 两侧都落地 → 关面板，带上完整结果。
    final platformSubmitted =
        _platformCommitted && _pendingPlatformTarget != null;
    Navigator.of(context).pop(
      PlatformFavoritePanelResult(
        platformOutcome: platformSubmitted
            ? PlatformFavoriteAction.platformSubmitted
            : null,
        platformTarget: platformSubmitted ? _pendingPlatformTarget : null,
        localOutcome: localBatch != null
            ? PlatformFavoriteAction.localSubmitted
            : null,
        localResult: localBatch,
        message: _platformMessage,
        partial: _platformPartial ||
            (localBatch != null &&
                (localBatch.failedRelations > 0 ||
                    localBatch.folderCreationFailures.isNotEmpty)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.6,
      minChildSize: 0.3,
      maxChildSize: 0.9,
      expand: false,
      builder: (context, scrollController) => Column(
        children: [
          const SizedBox(height: 8),
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.outline,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 8),
          TabBar(
            controller: _tab,
            onTap: (_) => setState(() {}),
            tabs: const [Tab(text: '网络'), Tab(text: '本地')],
          ),
          Expanded(
            child: TabBarView(
              controller: _tab,
              children: [
                _buildPlatformTab(scrollController),
                _buildLocalTab(scrollController),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: SizedBox(
              height: 60,
              child: Center(child: _buildSubmitButton()),
            ),
          ),
        ],
      ),
    );
  }

  /// 常驻的统一提交按钮 —— 不再随页签二选一。
  Widget _buildSubmitButton() {
    // 文案与「将要发生的事」同源：
    // - 只有网络侧有变更 → 沿用既有文案（「收藏」/「取消收藏」）；
    // - 本地侧也参与 → 用中性文案「完成」，因为可能同时包含取消。
    final localWork = _localDiff;
    final platformWork = widget.canFavorite && effectivePlatformTarget != null;
    final String label;
    if (localWork || (_platformCommitted && !platformWork)) {
      label = '完成';
    } else if (!widget.canFavorite) {
      label = '收藏';
    } else {
      final isDeselect = _selectedFolderId == null;
      label = (isDeselect && widget.isFavorite) ? '取消收藏' : '收藏';
    }
    return FilledButton(
      onPressed: _canSubmit ? _submit : null,
      child: Text(label),
    );
  }

  Widget _buildPlatformTab(ScrollController controller) {
    if (!widget.canFavorite) {
      return ListView(
        controller: controller,
        children: [
          const SizedBox(height: 24),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: Text('登录 ${widget.sourceTitle} 后可使用平台收藏'),
            enabled: false,
          ),
        ],
      );
    }
    if (_loadingFolders) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_foldersError != null) {
      return Center(child: Text(_foldersError!));
    }
    final folders = _folders ?? const <FavoriteFolderOption>[];
    if (folders.isEmpty) {
      return const Center(child: Text('暂无平台收藏夹'));
    }
    return ListView(
      controller: controller,
      children: [
        for (final folder in folders)
          _buildFolderRow(
            key: ValueKey('folder-${folder.id}'),
            name: folder.name,
            selected: _selectedFolderId == folder.id,
            onTap: () => _selectFolder(folder.id),
          ),
      ],
    );
  }

  Widget _buildFolderRow({
    required Key key,
    required String name,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: key,
      onTap: _busy ? null : onTap,
      child: SizedBox(
        height: 48,
        width: double.infinity,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Row(
            children: [
              Icon(
                selected ? Icons.folder : Icons.folder_outlined,
                size: 28,
                color: Theme.of(context).colorScheme.secondary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(name, overflow: TextOverflow.ellipsis),
              ),
              if (selected) const AnimatedCheckIcon(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLocalTab(ScrollController controller) {
    final folders = {..._localManager.folderNames, ..._localPending}.toList();
    final media = MediaQuery.of(context);
    return ListView(
      controller: controller,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            '勾选收藏夹后点「完成」生效',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        if (folders.isEmpty) const Text('暂无收藏夹，请先新建'),
        for (final folder in folders)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(folder),
            subtitle: _localPending.contains(folder) ? const Text('待新建') : null,
            value: _localSelected.contains(folder),
            onChanged:
                _busy ? null : (value) => _toggleLocal(folder, value == true),
          ),
        TextField(
          controller: _localName,
          enabled: !_busy,
          decoration: const InputDecoration(labelText: '新收藏夹名称'),
        ),
        TextButton.icon(
          icon: const Icon(Icons.create_new_folder_outlined),
          label: const Text('新建并选中'),
          onPressed: _busy ? null : _createLocal,
        ),
        if (_localError != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              _localError!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        // 给底部按钮留出空间，避免最后一项被盖住。
        SizedBox(height: math.max(0, media.padding.bottom)),
      ],
    );
  }
}

/// 本地侧一轮提交的结局。
///
/// [idle] 表示**没有可回传的结果**（无差异、或未挂载时提前返回）；
/// [ok] 为 false 且 [idle] 为 false 表示明细有失败 —— 调用方应留在面板重试。
class _LocalSideOutcome {
  const _LocalSideOutcome(this.batch, {required this.ok}) : idle = false;
  const _LocalSideOutcome.idle()
      : batch = null,
        ok = false,
        idle = true;

  final LocalFavoriteBatchResult? batch;
  final bool ok;
  final bool idle;
}
