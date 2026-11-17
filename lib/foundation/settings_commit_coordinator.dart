import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'log.dart';

/// 设置数组里与 AI 提示词标签相关的固定下标。
///
/// 这里集中定义，是因为磁盘上的设置数组是**按下标**存值的裸列表：任何一处
/// 手写 `132`/`137`/`180` 都会在下一次调整槽位时静默错位。其它模块（AI 设置页、
/// 导入导出、测试）必须从这里 import，而不是各自写字面量。
const int settingsPromptTemplatesSlot = 132;
const int settingsPromptTagsLongTermSlot = 136;
const int settingsPromptTemplatesInitializedSlot = 137;
const int settingsPromptDefaultsMigrationSlot = 180;

/// **受保护**的标签槽：只有 [SettingsCommitCoordinator.commitPromptTagPatch]
/// 能写。普通 `updateSettings` 的全量快照、以及任何显式补丁都不许碰这三槽——
/// 旧快照把 132/137/180 覆盖回旧值，就会出现"用户删掉的标签自己长回来"、
/// "迁移重复执行"之类的静默错误。
const Set<int> settingsProtectedTagSlots = <int>{
  settingsPromptTemplatesSlot,
  settingsPromptTemplatesInitializedSlot,
  settingsPromptDefaultsMigrationSlot,
};

/// 标签"同族"槽：132/136/137/180。只有这四槽允许走
/// [SettingsCommitCoordinator.commitPromptTagPatch]；136 是长期开关，
/// 它不是受保护槽（可被普通补丁写），但允许与标签列表同一次提交。
const Set<int> settingsPromptTagFamilySlots = <int>{
  settingsPromptTemplatesSlot,
  settingsPromptTagsLongTermSlot,
  settingsPromptTemplatesInitializedSlot,
  settingsPromptDefaultsMigrationSlot,
};

/// 一次设置提交在物理层会经过的阶段。
///
/// 只用于故障注入：测试在某个阶段抛出 [SettingsCommitSimulatedCrash]，等价于
/// "进程在该窗口被杀死"，协议不会执行任何回滚（真实进程死亡也不会）。
enum SettingsCommitStage {
  /// 写 prepare 记录之前。
  prepareWriting,

  /// prepare 记录已持久化。
  prepared,

  /// 同目录替换权威文件之前。
  beforeDiskReplace,

  /// 权威文件已被替换（新内容已在盘上）。
  afterDiskReplace,

  /// 写 prefs 镜像之前。
  beforePrefsMirror,

  /// prefs 镜像已写入。
  afterPrefsMirror,

  /// 写 commit 决定之前。
  beforeCommitDecision,

  /// commit 决定已持久化（此点之后重启必须按新槽恢复）。
  afterCommitDecision,

  /// 发布 live 快照之前。
  beforePublishLive,

  /// 清理本操作记录之前。
  beforeRecordCleanup,

  /// 本操作记录已清理。
  afterRecordCleanup,

  /// 冷读/提交前的 pending 恢复完成。
  afterRecovery,
}

/// 模拟"进程在某个提交窗口被杀死"。
///
/// 与普通异常的区别是：协议**不会**执行回滚，pending 记录会原样留在盘上，
/// 由下一次 [SettingsCommitCoordinator.recoverPending]（或重启后的冷读）处理。
/// 只应由测试通过构造参数 `onStage` 注入。
class SettingsCommitSimulatedCrash implements Exception {
  const SettingsCommitSimulatedCrash(this.stage);

  final SettingsCommitStage stage;

  @override
  String toString() => 'SettingsCommitSimulatedCrash(${stage.name})';
}

/// 设置提交失败。
///
/// 继承 [StateError] 是刻意的：设置写入失败在既有代码/测试里的语义就是
/// `StateError('设置保存失败')`，保持兼容，避免调用方把所有 `StateError`
/// 捕获逻辑改成新类型。
class SettingsCommitException extends StateError {
  SettingsCommitException(
    String message, {
    this.opId,
    this.recoveryRequired = false,
    this.retryable = true,
    this.cause,
  }) : super(message);

  /// 失败的那次操作 id；不是由具体操作引起的失败为 null。
  final String? opId;

  /// true 表示回滚/恢复**没有**完成：pending 记录仍在盘上，必须先
  /// `await recoverPending()` 成功，之后其它设置提交才会重新放行。
  final bool recoveryRequired;

  /// false 表示重试同一操作也不会成功（例如设置文件结构损坏）。
  final bool retryable;

  /// 底层原始异常，便于日志定位；不要直接展示给用户。
  final Object? cause;

  @override
  String toString() => 'SettingsCommitException($message'
      '${opId == null ? '' : ', opId: $opId'}'
      '${recoveryRequired ? ', recoveryRequired' : ''}'
      '${retryable ? '' : ', notRetryable'}'
      '${cause == null ? '' : ', cause: $cause'})';
}

/// 仅供同一设置路径的 app-data reset callback 使用；不能跨路径或跨 reset 复用。
class SettingsCommitResetToken {
  const SettingsCommitResetToken._(this._owner);

  final Object _owner;
}

/// 一次补丁提交的前后权威快照。
class SettingsCommitReport {
  const SettingsCommitReport({
    required this.base,
    required this.merged,
    required this.changedSlots,
  });

  /// 提交前从 disk（缺失时回退 prefs/live）读到的权威数组，已补齐到默认长度。
  final List<String> base;

  /// 实际落盘并发布的数组。
  final List<String> merged;

  /// 相对 [base] 真正变化的槽位。
  final Set<int> changedSlots;
}

/// 物理文件操作的最小接口。
///
/// 默认实现直接落 `dart:io`（[IoSettingsCommitFileOps]）。测试可以包一层真实
/// 实现：既能观察真实文件行为，又能在指定阶段制造真实 IO 异常（例如把目标路径
/// 变成目录、模拟磁盘写失败）。**不要**用它伪造"写成功但没写"，那会让崩溃窗口
/// 的测试失去意义。
abstract class SettingsCommitFileOps {
  Future<bool> exists(String path);

  /// 返回文件内容；文件不存在返回 null。真实 IO 错误按异常抛出。
  Future<String?> readString(String path);

  /// 创建（或截断）文件并 flush 到操作系统。
  Future<void> writeString(String path, String content);

  /// 同目录原子替换：先写临时文件，再 rename 到 [to]。
  Future<void> replaceFile({required String from, required String to});

  Future<void> delete(String path);

  Future<void> ensureDirectory(String path);
}

class IoSettingsCommitFileOps implements SettingsCommitFileOps {
  const IoSettingsCommitFileOps();

  @override
  Future<bool> exists(String path) => File(path).exists();

  @override
  Future<String?> readString(String path) async {
    final file = File(path);
    if (!await file.exists()) return null;
    return file.readAsString();
  }

  @override
  Future<void> writeString(String path, String content) =>
      File(path).writeAsString(content, flush: true);

  @override
  Future<void> replaceFile({required String from, required String to}) async {
    await File(from).rename(to);
  }

  @override
  Future<void> delete(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  @override
  Future<void> ensureDirectory(String path) =>
      Directory(path).create(recursive: true);
}

/// 按**规范化 settings 文件路径**串行的设置提交协调器。
///
/// ## 为什么需要它
///
/// 改动前，设置至少有四条互不知情的物理写入口：`Appdata.updateSettings`
/// 全量快照、`Appdata.setSearchMode`、`ComicSourcePreferences.save` 全量
/// 快照 + 尽力回滚、`UserDataTransfer` 直接 `writeAsString`。它们都基于**调用
/// 方手里的旧快照**写整份文件，于是并发时后完成的一方会把先完成者的成功字段
/// 覆盖回去；`132/137/180` 这类"迁移版本 / 一次性标记"槽一旦被旧快照回滚，
/// 就是数据损坏而不是显示问题。
///
/// 本类只做一件事：把这几条入口收敛成**同一条队列 + 同一套合并规则**，
/// 不动任何业务 setter、不改任何设置项的语义。
///
/// ## 不变量
///
/// 1. **disk 权威、prefs 镜像**：权威数组永远以 settings 文件为准；文件缺失
///    才回退 prefs，再回退 live。镜像落后不影响正确性（冷读先看 disk）。
/// 2. **同路径单队列**：队列与 pending 状态挂在"规范化绝对路径"上，而不是挂在
///    某个 `Appdata` 实例上。因此 `clearAppdata` 重建 `Appdata`、测试换实例，
///    都不会产生两个写者。
/// 3. **普通补丁只写自己的槽**：补丁在队列内与**最新权威**合并，绝不整份覆盖。
///    这正是"别人的成功写不会被我回滚"的实现方式。
/// 4. **132/137/180 只有标签协议能写**：普通补丁带这三槽直接 [ArgumentError]，
///    不静默忽略；全量快照也拿不到写权限。
/// 5. **标签提交是 prepare/commit 两阶段**：commit 决定落盘之前崩溃/失败一律
///    按**旧三槽**恢复；落盘之后按**新三槽**恢复。恢复总是与"最新其它字段"
///    合并，所以不会顺手回滚别人。
///
/// ## 明确不做
///
/// 普通补丁（槽 1、171、174、导入前缀等）**不写 journal**：它们的原子性由
/// "同目录替换 + flush" 提供，prefs 镜像失败时只需回滚本补丁的槽。真正的
/// 两阶段只给标签用，因为只有那三槽存在"旧快照回滚 = 数据损坏"的问题。
class SettingsCommitCoordinator {
  SettingsCommitCoordinator({
    required String Function() settingsPath,
    required List<String> Function() readLiveSettings,
    List<String> Function()? defaultsProvider,
    SettingsCommitFileOps fileOps = const IoSettingsCommitFileOps(),
    void Function(SettingsCommitStage stage)? onStage,
  })  : _settingsPath = settingsPath,
        _readLive = readLiveSettings,
        _defaultsProvider = defaultsProvider,
        _fileOps = fileOps,
        _onStage = onStage;

  final String Function() _settingsPath;

  /// 返回**当前 live 设置数组本身**（可变引用）。协调器在提交成功后只就地改
  /// “本次变化的槽 + 受保护三槽”，其余 live 值原样保留——整份替换会把调用方
  /// 在提交期间刚改的下一个字段抹回旧值。
  final List<String> Function() _readLive;

  final List<String> Function()? _defaultsProvider;
  final SettingsCommitFileOps _fileOps;

  /// 仅供测试注入故障；生产为 null。
  final void Function(SettingsCommitStage stage)? _onStage;

  /// 当前 Dart isolate 内的路径状态；不构成跨 isolate/engine 的文件锁。
  static final Map<String, _PathState> _pathStates = <String, _PathState>{};

  /// 仅供测试模拟"进程重启"：丢掉全部队列/pending/基线记忆，磁盘内容保持。
  @visibleForTesting
  static void debugResetAllPathState() => _pathStates.clear();

  /// 当前路径的恢复错误；journal 错误由显式恢复清除，reset 错误只由重试重置清除。
  SettingsCommitException? get recoveryError =>
      _state().blocked ?? _state().resetFailure;

  /// true 表示 pending 无法解码或读取，标签槽没有可证明的旧/新值。
  bool get protectedSlotsUnknown => _state().protectedSlotsUnknown;

  /// 仅供测试观察当前登记了几条路径。
  @visibleForTesting
  static int get debugPathStateCount => _pathStates.length;

  // ── 对调用方暴露的能力 ───────────────────────────────────────────────────

  /// 冷读完成时登记"已发布基线"。
  ///
  /// `updateSettings` 用它来区分"本次改动的槽"和"盘上已有的槽"：没有基线时
  /// （例如启动前的代码直接写设置）只能把 live 当作全量快照处理，这与改动前
  /// 的行为一致。
  void registerColdReadBaseline(
    List<String> values, {
    SettingsCommitResetToken? resetToken,
  }) {
    final state = _state();
    _assertResetAccess(state, resetToken);
    state.published = List<String>.of(values);
    state.snapshotBaseline = List<String>.of(values);
    state.pendingSnapshotDelta.clear();
  }

  /// 用新读到的权威重基线，但保留仍未落盘的本地差量。
  void rebaseAuthoritativeSnapshot(
    List<String> values, {
    required Map<int, String> preserveLocalDelta,
    SettingsCommitResetToken? resetToken,
  }) {
    final state = _state();
    _assertResetAccess(state, resetToken);
    state.published = List<String>.of(values);
    state.snapshotBaseline = List<String>.of(values);
    state.pendingSnapshotDelta
      ..clear()
      ..addEntries(preserveLocalDelta.entries.where(
        (entry) => _slotAt(values, entry.key) != entry.value,
      ));
  }

  /// 同步捕获相对上次观察到的 live 列表的真实本地变化。
  ///
  /// 权威快照单独维护：peer 已写入但 live 尚未更新的槽不会被误当成本地编辑；
  /// 已捕获但尚未成功落盘的差量会一直保留，直到某次提交确实包含该值。
  Map<int, String> captureSnapshotDelta({
    SettingsCommitResetToken? resetToken,
  }) {
    final state = _state();
    _assertResetAccess(state, resetToken);
    final live = _readLive();
    final baseline = state.snapshotBaseline;
    for (var i = 0; i < live.length; i++) {
      if (settingsProtectedTagSlots.contains(i)) continue;
      if (baseline == null || i >= baseline.length || baseline[i] != live[i]) {
        final authority = state.published;
        if (authority != null && _slotAt(authority, i) == live[i]) {
          state.pendingSnapshotDelta.remove(i);
        } else {
          state.pendingSnapshotDelta[i] = live[i];
        }
      }
    }
    state.snapshotBaseline = List<String>.of(live);
    return Map<int, String>.of(state.pendingSnapshotDelta);
  }

  /// 提交一个**显式补丁**：只改 [changes] 里的槽，其余字段一律取最新权威。
  ///
  /// 带 132/137/180 会 [ArgumentError]（不静默忽略）——它们属于
  /// [commitPromptTagPatch]。补丁在队列内与最新 disk 权威合并，所以并发时
  /// 不会抹掉别人已成功的字段。
  ///
  /// [normalizeMerged] 在合并之后、落盘之前调用，允许调用方按合并结果重算
  /// 派生槽（例如 171 的来源设置 JSON 必须基于合并后的数组重新编码）。
  Future<void> commitPatch(
    Map<int, String> changes, {
    String reason = 'patch',
    void Function(List<String> merged)? normalizeMerged,
    SettingsCommitResetToken? resetToken,
  }) async {
    await commitPatchWithReport(
      changes,
      reason: reason,
      normalizeMerged: normalizeMerged,
      resetToken: resetToken,
    );
  }

  /// 同 [commitPatch]，额外返回合并前后的权威快照。
  ///
  /// `ComicSourcePreferences` 需要它来比较"启用状态是否变化"，从而只在真正
  /// 变化时触发来源通知。
  Future<SettingsCommitReport> commitPatchWithReport(
    Map<int, String> changes, {
    String reason = 'patch',
    void Function(List<String> merged)? normalizeMerged,
    SettingsCommitResetToken? resetToken,
  }) {
    _validatePatch(changes, reason: reason, allowProtected: false);
    return _enqueue(() async {
      final handle = _handle();
      if (!_hasResetToken(handle.state, resetToken)) {
        _throwIfBlocked(handle.state);
        await _recoverLocked(handle, throwOnFailure: true, publish: true);
        _throwIfBlocked(handle.state);
      }
      final base = await _readAuthoritative(handle, strict: false);
      return _commitOrdinaryLocked(
        handle,
        base: base,
        patch: changes,
        reason: reason,
        normalizeMerged: normalizeMerged,
      );
    }, resetToken: resetToken);
  }

  /// 提交由 [captureSnapshotDelta] 同步捕获的全量快照差量。
  ///
  /// 只给 `Appdata.updateSettings` 用：它保留了"改一个开关就写整份设置"的
  /// 既有调用面，但写盘时只落本次改动的槽，并强制把受保护三槽取最新权威。
  Future<void> commitCapturedSnapshot(
    Map<int, String> delta, {
    String reason = 'updateSettings',
    SettingsCommitResetToken? resetToken,
  }) {
    _validatePatch(delta, reason: reason, allowProtected: false);
    if (delta.isEmpty) return Future<void>.value();
    return _enqueue(() async {
      final handle = _handle();
      if (!_hasResetToken(handle.state, resetToken)) {
        _throwIfBlocked(handle.state);
        await _recoverLocked(handle, throwOnFailure: true, publish: true);
        _throwIfBlocked(handle.state);
      }
      final base = await _readAuthoritative(handle, strict: false);
      await _commitOrdinaryLocked(
        handle,
        base: base,
        patch: delta,
        reason: reason,
        normalizeMerged: null,
      );
    }, resetToken: resetToken);
  }

  /// 提交提示词标签族（132/136/137/180）的变更，走 prepare/commit 两阶段。
  ///
  /// 成功返回时：disk + prefs 都已是新三槽，`appdata.settings` 已发布合并结果，
  /// 本操作的 pending 记录已清理。调用方（`AiPromptTagSettingsController`）
  /// 只需 `notifyListeners()`，**不要**自己再写这三槽，否则会被更晚的提交覆盖。
  Future<void> commitPromptTagPatch(
    Map<int, String> changes, {
    String reason = 'promptTags',
    SettingsCommitResetToken? resetToken,
  }) {
    _validatePatch(changes, reason: reason, allowProtected: true);
    if (changes.isEmpty) return Future<void>.value();
    return _enqueue(() async {
      final handle = _handle();
      if (!_hasResetToken(handle.state, resetToken)) {
        _throwIfBlocked(handle.state);
        await _recoverLocked(handle, throwOnFailure: true, publish: true);
        _throwIfBlocked(handle.state);
      }
      await _commitPromptTagsLocked(handle, changes);
    }, resetToken: resetToken);
  }

  /// 读取当前权威设置（disk → prefs → live），返回**未按默认值补齐**以外的
  /// 真实数组（已补齐到默认长度，避免调用方到处判长度）。
  ///
  /// 入同一队列：会先等所有在飞提交结束，再恢复 pending，然后才读盘。因此
  /// 返回的绝不是"半提交"的中间态。导入导出在计算目标前缀前应当用它，而不是
  /// 自己读文件。
  Future<List<String>> readAuthoritativeSettings({
    SettingsCommitResetToken? resetToken,
  }) {
    return _enqueue(() async {
      final handle = _handle();
      if (!_hasResetToken(handle.state, resetToken)) {
        _throwIfBlocked(handle.state);
        await _recoverLocked(handle, throwOnFailure: true, publish: false);
        _throwIfBlocked(handle.state);
      }
      final authority = await _readAuthoritative(handle, strict: false);
      return List<String>.of(authority.values);
    }, resetToken: resetToken);
  }

  /// 恢复 pending 记录（幂等）。冷读、以及每个提交入队后都会先跑一次。
  Future<void> recoverPending({SettingsCommitResetToken? resetToken}) {
    final state = _state();
    if (_hasResetToken(state, resetToken)) return Future<void>.value();
    return _enqueue(() async {
      final handle = _handle();
      await _recoverLocked(
        handle,
        throwOnFailure: true,
        publish: true,
        recoverOrdinaryRollback: true,
      );
    }, resetToken: resetToken);
  }

  /// 恢复失败时，把"可证明已提交"的三槽值覆盖到给定数组上。
  ///
  /// 用途只有一个：冷读发现 pending 恢复失败时，**不能**把盘上"标签写到一半"的
  /// 三槽直接交给标签控制器当成功状态。这里给出的是协议上唯一有依据的取值——
  /// 记录阶段为 `prepared`（没有 commit 决定）时是**旧槽**，为 `committed` 时是
  /// **新槽**；pending 记录仍然保留，等下次恢复。
  ///
  /// 同步、不碰队列：冷读路径已经先 `await recoverPending()`，此时调用不会与
  /// 队列内的写入交错。没有恢复失败时原样返回 [values]。
  List<String> applyProvisionalProtectedSlots(List<String> values) {
    final provisional = _state().provisional;
    if (provisional == null || provisional.isEmpty) return values;
    final result = List<String>.of(values);
    provisional.forEach((slot, value) {
      while (result.length <= slot) {
        result.add('');
      }
      result[slot] = value;
    });
    return result;
  }

  /// 等待当前队列排空。不会等待调用之后新入队的操作；不要在队列内部调用。
  Future<void> settle() => _state().tail;

  /// 应用重置专用：先恢复并清理可证明的设置 journal，再在完整 callback 期间
  /// 拒绝普通设置写入。未知记录或残留 temp 会在任何重置破坏前阻断。
  Future<void> resetForAppDataClear({
    Future<void> Function(SettingsCommitResetToken token)? duringReset,
  }) {
    final state = _state();
    if (state.resetScheduled || state.resetting) {
      return Future<void>.error(
        SettingsCommitException('设置重置已在进行中', recoveryRequired: true),
      );
    }
    state.resetRequested = true;
    state.resetScheduled = true;
    final reset = _enqueue(() async {
      final handle = _handle();
      final currentState = handle.state;
      currentState.resetting = true;
      final token = SettingsCommitResetToken._(currentState);
      try {
        await _recoverLocked(
          handle,
          throwOnFailure: true,
          publish: true,
          recoverOrdinaryRollback: true,
        );
        final realPath = handle.realPath;
        if (realPath != null) {
          final path = _recordPath(handle);
          try {
            if (await _fileOps.exists(path) ||
                await _fileOps.exists('$path.tmp')) {
              throw SettingsCommitException(
                '设置重置前仍有未确认的提交记录，未执行重置',
                recoveryRequired: true,
                retryable: false,
              );
            }
          } catch (error) {
            final exception = error is SettingsCommitException
                ? error
                : SettingsCommitException(
                    '无法确认设置提交记录是否已清理，未执行重置：$error',
                    recoveryRequired: true,
                    cause: error,
                  );
            currentState.blocked = exception;
            currentState.protectedSlotsUnknown = true;
            currentState.provisional = null;
            throw exception;
          }
        }

        await duringReset?.call(token);
        await _deleteTmp(handle);
        currentState.published = null;
        currentState.snapshotBaseline = null;
        currentState.pendingSnapshotDelta.clear();
        currentState.blocked = null;
        currentState.resetFailure = null;
        currentState.ordinaryRollback = null;
        currentState.provisional = null;
        currentState.protectedSlotsUnknown = false;
      } finally {
        currentState.resetting = false;
      }
    }, allowResetRequest: true);
    return reset.then<void>(
      (_) {
        state.resetScheduled = false;
        state.resetRequested = false;
      },
      onError: (Object error, StackTrace stack) {
        state.resetScheduled = false;
        state.resetFailure = SettingsCommitException(
          '设置重置失败，需显式重试重置：$error',
          recoveryRequired: true,
          cause: error,
        );
        state.resetRequested = true;
        Error.throwWithStackTrace(error, stack);
      },
    );
  }

  // ── 普通补丁 ─────────────────────────────────────────────────────────────

  Future<SettingsCommitReport> _commitOrdinaryLocked(
    _PathHandle handle, {
    required _Authority base,
    required Map<int, String> patch,
    required String reason,
    required void Function(List<String> merged)? normalizeMerged,
  }) async {
    // `merged` 是**新建**数组：调用方的 patch 与协调器读到的权威都不会被回调
    // 就地改写。回调只影响这一次提交的内容。
    final merged = _padValues(_applyPatch(base.values, patch), handle);
    if (normalizeMerged != null) {
      normalizeMerged(merged);
      // 机械保护：回调是"纯值归一化"的扩展点，**不是**受保护三槽的写权限。
      // 无论它是有意还是无意改了 132/137/180，都在写盘之前硬失败——此时
      // disk/prefs/live 一个字节都没动，调用方拿到 ArgumentError 可以立即修正。
      _assertProtectedSlotsUnchanged(base.values, merged, reason);
    }
    final changed = _diffSlots(base.values, merged);
    if (changed.isEmpty) {
      // 没有任何字段变化：不写盘、不碰 prefs。改动前这里会整份重写，
      // 但"写一遍一样的内容"除了放大覆盖窗口没有任何收益。
      _rememberPublished(handle, base.values);
      _acknowledgeSnapshotDelta(handle.state, base.values);
      return SettingsCommitReport(
        base: List<String>.of(base.values),
        merged: List<String>.of(merged),
        changedSlots: changed,
      );
    }
    try {
      _stage(handle, SettingsCommitStage.beforeDiskReplace);
      await _writeSettingsAtomic(handle, merged);
      _stage(handle, SettingsCommitStage.afterDiskReplace);
      _stage(handle, SettingsCommitStage.beforePrefsMirror);
      await _mirrorPrefs(merged);
      _stage(handle, SettingsCommitStage.afterPrefsMirror);
    } on SettingsCommitSimulatedCrash {
      rethrow;
    } catch (error) {
      final restored = await _restoreSlotsLocked(handle, base.values, changed);
      if (!restored) {
        // 普通补丁没有持久 journal；保留本进程的回滚依据，必须显式恢复成功
        // 才放行下一次提交，不能因 pending.json 不存在就丢掉这份证据。
        handle.state.ordinaryRollback = _OrdinaryRollback(base.values, changed);
        final exception = SettingsCommitException(
          '设置写入失败且回滚未完成，请重试恢复：$error',
          recoveryRequired: true,
          cause: error,
        );
        handle.state.blocked = exception;
        LogManager.addLog(LogLevel.error, 'SettingsCommit',
            'commit($reason) failed and rollback failed: $error');
        throw exception;
      }
      LogManager.addLog(LogLevel.error, 'SettingsCommit',
          'commit($reason) failed, slots rolled back: $error');
      throw SettingsCommitException('设置保存失败：$error', cause: error);
    }
    _stage(handle, SettingsCommitStage.beforePublishLive);
    _publishMerged(handle, base.values, merged);
    _rememberPublished(handle, merged);
    _acknowledgeSnapshotDelta(handle.state, merged);
    return SettingsCommitReport(
      base: List<String>.of(base.values),
      merged: List<String>.of(merged),
      changedSlots: changed,
    );
  }

  /// 只回滚 [slots]：把权威数组里这些槽改回 [oldValues] 的取值，其它字段保留
  /// 当前值（也就是别人已成功的写入）。
  Future<bool> _restoreSlotsLocked(
    _PathHandle handle,
    List<String> oldValues,
    Iterable<int> slots, {
    bool requireExistingAuthority = false,
  }) async {
    try {
      if (requireExistingAuthority &&
          handle.realPath != null &&
          !await _fileOps.exists(handle.realPath!)) {
        throw StateError('回滚恢复缺少权威设置文件');
      }
      final current = await _readAuthoritative(
        handle,
        strict: requireExistingAuthority,
      );
      final restored = List<String>.of(current.values);
      for (final slot in slots) {
        // 槽在旧快照里不存在时，`_slotAt` 返回空串：这与"补齐到默认长度后该槽
        // 为空"是同一语义，不会凭空造出一个有值的槽。
        _setSlot(restored, slot, _slotAt(oldValues, slot));
      }
      if (_diffSlots(current.values, restored).isEmpty) {
        // 盘上本来就是旧值（写根本没发生）：只需要把镜像核对一遍。
        await _mirrorPrefs(current.values);
        return true;
      }
      await _writeSettingsAtomic(handle, restored);
      await _mirrorPrefs(restored);
      _rememberPublished(handle, restored);
      return true;
    } catch (error) {
      LogManager.addLog(LogLevel.error, 'SettingsCommit',
          'rollback of slots $slots failed: $error');
      return false;
    }
  }

  // ── 标签提交（prepare / commit 两阶段）────────────────────────────────────

  Future<void> _commitPromptTagsLocked(
    _PathHandle handle,
    Map<int, String> changes,
  ) async {
    if (handle.realPath == null) {
      throw SettingsCommitException('设置存储路径尚未就绪，标签暂不能提交');
    }
    final base = await _readAuthoritative(handle, strict: true);
    final affected = changes.keys.toList()..sort();
    final oldSlots = <int, String>{
      for (final slot in affected) slot: _slotAt(base.values, slot),
    };
    final merged = _padValues(_applyPatch(base.values, changes), handle);
    final newSlots = <int, String>{
      for (final slot in affected) slot: _slotAt(merged, slot),
    };
    final record = _PendingRecord(
      opId: _newOpId(handle.state),
      phase: _PendingPhase.prepared,
      oldSlots: oldSlots,
      newSlots: newSlots,
      digest: _digest(merged),
      createdAt: DateTime.now().toIso8601String(),
    );

    try {
      _stage(handle, SettingsCommitStage.prepareWriting);
      await _writeRecord(handle, record);
      _stage(handle, SettingsCommitStage.prepared);
    } on SettingsCommitSimulatedCrash {
      rethrow;
    } catch (error) {
      var restored = false;
      try {
        // rename 可能已经完成后才报错，不能仅凭 Future 失败判断 prepare 未持久化。
        final durable = await _readRecord(handle);
        if (durable == null) {
          // 尚未触及 settings/prefs/live；只清本操作可识别的临时记录。
          restored = await _deletePrepareTempIfOwned(handle, record.opId);
          if (!restored) {
            handle.state.protectedSlotsUnknown = true;
          }
        } else if (durable.opId == record.opId &&
            durable.phase == _PendingPhase.prepared) {
          restored = await _rollbackPreparedLocked(handle, durable);
          if (!restored) handle.state.provisional = durable.oldSlots;
        } else if (durable.opId == record.opId &&
            durable.phase == _PendingPhase.committed) {
          handle.state.protectedSlotsUnknown = false;
          handle.state.provisional = durable.newSlots;
        } else {
          handle.state.protectedSlotsUnknown = true;
          handle.state.provisional = null;
        }
        // 外来记录或无法辨认的临时记录保留现场，绝不按旧槽撤销。
      } catch (recoveryError) {
        handle.state.protectedSlotsUnknown = true;
        handle.state.provisional = null;
        LogManager.addLog(LogLevel.error, 'SettingsCommit',
            'prepare ${record.opId} recovery failed: $recoveryError');
      }
      final exception = SettingsCommitException(
        restored ? '提示词标签准备失败：$error' : '提示词标签准备失败且恢复未完成：$error',
        opId: record.opId,
        recoveryRequired: !restored,
        cause: error,
      );
      if (!restored) handle.state.blocked = exception;
      throw exception;
    }

    try {
      _stage(handle, SettingsCommitStage.beforeDiskReplace);
      await _writeSettingsAtomic(handle, merged);
      _stage(handle, SettingsCommitStage.afterDiskReplace);
      _stage(handle, SettingsCommitStage.beforePrefsMirror);
      await _mirrorPrefs(merged);
      _stage(handle, SettingsCommitStage.afterPrefsMirror);
      _stage(handle, SettingsCommitStage.beforeCommitDecision);
      await _writeRecord(handle, record.asCommitted());
      _stage(handle, SettingsCommitStage.afterCommitDecision);
    } on SettingsCommitSimulatedCrash {
      // 模拟进程死亡：不清理、不回滚，记录留在盘上等重启恢复。
      rethrow;
    } catch (error) {
      final state = handle.state;
      _PendingRecord? durable;
      try {
        durable = await _readRecord(handle);
      } catch (recoveryError) {
        state.protectedSlotsUnknown = true;
        state.provisional = null;
        final exception = SettingsCommitException(
          '提示词标签提交结果未知，提交记录无法确认：$error',
          opId: record.opId,
          recoveryRequired: true,
          cause: recoveryError,
        );
        state.blocked = exception;
        throw exception;
      }
      if (durable == null || durable.opId != record.opId) {
        state.protectedSlotsUnknown = true;
        state.provisional = null;
        final exception = SettingsCommitException(
          '提示词标签提交结果未知，提交记录缺失或属于其他操作：$error',
          opId: record.opId,
          recoveryRequired: true,
          cause: error,
        );
        state.blocked = exception;
        throw exception;
      }
      if (durable.phase == _PendingPhase.committed) {
        try {
          await _rollForwardCommittedLocked(handle, durable);
          LogManager.addLog(LogLevel.warning, 'SettingsCommit',
              'prompt tags ${record.opId} committed durably after an IO error');
          return;
        } catch (recoveryError) {
          state.protectedSlotsUnknown = false;
          state.provisional = durable.newSlots;
          final exception = SettingsCommitException(
            '提示词标签已提交，前滚恢复尚未完成：$recoveryError',
            opId: record.opId,
            recoveryRequired: true,
            cause: recoveryError,
          );
          state.blocked = exception;
          throw exception;
        }
      }

      final rolledBack = await _rollbackPreparedLocked(handle, durable);
      if (!rolledBack) {
        state.protectedSlotsUnknown = false;
        state.provisional = durable.oldSlots;
        final exception = SettingsCommitException(
          '提示词标签提交失败且恢复未完成，请重试恢复：$error',
          opId: record.opId,
          recoveryRequired: true,
          cause: error,
        );
        state.blocked = exception;
        LogManager.addLog(LogLevel.error, 'SettingsCommit',
            'prompt tags ${record.opId} failed and rollback failed: $error');
        throw exception;
      }
      LogManager.addLog(LogLevel.error, 'SettingsCommit',
          'prompt tags ${record.opId} failed, slots rolled back: $error');
      throw SettingsCommitException(
        '提示词标签保存失败：$error',
        opId: record.opId,
        cause: error,
      );
    }

    _stage(handle, SettingsCommitStage.beforePublishLive);
    _publishMerged(handle, base.values, merged);
    _rememberPublished(handle, merged);
    _stage(handle, SettingsCommitStage.beforeRecordCleanup);
    final cleaned = await _deleteRecord(handle, expectedOpId: record.opId);
    if (!cleaned) {
      // 提交决定已确立：记录留着只会让下次恢复"按已提交重新写一遍三槽"，
      // 结果与新值一致，因此这里只记日志，不当失败、不重补标签。
      LogManager.addLog(LogLevel.warning, 'SettingsCommit',
          'committed prompt tags ${record.opId} left a stale record');
    }
    _stage(handle, SettingsCommitStage.afterRecordCleanup);
  }

  Future<void> _rollForwardCommittedLocked(
    _PathHandle handle,
    _PendingRecord record,
  ) async {
    final current = await _readAuthoritative(handle, strict: true);
    final merged = List<String>.of(current.values);
    record.newSlots.forEach((slot, value) => _setSlot(merged, slot, value));
    final padded = _padValues(merged, handle);
    if (_diffSlots(current.values, padded).isNotEmpty) {
      await _writeSettingsAtomic(handle, padded);
    }
    _publishMerged(handle, current.values, padded);
    await _mirrorPrefs(padded);
    _rememberPublished(handle, padded);
    handle.state.blocked = null;
    handle.state.provisional = null;
    handle.state.protectedSlotsUnknown = false;
    // Keep the committed record: a later explicit recovery confirms and cleans it.
  }

  /// commit 决定之前失败：按**旧槽**恢复，且与最新其它字段合并。
  Future<bool> _rollbackPreparedLocked(
    _PathHandle handle,
    _PendingRecord record,
  ) async {
    try {
      final current = await _readAuthoritative(handle, strict: true);
      final restored = List<String>.of(current.values);
      record.oldSlots.forEach((slot, value) => _setSlot(restored, slot, value));
      final padded = _padValues(restored, handle);
      if (_diffSlots(current.values, padded).isNotEmpty) {
        await _writeSettingsAtomic(handle, padded);
      }
      await _mirrorPrefs(padded);
      _rememberPublished(handle, padded);
      if (!await _deleteRecord(handle, expectedOpId: record.opId)) {
        throw StateError('prepared 提交记录仍未清理');
      }
      return true;
    } catch (error) {
      LogManager.addLog(LogLevel.error, 'SettingsCommit',
          'rollback of ${record.opId} failed: $error');
      return false;
    }
  }

  // ── pending 恢复 ────────────────────────────────────────────────────────

  /// 恢复盘上的 pending 记录。
  ///
  /// - `prepared`：commit 决定没落盘 → 按**旧槽**恢复（丢弃未提交的标签改动）。
  /// - `committed`：commit 决定已落盘 → 按**新槽**恢复（清理失败/镜像落后）。
  ///
  /// 两种情况都与最新其它字段合并，并且总会重新核对 prefs 镜像。恢复失败时
  /// 保留记录、把协调器置为阻断态并抛错——不假装回滚成功。
  Future<void> _recoverLocked(
    _PathHandle handle, {
    required bool throwOnFailure,
    required bool publish,
    bool recoverOrdinaryRollback = false,
  }) async {
    final state = handle.state;
    if (state.ordinaryRollback != null && !recoverOrdinaryRollback) {
      _throwIfBlocked(state);
    }
    _PendingRecord? record;
    try {
      record = handle.realPath == null ? null : await _readRecord(handle);
    } catch (error) {
      final exception = error is SettingsCommitException
          ? error
          : SettingsCommitException(
              '无法确认设置提交记录，未继续写入：$error',
              recoveryRequired: true,
              retryable: false,
              cause: error,
            );
      state.blocked = exception;
      state.provisional = null;
      state.protectedSlotsUnknown = true;
      LogManager.addLog(LogLevel.error, 'SettingsCommit',
          'pending record could not be read or decoded: $error');
      if (throwOnFailure) throw exception;
      return;
    }
    final rollback = state.ordinaryRollback;
    if (rollback != null) {
      // 同路径队列被阻断后不应有另一份 journal；遇到相互冲突的依据保留现场。
      if (record != null ||
          !await _restoreSlotsLocked(
            handle,
            rollback.values,
            rollback.slots,
            requireExistingAuthority: true,
          )) {
        _throwIfBlocked(state);
      }
      state.ordinaryRollback = null;
      state.blocked = null;
    }
    if (record == null) {
      // 无 journal 不代表恢复成功。没有本次失败的可验证恢复依据时保持阻断。
      _throwIfBlocked(state);
      state.protectedSlotsUnknown = false;
      state.provisional = null;
      await _deleteTmp(handle);
      return;
    }
    state.protectedSlotsUnknown = false;
    try {
      final target = record.phase == _PendingPhase.committed
          ? record.newSlots
          : record.oldSlots;
      final current = await _readAuthoritative(handle, strict: true);
      final merged = List<String>.of(current.values);
      target.forEach((slot, value) => _setSlot(merged, slot, value));
      final padded = _padValues(merged, handle);
      final changed = _diffSlots(current.values, padded);
      if (changed.isNotEmpty) {
        await _writeSettingsAtomic(handle, padded);
        if (publish) _publishMerged(handle, current.values, padded);
      }
      await _mirrorPrefs(padded);
      if (!await _deleteRecord(handle, expectedOpId: record.opId)) {
        state.protectedSlotsUnknown = true;
        state.provisional = null;
        throw SettingsCommitException(
          '设置恢复已应用，但提交记录仍未清理',
          opId: record.opId,
          recoveryRequired: true,
        );
      }
      _rememberPublished(handle, padded);
      state.blocked = null;
      state.provisional = null;
      state.protectedSlotsUnknown = false;
      _stage(handle, SettingsCommitStage.afterRecovery);
    } on SettingsCommitSimulatedCrash {
      rethrow;
    } catch (error) {
      final exception = SettingsCommitException(
        '有待恢复的设置提交尚未完成：$error',
        opId: record.opId,
        recoveryRequired: true,
        cause: error,
      );
      state.blocked = exception;
      if (!state.protectedSlotsUnknown) {
        // 合法记录的阶段是旧/新槽唯一可证明的依据。
        state.provisional = record.phase == _PendingPhase.committed
            ? record.newSlots
            : record.oldSlots;
      }
      LogManager.addLog(LogLevel.error, 'SettingsCommit',
          'pending recovery of ${record.opId} failed: $error');
      if (throwOnFailure) throw exception;
    }
  }

  void _throwIfBlocked(_PathState state) {
    final blocked = state.blocked;
    if (blocked == null) return;
    throw SettingsCommitException(
      blocked.message,
      opId: blocked.opId,
      recoveryRequired: true,
      retryable: blocked.retryable,
      cause: blocked.cause,
    );
  }

  // ── 队列 ────────────────────────────────────────────────────────────────

  void _assertResetAccess(
    _PathState state,
    SettingsCommitResetToken? resetToken,
  ) {
    if (resetToken != null) {
      if (!_hasResetToken(state, resetToken)) {
        throw ArgumentError('设置重置 token 无效或已过期');
      }
      return;
    }
    if (state.resetRequested || state.resetting) {
      throw SettingsCommitException('设置重置期间拒绝普通设置操作');
    }
  }

  bool _hasResetToken(
    _PathState state,
    SettingsCommitResetToken? resetToken,
  ) =>
      resetToken != null &&
      state.resetting &&
      identical(resetToken._owner, state);

  Future<T> _enqueue<T>(
    Future<T> Function() action, {
    SettingsCommitResetToken? resetToken,
    bool allowResetRequest = false,
  }) {
    final state = _state();
    if (resetToken != null) {
      if (!_hasResetToken(state, resetToken)) {
        return Future<T>.error(ArgumentError('设置重置 token 无效或已过期'));
      }
      return Future<T>.sync(action);
    }
    if ((state.resetRequested || state.resetting) && !allowResetRequest) {
      return Future<T>.error(
        SettingsCommitException('设置重置期间拒绝普通设置操作'),
      );
    }
    final completer = Completer<T>();
    final previous = state.tail;
    state.tail = completer.future.then<void>(
      (T _) {},
      onError: (Object _, StackTrace __) {},
    );
    previous.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  // ── 路径与文件 ───────────────────────────────────────────────────────────

  _PathState _state() => _handle().state;

  _PathHandle _handle() {
    String? realPath;
    try {
      final raw = _settingsPath();
      if (raw.isNotEmpty) realPath = File(raw).absolute.path;
    } catch (_) {
      // App.dataPath 还没就绪：降级为"只写 prefs + 发布 live"，与改动前
      // 那种"磁盘写失败但设置仍生效"的行为一致，不把设置写入升级成崩溃。
      realPath = null;
    }
    final key = realPath == null
        ? '<unbound>'
        : (Platform.isWindows ? realPath.toLowerCase() : realPath);
    return _PathHandle(
      realPath: realPath,
      state: _pathStates.putIfAbsent(key, _PathState.new),
    );
  }

  /// pending 记录所在目录。放在 settings 同级，保证与权威文件同一个受管根，
  /// 不会因为根切换/清理策略不同而丢记录。
  String _recordDirectory(_PathHandle handle) =>
      '${File(handle.realPath!).parent.path}${Platform.pathSeparator}settings_commit';

  String _recordPath(_PathHandle handle) =>
      '${_recordDirectory(handle)}${Platform.pathSeparator}pending.json';

  String _tmpPath(_PathHandle handle) => '${handle.realPath!}.tmp';

  Future<void> _writeSettingsAtomic(
    _PathHandle handle,
    List<String> values,
  ) async {
    final path = handle.realPath;
    if (path == null) return;
    final tmp = _tmpPath(handle);
    await _fileOps.ensureDirectory(File(path).parent.path);
    // 先写临时文件并 flush，再同目录 rename 覆盖：任何时刻 settings 都是
    // 完整的旧内容或完整的新内容，不会出现半截 JSON。
    await _fileOps.writeString(tmp, jsonEncode(values));
    await _fileOps.replaceFile(from: tmp, to: path);
  }

  Future<void> _writeRecord(_PathHandle handle, _PendingRecord record) async {
    if (handle.realPath == null) return;
    final dir = _recordDirectory(handle);
    await _fileOps.ensureDirectory(dir);
    final path = _recordPath(handle);
    final tmp = '$path.tmp';
    await _fileOps.writeString(tmp, jsonEncode(record.toJson()));
    await _fileOps.replaceFile(from: tmp, to: path);
  }

  /// 返回是否干净地删掉了记录（不存在也算成功）。
  Future<bool> _deleteRecord(
    _PathHandle handle, {
    String? expectedOpId,
  }) async {
    if (handle.realPath == null) return true;
    final path = _recordPath(handle);
    try {
      if (expectedOpId != null) {
        final durable = await _readRecord(handle);
        if (durable != null && durable.opId != expectedOpId) return false;
        if (!await _deletePrepareTempIfOwned(handle, expectedOpId))
          return false;
        await _fileOps.delete(path);
        return true;
      }
      await _fileOps.delete(path);
      await _fileOps.delete('$path.tmp');
      return true;
    } catch (error) {
      LogManager.addLog(LogLevel.warning, 'SettingsCommit',
          'failed to delete pending record: $error');
      return false;
    }
  }

  /// 临时记录也核对属主；内容残缺或属于别的操作时留证，不猜测删除。
  Future<bool> _deletePrepareTempIfOwned(
    _PathHandle handle,
    String opId,
  ) async {
    if (handle.realPath == null) return true;
    final path = '${_recordPath(handle)}.tmp';
    try {
      final raw = await _fileOps.readString(path);
      if (raw == null) return true;
      final temporary = _PendingRecord.tryDecode(raw);
      if (temporary == null || temporary.opId != opId) return false;
      await _fileOps.delete(path);
      return true;
    } catch (error) {
      LogManager.addLog(LogLevel.warning, 'SettingsCommit',
          'prepare temporary record preserved: $error');
      return false;
    }
  }

  Future<void> _deleteTmp(_PathHandle handle) async {
    if (handle.realPath == null) return;
    try {
      await _fileOps.delete(_tmpPath(handle));
    } catch (_) {}
  }

  Future<_PendingRecord?> _readRecord(_PathHandle handle) async {
    if (handle.realPath == null) return null;
    final path = _recordPath(handle);
    if (!await _fileOps.exists(path)) return null;
    final raw = await _fileOps.readString(path);
    if (raw == null) return null;
    try {
      return _PendingRecord.tryDecode(raw);
    } on FormatException catch (error) {
      // 记录本身损坏时不能猜：保守起见按"有未完成操作"处理，交给用户重试，
      // 而不是当它不存在继续写盘。
      throw SettingsCommitException(
        '设置提交记录损坏，未继续写入：${error.message}',
        recoveryRequired: true,
        retryable: false,
        cause: error,
      );
    }
  }

  Future<void> _mirrorPrefs(List<String> values) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setStringList('settings', values)) {
      // 与改动前同一条错误文案：调用方/测试已经按这句断言。
      throw StateError('设置保存失败');
    }
  }

  /// 读权威数组。
  ///
  /// [strict] 为 true（标签提交、pending 恢复）时，settings 文件结构损坏直接
  /// 失败，绝不覆盖原文；为 false（普通补丁、导入）时把损坏文件改名留证，再回退
  /// prefs/live 继续修复——否则一个坏文件会让"改一个开关"永久失败。
  Future<_Authority> _readAuthoritative(
    _PathHandle handle, {
    required bool strict,
  }) async {
    final path = handle.realPath;
    List<String>? values;
    if (path != null) {
      String? raw;
      try {
        if (await _fileOps.exists(path)) {
          raw = await _fileOps.readString(path);
        }
      } catch (error) {
        throw SettingsCommitException('无法读取设置文件：$error', cause: error);
      }
      if (raw != null) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is! List) {
            throw const FormatException('设置文件顶层不是数组');
          }
          values = decoded.map((item) => item?.toString() ?? '').toList();
        } on FormatException catch (error) {
          if (strict) {
            throw SettingsCommitException(
              '设置文件内容损坏，未覆盖原文：${error.message}',
              retryable: false,
              cause: error,
            );
          }
          await _quarantineCorruptSettings(handle);
        }
      }
    }
    if (values == null) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final mirror = prefs.getStringList('settings');
        if (mirror != null) values = List<String>.of(mirror);
      } catch (_) {
        // prefs 不可用时继续回退 live；磁盘仍是权威，镜像缺失不影响正确性。
      }
    }
    values ??= List<String>.of(_readLive());
    return _Authority(_padValues(values, handle));
  }

  /// 结构损坏的 settings 文件改名留证，避免被后续写入直接覆盖掉。
  Future<void> _quarantineCorruptSettings(_PathHandle handle) async {
    final path = handle.realPath;
    if (path == null) return;
    try {
      final stamp = DateTime.now().toIso8601String().replaceAll(':', '-');
      await _fileOps.replaceFile(from: path, to: '$path.corrupt-$stamp');
      LogManager.addLog(LogLevel.error, 'SettingsCommit',
          'settings file was corrupt; preserved as settings.corrupt-$stamp');
    } catch (error) {
      LogManager.addLog(LogLevel.error, 'SettingsCommit',
          'settings file corrupt and could not be preserved: $error');
    }
  }

  // ── 合并 / 发布 / 校验 ───────────────────────────────────────────────────

  List<String> _applyPatch(List<String> base, Map<int, String> patch) {
    final merged = List<String>.of(base);
    patch.forEach((slot, value) => _setSlot(merged, slot, value));
    return merged;
  }

  void _setSlot(List<String> values, int index, String value) {
    while (values.length <= index) {
      values.add('');
    }
    values[index] = value;
  }

  String _slotAt(List<String> values, int index) =>
      index >= 0 && index < values.length ? values[index] : '';

  List<String> _padValues(List<String> values, _PathHandle handle) {
    final defaults = _defaultsProvider?.call();
    if (defaults == null || values.length >= defaults.length) return values;
    return <String>[...values, ...defaults.skip(values.length)];
  }

  Set<int> _diffSlots(List<String> before, List<String> after) {
    final changed = <int>{};
    final length = before.length > after.length ? before.length : after.length;
    for (var i = 0; i < length; i++) {
      final left = i < before.length ? before[i] : null;
      final right = i < after.length ? after[i] : null;
      if (left != right) changed.add(i);
    }
    return changed;
  }

  /// 把 [merged] 的**变化部分**发布到 live。
  ///
  /// 刻意不整份替换：`updateSettings` 常在"改完就调、调用方不 await"的路径上，
  /// 整份发布会把调用之后才改的下一个字段抹回旧值。只发布相对权威真正变了的
  /// 槽 + 受保护三槽（它们以权威为准），其余 live 值原样保留，等下一次提交带走。
  ///
  /// 就地修改 live 列表（`appdata.settings` 是同一个引用，UI 读取不需要重新赋值）；
  /// live 比权威短时先补齐长度，保证"补齐到默认长度"这件事也落到 live 上。
  void _publishMerged(
    _PathHandle handle,
    List<String> base,
    List<String> merged,
  ) {
    final state = handle.state;
    final live = _readLive();
    final originalLength = live.length;
    final snapshotBaseline = state.snapshotBaseline;
    if (live.length < merged.length) {
      live.addAll(merged.skip(live.length));
    }
    for (var i = 0; i < merged.length; i++) {
      final protected = settingsProtectedTagSlots.contains(i);
      final changed = i >= base.length || base[i] != merged[i];
      if (!protected && !changed) continue;

      final changedLocallyDuringCommit = originalLength > i &&
          snapshotBaseline != null &&
          (i >= snapshotBaseline.length || snapshotBaseline[i] != live[i]);
      final pendingValue = state.pendingSnapshotDelta[i];
      final hasDifferentPendingValue =
          pendingValue != null && pendingValue != merged[i];
      if (!protected &&
          (changedLocallyDuringCommit || hasDifferentPendingValue)) {
        continue;
      }
      live[i] = merged[i];
      if (snapshotBaseline != null) _setSlot(snapshotBaseline, i, merged[i]);
    }
  }

  void _acknowledgeSnapshotDelta(_PathState state, List<String> values) {
    state.pendingSnapshotDelta.removeWhere(
      (slot, value) => _slotAt(values, slot) == value,
    );
  }

  void _rememberPublished(_PathHandle handle, List<String> values) {
    handle.state.published = List<String>.of(values);
  }

  void _stage(_PathHandle handle, SettingsCommitStage stage) {
    _onStage?.call(stage);
  }

  /// `normalizeMerged` 之后逐槽核对受保护三槽：必须与最新权威**完全一致**。
  ///
  /// 重复赋同值是无害的（相等即通过），所以 A/T 的守规写法不会因此失败；但任何
  /// 试图通过这个回调改写 132/137/180 的实现都会在这里拿到 [ArgumentError]，
  /// 且发生在写盘之前——disk、prefs、live 一个字节都不会变。
  void _assertProtectedSlotsUnchanged(
    List<String> base,
    List<String> merged,
    String reason,
  ) {
    for (final slot in settingsProtectedTagSlots) {
      if (_slotAt(base, slot) == _slotAt(merged, slot)) continue;
      throw ArgumentError(
        'normalizeMerged 不得改写受保护的提示词标签槽 $slot'
        '（权威=${_slotAt(base, slot)}，回调结果=${_slotAt(merged, slot)}；'
        '本次入口：$reason）',
      );
    }
  }

  void _validatePatch(
    Map<int, String> changes, {
    required String reason,
    required bool allowProtected,
  }) {
    for (final entry in changes.entries) {
      if (entry.key < 0) {
        throw ArgumentError.value(entry.key, 'changes', '设置下标不能为负（$reason）');
      }
      if (!allowProtected && settingsProtectedTagSlots.contains(entry.key)) {
        throw ArgumentError(
          '设置槽 ${entry.key} 属于受保护的提示词标签槽，只能通过 '
          'commitPromptTagPatch 提交（本次入口：$reason）',
        );
      }
      if (allowProtected && !settingsPromptTagFamilySlots.contains(entry.key)) {
        throw ArgumentError(
          'commitPromptTagPatch 只接受 132/136/137/180，收到 ${entry.key}'
          '（本次入口：$reason）',
        );
      }
    }
  }

  String _newOpId(_PathState state) =>
      '${DateTime.now().toUtc().toIso8601String()}#${state.opCounter++}';

  String _digest(List<String> values) =>
      'sha256:${sha256.convert(utf8.encode(jsonEncode(values)))}';
}

// ── 内部数据结构 ───────────────────────────────────────────────────────────

class _PathHandle {
  const _PathHandle({required this.realPath, required this.state});

  /// null 表示 App.dataPath 还没就绪：此时只写 prefs 并发布 live。
  final String? realPath;
  final _PathState state;
}

class _PathState {
  /// 队列尾。永远以"不失败"的形式续接，否则一次失败会让后续所有操作短路。
  Future<void> tail = Future<void>.value();

  /// 上次已知的权威数组，仅表示盘上状态，不代表 live 的当前值。
  List<String>? published;

  /// 上次同步观察到的 live；用于区分未变的陈旧值与本地新编辑。
  List<String>? snapshotBaseline;

  /// 已捕获但尚未被成功持久化的本地差量。
  final Map<int, String> pendingSnapshotDelta = <int, String>{};

  bool resetRequested = false;
  bool resetScheduled = false;
  bool resetting = false;

  /// callback 失败后保留错误；只允许显式 reset 重试成功后清除。
  SettingsCommitException? resetFailure;

  /// 恢复失败留下的阻断态：存在时普通提交只允许显式恢复后重新放行。
  SettingsCommitException? blocked;

  /// pending 无法读取/解码，不能证明提示词槽应取旧值还是新值。
  bool protectedSlotsUnknown = false;

  /// 普通提交回滚失败的进程内证据；只有显式恢复权威及 prefs 成功后才能丢弃。
  _OrdinaryRollback? ordinaryRollback;

  /// 恢复失败时协议上唯一有依据的三槽（prepared→旧槽 / committed→新槽）。
  Map<int, String>? provisional;

  int opCounter = 0;
}

class _OrdinaryRollback {
  _OrdinaryRollback(List<String> values, Set<int> slots)
      : values = List<String>.unmodifiable(values),
        slots = Set<int>.unmodifiable(slots);

  final List<String> values;
  final Set<int> slots;
}

class _Authority {
  const _Authority(this.values);

  final List<String> values;
}

enum _PendingPhase {
  prepared,
  committed;

  static _PendingPhase parse(Object? raw) {
    if (raw == 'committed') return _PendingPhase.committed;
    if (raw == 'prepared') return _PendingPhase.prepared;
    throw FormatException('未知的提交阶段：$raw');
  }

  String get value => name;
}

/// pending 记录：一次标签提交的全部恢复依据。
///
/// 只存**受影响的槽**（通常就是 132/137/180，可能含 136）的旧/新值，不存整份
/// 设置数组：其它字段的权威永远以最新盘面为准，恢复时不会顺手回滚别人。
class _PendingRecord {
  const _PendingRecord({
    required this.opId,
    required this.phase,
    required this.oldSlots,
    required this.newSlots,
    required this.digest,
    required this.createdAt,
  });

  static const int formatVersion = 1;

  final String opId;
  final _PendingPhase phase;
  final Map<int, String> oldSlots;
  final Map<int, String> newSlots;

  /// 当前仅随记录保存以保留格式信息；恢复证明依赖 phase 与受影响槽，不验证此摘要。
  final String digest;
  final String createdAt;

  _PendingRecord asCommitted() => _PendingRecord(
        opId: opId,
        phase: _PendingPhase.committed,
        oldSlots: oldSlots,
        newSlots: newSlots,
        digest: digest,
        createdAt: createdAt,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'format': formatVersion,
        'opId': opId,
        'phase': phase.value,
        'oldSlots': <String, String>{
          for (final entry in oldSlots.entries) '${entry.key}': entry.value,
        },
        'newSlots': <String, String>{
          for (final entry in newSlots.entries) '${entry.key}': entry.value,
        },
        'digest': digest,
        'createdAt': createdAt,
      };

  static _PendingRecord? tryDecode(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) throw const FormatException('提交记录顶层不是对象');
    final map = Map<String, dynamic>.from(decoded);
    const expectedKeys = <String>{
      'format',
      'opId',
      'phase',
      'oldSlots',
      'newSlots',
      'digest',
      'createdAt',
    };
    if (map.keys.toSet().difference(expectedKeys).isNotEmpty ||
        !map.keys.toSet().containsAll(expectedKeys)) {
      throw const FormatException('提交记录字段集合无效');
    }
    final format = map['format'];
    if (format is! int || format != formatVersion) {
      throw FormatException('不支持的提交记录版本：$format');
    }
    final opId = map['opId'];
    if (opId is! String || opId.isEmpty) {
      throw const FormatException('提交记录缺少 opId');
    }
    final phase = _PendingPhase.parse(map['phase']);
    final oldSlots = _decodeSlots(map['oldSlots'], 'oldSlots');
    final newSlots = _decodeSlots(map['newSlots'], 'newSlots');
    final oldKeys = oldSlots.keys.toSet();
    if (oldKeys.isEmpty ||
        oldKeys.length != newSlots.length ||
        !oldKeys.containsAll(newSlots.keys)) {
      throw const FormatException('oldSlots 与 newSlots 必须是相同的非空键集');
    }
    final digest = map['digest'];
    final createdAt = map['createdAt'];
    if (digest is! String || createdAt is! String || createdAt.isEmpty) {
      throw const FormatException('提交记录缺少合法 digest 或 createdAt');
    }
    return _PendingRecord(
      opId: opId,
      phase: phase,
      oldSlots: oldSlots,
      newSlots: newSlots,
      digest: digest,
      createdAt: createdAt,
    );
  }

  static Map<int, String> _decodeSlots(Object? raw, String field) {
    if (raw is! Map) throw FormatException('提交记录缺少 $field');
    final slots = <int, String>{};
    raw.forEach((key, value) {
      final index = key is String ? int.tryParse(key) : null;
      if (index == null ||
          index < 0 ||
          '$index' != key ||
          !settingsPromptTagFamilySlots.contains(index) ||
          value is! String) {
        throw FormatException('提交记录的 $field 含非法项：$key');
      }
      slots[index] = value;
    });
    return slots;
  }
}
