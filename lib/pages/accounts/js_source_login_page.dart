// 自定源（JS 源）的登录入口 —— 只是一层薄封装，真正的页面是 `LoginPage`。
//
// ## 2026-12-11：中间那层「登录方式选择页」已删除
//
// 旧实现：漫画源页 / 账号页点「登录」→ **本文件的 `JsSourceLoginPage`**（一行
// 「网页登录」、一行「粘贴 Cookie 登录」）→ 再点其中一行才进 `LoginPage` 表单。
// 用户反馈「我们的点进去就是右边那样，多一级界面」「而且我们的内置源也不是这样啊」
// ——内置源（Picacg / JM）点「登录」是**直接**进表单；venera 也是：`comic_source_page`
// 的 `Log in` 一行 `context.to(() => _LoginPage(...))`，一页里按源声明组合渲染
// 账密 / Cookie / 网页链接（`_LoginPage` 的 `if (config.cookieFields == null)` 闸只
// 在**没有** Cookie 字段时才画账密框）。
//
// 所以现在「登录」直接推到 [LoginPage]：能力解析、表单组合、三种提交路径（账密 /
// Cookie / 网页）全部收敛在那一个页面里（规则是纯函数 `buildLoginFormPlan`，单测
// 直接断言）。本文件只剩三件共用的事：
//   1. [sourceAccountLoggedIn]：「这个源现在登没登」的统一判据；
//   2. [sourceHasLoginEntry]：「该不该给一个登录入口」的统一判据；
//   3. [openSourceLoginPage]：统一的跳转 + 收尾（设置页 / 账号页 / 其它入口都调它，
//      避免三处各写一套导航与登录后同步）。
// [JsSourceLoginPage] 保留为**兼容壳**（旧路由 / 旧测试仍引用它），内部就是
// [LoginPage]，行为与新的直达路径完全一致。

import 'dart:async';

import 'package:flutter/material.dart';

import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/comic_source/js_source/lookup.dart';
import 'package:picakeep/comic_source/js_source/sources.dart';
import 'package:picakeep/foundation/comic_source_preferences.dart';
import 'package:picakeep/foundation/explore/explore_snapshot_store.dart';
import 'package:picakeep/pages/accounts/login_page.dart';

/// 这个源的账号区是否该按「已登录」显示。
///
/// ## 为什么不复用账号页的私有判据
///
/// 判据很短：本地镜像 `isLoggedIn`（只读 `data['token']`）**或** 源自己 `.data` 里的
/// `account` 键存在（= 源侧 `isLogged()` 为真）。两处各留一份是因为 import 方向只能
/// 是「设置页 → 账号页」这一条：把判据下放成账号页的公开函数会让账号页反过来被设置页
/// 依赖，等于在 foundation 之外造第二套依赖方向。
///
/// ⚠️ 只影响**显示口径**，不动 `ComicSource.isLoggedIn` 的既有语义。
bool sourceAccountLoggedIn(ComicSource source) {
  if (source.isLoggedIn) return true;
  final jsKey = jsKeyOfSourceKey(source.key);
  if (jsKey == null) return false;
  // 源的实例数据里 `account` 有值 = 源自己认为登着（源里 `isLogged()` 的同一判据）。
  return JsSources.dataOf(jsKey)['account'] != null;
}

/// 该不该给这个源一个「登录」入口。
///
/// 判据是 `account == null`：没有账号配置的源点进去什么都没有，给入口只会让用户
/// 白跑一趟。设置页与账号页都用这一个判据，避免一边给入口、一边当它不存在。
bool sourceHasLoginEntry(ComicSource source) => source.account != null;

/// 打开某个源的登录页（**直接就是表单页**，没有中间选择页）。
///
/// [onChanged] 在登录页关闭后回调，调用方据此重画标题行 / 资料区（不必依赖返回值：
/// 直接重读 [sourceAccountLoggedIn] 更可靠，Cookie 登录成功后源侧也会自己写 `account`）。
///
/// ## 为什么这里要做登录后的收尾
///
/// 登录成功意味着**身份变了**：磁盘上该源的探索快照不再可信（同一个源换个账号，
/// 快照里是上一个人的内容），按账号身份发起的「立即尝试签到」也要重新同步。
/// 放在这个共用入口里做，设置页、账号页、详情页「去登录」走的是同一条收尾，不会
/// 有哪一处漏掉。能力解析交给 [LoginPage] 自己（新装源是纯内存快路径，老源在里面
/// 才建一次引擎），这里先 await 只会让「点登录」多转一圈加载。
Future<bool> openSourceLoginPage(
  BuildContext context,
  ComicSource source, {
  VoidCallback? onChanged,
}) async {
  final ok = await Navigator.push<bool>(
    context,
    MaterialPageRoute(builder: (_) => LoginPage(source: source)),
  );
  ComicSource.notifyAvailabilityChanged(source.key);
  // 清探索快照：那是**磁盘清扫**，失败没有业务后果（快照读取侧另有 contextDigest
  // 判废兜底），所以不 await——它只是顺手的磁盘卫生，不该拖住「登录页关掉后立刻
  // 刷新标题行」。⚠️ `ExploreSnapshotStore.instance` 首次访问会去问应用数据目录，
  // 没有路径提供者时会抛；异步化后这个异常不会传染给页面（之前同步 await 时，
  // 它会让后续的签到同步与 onChanged 全部跳过）。
  unawaited(_clearExploreSnapshots(source.key));
  await ComicSourceCheckIn.instance.synchronize(sourceKey: source.key);
  onChanged?.call();
  return ok == true;
}

/// 清掉某个源的探索快照（身份变了，磁盘上那份属于上一个身份）。
///
/// 吞掉异常并只写 debugPrint：快照是缓存，删不掉既不影响登录结果，也不影响后续
/// 读取（`load` 校验 `contextDigest`，身份不符的快照会自己失效）。
Future<void> _clearExploreSnapshots(String sourceKey) async {
  try {
    await ExploreSnapshotStore.instance.clearForSource(sourceKey);
  } catch (error) {
    debugPrint('清理探索快照失败（$sourceKey）：$error');
  }
}

/// 兼容壳：旧引用点进来就是**同一页表单**（不再是登录方式选择页）。
///
/// 为什么保留而不是直接删：设置页与账号页已改为调用 [openSourceLoginPage]，但历史
/// 路由、深层链接与既有测试仍可能引用本类型；做成 [LoginPage] 的薄壳既保住编译，
/// 也保住行为（不会再出现任何一级中间页面）。
class JsSourceLoginPage extends StatelessWidget {
  const JsSourceLoginPage({super.key, required this.source, this.onChanged});

  final ComicSource source;

  /// 兼容参数：本壳不自己导航，登录页关闭后由调用方（外层路由）刷新；保留它只为
  /// 旧调用点不必改签名。
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) => LoginPage(source: source);
}