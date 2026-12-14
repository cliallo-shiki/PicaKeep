// 自定源（JS 源）的「账号」区——**已由独立登录页取代**，本文件只保留一个转接类。
//
// ## 为什么保留这个文件而不是删掉
//
// 改动前设置页在该源的展开区里直接平铺三种登录入口（账密 / 网页 / 粘贴 Cookie），
// 由本文件的 `JsAccountLoginSection` 渲染。现在登录收敛成一行「登录 >」，点进去是
// `pages/accounts/js_source_login_page.dart`（独立页面，形态对齐 venera）。
//
// 这里不删文件、而是留一个**只做转接的薄壳**，理由有两条：
//
// 1. 既有测试 `test/comic_source_settings_capability_test.dart` 覆盖的是「源声明
//    什么能力就给什么入口」这条规则。规则本身没有变，变的是承载它的页面；把同一套
//    断言改成直接泵 `JsSourceLoginPage` 即可，而设置页那边只需要断言"有且只有一行
//    登录入口"。两边各验一半，比把整块删掉再重建测试更省事也更不容易漏。
// 2. 将来若某处（比如详情页错误视图）需要"就地列出登录方式"，这个壳可以直接嵌进
//    任何 Column，不必再把独立页的 Scaffold 拆开。
//
// ⚠️ 本文件的 `SourceBlockHeader` 曾被引用但全仓都不存在（半成品留下的悬空符号），
// 现在改用内联的小标题，避免再引入一个无人定义的类型。

import 'package:flutter/material.dart';

import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/pages/accounts/js_source_login_page.dart';

/// 嵌入用的一行「登录」入口：点进去是独立登录页。
///
/// [onChanged] 在登录态可能变化时回调（由外层刷新自己的副标题）。
class JsAccountLoginSection extends StatelessWidget {
  const JsAccountLoginSection({
    super.key,
    required this.source,
    this.onChanged,
  });

  final ComicSource source;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    final loggedIn = sourceAccountLoggedIn(source);
    final name = source.data['name']?.toString() ?? '';
    final account = source.account;
    return ListTile(
      leading: Icon(loggedIn
          ? Icons.account_circle_outlined
          : Icons.login_outlined),
      title: const Text('登录'),
      subtitle: Text(loggedIn
          ? (name.isEmpty ? '已登录' : '已登录：$name')
          : (account == null ? '该源没有账号入口' : '未登录')),
      trailing: const Icon(Icons.chevron_right),
      // 没有账号配置的源不该给一个点进去也什么都没有的入口。
      onTap: account == null
          ? null
          : () async {
              await Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => JsSourceLoginPage(source: source)));
              onChanged?.call();
            },
    );
  }
}
