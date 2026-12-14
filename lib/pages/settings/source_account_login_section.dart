// 自定源（JS 源）的「账号」区——**已由独立的登录表单页取代**，本文件只保留一个转接类。
//
// ## 为什么保留这个文件而不是删掉
//
// 改动前设置页在该源的展开区里直接平铺三种登录入口（账密 / 网页 / 粘贴 Cookie），
// 由本文件的 `JsAccountLoginSection` 渲染。现在登录收敛成一行「登录 >」，点进去**直接**
// 是登录表单页 `pages/accounts/login_page.dart`（与 venera `_LoginPage`、以及内置源点
// 「登录」同一条路径；中间那层「登录方式选择页」已删除，见
// `pages/accounts/js_source_login_page.dart` 文件头）。
//
// 这里不删文件、而是留一个**只做转接的薄壳**，理由有两条：
//
// 1. 既有测试与页面可能仍按「嵌入一个账号区」的方式引用它。规则本身没有变，变的是
//    承载它的页面；这个壳可以直接嵌进任何 Column，不必把登录页的 Scaffold 拆开。
// 2. 将来若某处（比如详情页错误视图）需要"就地给出登录入口"，这个壳就是那一个入口，
//    跳转与登录后收尾统一走 `openSourceLoginPage`，不会有第二套导航代码。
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
    final hasEntry = sourceHasLoginEntry(source);
    return ListTile(
      leading: Icon(loggedIn
          ? Icons.account_circle_outlined
          : Icons.login_outlined),
      title: const Text('登录'),
      subtitle: Text(loggedIn
          ? (name.isEmpty ? '已登录' : '已登录：$name')
          : (hasEntry ? '未登录' : '该源没有账号入口')),
      trailing: const Icon(Icons.chevron_right),
      // 没有账号配置的源不该给一个点进去也什么都没有的入口。
      // 点进去**直接**是登录表单页（`LoginPage`），不再有中间那层选择页。
      onTap: hasEntry
          ? () => openSourceLoginPage(context, source, onChanged: onChanged)
          : null,
    );
  }
}
