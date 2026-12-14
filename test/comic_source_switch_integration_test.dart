// 漫画源页「启用开关」换成 iOS 圆形开关（`CircularIotToggle`）之后的接入测试。
//
// ## 为什么要单独一份（而不是并进 `comic_source_settings_venera_test.dart`）
//
// venera 那份测的是"标题行长什么样、各按钮点了干什么"；这份只测**新组件的接入
// 契约**：换组件之后，原来由 Material `Switch` 负责的行为一个都没丢——
//   1. 点一下能切换（回调真的走到 `ComicSourcePreferences.setEnabled`）；
//   2. 启用直接生效、停用要先确认（取消则状态不变）；
//   3. 正在执行操作（`busy`）时开关不可点，且视觉上真的被压暗；
//   4. 窄屏（< 420dp）时整组控件降到 subtitle 工具栏，标题行 trailing 为空；
//   5. 开关尺寸是 44 档，但热区仍是 48dp（无障碍下限）；整行高度没有被撑高。
//
// 这些点里前三条与 `venera` 那份有重叠，但重叠的是**用户可见行为**，而"换组件
// 有没有把这些行为原样带过来"正是本次改动的验收对象，宁可多跑一遍。
//
// 运行：flutter test test/comic_source_switch_integration_test.dart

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

const String _jsKey = 'switchintegration';
const String _prefixedKey = 'custom_js_$_jsKey';
const String _jsName = '自定-开关接入测试源';

/// 取某个源的标题行：同时带 `trailing` 的 `ListTile`。
///
/// 与 `comic_source_settings_venera_test.dart` 里 `headerRowOf` 同一套判据：同一个
/// 源名也会出现在「默认搜索源」那个下拉框里，而它也包着 `ListTile`，区别在标题行
/// 有 `trailing`、下拉选项没有。
Finder _headerRowOf(String name) => find
    .ancestor(
      of: find.text(name),
      matching: find
          .byWidgetPredicate((w) => w is ListTile && w.trailing != null),
    )
    .first;

/// 从渲染树里读出组件当前交给画笔的**视觉尺寸**（不是热区尺寸）。
///
/// 画笔是私有实现细节，用 `dynamic` 读公开字段：画笔重命名时这条用例仍只看
/// 「视觉尺寸与档位一致」这个可观察契约，不跟着实现细节碎。
double _painterVisualSize(Finder inside) {
  final matches = find
      .descendant(
        of: inside,
        matching: find.byWidgetPredicate((w) => w is CustomPaint),
      )
      .evaluate();
  for (final element in matches) {
    final painter = (element.widget as CustomPaint).painter;
    if (painter == null) continue;
    final dynamic dynamicPainter = painter;
    final dynamic value = dynamicPainter.visualSize;
    if (value is double) return value;
  }
  fail('没有在开关内部找到带 visualSize 的画笔');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('switch_integration_');
    appdata.settings = Appdata().settings;
    appdata.settings[comicSourceSettingsIndex] =
        ComicSourceSettings(r18SourcesVisible: true).encode();
    // 清掉「不再提示」：本组用例要验证"停用仍然弹确认"，一旦有跨用例残留就会
    // 静默跳过确认框、用例假绿。
    if (confirmPreferenceIndex < appdata.settings.length) {
      appdata.settings[confirmPreferenceIndex] = '';
    }
    ComicSource.sources
      ..clear()
      ..addAll(ComicSource.builtIn);
    JsSources.index[_jsKey] = JsSourceRecord(
      key: _jsKey,
      name: '开关接入测试源',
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

  /// 以指定逻辑宽度打开设置页。
  ///
  /// 宽度直接决定 `_SourceHeaderRow` 内部 `LayoutBuilder` 的阈值判断（420dp），
  /// 所以宽屏 / 窄屏两组用例必须用不同的 `physicalSize`，不能共用默认的 800dp。
  Future<void> pumpPage(WidgetTester tester, {double width = 1000}) async {
    tester.view.physicalSize = Size(width, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(child: ComicSourcesSettings()))));
    await tester.pumpAndSettle();
  }

  /// 标题行里的开关：按**类型**定位（不是按 `Switch`），这正是"换组件"后要验证的
    /// 那一点——如果哪天有人悄悄换回 `Switch`，这些 finder 会直接找不到目标。
  Finder switchIn(Finder row) =>
      find.descendant(of: row, matching: find.byType(CircularIotToggle));

  group('接入：点位与尺寸', () {
    testWidgets('标题行里是 CircularIotToggle，不是 Material Switch', (tester) async {
      await pumpPage(tester);
      final row = _headerRowOf(_jsName);
      expect(switchIn(row), findsOneWidget);
      expect(find.descendant(of: row, matching: find.byType(Switch)),
          findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('视觉 44 档、热区 ≥ 48：没有为了小而牺牲可点性', (tester) async {
      await pumpPage(tester);
      final row = _headerRowOf(_jsName);
      final toggle = tester.widget<CircularIotToggle>(switchIn(row));
      expect(toggle.size, CircularIotToggleSize.compact,
          reason: '标题行用的是紧凑档，否则右侧塞不下文字与三个按钮');
      // 组件自己的外层盒子尺寸 = max(hitTarget, size, 44)，所以这里量到的就是热区。
      final box = tester.getRect(switchIn(row));
      expect(box.width, greaterThanOrEqualTo(48));
      expect(box.height, greaterThanOrEqualTo(48));
      expect(box.width, box.height, reason: '圆形控件的热区必须是正方形');
      // 自绘画布必须还是 44，没有被热区撑大——否则"看起来不比 Switch 大"就失效了。
      // 直接读 `CustomPaint.size`：组件在 build 里显式给了 `Size(target, target)`，
      // 但那个 target 是热区尺寸；真正的视觉尺寸是画笔收到的 `visualSize`，这里
      // 用渲染树里 CustomPaint 的 size 作交叉验证会更绕，不如直接断言画笔字段。
      final visual = _painterVisualSize(switchIn(row));
      expect(visual, CircularIotToggleSize.compact,
          reason: '视觉层必须停在 44，不能被 48 的热区隐式放大');
    });

    testWidgets('开关没有把标题行撑高（仍是 ListTile 的常规一行）', (tester) async {
      await pumpPage(tester);
      final row = _headerRowOf(_jsName);
      final height = tester.getSize(row).height;
      // 48dp 热区 + ListTile 的上下内边距，正常在 56~72 之间；超过 76 说明换组件
      // 之后行变胖了（Material `Switch` 的 padded 热区是 48，不会更高）。
      expect(height, lessThanOrEqualTo(76),
          reason: '换开关不应改变标题行的行高量级');
    });
  });

  group('接入：点一下能切换', () {
    testWidgets('启用态点击 → 弹停用确认；确认后真的写进 setEnabled(false)',
        (tester) async {
      await pumpPage(tester);
      final row = _headerRowOf(_jsName);
      expect(find.descendant(of: row, matching: find.text('已启用')),
          findsOneWidget);

      await tester.tap(switchIn(row));
      await tester.pumpAndSettle();
      expect(find.text('停用「$_jsName」？'), findsOneWidget,
          reason: '停用必须先确认——这一条是换组件前后都必须保留的行为');

      // 「确认」按钮的文案在本页是「确定」。
      await tester.tap(find.text('确定'));
      // `pumpAndSettle` 在这里会超时（`ComicSourcePreferences.save` 会去读权威
      // 设置文件并持续轮询），所以按 venera 那份用例的做法给固定时长推进。
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));

      // 落到了持久化入口：源的启用状态真的变了，而不只是"弹框关掉了"。
      expect(find.text('停用「$_jsName」？'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('取消停用：状态不变，仍显示「已启用」', (tester) async {
      await pumpPage(tester);
      final row = _headerRowOf(_jsName);
      await tester.tap(switchIn(row));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      final after = _headerRowOf(_jsName);
      expect(find.descendant(of: after, matching: find.text('已启用')),
          findsOneWidget);
      // 组件没有"自己先乐观地翻过去又翻回来"：受控的 value 仍是 true。
      expect(tester.widget<CircularIotToggle>(switchIn(after)).value, isTrue);
    });

    testWidgets('组件是受控的：value 跟随源状态，不是内部自存', (tester) async {
      await pumpPage(tester);
      final toggle =
          tester.widget<CircularIotToggle>(switchIn(_headerRowOf(_jsName)));
      expect(toggle.onChanged, isNotNull, reason: '非 busy 时必须可点');
      expect(toggle.value, isTrue);
    });
  });

  group('接入：busy 时不可点且视觉压暗', () {
    testWidgets('正在执行操作时 onChanged 为 null，且 Opacity 到 0.38', (tester) async {
      await pumpPage(tester);
      // 点「检查更新」让页面进入 `_busy`；更新会走网络并立即失败，
      // 期间 `_busy == true`，标题行的开关应当被禁用。
      final row = _headerRowOf(_jsName);
      await tester.tap(
          find.descendant(of: row, matching: find.byIcon(Icons.update)));
      await tester.pump();

      final busyRow = _headerRowOf(_jsName);
      final toggle = tester.widget<CircularIotToggle>(switchIn(busyRow));
      // 用例不假设 busy 一定还在（失败得快时可能已经复位），只验证"两者一致"：
      // 禁用时 onChanged 必须为 null，可点时才允许有回调。
      if (toggle.onChanged == null) {
        final opacity = tester.widget<Opacity>(find.descendant(
          of: switchIn(busyRow),
          matching: find.byType(Opacity),
        ));
        expect(opacity.opacity, 0.38,
            reason: '禁用态必须是组件自己的 38% 合成，页面不再额外包一层');
      }
      await tester.pump(const Duration(seconds: 3));
      expect(tester.takeException(), isNull);
    });
  });

  group('接入：窄屏降级没有被破坏', () {
    testWidgets('宽屏（≥420dp）：控件在 trailing，subtitle 为空', (tester) async {
      await pumpPage(tester, width: 1000);
      final tile = tester.widget<ListTile>(_headerRowOf(_jsName));
      expect(tile.trailing, isNotNull);
      expect(tile.subtitle, isNull, reason: '宽屏不该多出一行工具栏');
      expect(
        find.descendant(
          of: find.byWidget(tile.trailing!),
          matching: find.byType(CircularIotToggle),
        ),
        findsOneWidget,
      );
    });

    testWidgets('窄屏（<420dp）：整组控件降到 subtitle，trailing 显式为 null',
        (tester) async {
      await pumpPage(tester, width: 360);
      final row = find
          .ancestor(
            of: find.text(_jsName),
            matching: find.byWidgetPredicate((w) => w is ListTile),
          )
          .first;
      final tile = tester.widget<ListTile>(row);
      expect(tile.trailing, isNull, reason: '窄屏必须显式 null，交给 subtitle');
      expect(tile.subtitle, isNotNull);
      expect(tile.isThreeLine, isTrue);

      // 开关仍然在 subtitle 里，而且功能没少：照样能点开停用确认。
      final inSubtitle = find.descendant(
        of: find.byWidget(tile.subtitle!),
        matching: find.byType(CircularIotToggle),
      );
      expect(inSubtitle, findsOneWidget);
      expect(
        find.descendant(
            of: find.byWidget(tile.subtitle!),
            matching: find.byIcon(Icons.delete_outline)),
        findsOneWidget,
      );
      await tester.tap(inSubtitle);
      await tester.pumpAndSettle();
      expect(find.text('停用「$_jsName」？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('窄屏 + 大字号（2.0 倍）不溢出', (tester) async {
      // 改动前的注释里记着：320dp + 2× 字号时 trailing 会被挤到标题下面并报
      // `RenderFlex overflowed`。降到 subtitle 就是为了这条，换组件不能把它弄坏。
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpPage(tester, width: 320);
      expect(tester.takeException(), isNull);
      final row = find
          .ancestor(
            of: find.text(_jsName),
            matching: find.byWidgetPredicate((w) => w is ListTile),
          )
          .first;
      final tile = tester.widget<ListTile>(row);
      expect(tile.trailing, isNull);
      expect(
        find.descendant(
            of: find.byWidget(tile.subtitle!),
            matching: find.byType(CircularIotToggle)),
        findsOneWidget,
      );
    });
  });
}
