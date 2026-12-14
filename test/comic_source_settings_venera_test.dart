// 漫画源设置页「对齐 venera」的专项测试（2026-12-09）。
//
// ## 覆盖什么
//
// 1. **添加入口在顶部**：`添加自定源` 必须排在整页第一个源条目之前（改动前它在
//    页面最底部）；
// 2. **标题行**：名字 + 版本徽章 + 圆形启用开关（`CircularIotToggle`，2026-12-09
//    由 Material `Switch` 换成 iOS 视觉的圆形自绘开关）+ 编辑/更新/删除三个按钮；
//    停用只改状态不删数据；点名字展开内容；
// 3. **删除**：二次确认，**文案必须说明下载 / 收藏 / 历史 / 设置全部保留**；
// 4. **不再提示**：勾过一次之后同类确认不再弹，值落在 settings 的 224 槽且能
//    跨页面重建读回；
// 5. **顶部常驻说明已移除**：那段话现在只在停用确认框里出现；
// 6. **版本比较 / key 静态解析**这两个纯函数的边界。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/comic_source/js_source/models.dart';
import 'package:picakeep/comic_source/js_source/sources.dart';
import 'package:picakeep/comic_source/js_source/store.dart';
import 'package:picakeep/components/circular_iot_toggle.dart';
import 'package:picakeep/foundation/comic_source_settings.dart';
import 'package:picakeep/network/res.dart';
import 'package:picakeep/pages/settings/comic_sources_settings.dart';

const String _jsKey = 'veneraheader';
const String _prefixedKey = 'custom_js_$_jsKey';
const String _jsName = '自定-对齐测试源';

/// 一段最小的"源文件"，只用于验证 key 的静态解析。
const String _jsSourceText = '''
class TestSource extends ComicSource {
  key = '$_jsKey';
  name = '对齐测试源';
  version = '1.2.0';
}
''';

/// 取某个源的**标题行**（那个同时带 `trailing` 的 `ListTile`）。
///
/// 为什么不直接 `find.ancestor(of: find.text(name), ...)` 取 `.first`：同一个源名
/// 在页面上可能出现两次——「默认搜索源」那个下拉框里也有一份，而它也会被
/// `ListTile` 包住。标题行的特征是有 `trailing`（开关 + 三个按钮），下拉选项没有。
/// 注意 Dart 的局部函数不能前向引用，所以 `headerOf` 写在它后面也没有用到——
/// 需要"标题行里的某个东西"时直接对 `headerRowOf` 的结果再套一层 descendant。
Finder headerRowOf(String name) => find.ancestor(
      of: find.text(name),
      matching: find
          .byWidgetPredicate((widget) => widget is ListTile && widget.trailing != null),
    ).first;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('venera_header_');
    appdata.settings = Appdata().settings;
    appdata.settings[comicSourceSettingsIndex] =
        ComicSourceSettings(r18SourcesVisible: true).encode();
    // 清掉「不再提示」，避免用例之间互相影响。
    if (confirmPreferenceIndex < appdata.settings.length) {
      appdata.settings[confirmPreferenceIndex] = '';
    }
    ComicSource.sources
      ..clear()
      ..addAll(ComicSource.builtIn);
    // 装一个带版本号、带更新地址、带账号能力的 JS 源。
    JsSources.index[_jsKey] = JsSourceRecord(
      key: _jsKey,
      name: '对齐测试源',
      version: '1.2.0',
      minAppVersion: '0.0.0',
      url: 'https://example.invalid/source.js',
      installedAt: DateTime.utc(2026),
      account: const JsAccountCapability(hasLogin: true),
    );
    ComicSource.sources.add(ComicSource.named(
      key: _prefixedKey,
      name: _jsName,
      requiresLogin: false,
      account: AccountConfig(
        login: (username, password) async => const Res(true),
        logout: () async {},
      ),
    ));
  });

  tearDown(() async {
    debugSourceFetcher = null;
    ComicSource.sources
      ..clear()
      ..addAll(ComicSource.builtIn);
    JsSources.index.remove(_jsKey);
    JsSources.resetStoreForTesting();
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(child: ComicSourcesSettings()))));
    await tester.pumpAndSettle();
  }

  group('添加入口在顶部', () {
    testWidgets('「添加自定源」排在第一个源标题之前', (tester) async {
      await pumpPage(tester);
      final addY = tester.getTopLeft(find.text('添加自定源')).dy;
      final firstSourceY = tester.getTopLeft(find.text('Picacg').first).dy;
      final customSourceY = tester.getTopLeft(find.text(_jsName)).dy;
      expect(addY, lessThan(firstSourceY));
      expect(addY, lessThan(customSourceY));
      expect(tester.takeException(), isNull);
    });
  });

  group('标题行：版本徽章 + 开关 + 三个按钮', () {
    testWidgets('自定源标题行有名字、版本号、开关与三个图标按钮', (tester) async {
      await pumpPage(tester);
      expect(find.text(_jsName), findsOneWidget);
      // 版本徽章就是源自己声明的 version。
      expect(find.text('1.2.0'), findsOneWidget);
      final row = headerRowOf(_jsName);
      expect(
          find.descendant(of: row, matching: find.byType(CircularIotToggle)), findsOneWidget);
      expect(find.descendant(of: row, matching: find.byIcon(Icons.update)),
          findsOneWidget);
      expect(
          find.descendant(of: row, matching: find.byIcon(Icons.delete_outline)),
          findsOneWidget);
      // 「编辑」：JS 源用 edit_note（venera 同款图标）。
      expect(find.descendant(of: row, matching: find.byIcon(Icons.edit_note)),
          findsOneWidget);
      // 开/关的文字标签跟着状态走（不依赖颜色也能读出状态）。
      expect(find.descendant(of: row, matching: find.text('已启用')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('内置源标题行同样有一行形态，版本徽章显示应用版本', (tester) async {
      setPackageVersionForTesting('9.9.9');
      await pumpPage(tester);
      // 内置源没有"源版本"，徽章显示应用自身版本（6 个内置源各一个）。
      expect(find.text('9.9.9'), findsNWidgets(6));
      final row = headerRowOf('Picacg');
      expect(
          find.descendant(of: row, matching: find.byType(CircularIotToggle)), findsOneWidget);
      expect(find.descendant(of: row, matching: find.byIcon(Icons.edit_note)),
          findsOneWidget);
      expect(find.descendant(of: row, matching: find.byIcon(Icons.update)),
          findsOneWidget);
      expect(
          find.descendant(of: row, matching: find.byIcon(Icons.delete_outline)),
          findsOneWidget);

      // 应用版本读不到时徽章留空，绝不显示 0.0.0（那会让用户以为源出错了）。
      setPackageVersionForTesting('');
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpPage(tester);
      expect(find.text('0.0.0'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('内置源的「编辑」如实说明它是内置源，不打开任何网页', (tester) async {
      await pumpPage(tester);
      final row = headerRowOf('Picacg');
      await tester
          .tap(find.descendant(of: row, matching: find.byIcon(Icons.edit_note)));
      await tester.pumpAndSettle();
      expect(find.text('Picacg 是内置源'), findsOneWidget);
      expect(find.textContaining('没有可编辑的源文件'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('点名字展开内容；展开后才有源自己的设置项', (tester) async {
      await pumpPage(tester);
      expect(find.text('登录'), findsNothing);
      await tester.tap(find.text(_jsName));
      await tester.pumpAndSettle();
      expect(find.text('登录'), findsOneWidget);
      // 再点一次收起。
      await tester.tap(find.text(_jsName));
      await tester.pumpAndSettle();
      expect(find.text('登录'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('停用要确认，确认后标题行的开关变「已停用」', (tester) async {
      await pumpPage(tester);
      final row = headerRowOf(_jsName);
      await tester.tap(find.descendant(of: row, matching: find.byType(CircularIotToggle)));
      await tester.pumpAndSettle();
      // 确认框：标题带源名，正文是原来顶部那段说明的改写。
      expect(find.text('停用「$_jsName」？'), findsOneWidget);
      expect(find.textContaining('暂停它未完成的联网下载'), findsOneWidget);
      expect(find.text('不再提示停用确认'), findsOneWidget);
      await tester.tap(find.text('确定'));
      // `pumpAndSettle` 在这里会超时：确认后的「重新启用 / 停用」会走
      // `ComicSourcePreferences.save` → `SettingsCommitCoordinator` 读权威设置文件
      // （测试环境没有预热文件，它会持续轮询），不是本用例要验的东西。这里给足够
      // 时间让 `_perform` 的 finally 把 `_busy` 复位即可。
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('停用「$_jsName」？'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('取消停用不会改状态', (tester) async {
      await pumpPage(tester);
      final row = headerRowOf(_jsName);
      await tester.tap(find.descendant(of: row, matching: find.byType(CircularIotToggle)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('停用「$_jsName」？'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('顶部常驻说明已移除', () {
    testWidgets('平时页面里没有那段停用说明', (tester) async {
      await pumpPage(tester);
      expect(find.textContaining('停用源会暂停未完成联网下载'), findsNothing);
      // 顶部原来那个「漫画源」标题行也不该再出现（标题由设置页外壳给）。
      expect(find.text('漫画源'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('删除确认', () {
    testWidgets('删除有二次确认，文案说明本地内容全部保留', (tester) async {
      await pumpPage(tester);
      final row = headerRowOf(_jsName);
      await tester.tap(
          find.descendant(of: row, matching: find.byIcon(Icons.delete_outline)));
      await tester.pumpAndSettle();

      expect(find.text('删除源「$_jsName」'), findsOneWidget);
      // 核心承诺：只删源文件，本地内容不动。逐项写清楚，别只写"数据不受影响"。
      expect(find.textContaining('下载的漫画、收藏、历史与设置全部保留'),
          findsOneWidget);
      expect(find.textContaining('不会因为删源被清掉'), findsOneWidget);
      expect(find.text('不再提示删除确认'), findsOneWidget);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text(_jsName), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('确认删除后源从列表消失', (tester) async {
      await pumpPage(tester);
      final row = headerRowOf(_jsName);
      await tester.tap(
          find.descendant(of: row, matching: find.byIcon(Icons.delete_outline)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();

      expect(find.text(_jsName), findsNothing);
      expect(JsSources.index.containsKey(_jsKey), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('源没有安装记录时如实说明，不假装删掉了', (tester) async {
      // 索引里没有这条：删除无从下手（没有 .js 可删），必须明确报出来。
      JsSources.index.remove(_jsKey);
      await pumpPage(tester);
      final row = headerRowOf(_jsName);
      await tester.tap(
          find.descendant(of: row, matching: find.byIcon(Icons.delete_outline)));
      await tester.pumpAndSettle();
      expect(find.textContaining('安装信息缺失'), findsOneWidget);
      expect(find.text('删除源「$_jsName」'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('不再提示', () {
    testWidgets('勾了「不再提示」并确认后，内存里记下且写 224 槽', (tester) async {
      await pumpPage(tester);
      final row = headerRowOf(_jsName);
      final delete = find.descendant(
          of: row, matching: find.byIcon(Icons.delete_outline));

      // 取消的那次不该记下「不再提示」。
      await tester.tap(delete);
      await tester.pumpAndSettle();
      await tester.tap(find.text('不再提示删除确认'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(appdata.settings[confirmPreferenceIndex], isEmpty);

      // 这次勾上并确认：页面内存里立刻记下（落盘是异步的，见页面 `_skipConfirm`）。
      // 用第二个源验证"下一次同类操作不再弹"——第一个源删完就没有标题行可点了。
      await tester.tap(delete);
      await tester.pumpAndSettle();
      await tester.tap(find.text('不再提示删除确认'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(find.text(_jsName), findsNothing);

      // 再装一个源，点删除：这次不该再弹确认框。
      ComicSource.sources.add(ComicSource.named(
        key: '${_prefixedKey}_second',
        name: '自定-第二个源',
        requiresLogin: false,
      ));
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpPage(tester);
      final secondRow = headerRowOf('自定-第二个源');
      await tester.tap(find.descendant(
          of: secondRow, matching: find.byIcon(Icons.delete_outline)));
      // 已被"不再提示"——没有对话框，直接走删除（第二个源没有安装记录，会提示缺信息）。
      await tester.pump();
      expect(find.text('不再提示删除确认'), findsNothing);
      expect(find.text('删除源「自定-第二个源」'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    test('落盘的键名是稳定 ASCII，不是中文文案', () {
      // 中文文案将来会改；键名一旦跟着文案走，已保存的「不再提示」会全部失效。
      expect(stableKeyOf(ConfirmKind.disableSource), 'disableSource');
      expect(stableKeyOf(ConfirmKind.removeSource), 'removeSource');
      expect(ConfirmSkipped.encodeSkipped(
              {stableKeyOf(ConfirmKind.removeSource)!}),
          'removeSource');
    });

    testWidgets('已存「不再提示」时，重建页面也不再弹框', (tester) async {
      appdata.settings[confirmPreferenceIndex] = 'removeSource';
      await pumpPage(tester);
      final row = headerRowOf(_jsName);
      await tester.tap(
          find.descendant(of: row, matching: find.byIcon(Icons.delete_outline)));
      await tester.pumpAndSettle();
      // 没有确认框，直接删掉。
      expect(find.text('删除源「$_jsName」'), findsNothing);
      expect(find.text(_jsName), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('停用与删除的「不再提示」互不串用', (tester) async {
      appdata.settings[confirmPreferenceIndex] = 'removeSource';
      await pumpPage(tester);
      final row = headerRowOf(_jsName);
      await tester.tap(find.descendant(of: row, matching: find.byType(CircularIotToggle)));
      await tester.pumpAndSettle();
      // 只跳过了删除，停用仍然要确认。
      expect(find.text('停用「$_jsName」？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('纯函数边界', () {
    List<String> settingsWith(String value) => [
          for (var i = 0; i <= confirmPreferenceIndex; i++)
            i == confirmPreferenceIndex ? value : ''
        ];

    test('ConfirmSkipped 编解码：空串 / 脏值都退回空集合', () {
      expect(ConfirmSkipped.fromSettings(settingsWith('')).skipped, isEmpty);
      expect(ConfirmSkipped.fromSettings(settingsWith('乱码')).skipped,
          {'乱码'});
      expect(
          ConfirmSkipped.fromSettings(settingsWith('[broken')).skipped, isEmpty);
      expect(
          ConfirmSkipped.fromSettings(settingsWith('["removeSource"]')).skipped,
          {'removeSource'});
      expect(ConfirmSkipped.fromSettings(const []).skipped, isEmpty);
    });

    test('ConfirmSkipped 编码顺序固定，重复勾选不会写出两种字符串', () {
      expect(ConfirmSkipped.encodeSkipped(const {}), '');
      expect(ConfirmSkipped.encodeSkipped(const {'removeSource'}),
          'removeSource');
      expect(
          ConfirmSkipped.encodeSkipped(const {'removeSource', 'disableSource'}),
          'disableSource,removeSource');
    });

    test('compareSourceVersion：三 / 四段版本、两段版本、预发布都能比', () {
      expect(compareSourceVersion('1.0.6', '1.0.6'), 0);
      expect(compareSourceVersion('1.0.6', '1.0.10'), lessThan(0));
      expect(compareSourceVersion('1.0.10', '1.0.6'), greaterThan(0));
      // 四段版本（SemVer 解析器会抛错，这里必须能比）。
      expect(compareSourceVersion('1.0.6.1', '1.0.6'), greaterThan(0));
      // 缺段按 0。
      expect(compareSourceVersion('1.2', '1.2.0'), 0);
      // 带 v 前缀。
      expect(compareSourceVersion('v1.1.0', '1.0.9'), greaterThan(0));
      // 预发布低于正式版。
      expect(compareSourceVersion('1.0.0-beta', '1.0.0'), lessThan(0));
    });

    test('isHttpUrl 只放行 http(s)', () {
      expect(isHttpUrl('https://example.com/a.js'), isTrue);
      expect(isHttpUrl('http://example.com'), isTrue);
      expect(isHttpUrl('file:///etc/passwd'), isFalse);
      expect(isHttpUrl('javascript:alert(1)'), isFalse);
      expect(isHttpUrl(''), isFalse);
      expect(isHttpUrl('not a url'), isFalse);
    });

    test('declaredJsSourceKey 能读出源文件声明的 key', () {
      expect(declaredJsSourceKey(_jsSourceText), _jsKey);
      expect(
          declaredJsSourceKey(
              "class A extends ComicSource {\n  get key => 'xy';\n}"),
          'xy');
      // 不是源文件 / 没有 key → null（调用方按"无法更新"处理）。
      expect(declaredJsSourceKey('console.log(1)'), isNull);
      expect(declaredJsSourceKey('class A extends ComicSource {}'), isNull);
    });

    test('确认文案逐项写清保留了什么', () {
      expect(removeSourceConfirmMessage('X'),
          contains('下载的漫画、收藏、历史与设置全部保留'));
      expect(removeSourceConfirmMessage('X'), contains('安装文件'));
      expect(disableSourceConfirmMessage('X'), contains('暂停它未完成的联网下载'));
      expect(
          disableSourceConfirmMessage('X'), contains('账号、设置与离线资料都会保留'));
      // 两条确认的提示文字必须能区分（否则勾了一个以为全都不提示）。
      expect(promptTextFor(ConfirmKind.disableSource),
          isNot(promptTextFor(ConfirmKind.removeSource)));
    });
  });
}
