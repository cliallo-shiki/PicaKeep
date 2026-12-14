import 'package:picakeep/foundation/comic_source_preferences.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import 'package:picakeep/base.dart';
import 'package:picakeep/components/animated_segmented_control.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/comic_source/js_source/lookup.dart';
import 'package:picakeep/comic_source/js_source/sources.dart';
import 'package:picakeep/foundation/app_page_route.dart';
import 'package:picakeep/foundation/explore/explore_snapshot_store.dart';
import 'package:picakeep/network/eh_network/eh_site.dart';
import 'package:picakeep/tools/translations.dart';

import 'account_mode_controller.dart';
import 'account_operation_scope.dart';
import 'login_page.dart';

/// 这个源的账号区是否该按「已登录」显示。
///
/// ## 为什么不能只看 `ComicSource.isLoggedIn`
///
/// `isLoggedIn` 只读 `data['token']`（`comic_source.dart:631`），而 JS 源有两份
/// 存储：源的登录态在 `js_sources/<key>.data` 的 `account` 键里（源自己的
/// `isLogged()` 也是看它），`token` 只是本仓镜像的登录标记。
///
/// 源自己登上一次（或从 venera 导入时带着已登录的 `.data`）之后，`token` 镜像
/// 可能并不存在。此时只看 `token` 会得到「未登录 + 退出登录」并存——用户看到
/// 一条"登录"、一条"退出登录"，既不知道点了会怎样，也没法解释。这里把 JS 源
/// 的源侧登录态也算进来，只改**显示口径**，不动 `isLoggedIn` 本身（它还被
/// 下载、收藏、探索等十几处当作"账号身份"判据，改它会波及那些链路）。
bool _accountLoggedIn(ComicSource source) {
  if (source.isLoggedIn) return true;
  final jsKey = jsKeyOfSourceKey(source.key);
  if (jsKey == null) return false;
  // 源的实例数据里 `account` 有值 = 源自己认为登着（`isLogged()` 同一判据）。
  // 网页登录（`loginWithWebview`）的凭据在 CookieJar 里，源的实例数据里没有
  // `account` 键，这种情况本仓会镜像写入 `token`，已被上面的分支覆盖——所以
  // 这里不再额外放宽，避免在没把握时宣称"已登录"。
  return JsSources.dataOf(jsKey)['account'] != null;
}

/// 账号页每一行（源分组）在滚动方向上的**固定高度**，由
/// [_AccountsPageState._rowExtent] 统一给出、由列表的 `itemExtentBuilder` 强制。
///
/// ## 为什么必须固定，而不是让每行自己决定高度
///
/// 旧实现是普通 `ListView` + 每个源一个变高分组，标题行的「已登录」徽标、
/// EH 表里站切换控件、资料区、错误行、进度条各占不同高度。只要**任何**
/// 一行在滚动中被重建（最典型的是资料异步加载完成、`isBusy` 变化）而高度变了，
/// 列表就会沿滚动方向收缩或变长：收缩且用户已经滑过它时（往上滚到已读区），
/// 位置被夹回新上限，观感就是「一往上滑就弹回原位」。见
/// `docs/计划/round-01/92-修复-账号管理页上滑弹回.md`。
///
/// 固定高度把「内容会变」与「高度会变」彻底解耦：内容增减只影响行内留白，
/// 不改变任何一行的 extent，也就不可能推动滚动位置。
///
/// ## 三个数值的来历（改动任意一个都必须同步另外两个）
///
/// 行高 = 标题行 [_kAccountRowTitleExtent] + 正文区 [_kAccountRowBodyExtent]
/// + 分隔线 1dp。
///
/// - 标题行 36：EH 表里站切换控件高 32dp，上下各 2dp 恰好包住它；20sp 源名
///   （≈27.5 行高）在其中垂直居中。
/// - 正文区 69：够放下**一条** `dense` 资料行（≈48dp）、一条 `ListTile` 副标题
///   行（≈56dp）或一条错误行（≈72dp，超出的 3dp 由正文区内部滚动吸收）。
///   登录页段、重登、退出登录这些更长的内容同样由正文区内部滚动呈现。
///
/// 所以单源整体约 106dp（旧实现约 64dp）。这是 2026-12-09 用户明确拍板的取舍：
/// 「宁可更高，也绝不弹回」——固定行高是消除弹回的必要条件，而 40dp 的行高
/// 既放不下资料行、又让这些行无法通过点击命中测试，只能给到这个量级。
const double _kAccountRowExtent = _kAccountRowTitleExtent +
    _kAccountRowBodyExtent +
    1;
const double _kAccountRowTitleExtent = 36;
const double _kAccountRowBodyExtent = 69;

/// 账号页第 0 行（本地 / NAS 分段控件 + 下方 8dp 间距）的高度。
///
/// 分段控件自身高度 34dp，下边距 8dp；外层 `ListView` 的上下 `padding`
/// （见 [_AccountsPageState._listPadding]）由列表自己处理，不计入这里。
const double _kAccountHeaderExtent = 34 + 8;

/// 账号页的「无可用源」提示行高度：`top: 80` 留白 + 一行常规字高的居中文字。
///
/// 高度只需固定、不必精确等于文字固有高度（文字在行内居中即可），
/// 所以这里给一个不会被系统字体度量打破的整值。
const double _kAccountEmptyRowExtent = 80 + 20;

/// 源分组正文区内部的上下留白。
///
/// 固定高度本身就紧，两者相减才是「第一条内容行可见的净高度」：
/// `_kAccountRowBodyExtent - 2 × 本值` 就是正文区在任何时刻至少能看到的高度。
const double _kAccountBodyPadding = 4;

/// 账号页可被测试与外部稳定定位的几个 Key。
///
/// 为什么用 Key 而不是暴露私有类型：本文件的行分组、加载占位都是私有类，
/// 测试无法按类型查找；而滚动位置是否稳定必须逐帧断言，需要一个**稳定**的
/// 锚点。Key 挂在真正决定高度的盒子上，量到的就是用户看到的那块区域。
abstract final class AccountsPageKeys {
  /// 外层源列表。
  static const Key list = ValueKey<String>('accounts-source-list');

  /// 单个源分组在列表里的行（整体，含标题行与正文区）。
  static Key row(String sourceKey) => ValueKey<String>('accounts-row-$sourceKey');

  /// 源分组的正文区（固定高度、可内部滚动的部分）。
  static Key body(String sourceKey) =>
      ValueKey<String>('accounts-body-$sourceKey');

  /// 资料加载中的占位块。
  static Key loading(String sourceKey) =>
      ValueKey<String>('accounts-loading-$sourceKey');
}

class AccountsPage extends StatefulWidget {
  const AccountsPage({super.key, this.onClose});

  /// 作为账号容器根页面时用于关闭整个容器；为 null 时按普通路由返回
  /// （保留 `AccountsPage()` 直接 push 的既有用法）。
  final VoidCallback? onClose;

  @override
  State<AccountsPage> createState() => _AccountsPageState();
}

class _AccountsPageState extends State<AccountsPage> {
  final _modeController = AccountModeController.instance;
  bool _loadingMode = true;
  bool _savingMode = false;

  /// 账号页只列出当前应显示的源；R18 内置源开关关闭时，
  /// 其账号入口与登录态一并隐藏（数据本身不删除）。
  Iterable<ComicSource> get _accountSources => ComicSource.sources
      .where((source) => source.account != null && source.isListed);

  /// 列表内边距：左右留白交给各组自己的内边距，源分组才能做到
  /// "标题 + 行 + 分隔线"的扁平结构。
  static const EdgeInsets _listPadding = EdgeInsets.symmetric(vertical: 16);

  @override
  void initState() {
    super.initState();
    _loadMode();
  }

  Future<void> _loadMode() async {
    try {
      await _modeController.load();
    } catch (error) {
      if (mounted) _modeError(error);
    } finally {
      if (mounted) setState(() => _loadingMode = false);
    }
  }

  void _modeError(Object error) => ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('保存失败：@error'.tlParams({'error': '$error'}))),
      );

  Future<void> _setMode(AccountStorageMode mode) async {
    if (_loadingMode || _savingMode) return;
    if (mode == AccountStorageMode.nas) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('NAS 账号管理暂未接入'.tl)),
        );
      }
      return;
    }
    setState(() => _savingMode = true);
    try {
      await _modeController.save(mode);
    } catch (error) {
      if (mounted) _modeError(error);
    } finally {
      if (mounted) setState(() => _savingMode = false);
    }
  }

  /// 第 [index] 行的固定高度（拖高列表的 `itemExtentBuilder`）。
  ///
  /// 行序：0 = 本地/NAS 分段控件；1..n = 源分组；源为空时 1 = 空态提示。
  /// 三种行高度都来自上面那几个常量的中继，**不是**从内容量出来的——
  /// 这正是「滚动中高度恒定」的保证来源。详见 [_kAccountRowExtent]。
  double? _rowExtent(int index, int sourceCount) {
    if (index == 0) return _kAccountHeaderExtent;
    final row = index - 1;
    if (sourceCount == 0) {
      return row == 0 ? _kAccountEmptyRowExtent : null;
    }
    return row < sourceCount ? _kAccountRowExtent : null;
  }

  /// 让列表在「源数量变化」时仍能把已有孩子认回同一行。
  ///
  /// 为什么需要：每行都带 `ValueKey(source.key)`，而懒加载列表在源集合变化后
  /// 必须靠它把老的 element 映射回新下标；不提供映射时 Flutter 只能按序号猜，
  /// 一旦下标错位（例如第一个源被隐藏），行的 State（含在途的资料加载）会串到
  /// 别的源上。返回的是**行下标**（第 0 行是分段控件，源从第 1 行开始）。
  int? _findChildIndex(Key key, List<ComicSource> sources) {
    if (key is! ValueKey<String>) return null;
    final index = sources.indexWhere((source) => source.key == key.value);
    return index < 0 ? null : index + 1;
  }

  @override
  Widget build(BuildContext context) {
    final sources = _accountSources.toList(growable: false);
    // 空态也占一行，所以 item 数至少是「表头 + 1」。
    final itemCount = 1 + (sources.isEmpty ? 1 : sources.length);
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(
          onPressed: () {
            final onClose = widget.onClose;
            if (onClose != null) {
              // 账号容器根页面：返回关闭整个容器。
              onClose();
            } else {
              Navigator.of(context).maybePop();
            }
          },
        ),
        title: Text('账号管理'.tl),
      ),
      body: ListView.builder(
        key: AccountsPageKeys.list,
        padding: _listPadding,
        // 固定行高：内容怎么变都不会改变任何一行的 extent，从根上消除
        // 「资料加载完成后把上方内容顶高、已滑过的位置被夹回」这类跳动。
        //
        // 注意这里**不传 `scrollOffsetCorrection`**：那是用来补偿估算高度的，
        // 而本列表的高度全部由 builder 精确给出，传了反而引入跳变。
        //
        // 回调签名是 `(index, dimensions)`——第二个参数是视口尺寸（Flutter 3.38
        // 的 `ItemExtentBuilder`），本页行高与视口尺寸无关，直接忽略。
        itemExtentBuilder: (index, _) => _rowExtent(index, sources.length),
        // 懒加载：一次只建视口附近的几行。旧实现一次性构造全部源分组，进页瞬间
        // 每个源都在 initState 里发一次资料请求（装了 30+ 个源的机器上是 30 路
        // 并发），也正是这些迟到结果造成的高度变化。
        itemCount: itemCount,
        findChildIndexCallback: (key) => _findChildIndex(key, sources),
        itemBuilder: (context, index) {
          if (index == 0) {
            // 分段控件高度由 _kAccountHeaderExtent 固定为 34，这里垂直居中，
            // 剩余 8dp 自然落到下方，等价于原来「控件 + SizedBox(8)」。
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Align(
                alignment: Alignment.topCenter,
                child: AnimatedSegmentedControl<AccountStorageMode>(
                  segments: [
                    AnimatedSegment(
                      value: AccountStorageMode.local,
                      label: '本地'.tl,
                    ),
                    const AnimatedSegment(
                      value: AccountStorageMode.nas,
                      label: 'NAS',
                    ),
                  ],
                  selected: _modeController.mode,
                  onChanged: _loadingMode || _savingMode ? null : _setMode,
                  height: 34,
                  fontSize: 12,
                ),
              ),
            );
          }
          if (sources.isEmpty) {
            return Center(child: Text('暂无可登录的在线源'.tl));
          }
          final source = sources[index - 1];
          // key 必须稳定：滚出视口再滚回来时，行的 State（含在途请求与
          // 「已展开」等交互状态）跟着同一个源走，而不是跟着行号走。
          return _AccountSourceTile(
            key: ValueKey(source.key),
            source: source,
          );
        },
      ),
    );
  }
}

class _AccountSourceTile extends StatefulWidget {
  const _AccountSourceTile({super.key, required this.source});

  final ComicSource source;

  @override
  State<_AccountSourceTile> createState() => _AccountSourceTileState();
}

class _AccountSourceTileState extends State<_AccountSourceTile> {
  Future<List<AccountInfoItem>>? _infoFuture;

  /// 上一次 `build` 时该源是否处于登录态。
  ///
  /// 为什么存它：登录/退出的**【加载中】**过渡帧（`_openLogin` / `_logout` 已把
  /// 门禁置忙、但磁盘上的登录标记还没变）不该让行内容整体换一套。旧实现每次
  /// 都按实时登录态渲染，于是一次登录会让这一行「登录行 → 资料占位 → 资料行」
  /// 连跳两次高度。现在整行高度已固定，这里保留它不再是为了防跳动，而是让
  /// 过渡帧不闪烁、且与 [didUpdateWidget] 里跨源重建的语义保持一致。
  bool _lastLoggedIn = false;

  /// 非账号容器入口（取不到 Scope）时的页内退路，保证不因缺 Scope 崩溃。
  AccountOperationController? _ownOperations;
  AccountOperationController? _operations;
  int _revision = 0;
  bool _refreshRequested = false;
  bool _reloadScheduled = false;
  bool _opening = false;
  bool _savingSite = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final operations = AccountOperationScope.maybeOf(context) ??
        (_ownOperations ??= AccountOperationController());
    if (identical(_operations, operations)) return;
    _operations?.removeListener(_operationChanged);
    _operations = operations;
    _revision = operations.revisionOf(widget.source.key);
    operations.addListener(_operationChanged);
    _requestInfo();
  }

  @override
  void didUpdateWidget(covariant _AccountSourceTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source)) _requestInfo();
  }

  void _operationChanged() {
    if (!mounted) return;
    final revision = _operations!.revisionOf(widget.source.key);
    if (revision != _revision) {
      _revision = revision;
      _refreshRequested = true;
    }
    if (_refreshRequested) _requestInfo();
    setState(() {});
  }

  void _requestInfo() {
    _refreshRequested = true;
    if (_reloadScheduled) return;
    _reloadScheduled = true;
    scheduleMicrotask(() {
      _reloadScheduled = false;
      if (!mounted || _operations!.isBusy(widget.source.key)) return;
      _refreshRequested = false;
      _reloadInfo();
    });
  }

  @override
  void dispose() {
    _operations?.removeListener(_operationChanged);
    _ownOperations?.dispose();
    super.dispose();
  }

  void _reloadInfo() {
    final loader = widget.source.account?.infoItems;
    // 判据与 [build] 里的 `loggedIn` 同一口径（[_accountLoggedIn]）：只按
    // `token` 判会让 JS 源资料区永远为空，而它其实是已登录的。
    if (!_accountLoggedIn(widget.source) || loader == null) {
      setState(() {
        _infoFuture = Future.value(const <AccountInfoItem>[]);
      });
      return;
    }
    final future = _operations!.execute<List<AccountInfoItem>>(
      widget.source.key,
      () async {
        final res = await loader();
        if (res.error) throw StateError(res.errorMessageWithoutNull);
        return res.data;
      },
      operation: 'info',
    );
    // A synchronous loader failure can settle before the next frame attaches
    // FutureBuilder. Keep the original future (and error) for its error view.
    unawaited(future.then<void>((_) {}, onError: (Object _, StackTrace __) {}));
    setState(() {
      _infoFuture = future;
    });
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _changeSite(String value) async {
    final normalized = value == '0' ? '0' : '1';
    // 与登录页同源归一：settings 越界按 '0'（表站）读，再交给 ehPublicSiteSelected。
    final settingsValue =
        appdata.settings.length > 20 ? appdata.settings[20] : '0';
    final current = ehPublicSiteSelected(settingsValue) ? '0' : '1';
    if (normalized == current || _savingSite) return;
    setState(() => _savingSite = true);
    try {
      await ComicSourcePreferences.save({20: normalized},
          sourceKey: 'ehentai');
      if (!mounted) return;
      setState(() {}); // 重画选中档 + 控件禁用状态
      _requestInfo(); // 重建 EhCookieManagementView（_values 是 late 字段）
    } catch (_) {
      if (!mounted) return;
      setState(() {});
      _showMessage('站点设置保存失败，请重试'.tl);
    } finally {
      if (mounted) setState(() => _savingSite = false);
    }
  }

  Future<void> _openLogin() async {
    if (_opening || _operations!.isBusy(widget.source.key)) return;
    final revision = _revision;
    setState(() => _opening = true);
    try {
      final account = widget.source.account;
      // 先问「这个源到底怎么登录」，再决定是开网页还是推账密表单。
      //
      // 为什么要 await 一次：老版本装的 JS 源索引里没有安装期登记的账号能力，
      // 只能在这一刻（用户已经点进来）为**这一个**源建引擎现探。这一步不在启动
      // 路径上；新装的源走索引快路径，这里是纯内存判断，不建引擎。
      // 探测失败时 resolveLoginCapability 内部回退成保守估计（保留账密表单），
      // 不会抛错打断用户。
      final capability = await account?.resolveLoginCapability();
      if (!mounted) return;
      // 若源提供了网页登录入口，优先走它。内置源的自定义登录页（ehentai /
      // nhentai / pixiv 的 Cookie 登录页）也由这里返回（account.onLogin）。
      final openWebview = account?.webviewLoginActionFor(capability);
      if (openWebview != null) {
        // 返回 Future，await 它（登录页关闭）后再刷新账号信息区。
        await openWebview(context);
      } else {
        await Navigator.of(context).push<bool>(
          AppPageRoute(
            builder: (_) => LoginPage(
              source: widget.source,
              operations: _operations,
              loginCapability: capability,
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) _showMessage('$error');
    } finally {
      if (mounted) {
        setState(() => _opening = false);
        if (_revision == revision) _requestInfo();
        await ComicSourceCheckIn.instance.synchronize(sourceKey: widget.source.key);
      }
    }
  }

  Future<void> _logout() async {
    final logout = widget.source.account?.logout;
    if (logout == null) return;
    if (_operations!.isBusy(widget.source.key)) return;
    try {
      await _operations!.execute<void>(
          widget.source.key, () async => await logout(),
          operation: 'logout');
      ComicSource.notifyAvailabilityChanged(widget.source.key);
      // 身份已变：磁盘上该源的探索快照不再可信。判废由 contextDigest 兜底，
      // 这里清是为了不让上个账号的大快照无限堆积（磁盘卫生）。
      unawaited(
          ExploreSnapshotStore.instance.clearForSource(widget.source.key));
      await ComicSourceCheckIn.instance.synchronize(sourceKey: widget.source.key);
    } catch (error) {
      if (mounted) _showMessage('退出失败：@error'.tlParams({'error': '$error'}));
    }
  }

  Future<void> _reLogin() async {
    final relogin = widget.source.account?.reLogin;
    if (relogin == null) return;
    if (_operations!.isBusy(widget.source.key)) return;
    try {
      await _operations!.execute<void>(widget.source.key, () async {
        final res = await relogin();
        if (res.error) {
          throw StateError(res.errorMessageWithoutNull);
        }
        if (res.dataOrNull != true) throw StateError('登录未完成，请重试'.tl);
      }, operation: 'relogin');
      ComicSource.notifyAvailabilityChanged(widget.source.key);
      unawaited(
          ExploreSnapshotStore.instance.clearForSource(widget.source.key));
      await ComicSourceCheckIn.instance.synchronize(sourceKey: widget.source.key);
      if (mounted) _showMessage('重新登录成功'.tl);
    } catch (error) {
      if (mounted) _showMessage('$error');
    }
  }

  /// 「登录」行的说明文字：只在使用方式与默认（账密表单）不同时才给。
  ///
  /// 返回 null 时 ListTile 不占副标题高度，内置源观感保持原样。
  ///
  /// ⚠️ 这里**不能**靠 `account.onLogin != null` 判断有没有网页登录：那个字段只有
  /// 内置源自带登录页时才挂，JS 源走的是 `openWebviewLogin`（要等能力解析出来）。
  ///
  /// 先看静态字段（安装期登记过的源有值，准确）；静态字段没给出信息时，JS 源要
  /// 现探才知道登录方式，此刻说不出准确话，宁可不给副标题——说错了比不说更糟。
  String? _loginHint(ComicSource source) {
    final account = source.account;
    if (account == null) return null;
    final webview = (account.webviewLoginUrl ?? '').isNotEmpty;
    if (webview && !account.supportsPasswordLogin) return '需要网页登录'.tl;
    if (webview) return '也可用网页登录'.tl;
    // 到这里静态字段没给出信息：JS 源（有解析器）要现探，内置源则确实只有账密。
    if (account.resolveAccountCapability != null) return null;
    if (!account.supportsPasswordLogin) {
      return '该源不支持账号密码登录'.tl;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.source;
    // 登录态只在真正落定时刷新记忆值：忙碌过渡帧沿用上一帧，避免行内容在
    // 「登录行 / 资料区」之间来回切换造成的闪烁。见 [_lastLoggedIn]。
    final liveLoggedIn = _accountLoggedIn(source);
    // 依赖 Scope：协调器的忙碌状态变化会重建该分组。
    final busy = _operations?.isBusy(source.key) ?? false;
    if (!busy) _lastLoggedIn = liveLoggedIn;
    final loggedIn = busy ? _lastLoggedIn : liveLoggedIn;
    final error = _operations?.errorOf(source.key);
    final retryLogout =
        error != null && _operations?.failedOperationOf(source.key) == 'logout';
    return Column(
      key: AccountsPageKeys.row(source.key),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 扁平源分组：20sp 源标题 + 资料/动作行 + 分隔线，不再套通用卡片与云图标。
        //
        // ⚠️ 整行高度被列表的 `itemExtentBuilder` **钉死**为 [_kAccountRowExtent]，
        // 这是「滚动中高度恒定」的保证。固定高度让行内可用高度变成有限值，所以：
        //   1. 标题行 `SizedBox(height: _kAccountRowTitleExtent)` 定高；
        //   2. 正文区 `SizedBox(height: _kAccountRowBodyExtent)` 定高，内容超出自己滚；
        //   3. 任何子元素都**不能**再按自然高度顺序堆叠——那只是把溢出从外层挪到内层。
        // 行高 = 标题行 + 正文区 + 分隔线 1dp，由 [_kAccountRowExtent] 的文档说明，
        // 改动任意一个必须同步另外两个（有编译期断言兜底）。
        SizedBox(
          height: _kAccountRowTitleExtent,
          child: Padding(
            // 上下各 2dp：标题行主要给行内的 EH 表里站切换控件（32dp）留出
            // 完整高度，2+32+2 = 36 恰好等于 [_kAccountRowTitleExtent]。
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    source.name,
                    maxLines: 1,
                    style: const TextStyle(fontSize: 20),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (loggedIn) ...[
                  const SizedBox(width: 8),
                  Builder(builder: (context) {
                    final cs = Theme.of(context).colorScheme;
                    return Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: cs.primaryContainer,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        '已登录'.tl,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 11,
                          color: cs.onPrimaryContainer,
                        ),
                      ),
                    );
                  }),
                ],
                if (loggedIn && source.key == 'ehentai') ...[
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 96,
                    child: AnimatedSegmentedControl<String>(
                      height: 32,
                      fontSize: 11,
                      segments: [
                        AnimatedSegment<String>(value: '0', label: '表站'.tl),
                        AnimatedSegment<String>(value: '1', label: '里站'.tl),
                      ],
                      selected: ehPublicSiteSelected(
                              appdata.settings.length > 20
                                  ? appdata.settings[20]
                                  : '0')
                          ? '0'
                          : '1',
                      onChanged: (busy || _opening || _savingSite)
                          ? null
                          : _changeSite,
                    ),
                  ),
                ],
                if (!loggedIn) ...[
                  const SizedBox(width: 8),
                  Text(
                    '未登录'.tl,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.outline,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        // 正文区：固定高度，内容超出就自己滚（见上方 ⚠️ 与 [_kAccountRowBodyExtent]）。
        SizedBox(
          key: AccountsPageKeys.body(source.key),
          height: _kAccountRowBodyExtent,
          width: double.infinity,
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.symmetric(vertical: _kAccountBodyPadding),
            child: _buildBody(
              context,
              source: source,
              busy: busy,
              error: error,
              retryLogout: retryLogout,
              loggedIn: loggedIn,
            ),
          ),
        ),
        // 分隔线必须是**固定**工作高度：贴边显示，不参与剩余高度的分配。
        // 1px 若放在 Expanded 的计算里会被四舍五入成 0 或让某一行多 1px，
        // 但更关键的是它必须永远存在——否则「最后一行后面少一条线」这种
        // 视觉状态会和滚动位置纠缠在一起。
        const Divider(height: 1),
      ],
    );
  }

  /// 源分组正文：登录入口 / 资料区 / 重登 / 退出。
  ///
  /// 只被 [_AccountSourceTileState.build] 的正文区调用；这里**不管高度**，
  /// 高度由外层固定、由正文区自己滚动。
  Widget _buildBody(
    BuildContext context, {
    required ComicSource source,
    required bool busy,
    required String? error,
    required bool retryLogout,
    required bool loggedIn,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (retryLogout)
          ListTile(
            title: Text('重试退出'.tl),
            // 走到这里时 `error` 必然非空（由 retryLogout 的定义保证），
            // 但类型上是可空的；给空串兜底只为满足类型，不改变显示。
            subtitle: Text(error ?? ''),
            trailing: const Icon(Icons.logout, size: _kAccountBodyIconSize),
            onTap: busy ? null : _logout,
          ),
        if (!loggedIn && !retryLogout)
          ListTile(
            title: Text('登录'.tl),
            // 登录方式说明：JS 源里有只声明网页登录的（venera 的
            // `loginWithWebview`，如 nhentai），点「登录」会直接开网页，
            // 不出现账密表单。先说清楚，用户不会以为自己点错了。
            subtitle: switch (_loginHint(source)) {
              final hint? => Text(hint),
              null => null,
            },
            onTap: busy || _opening ? null : _openLogin,
          )
        else if (loggedIn) ...[
          FutureBuilder<List<AccountInfoItem>>(
            future: _infoFuture,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                // 加载态：占位标题条 + 细进度条（见 [_AccountBodyPlaceholder]）。
                //
                // 旧实现在这里放 `Padding(16) + LinearProgressIndicator()`
                // （约 4dp），加载完成后换成资料行（约 48dp/条），整行内容高度就会
                // 突变——那是「上滑弹回」的触发器。现在行高已由列表固定，占位
                // 再把高度对齐到「一条 dense 资料行」，视觉过渡也不塌陷。
                return _AccountBodyPlaceholder(
                  key: AccountsPageKeys.loading(widget.source.key),
                );
              }
              if (snapshot.hasError) {
                return ListTile(
                  leading: const Icon(Icons.error_outline,
                      size: _kAccountBodyIconSize),
                  title: Text('账号信息加载失败'.tl),
                  subtitle: Text(snapshot.error.toString()),
                  // 失败与"登录标记"是两种状态：这里只让用户重试读取，
                  // 不自动把他退出登录，也不把缓存错误当新资料。
                  trailing: TextButton(
                    onPressed: busy ? null : _requestInfo,
                    child: Text('重试'.tl),
                  ),
                );
              }
              final items = snapshot.data ?? const <AccountInfoItem>[];
              if (items.isEmpty) {
                // 无资料可显示时不渲染噪声行（例如 NH 没有资料项）。
                return const SizedBox.shrink();
              }
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final item in items)
                    if (item.builder != null)
                      item.builder!(context)
                    else
                      ListTile(
                        dense: true,
                        title: Text(item.title.tl),
                        subtitle: item.value.isEmpty ? null : Text(item.value),
                      ),
                ],
              );
            },
          ),
          // 只有源显式允许且确实提供 handler 时才显示重登；
          // EH/NH 的 reLogin 不是"重新登录"语义，不在此暴露。
          // 忙碌状态取自协调器：真实 Future 结束前同一个源只允许一份操作。
          if ((source.account?.allowReLogin ?? true) &&
              source.account?.reLogin != null)
            ListTile(
              title: Text('重新登录'.tl),
              subtitle: Text('如果登录失效点击此处'.tl),
              trailing: busy
                  ? const SizedBox.square(
                      dimension: 24,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh, size: _kAccountBodyIconSize),
              onTap: busy ? null : _reLogin,
            ),
          if (!retryLogout)
            ListTile(
              title: Text('退出登录'.tl),
              trailing: busy
                  ? const SizedBox.square(
                      dimension: 24,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.logout, size: _kAccountBodyIconSize),
              onTap: busy ? null : _logout,
            ),
        ],
      ],
    );
  }
}

/// 账号页正文区的图标尺寸。
///
/// 正文区的可见高度按「一条 `dense` 资料行 / 一条带副标题的 `ListTile`」设计，
/// 默认 24dp 的图标会让一条行更靠近 56dp，给内部滚动增加不必要的行程；20dp
/// 在视觉上与 20sp 源名同级，也留出更多可见内容。
const double _kAccountBodyIconSize = 20;

/// 资料加载中的占位：**一条占位标题 + 细进度条**，尺寸对齐一条 `dense` 资料行。
///
/// 旧实现的加载态是 `Padding(16) + LinearProgressIndicator()`（约 4dp 高），
/// 加载完成后换成一条甚至多条资料行（每条约 48dp）——同一个源在加载完成那一刻
/// 让列表内容整体变高，用户滑过的位置被重新夹回，表现为「往上滑又弹回原位」。
/// 详见 92 号计划。
///
/// 现在整行高度由列表的 `itemExtentBuilder` 固定，本占位不再是防跳动的**唯一**
/// 防线；它保留两个作用：
/// 1. 让「加载中 → 已加载」的视觉过渡不塌陷成一条空白；
/// 2. 占位与一条真实资料行同尺，用户不会感到版面跳动（即使行高已经钉死）。
class _AccountBodyPlaceholder extends StatelessWidget {
  const _AccountBodyPlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // 一条 `dense` 资料行的高度：上下各 4dp 留白 + 标题行 14 + 副标题行 14，
    // 与本占位里的「占位标题条 + 细进度条」的相对关系保持一致。
    return Padding(      padding: const EdgeInsets.symmetric(
        horizontal: 16,
        vertical: _kAccountBodyPadding,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 96,
            height: 12,
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(6),
            ),
          ),
          const SizedBox(height: 4),
          // 细进度条：2dp，只占一条线。用定值（非不确定动画）避免测试里
          // 常驻帧循环；这一行的「正在加载」语义由列表外层与占位条共同表达。
          ClipRRect(
            borderRadius: BorderRadius.circular(1),
            child: const LinearProgressIndicator(minHeight: 2),
          ),
        ],
      ),
    );
  }
}
