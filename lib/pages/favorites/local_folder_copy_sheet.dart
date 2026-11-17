import 'package:flutter/material.dart';

import 'package:picakeep/components/animated_check_icon.dart';
import 'package:picakeep/components/group_tab_bar.dart';
import 'package:picakeep/foundation/local_favorite_group_service.dart';
import 'package:picakeep/foundation/local_favorites.dart';

/// 「放进目标夹」的结果：目标夹名 + **已落库**的批量明细 + 本次涉及的漫画。
///
/// 三条提示文案（失败 / 已存在 / 成功）由调用方生成，面板自己不弹提示：
/// 面板在提交完成后立即关闭，关掉之后再弹提示才不会随面板一起消失。
///
/// 带上 [comics] 是因为「移动」要拿它做**后置删除**：只有真正落进目标夹的那些
/// 才可以从来源夹删掉（见 `_ComicsPageViewState._moveSelectedTo`）。
class LocalFolderCopyOutcome {
  const LocalFolderCopyOutcome({
    required this.target,
    required this.result,
    required this.comics,
  });

  /// 用户选中的目标收藏夹名。
  final String target;

  /// `addComicsToFolders` 返回的真实逐关系结果（不是"发出去就算成功"）。
  final LocalFavoriteBatchResult result;

  /// 本次提交涉及的漫画（整夹 = 全集；多选 = 选中的那几本）。
  final List<FavoriteItem> comics;
}

/// 弹出「放进收藏夹」底部面板。
///
/// 形态对齐网络收藏面板的**本地页签**（手把 + 标题 + 分组栏 + 单选列表 + 底栏主
/// 按钮），但这里是**单选**：选一个目标夹，确认后把漫画写进去。
///
/// [comics] 为 null ⇒ **整夹**模式：写入 [sourceFolder] 的**全部**漫画；
/// 传入列表 ⇒ 只写这一批（漫画多选栏的「移动 / 复制」用它）。
///
/// [verb] 只影响文案（底栏「复制到…」/「移动到…」）。本函数**只负责写入目标
/// 夹**；"从来源夹删掉"是移动语义的补充步骤，由调用方按落库明细决定（先加后删，
/// 失败时宁可留一份重复，也不丢数据）。
///
/// 返回 null = 用户取消（点遮罩 / 返回键 / 下拖关闭，零副作用）；
/// 否则返回 [LocalFolderCopyOutcome]，且此刻写入已经完成 —— 本函数不会在
/// 落库完成前 pop（"先关再写会让失败无处提示"）。
Future<LocalFolderCopyOutcome?> showLocalFolderCopySheet(
  BuildContext context, {
  required String sourceFolder,
  List<FavoriteItem>? comics,
  String verb = '复制',
}) {
  return showModalBottomSheet<LocalFolderCopyOutcome>(
    context: context,
    // 面板 = 常驻头 + 可滚列表 + 常驻底栏，必须放开高度限制，
    // 否则 `DraggableScrollableSheet` 拿不到可用高度（列表被压到不可点）。
    isScrollControlled: true,
    builder: (_) => _LocalFolderCopySheet(
      sourceFolder: sourceFolder,
      comics: comics,
      verb: verb,
    ),
  );
}

class _LocalFolderCopySheet extends StatefulWidget {
  const _LocalFolderCopySheet({
    required this.sourceFolder,
    this.comics,
    this.verb = '复制',
  });

  /// 来源夹名：既用于读全集，也用于在列表里**禁用并标注「来源」**。
  final String sourceFolder;

  /// 要写入目标夹的漫画；null = 整夹（读 [sourceFolder] 的全集）。
  final List<FavoriteItem>? comics;

  /// 底栏按钮 / 标题里的动词（「复制」或「移动」）。
  final String verb;

  @override
  State<_LocalFolderCopySheet> createState() => _LocalFolderCopySheetState();
}

class _LocalFolderCopySheetState extends State<_LocalFolderCopySheet> {
  final LocalFavoritesManager _manager = LocalFavoritesManager();

  LocalFavoriteGroupService get _groupService =>
      LocalFavoriteGroupService.instance;

  /// 当前分组栏选中的组 id。初值 = **来源夹所属组**，用户可切到其它组挑目标。
  String? _selectedGroupId;

  /// 用户是否自己切过组。
  ///
  /// 组快照比面板晚就绪时，[initState] 那次 `groupIdOfFolder` 会读不到来源夹的
  /// 归属、退回默认组；快照一到就要把初值补正回来 —— 但只在用户还没自己切过组
  /// 时补，否则会把用户的选择抢掉。
  bool _userPickedGroup = false;

  /// 单选的**目标**夹名；null = 还没选（底栏按钮不可用）。
  String? _target;

  /// 来源夹里的漫画总数（异步读一次，用于说明与按钮文案）。
  int? _sourceCount;

  bool _busy = false;
  String? _error;

  /// 批量写入进度：null = 还没开始；`(已完成, 总数)` 来自
  /// `addComicsToFolders` 的 `onProgress`（它每 32 条让出一次事件循环，
  /// 大夹复制时按钮上的数字是真进度，不是假转圈）。
  (int, int)? _progress;

  @override
  void initState() {
    super.initState();
    // 初值用来源夹自己的组：默认就落在"同一个组里找另一个夹"这个最常见的场景。
    _selectedGroupId = _groupService.groupIdOfFolder(widget.sourceFolder) ??
        _groupService.defaultGroupId;
    _loadGroups();
    _loadSourceComics();
  }

  /// 组快照可能还没就绪（本面板也能从搜索页的 `LocalFavoritesFolder` 打开，
  /// 那条路径不经过收藏页的 `FavoriteGroupUiBridge.ensureReady`）。先就绪再刷新，
  /// 失败也不抛给用户：列表按"分组暂不可用"如实说明，而不是伪装成空组。
  Future<void> _loadGroups() async {
    try {
      await _groupService.ensureReady();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    setState(() {
      if (!_userPickedGroup) {
        _selectedGroupId = _groupService.groupIdOfFolder(widget.sourceFolder) ??
            _groupService.defaultGroupId;
      }
    });
  }

  /// 当前真正生效的组 id：选中的组在快照里不存在（首帧未就绪 / 该组被删）时
  /// 回落到默认组，与收藏页、收藏面板同一口径。
  String get _effectiveGroupId {
    final wanted = _selectedGroupId;
    if (wanted != null &&
        _groupService.groups.any((group) => group.groupId == wanted)) {
      return wanted;
    }
    return _groupService.defaultGroupId;
  }

  List<LocalFavoriteFolderView> get _foldersInGroup =>
      _groupService.foldersOf(_effectiveGroupId);

  /// 面板要写入的漫画：传了 [widget.comics] 就只这批，否则读来源夹全集。
  ///
  /// 每次现读（而不是把结果缓存到字段）：提交瞬间以库为准，避免用户在面板里
  /// 停留期间库被别处改动后写进过期数据。`getAllComics` 是**同步**整表查询。
  List<FavoriteItem> _resolveComics() =>
      widget.comics ?? _manager.getAllComics(widget.sourceFolder);

  /// 来源夹里的**全部**漫画（整夹模式）或本次要写的那批（多选模式）。
  ///
  /// `LocalFavoritesManager.getAllComics` 是同步读已提交状态的整表查询
  /// （`select * from "夹名" ORDER BY display_order`，主/次库合并），**没有分页**，
  /// 因此整夹模式下拿到的是全集，不是"界面上已加载的那一屏"。
  Future<void> _loadSourceComics() async {
    try {
      await _manager.ensureReady();
      final comics = _resolveComics();
      if (!mounted) return;
      setState(() => _sourceCount = comics.length);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '读取收藏夹失败：$e');
    }
  }

  void _selectFolder(String folder) {
    // 来源夹不能复制到自己：行本身已禁用，这里再兜一层。
    if (_busy || folder == widget.sourceFolder) return;
    setState(() {
      _target = _target == folder ? null : folder;
      _error = null;
    });
  }

  void _selectGroup(String groupId) {
    if (_busy || groupId == _effectiveGroupId) return;
    setState(() {
      _userPickedGroup = true;
      _selectedGroupId = groupId;
      // 切组后旧目标已不在列表里：清掉，避免"看不见的目标"还能提交。
      final names = {
        for (final folder in _groupService.foldersOf(groupId))
          folder.folderName,
      };
      if (_target != null && !names.contains(_target)) _target = null;
      _error = null;
    });
  }

  /// 只表达"目标是否可提交"，**不含** `_busy`：忙碌时按钮仍按下的样子显示转圈
  /// （禁用态的底色会让 `onPrimary` 的进度环看不清），重复点击由 [_submit] 的
  /// 首个判断拦住。
  ///
  /// 条数**未知**（还在读 / 读取失败）时同样不可提交：按钮上的「复制 N 本」是
  /// 用户按下前的确认信息，给不出这个数就不该让人按。
  bool get _canSubmit => _target != null && (_sourceCount ?? 0) > 0;

  /// 提交：取要写的漫画 → 批量写入 → **等真实结果** → 带结果关面板。
  ///
  /// 失败（抛异常）时留在面板并就地显示原因，用户可以重试或取消；逐关系失败
  /// （`failedRelations > 0`）不抛异常，随结果一起回传，由调用方按 `_copyTo` 的
  /// 三分支出提示。
  Future<void> _submit() async {
    final target = _target;
    if (_busy || target == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _progress = null;
    });
    try {
      await _manager.ensureReady();
      final comics = _resolveComics();
      if (comics.isEmpty) {
        if (!mounted) return;
        // 文案由 [_issue] 从 `_sourceCount == 0` 派生，这里只同步状态。
        setState(() {
          _busy = false;
          _sourceCount = 0;
        });
        return;
      }
      final result = await _manager.addComicsToFolders(
        [target],
        comics,
        onProgress: (completed, total) {
          if (!mounted || !_busy) return;
          setState(() => _progress = (completed, total));
        },
      );
      if (!mounted) return;
      // `addComicsToFolders` 是**持久完成 Future**（`_runStructural` 里已 await
      // 队列与属主同步）：走到这里写入真的落库了，才允许关面板。
      Navigator.of(context).pop(LocalFolderCopyOutcome(
        target: target,
        result: result,
        comics: comics,
      ));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '${widget.verb}失败，请重试：$e';
      });
    }
  }

  /// 面板底栏上方的说明文案（失败原因优先，其次是"没有可写的漫画"）。
  ///
  /// 空说明**由状态派生**而不是写进 [_error]：`_error` 会在切组 / 选夹时被
  /// 清空（那些动作本来就该消掉"上一次失败"），而"没有可写的漫画"是客观事实，
  /// 不该因为点了一下列表就消失。
  ///
  /// 返回值第二项是"是否是错误"——错误用 `error` 色，事实说明用次要字色，
  /// 免得把"这个夹是空的"渲染成报警。
  (String, bool)? get _issue {
    final error = _error;
    if (error != null) return (error, true);
    if (_sourceCount == 0) {
      return (widget.comics == null
          ? '这个收藏夹里没有可复制的漫画'
          : '没有选中的漫画', false);
    }
    return null;
  }

  String get _headerHint {
    final count = _sourceCount;
    final base = switch ((widget.comics, count)) {
      // 多选模式：标题写"选中的 N 本"，而不是夹名 —— 用户点的是那几本，不是整个夹。
      (final List<FavoriteItem> selected, _) =>
        '把选中的 ${selected.length} 本${widget.verb}到目标收藏夹',
      (_, final int n) => '把「${widget.sourceFolder}」里的全部漫画'
          '${widget.verb}到目标收藏夹（$n 本）',
      _ => '把「${widget.sourceFolder}」里的全部漫画'
          '${widget.verb}到目标收藏夹',
    };
    return base;
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final groups = _groupService.groups;

    return DraggableScrollableSheet(
      // 与收藏面板同档：常驻头 + 列表 + 底栏，0.62 给列表留够可点高度。
      initialChildSize: 0.62,
      minChildSize: 0.3,
      maxChildSize: 0.9,
      expand: false,
      // `backgroundColor` / `shape` 一律不写：让 sheet 自带的主题 `Material`
      // 决定底色与圆角（写 `Colors.transparent` + 自绘圆角是网络收藏面板为绕开
      // `DraggableScrollableSheet` 直角把手块才做的，本面板没必要，而且会引入
      // 颜色字面量）。
      builder: (BuildContext context, ScrollController scrollController) =>
          Column(
        children: [
          // ── 手把（与收藏面板同口径：36 × 4、全圆角、outlineVariant）──────
          const SizedBox(height: 8),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: scheme.outlineVariant,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                widget.verb == '移动' ? '移动到收藏夹' : '复制到收藏夹',
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _headerHint,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ),
          // ── 分组栏：直接复用定稿组件，不另画一套 ─────────────────────────
          //
          // 用 `browse`（下划线指示条、点击即切组）：这里页签表达的是"看哪个组"，
          // 选目标发生在下面的列表里，不用 `pick` 态（那会带永续呼吸动画）。
          if (groups.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: GroupTabBar(
                groups: [
                  for (final group in groups)
                    GroupTabBarItem(
                      id: group.groupId,
                      label: group.displayName,
                    ),
                ],
                selectedId: _effectiveGroupId,
                mode: GroupTabBarMode.browse,
                onSelected: _selectGroup,
              ),
            ),
          Expanded(child: _buildList(scrollController, theme, scheme)),
          if (_issue != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _issue!.$1,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: _issue!.$2 ? scheme.error : scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Divider(height: 1, color: scheme.outlineVariant),
          ),
          SafeArea(
            top: false,
            // 底栏口径与收藏面板一致：左右 16、上 12、下 20，按钮自己 56 高。
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
              child: _buildSubmitButton(scheme),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildList(
    ScrollController scrollController,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    if (_groupService.groups.isEmpty) {
      // 组快照还没就绪（或上下文受限）：不能伪装成"这个组一个夹都没有"。
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(
            '收藏分组暂不可用，请稍后重试',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }
    final folders = _foldersInGroup;
    if (folders.isEmpty) {
      return Center(
        child: Text(
          '这个分组还没有收藏夹',
          style: theme.textTheme.bodyMedium
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
      );
    }
    return ListView(
      controller: scrollController,
      // 与收藏面板本地页签同一套列表内边距，行左边缘对齐。
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      children: [
        for (final folder in folders)
          _buildFolderRow(folder: folder, theme: theme, scheme: scheme),
      ],
    );
  }

  /// 一行收藏夹：**单选**（选中行尾出勾），来源夹禁用并标「来源」。
  Widget _buildFolderRow({
    required LocalFavoriteFolderView folder,
    required ThemeData theme,
    required ColorScheme scheme,
  }) {
    final String name = folder.folderName;
    final bool isSource = name == widget.sourceFolder;
    final bool selected = !isSource && _target == name;
    return InkWell(
      key: ValueKey<String>('copy-target-$name'),
      onTap: (isSource || _busy) ? null : () => _selectFolder(name),
      child: SizedBox(
        // 行高与收藏面板夹行一致（48，便于点击）。
        height: 48,
        width: double.infinity,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              Icon(
                selected ? Icons.folder : Icons.folder_outlined,
                size: 24,
                // 来源夹降级成 outline，读起来就是"这一条不可选"。
                color: isSource ? scheme.outline : scheme.secondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: isSource ? scheme.onSurfaceVariant : null,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${folder.count}',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
              if (isSource) ...[
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '来源',
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ] else if (selected)
                const AnimatedCheckIcon(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSubmitButton(ColorScheme scheme) {
    final String? target = _target;
    final int? count = _sourceCount;
    final String verb = widget.verb;
    final String label = target == null
        ? '选择目标收藏夹'
        : count == null
            ? '$verb到「$target」'
            : '$verb $count 本到「$target」';
    return SizedBox(
      width: double.infinity,
      child: FilledButton(
        onPressed: _canSubmit ? _submit : null,
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(56),
        ),
        child: _busy
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      // 按钮底色是 primary，进度环要用 onPrimary 才看得见。
                      color: scheme.onPrimary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(_progress == null
                      ? '正在$verb…'
                      : '正在$verb ${_progress!.$1}/${_progress!.$2}…'),
                ],
              )
            : Text(label),
      ),
    );
  }
}
