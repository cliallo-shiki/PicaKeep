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

  @override
  Widget build(BuildContext context) {
    final sources = _accountSources.toList(growable: false);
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
      body: ListView(
        // 左右留白交给各组自己的内边距，源分组才能做到"标题 + 行 + 分隔线"的扁平结构。
        padding: const EdgeInsets.symmetric(vertical: 16),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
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
          const SizedBox(height: 8),
          for (final source in sources)
            _AccountSourceTile(key: ValueKey(source.key), source: source),
          if (sources.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 80),
              child: Center(child: Text('暂无可登录的在线源'.tl)),
            ),
        ],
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
    final loggedIn = _accountLoggedIn(source);
    // 依赖 Scope：协调器的忙碌状态变化会重建该分组。
    final busy = _operations?.isBusy(source.key) ?? false;
    final error = _operations?.errorOf(source.key);
    final retryLogout =
        error != null && _operations?.failedOperationOf(source.key) == 'logout';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 扁平源分组：20sp 源标题 + 资料/动作行 + 分隔线，不再套通用卡片与云图标。
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Row(
            children: [
              Flexible(
                child: Text(
                  source.name,
                  style: const TextStyle(fontSize: 20),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (loggedIn) ...[
                const SizedBox(width: 8),
                Builder(builder: (context) {
                  final cs = Theme.of(context).colorScheme;
                  return Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: cs.primaryContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '已登录'.tl,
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
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.outline,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (retryLogout)
          ListTile(
            title: Text('重试退出'.tl),
            subtitle: Text(error),
            trailing: const Icon(Icons.logout),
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
                return const Padding(
                  padding: EdgeInsets.all(16),
                  child: LinearProgressIndicator(),
                );
              }
              if (snapshot.hasError) {
                return ListTile(
                  leading: const Icon(Icons.error_outline),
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
                  : const Icon(Icons.refresh),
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
                  : const Icon(Icons.logout),
              onTap: busy ? null : _logout,
            ),
        ],
        const Divider(height: 1),
      ],
    );
  }
}
