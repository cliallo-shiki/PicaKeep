// 漫画源设置页：内置源 / 自定源分区，以及自定源的「登录 >」入口。
//
// ## 这个文件在 2026-12-09 的对齐 venera 重构后验什么
//
// 登录方式不再平铺在设置页展开区里，而是收敛成一行「登录 >」、点进去是独立页
// （`lib/pages/accounts/js_source_login_page.dart`）。所以断言拆成两半：
//
//   1. **设置页**：自定源条目有且只有一行「登录」，不再出现三种入口中的任何一个；
//      内置源仍是原来的「账号管理」一行。
//   2. **独立登录页**：源声明什么能力就列什么入口（账密 / 网页 / Cookie），探测失败
//      降级成「账号管理」，明确没声明就如实说明，已登录时给「退出登录」。
//
// ⚠️ 测试里**不能真建 JS 引擎**（`flutter_qjs` 原生库在测试环境不可用），所以
// 凡是需要能力的用例都走安装期元信息（`JsSources.index[key].account`）这条
// 纯内存快路径——它正是 `ComicSource.accountCapabilityFor` 的第一分支。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/comic_source/js_source/models.dart';
import 'package:picakeep/comic_source/js_source/sources.dart';
import 'package:picakeep/comic_source/js_source/store.dart';
import 'package:picakeep/foundation/comic_source_settings.dart';
import 'package:picakeep/network/res.dart';
import 'package:picakeep/pages/accounts/js_source_login_page.dart';
import 'package:picakeep/pages/settings/comic_sources_settings.dart';

const String _jsKey = 'capabilityuitest';
const String _prefixedKey = 'custom_js_$_jsKey';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('capability_ui_');
    appdata.settings = Appdata().settings;
    // R18 内置源可见：内置源面板要完整渲染，「零变化」才有可比性。
    appdata.settings[comicSourceSettingsIndex] =
        ComicSourceSettings(r18SourcesVisible: true).encode();
    ComicSource.sources
      ..clear()
      ..addAll(ComicSource.builtIn);
  });

  tearDown(() async {
    ComicSource.sources
      ..clear()
      ..addAll(ComicSource.builtIn);
    JsSources.index.remove(_jsKey);
    JsSources.resetStoreForTesting();
    if (await root.exists()) await root.delete(recursive: true);
  });

  /// 给 `_jsKey` 登记安装期账号能力（模拟「新装的源」，探测不建引擎）。
  void installDeclaredCapability(JsAccountCapability capability) {
    JsSources.index[_jsKey] = JsSourceRecord(
      key: _jsKey,
      name: '能力测试源',
      version: '1.0.0',
      minAppVersion: '0.0.0',
      url: '',
      installedAt: DateTime.utc(2026),
      account: capability,
    );
  }

  /// 加一个自定源（JS 源形态，账号配置与真实注册链路一致）。
  ComicSource addCustomSource(String name) {
    final source = ComicSource.named(
      key: _prefixedKey,
      name: name,
      requiresLogin: false,
      account: AccountConfig(
        login: (username, password) async => const Res(true),
        logout: () async {},
      ),
    );
    ComicSource.sources.add(source);
    return source;
  }

  Future<void> pumpSettingsPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(child: ComicSourcesSettings()))));
    await tester.pumpAndSettle();
  }

  /// 展开某个源的标题行（点名字）。
  Future<void> expand(WidgetTester tester, String title) async {
    final tile = find.text(title).last;
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
  }

  /// 直接泵独立登录页（省掉"从设置页点登录"这一步的滚动与导航噪声）。
  Future<void> pumpLoginPage(WidgetTester tester, ComicSource source) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester
        .pumpWidget(MaterialApp(home: JsSourceLoginPage(source: source)));
    // 能力是首帧后异步取的（纯内存，但仍是 Future）。
    await tester.pumpAndSettle();
  }

  group('分区标题', () {
    testWidgets('有自定源时：内置源一组、自定源一组，标题带数量', (tester) async {
      addCustomSource('自定-能力测试源');
      await pumpSettingsPage(tester);

      final builtInHeader = find.byWidgetPredicate(
          (w) => w is SourceSectionHeader && w.label == '内置源');
      final customHeader = find.byWidgetPredicate(
          (w) => w is SourceSectionHeader && w.label == '自定源');
      expect(builtInHeader, findsOneWidget);
      expect(customHeader, findsOneWidget);

      // 数量按"这次真正画出来的自定源条目"计。
      final header = tester.widget<SourceSectionHeader>(customHeader);
      expect(header.count, 1);
      expect(find.text('自定源（1）'), findsOneWidget);

      // 两个标题按顺序排列：内置源在前。
      final builtInY = tester.getTopLeft(builtInHeader).dy;
      final customY = tester.getTopLeft(customHeader).dy;
      expect(builtInY, lessThan(customY));
      expect(tester.takeException(), isNull);
    });

    testWidgets('没有自定源时只留一句引导，不画空数量的标题', (tester) async {
      // 先清空再泵：`ComicSource.sources` 可能在别的用例里被加过源，这里要的初始
      // 条件就是「一个自定源都没有」。
      ComicSource.sources.clear();
      await pumpSettingsPage(tester);
      expect(find.text('还没有自定源'), findsOneWidget);
      expect(find.text('自定源（0）'), findsNothing);
      // 内置源标题仍在。
      expect(
          find.byWidgetPredicate(
              (w) => w is SourceSectionHeader && w.label == '内置源'),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Pixiv / Komiic 仍可见时照常画「内置源」标题', (tester) async {
      // R18 关闭时 Pixiv / Komiic 仍然可见（isSourceListed 的既有语义），
      // 所以「内置源」标题必须还在——否则它们的条目会失去归属。
      ComicSourceSettings().writeTo(appdata.settings);
      addCustomSource('自定-能力测试源');
      await pumpSettingsPage(tester);
      expect(
          find.byWidgetPredicate(
              (w) => w is SourceSectionHeader && w.label == '内置源'),
          findsOneWidget);
      expect(find.text('Pixiv'), findsWidgets);
      expect(find.text('Picacg'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('设置页：登录收敛成一行', () {
    testWidgets('自定源展开后只有一行「登录」，不再平铺三种入口', (tester) async {
      installDeclaredCapability(const JsAccountCapability(
        hasLogin: true,
        webviewUrl: 'https://example.com/login',
        cookieFields: ['sid'],
      ));
      addCustomSource('自定-能力测试源');
      await pumpSettingsPage(tester);
      await expand(tester, '自定-能力测试源');

      expect(find.text('登录'), findsOneWidget);
      // 三种入口在设置页上一条都不该出现——它们只属于独立登录页。
      expect(find.text('账号密码登录'), findsNothing);
      expect(find.text('网页登录'), findsNothing);
      expect(find.text('粘贴 Cookie 登录'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('点「登录」进入独立登录页', (tester) async {
      installDeclaredCapability(const JsAccountCapability(
        webviewUrl: 'https://forums.e-hentai.org/login',
        cookieFields: ['ipb_member_id', 'ipb_pass_hash'],
      ));
      addCustomSource('自定-能力测试源');
      await pumpSettingsPage(tester);
      await expand(tester, '自定-能力测试源');

      await tester.tap(find.text('登录'));
      await tester.pumpAndSettle();
      expect(find.byType(JsSourceLoginPage), findsOneWidget);
      expect(find.text('登录 自定-能力测试源'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('内置源展开后仍是「账号管理」一行（零变化）', (tester) async {
      addCustomSource('自定-能力测试源');
      await pumpSettingsPage(tester);
      await expand(tester, 'Picacg');

      expect(find.text('账号管理'), findsOneWidget);
      // 自定源那套「登录」入口没有串到内置源这边：内置源的展开区里没有「登录」
      // 这一行。⚠️ 页面上仍会有一个「登录」——那是自定源自己的（自定源 2026-12-09
      // 起恒展开，见 `_sourceIsCollapsible`），所以这里按标题行范围断言，而不是
      // 断言整页找不到。
      final picacgRow = find
          .ancestor(
            of: find.text('Picacg').last,
            matching: find.byWidgetPredicate(
                (w) => w is ListTile && w.trailing != null),
          )
          .first;
      final picacgTop = tester.getBottomLeft(picacgRow).dy;
      final loginY = tester.getTopLeft(find.text('登录')).dy;
      expect(loginY, greaterThan(picacgTop),
          reason: '「登录」不属于内置源的展开区');
      expect(find.text('账号密码登录'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('独立登录页：源声明什么能力就给什么入口', () {
    testWidgets('只有账密 → 只出现「账号密码登录」', (tester) async {
      installDeclaredCapability(const JsAccountCapability(hasLogin: true));
      final source = addCustomSource('自定-能力测试源');
      await pumpLoginPage(tester, source);

      expect(find.text('账号密码登录'), findsOneWidget);
      expect(find.text('网页登录'), findsNothing);
      expect(find.text('粘贴 Cookie 登录'), findsNothing);
      expect(find.text('账号管理'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('网页 + Cookie、无账密（ehentai 形态）→ 两条入口且没有账密表单',
        (tester) async {
      installDeclaredCapability(const JsAccountCapability(
        webviewUrl: 'https://forums.e-hentai.org/index.php?act=Login&CODE=00',
        cookieFields: ['ipb_member_id', 'ipb_pass_hash', 'igneous', 'star'],
        hasCookieValidate: true,
      ));
      final source = addCustomSource('自定-能力测试源');
      await pumpLoginPage(tester, source);

      expect(find.text('网页登录'), findsOneWidget);
      expect(find.text('粘贴 Cookie 登录'), findsOneWidget);
      expect(find.text('账号密码登录'), findsNothing);
      // 入口副标题把要填的字段名说清楚，用户不必先点进去才知道。
      expect(find.textContaining('ipb_member_id'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('三种都有 → 三条入口都在，顺序为 账密 → 网页 → Cookie',
        (tester) async {
      installDeclaredCapability(const JsAccountCapability(
        hasLogin: true,
        webviewUrl: 'https://example.com/login',
        cookieFields: ['sid'],
      ));
      final source = addCustomSource('自定-能力测试源');
      await pumpLoginPage(tester, source);

      final passwordY = tester.getTopLeft(find.text('账号密码登录')).dy;
      final webviewY = tester.getTopLeft(find.text('网页登录')).dy;
      final cookieY = tester.getTopLeft(find.text('粘贴 Cookie 登录')).dy;
      expect(passwordY, lessThan(webviewY));
      expect(webviewY, lessThan(cookieY));
      expect(tester.takeException(), isNull);
    });

    testWidgets('探测失败（只有保守估计、没登记元信息）→ 降级成「账号管理」',
        (tester) async {
      // 模拟老安装：索引里没有 account 字段 → accountCapabilityFor 会现探；
      // 测试环境没有引擎，探测必然失败，于是拿到 `maybe()`（observed == false）。
      JsSources.index[_jsKey] = JsSourceRecord(
        key: _jsKey,
        name: '能力测试源',
        version: '1.0.0',
        minAppVersion: '0.0.0',
        url: '',
        installedAt: DateTime.utc(2026),
      );
      final source = addCustomSource('自定-能力测试源');
      await pumpLoginPage(tester, source);

      expect(find.text('账号管理'), findsOneWidget);
      // 探测失败时不能凭保守估计画账密表单（那是往用户脸上塞错误的入口）。
      expect(find.text('账号密码登录'), findsNothing);
      expect(find.text('暂时读不到该源的登录方式'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('源明确什么都没声明 → 如实说明，不给任何登录入口', (tester) async {
      installDeclaredCapability(const JsAccountCapability());
      final source = addCustomSource('自定-能力测试源');
      await pumpLoginPage(tester, source);

      expect(find.text('该源没有声明登录方式'), findsOneWidget);
      expect(find.text('账号密码登录'), findsNothing);
      expect(find.text('网页登录'), findsNothing);
      expect(find.text('粘贴 Cookie 登录'), findsNothing);
      expect(find.text('账号管理'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('已登录（源侧 account 有值）→ 显示账号 + 退出登录，不列登录入口',
        (tester) async {
      installDeclaredCapability(const JsAccountCapability(
        hasLogin: true,
        webviewUrl: 'https://example.com/login',
      ));
      JsSources.installStoreForTesting(JsSourceStore(root));
      final source = addCustomSource('自定-能力测试源');
      // 源自己登着（凭据在源侧 .data 的 account 键里），本地镜像没写 token。
      JsSources.dataOf(_jsKey)['account'] = ['user', 'pwd'];
      await pumpLoginPage(tester, source);

      expect(find.text('退出登录'), findsOneWidget);
      expect(find.text('账号密码登录'), findsNothing);
      expect(find.text('网页登录'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('内置源零变化', () {
    testWidgets('Picacg 展开仍是原来的定制面板 + 「账号管理」一行', (tester) async {
      addCustomSource('自定-能力测试源');
      await pumpSettingsPage(tester);
      await expand(tester, 'Picacg');

      expect(find.text('API分流'), findsOneWidget);
      expect(find.text('站点图片品质'), findsOneWidget);
      expect(find.text('立即尝试签到'), findsOneWidget);
      // 内置源仍是那一条「账号管理」（没有被改成按能力拆分的入口）。
      expect(find.text('账号管理'), findsOneWidget);
      // 自定源的按能力入口没有串到内置源这边。
      expect(find.text('账号密码登录'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('内置源不会因为自定源那块而少画或多画源条目', (tester) async {
      await pumpSettingsPage(tester);
      // 四个 R18 内置源 + Pixiv / Komiic 都在。
      for (final name in ['Picacg', 'E-Hentai', '禁漫', 'Nhentai']) {
        expect(find.text(name), findsWidgets);
      }
      expect(tester.takeException(), isNull);
    });
  });
}
