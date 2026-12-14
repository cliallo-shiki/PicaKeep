// 自定源（JS 源）的**独立登录页**：venera 的源设置里「登录」只占一行，点进去才列出
// 该源声明的登录方式。
//
// ## 为什么要有这一页（而不是沿用展开区里那一串入口）
//
// 旧实现把「账号密码 / 网页登录 / 粘贴 Cookie」三种入口**直接平铺**在设置页该源的
// 展开区里：每行带图标 + 标题 + 两行副标题（URL、要填的字段名）。30 个源的设置页
// 里，光是登录方式就把每个展开区撑得很高，而用户真正要点的永远只有一条。
// venera 的做法是「登录 >」一行、点进去再选，本页就是"点进去之后"的那个地方。
//
// ## 这一页只做两件事
//
// 1. **列方式**：只列源**真正声明**的方式，判定规则复用既有的纯函数
//    `resolveSourceAccountEntries(capability)`（`source_account_entries.dart`），
//    不另写一套判定。
// 2. **转发动作**：三条提交路径全部复用既有实现，本页不重写其中任何一条——
//    - 网页登录：`AccountConfig.openWebviewLogin`（内部推
//      `JsSourceWebviewLoginPage`：WebView + 轮询 `checkStatus` + `onLoginSuccess`）；
//    - 粘贴 Cookie：`showCookieLoginDialog`（`source_cookie_login_dialog.dart`）；
//    - 账号密码：`LoginPage`（`pages/accounts/login_page.dart`）。
//
// ## 能力什么时候取
//
// 页面一进来就为**这一个源**取一次能力（`ComicSource.accountCapabilityFor`）：新装源
// 走安装期元信息（纯内存），老源建一次引擎现探并缓存。**不做批量探测**——本页只
// 服务当前打开的源，与旧实现「展开才探测」的懒加载语义一致，只是把触发时机从
// 「展开」换成「点登录」。

import 'dart:async';

import 'package:flutter/material.dart';

import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/comic_source/js_source/lookup.dart';
import 'package:picakeep/comic_source/js_source/models.dart';
import 'package:picakeep/comic_source/js_source/sources.dart';
import 'package:picakeep/foundation/explore/explore_snapshot_store.dart';
import 'package:picakeep/pages/accounts/account_operation_scope.dart';
import 'package:picakeep/pages/accounts/accounts_page.dart';
import 'package:picakeep/pages/accounts/login_page.dart';
import 'package:picakeep/pages/settings/source_account_entries.dart';
import 'package:picakeep/pages/settings/source_cookie_login_dialog.dart';

/// 这个源的账号区是否该按「已登录」显示（与 `accounts_page._accountLoggedIn` 同口径）。
///
/// ## 为什么不去复用账号页的私有函数
///
/// 判据很短：本地镜像 `isLoggedIn`（只读 `data['token']`）**或** 源自己 `.data` 里的
/// `account` 键存在（= 源侧 `isLogged()` 为真）。两处各留一份是因为 import 方向只能
/// 是「设置页 / 登录页 → 账号页」这一条：把判据上提成账号页的公开函数会让账号页
/// 反过来被这两页依赖，等于在 foundation 之外造第二套依赖方向。
///
/// ⚠️ 只改**显示口径**，不动 `ComicSource.isLoggedIn` 的既有语义。
bool sourceAccountLoggedIn(ComicSource source) {
  if (source.isLoggedIn) return true;
  final jsKey = jsKeyOfSourceKey(source.key);
  if (jsKey == null) return false;
  // 源的实例数据里 `account` 有值 = 源自己认为登着（源里 `isLogged()` 的同一判据）。
  return JsSources.dataOf(jsKey)['account'] != null;
}

/// 一条登录入口在界面上要画的那一行（纯数据，便于单测，不必起 Widget 树）。
class JsSourceLoginEntryView {
  const JsSourceLoginEntryView({
    required this.kind,
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final SourceLoginEntryKind kind;
  final IconData icon;
  final String title;
  final String subtitle;
}

/// 把一条 [SourceLoginEntry] 转成一行要显示的内容。
///
/// [capability] 只用来补副标题（网页登录的地址、Cookie 要填的字段名）：
/// [SourceLoginEntry] 自带 webview 地址，但不带 cookie 字段。
JsSourceLoginEntryView buildLoginEntryView(
  SourceLoginEntry entry,
  JsAccountCapability capability,
) =>
    switch (entry.kind) {
      SourceLoginEntryKind.password => const JsSourceLoginEntryView(
          kind: SourceLoginEntryKind.password,
          icon: Icons.password,
          title: '账号密码登录',
          subtitle: '源声明了 account.login',
        ),
      SourceLoginEntryKind.webview => JsSourceLoginEntryView(
          kind: SourceLoginEntryKind.webview,
          icon: Icons.public,
          title: '网页登录',
          // 地址是用户判断「去的是不是对的站点」的唯一依据，原样给出。
          subtitle: entry.webviewUrl ?? '源声明了 loginWithWebview',
        ),
      SourceLoginEntryKind.cookies => JsSourceLoginEntryView(
          kind: SourceLoginEntryKind.cookies,
          icon: Icons.cookie_outlined,
          title: '粘贴 Cookie 登录',
          subtitle: capability.cookieFields.isEmpty
              ? '源声明了 loginWithCookies'
              : '需要填写：${capability.cookieFields.join('、')}',
        ),
      SourceLoginEntryKind.legacyAccountsPage => const JsSourceLoginEntryView(
          kind: SourceLoginEntryKind.legacyAccountsPage,
          icon: Icons.manage_accounts_outlined,
          title: '账号管理',
          subtitle: '在账号管理页查看登录状态与可用登录方式',
        ),
    };

/// 自定源的独立登录页。
///
/// [onChanged] 在登录态可能发生变化时回调（登录成功 / 退出 / 网页登录返回），
/// 由设置页据此刷新标题行的「已登录 / 未登录」。
class JsSourceLoginPage extends StatefulWidget {  const JsSourceLoginPage({super.key, required this.source, this.onChanged});

  final ComicSource source;
  final VoidCallback? onChanged;

  @override
  State<JsSourceLoginPage> createState() => _JsSourceLoginPageState();
}

class _JsSourceLoginPageState extends State<JsSourceLoginPage> {
  /// 已拿到的能力；null = 还没问过 / 正在问。
  ///
  /// 与旧组件同一套语义：`observed == true` 且全空的能力对象**也是有效结论**
  /// （源明确什么都没声明），所以不能拿它当「还没问」。
  JsAccountCapability? _capability;

  /// 是否正在申请能力（挡住重复发起；能力探测只做一次）。
  bool _resolving = false;

  /// 该源是否已登录（源侧 `account` 数据或本地镜像任一为真）。
  late bool _loggedIn = sourceAccountLoggedIn(widget.source);

  /// 提交 / 退出期间为真：本页所有入口禁用，避免并发提交同一账号。
  bool _busy = false;

  final _operations = AccountOperationController();

  @override
  void initState() {
    super.initState();
    // 首帧之后再取：能力可能建引擎（老源），先给一个「读取中」的界面更诚实。
    Future.microtask(_resolve);
  }

  @override
  void didUpdateWidget(covariant JsSourceLoginPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 设置页按源复用 State（同一位置换 source 时 Flutter 会保留 State）。沿用上一份
    // 能力会把 A 源的登录方式画到 B 源上。
    if (!identical(oldWidget.source, widget.source)) {
      _capability = null;
      _resolving = false;
      _loggedIn = sourceAccountLoggedIn(widget.source);
      Future.microtask(_resolve);
    }
  }

  @override
  void dispose() {
    _operations.dispose();
    super.dispose();
  }

  /// 一次性取该源的账号能力（只探**当前这一个**源）。
  Future<void> _resolve() async {
    if (_resolving || _capability != null) return;
    setState(() => _resolving = true);
    final source = widget.source;
    final jsKey = jsKeyOfSourceKey(source.key);
    JsAccountCapability? capability;
    if (jsKey != null) {
      try {
        // 老安装的源会在这里建一次引擎（只有这一个源）；新装源走安装期元信息，
        // 纯内存读取。探测失败时该方法自己回退成保守估计，不抛错。
        capability = await ComicSource.accountCapabilityFor(jsKey);
      } catch (error) {
        // 兜一层：拿不到能力就按「未探测」渲染（降级成账号管理入口），不白屏。
        debugPrint('自定源登录能力探测失败（${source.key}）：$error');
        capability = null;
      }
    }
    if (!mounted || !identical(widget.source, source)) return;
    setState(() {
      _resolving = false;
      _capability = capability;
      _loggedIn = sourceAccountLoggedIn(source);
    });
  }

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _setBusy(bool busy) {
    if (!mounted) return;
    setState(() => _busy = busy);
  }

  /// 身份变了：磁盘上该源的探索快照不再可信（与账号页退出时同一处理），并通知
  /// 来源可用性变化，让依赖列表在回到主页时重新取。
  void _afterIdentityChanged() {
    ComicSource.notifyAvailabilityChanged(widget.source.key);
    unawaited(ExploreSnapshotStore.instance.clearForSource(widget.source.key));
  }

  void _syncLoggedIn() {
    if (!mounted) return;
    setState(() => _loggedIn = sourceAccountLoggedIn(widget.source));
    widget.onChanged?.call();
  }

  /// 打开账号管理页（降级入口，以及已登录时查看资料）。
  Future<void> _openAccountsPage() async {
    await Navigator.push(
        context, MaterialPageRoute(builder: (_) => const AccountsPage()));
    _syncLoggedIn();
  }

  /// 账号密码登录。
  ///
  /// 复用整页 [LoginPage]，而不是本页再画一遍两个输入框：它带注册入口、错误提示
  /// 与「在途操作」门禁（同源并发提交会被它挡住），维护两份表单只会让两边走样。
  Future<void> _loginWithPassword() async {
    final capability = _capability;
    final ok = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => LoginPage(
          source: widget.source,
          operations: _operations,
          // 把本次探测到的能力传进去：`LoginPage` 靠它决定渲染账密表单还是
          // 「该源只支持网页登录」的说明，避免用户填完才被告知不支持。
          loginCapability: capability == null
              ? null
              : AccountLoginCapability.fromJs(capability),
        ),
      ),
    );
    if (ok == true) _afterIdentityChanged();
    _syncLoggedIn();
    if (ok == true) _message('登录成功');
  }

  Future<void> _loginWithWebview(JsAccountCapability capability) async {
    final account = widget.source.account;
    final open = account
        ?.webviewLoginActionFor(AccountLoginCapability.fromJs(capability));
    if (open == null) {
      // 源声明了网页登录但没写 URL（只有 checkStatus 之类）：拿空地址开网页只会
      // 白屏，所以退回账号管理页，由那边给出同样的判断。
      await _openAccountsPage();
      return;
    }
    // `openWebviewLogin` 自己负责建引擎、轮询 checkStatus、写本地登录镜像，并在
    // 登录成功后关闭页面；它不抛错（失败只写日志），所以这里只看返回后的状态。
    _setBusy(true);
    try {
      await open(context);
    } finally {
      _setBusy(false);
      _afterIdentityChanged();
      _syncLoggedIn();
    }
  }

  Future<void> _loginWithCookies(JsAccountCapability capability) async {
    _setBusy(true);
    final ok = await showCookieLoginDialog(context, widget.source, capability);
    _setBusy(false);
    if (ok != true) return;
    _afterIdentityChanged();
    _syncLoggedIn();
    _message('登录成功');
  }

  Future<void> _logout() async {
    final logout = widget.source.account?.logout;
    if (logout == null) return;
    _setBusy(true);
    try {
      await logout();
      _afterIdentityChanged();
    } catch (error) {
      _message('退出失败：$error');
    } finally {
      _setBusy(false);
      _syncLoggedIn();
    }
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.source;
    return Scaffold(
      appBar: AppBar(title: Text('登录 ${source.name}')),
      body: ListView(
        children: [
          if (_busy) const LinearProgressIndicator(),
          ..._buildBody(source),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  List<Widget> _buildBody(ComicSource source) {
    final capability = _capability;
    if (capability == null) {
      return const [
        ListTile(
          leading: SizedBox.square(
              dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
          title: Text('正在读取该源的登录方式…'),
        ),
      ];
    }
    // 已登录时不再列登录方式：那会造出「登录」与「退出登录」并存这种自相矛盾的
    // 界面。此时只显示账号资料与退出入口。
    if (_loggedIn) return _buildLoggedIn(source);
    final entries = resolveSourceAccountEntries(capability);
    if (entries.isEmpty) {
      // 源明确声明了什么登录方式都没有。如实说明，不给假入口。
      return const [
        ListTile(
          leading: Icon(Icons.info_outline),
          title: Text('该源没有声明登录方式'),
          subtitle: Text('源里的 account 对象是空的'),
        ),
      ];
    }
    return [
      for (final entry in entries) _buildEntry(entry, capability),
      // 探测失败（`observed == false`）时画的是降级入口，用户应当知道「不是这个源
      // 没有登录方式，而是这次读不到」。
      if (!capability.observed)
        const ListTile(
          leading: Icon(Icons.help_outline),
          title: Text('暂时读不到该源的登录方式'),
          subtitle: Text('可能是源还没装载完成；可进入账号管理页再试一次'),
        ),
    ];
  }

  Widget _buildEntry(SourceLoginEntry entry, JsAccountCapability capability) {
    final view = buildLoginEntryView(entry, capability);
    return ListTile(
      leading: Icon(view.icon),
      title: Text(view.title),
      subtitle:
          Text(view.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: const Icon(Icons.chevron_right),
      enabled: !_busy,
      onTap: _busy
          ? null
          : switch (entry.kind) {
              SourceLoginEntryKind.password => _loginWithPassword,
              SourceLoginEntryKind.webview => () =>
                  _loginWithWebview(capability),
              SourceLoginEntryKind.cookies => () =>
                  _loginWithCookies(capability),
              SourceLoginEntryKind.legacyAccountsPage => _openAccountsPage,
            },
    );
  }

  /// 已登录形态：资料 + 退出登录。
  ///
  /// 资料从源数据里的 `name` 取；Cookie 登录没有名字可写（见 `submitCookieLogin`
  /// 的说明），这时说「已登录」而不是编一个名字出来。
  List<Widget> _buildLoggedIn(ComicSource source) {
    final name = source.data['name']?.toString() ?? '';
    return [
      // 与设置页的分组标题同一形态（见 `comic_sources_settings.dart` 的
      // `SourceSectionHeader`）：这里只借它的排版，文字换成「已登录」。
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
        child: Text(
          '已登录',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
      ListTile(
        leading: const Icon(Icons.account_circle_outlined),
        title: Text(name.isEmpty ? '已登录' : name),
        subtitle: const Text('查看账号资料与签到状态'),
        trailing: const Icon(Icons.chevron_right),
        onTap: _openAccountsPage,
      ),
      ListTile(
        leading: const Icon(Icons.logout),
        title: const Text('退出登录'),
        // 说清楚退出只删凭据：用户最担心的是「退出会不会把下载/收藏一起清掉」。
        subtitle: const Text('只清除该源的登录凭据，下载、收藏与历史都保留'),
        enabled: !_busy && source.account?.logout != null,
        onTap: _busy || source.account?.logout == null ? null : _logout,
      ),
    ];
  }
}
