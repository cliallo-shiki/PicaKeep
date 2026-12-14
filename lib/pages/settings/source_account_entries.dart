// 自定源展开区里「该画哪几条账号入口」的判定规则（纯函数，不碰 UI、不建引擎）。
//
// ## 为什么单独一个文件
//
// 「源声明了什么能力，就显示什么入口」这条规则要同时被三处用到：设置页的展开区、
// cookie 登录弹窗（提交前的字段校验）、以及测试。放进页面文件里，测试只能靠
// Widget 树反推结论——一旦某条入口因为布局被裁掉，测试就从「规则错了」变成
// 「没滚到」这种噪声失败。所以把判定抽成输入输出都只有数据的函数。
//
// ## 为什么必须区分「没声明」与「不知道」
//
// 三个来源的「空」长得一样、含义完全不同：
// - 安装期登记的元信息（`JsAccountCapability.tryParse`）：`observed == true`，
//   空就是「源确实什么登录方式都没声明」；
// - 探测失败（`JsAccountCapability.maybe`）：`observed == false` 但 `hasLogin`
//   被保守地置为 true，为的是保住老源能点的账密入口；
// - 从未探测（`JsAccountCapability.unknown()`）：`observed == false` 且全空。
//
// 把第三种当成「没有」是**错误的入口**：用户会在一个明明能网页登录的源上找不到
// 登录按钮。所以 [resolveSourceAccountEntries] 用它来决定「是不是该给一条降级入口」。

import 'package:picakeep/comic_source/js_source/models.dart';

/// 一条登录入口的形态。前三种是源声明的真实能力（每种对应一个专门的提交路径），
/// [legacyAccountsPage] 是「能力不明」时通往账号管理页的降级入口。
enum SourceLoginEntryKind {
  /// `account.login(user, pwd)`：账密表单。
  password,

  /// `account.loginWithWebview`：打开源的登录网页，由源的 `checkStatus` 判定。
  webview,

  /// `account.loginWithCookies`：按 `fields` 粘贴 Cookie，交给源的 `validate`。
  cookies,

  /// 降级：不知道这个源怎么登录（或它根本没声明可用的登录方式），交给账号管理页
  /// 走原来的「先解析能力、再决定开网页还是推账密表单」链路。
  legacyAccountsPage,
}

/// 一条要显示的登录入口。
class SourceLoginEntry {
  const SourceLoginEntry(this.kind, {this.webviewUrl});

  final SourceLoginEntryKind kind;

  /// 只有 [SourceLoginEntryKind.webview] 有值。
  final String? webviewUrl;

  @override
  bool operator ==(Object other) =>
      other is SourceLoginEntry &&
      other.kind == kind &&
      other.webviewUrl == webviewUrl;

  @override
  int get hashCode => Object.hash(kind, webviewUrl);

  @override
  String toString() =>
      'SourceLoginEntry($kind${webviewUrl == null ? '' : ', $webviewUrl'})';
}

/// 按源声明的能力，算出这个源**未登录**时该显示哪几条登录入口（顺序固定：
/// 账密 → 网页 → Cookie → 降级）。
///
/// ## 降级规则（三条都要，缺一条都会制造「入口消失」或「入口重复」）
///
/// 1. [capability] 为 null：还没问过该源。给一条 [SourceLoginEntryKind.legacyAccountsPage]，
///    而不是什么都不画——那样用户会以为这个源不能登录。
/// 2. `!observed`（探测失败，`maybe` 的保守估计）：同上，保留原来的「账号管理」入口，
///    绝不因为一次引擎起不来就把入口整个藏掉。
/// 3. `observed && isEmpty`（源明确什么都没声明）：此时给降级入口没有意义，
///    账号页也只会在「登录」行上给同样一句说明，所以返回空表，由调用方如实写一句
///    「该源没有声明登录方式」。
///
/// ⚠️ 第 2 条与第 3 条的区别就在 `observed`，这正是 `JsAccountCapability` 里那个
/// 字段存在的理由，别为了少一个分支把它抹平。
List<SourceLoginEntry> resolveSourceAccountEntries(
    JsAccountCapability? capability) {
  if (capability == null) {
    return const [SourceLoginEntry(SourceLoginEntryKind.legacyAccountsPage)];
  }
  if (!capability.observed) {
    // 探测失败：`maybe()` 会把 hasLogin 保守置真，这里不按它画账密表单——
    // 从未探测过的源画一条账密表单等于让用户先填一遍再被告知「不支持」。
    // 统一退回账号管理页，由那里的解析链路（已经有探测 + 回退）决定去向。
    return const [SourceLoginEntry(SourceLoginEntryKind.legacyAccountsPage)];
  }
  final url = capability.webviewUrl;
  final entries = <SourceLoginEntry>[
    if (capability.hasLogin) const SourceLoginEntry(SourceLoginEntryKind.password),
    if (url != null && url.isNotEmpty)
      SourceLoginEntry(SourceLoginEntryKind.webview, webviewUrl: url),
    if (capability.cookieFields.isNotEmpty)
      const SourceLoginEntry(SourceLoginEntryKind.cookies),
  ];
  if (entries.isEmpty) return const [];
  return entries;
}
