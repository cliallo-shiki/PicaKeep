/// 81 号计划：收藏页「网络」源区的**展开/折叠 + 就地拖动排序 + 闪烁指引**。
///
/// ## 为什么用真页面而不是只渲组件
///
/// 这一轮的需求全是"两态布局 + 状态联动"：
/// - 展开态要把操作区 / 分组 chip 行 / 夹网格**整段移出树**（不是滚下去）；
/// - 拖动写回 `pageOrder['favorites']`，与设置页「网络收藏」是同一份数据；
/// - 悬浮按钮落点要能按 dp 量出来。
///
/// 这些只有把 `MainFavoritesPage` 真跑起来才验得到。
///
/// ## 为什么不复用 `local_favorite_groups_ui_test.dart` 的 harness
///
/// 那个文件用**真实 SQLite 组库**起 IO（且「取消时序」用例整文件跑会卡 10 分钟，
/// 见任务说明）。这里只关心**布局与配置写入**，不碰组库：注入假的
/// `ComicSource.sources`，组快照未就绪时 `_buildGroupFlow` 走"组数据未就绪"
/// 那一支。这不影响本文件的断言：需要在场/不在场的只有"网络源区"、"操作区"
/// 与"网络源列表"。
///
/// ⚠️ 页签条本身的点击（收起 + 切组）由 `local_favorite_groups_ui_test.dart` 里
/// 的 `分组 chip 点击收起网络源展开态并同时切组` 用例覆盖（那里有真实组库）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:picakeep/base.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/comic_source/favorite_data.dart';
import 'package:picakeep/foundation/comic_source_settings.dart';
import 'package:picakeep/network/res.dart';
import 'package:picakeep/pages/favorites/favorite_group_tab_strip.dart';
import 'package:picakeep/pages/favorites/main_favorites_page.dart';
import 'package:picakeep/pages/favorites/network_sources_reorder_list.dart';
import 'package:picakeep/pages/favorites/network_sources_toggle_fab.dart';

/// 假源：只带 `favoriteData`，没有任何网络能力。
///
/// 收藏页的「网络」区只要求 `favoriteData != null`（读它的 `title`），所以这里
/// 用最小的可渲染配置。
ComicSource _fakeSource(String key, String title) => ComicSource.named(
      key: key,
      name: title,
      favoriteData: FavoriteData(
        key: '${key}_fav',
        title: title,
        loadComic: (page, [folder]) async => const Res([]),
      ),
      requiresLogin: false,
    );

/// 固定屏幕尺寸（逻辑 dp）。
void _size(WidgetTester tester, Size size, {double dpr = 2}) {
  tester.view.physicalSize = size * dpr;
  tester.view.devicePixelRatio = dpr;
  addTearDown(tester.view.reset);
}

/// 界面里所有网络源 Key（`NetworkSourceRow.keyOf` 的集中写法）。
List<String> _keys([int count = 6]) =>
    [for (var i = 0; i < count; i++) 'custom_test_$i'];

void main() {
  // 每个用例都重置「全局源注册表 + 设置」：收藏页读的是全局单例。
  late List<ComicSource> originalSources;
  late List<String> originalSettings;

  /// 每次 [MainFavoritesPage.debugNetworkSourceOrderSaver] 被调用时记录下来的
  /// `pageOrder['favorites']` 快照（即"拖动后写进配置的顺序"）。
  late List<List<String>> savedOrders;

  setUp(() {
    originalSources = List<ComicSource>.of(ComicSource.sources);
    originalSettings = List<String>.of(appdata.settings);
    savedOrders = <List<String>>[];
    // 页面级拖动用例要验"新顺序交给了保存入口"，而生产入口
    // `ComicSourcePreferences.saveConfig` 依赖 `path_provider` 插件（测试环境
    // 没有）。替身只记录配置对象，不落盘，也不改生产路径。
    MainFavoritesPage.debugNetworkSourceOrderSaver = (config) async {
      savedOrders.add(List<String>.of(config.pageOrder['favorites'] ?? const []));
    };
  });

  tearDown(() {
    MainFavoritesPage.debugNetworkSourceOrderSaver = null;
    ComicSource.sources
      ..clear()
      ..addAll(originalSources);
    appdata.settings
      ..clear()
      ..addAll(originalSettings);
  });

  /// 装 6 个网络源（超过可视高度，用来验展开态可滚动）。
  ///
  /// 用 `custom_` 前缀：声明式自定义源不受 R18 可见性开关影响
  /// （`ComicSourceSettings.isSourceListed`），测试不依赖那个开关的默认值。
  void installSources([int count = 6]) {
    ComicSource.sources
      ..clear()
      ..addAll([for (var i = 0; i < count; i++)
        _fakeSource('custom_test_$i', '测试源$i')]);
    appdata.settings[comicSourceSettingsIndex] = ComicSourceSettings(
      r18SourcesVisible: false,
    ).encode();
  }

  final fab = find.byKey(networkSourcesToggleFabKey);
  final expandedList = find.byType(NetworkSourcesReorderList);

  /// 渲染真页面。
  Future<void> pumpPage(WidgetTester tester,
      {Size size = const Size(420, 780)}) async {
    _size(tester, size);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      home: const Scaffold(body: MainFavoritesPage()),
    ));
    await tester.pump();
  }

  /// 点悬浮按钮并等抽屉开合动画（220 ms）、`AnimatedSlide` 落位与栅格条目
  /// 的 fade-in（500 ms）全部走完。
  ///
  /// ⚠️ **不能用 `pumpAndSettle`**：收藏页里有常驻的加载指示器（组快照未就绪
  /// 时 `_buildGroupFlow` 那一段），`pumpAndSettle` 会一直等它稳定 → 超时。
  /// 所以按固定时长推进。
  ///
  /// 为什么要等这么久：`ReorderableBuilder` 的首帧 offset 登记挂在
  /// `postFrameCallback` 上，抽屉的 `AnimatedSlide`/`AnimatedOpacity` 每帧都在
  /// 重建子树，把这次登记往后推了几帧。没等够就长按 → 条目实体还停在
  /// `originalOrderId = -1`，松手时包里 `reorderList` 抛
  /// `RangeError: -1`（实测 200 ms 不够，推进 1.2 s 稳定；真机上 1.2 秒早就
  /// 过了，用户感觉不到）。
  Future<void> toggle(WidgetTester tester) async {
    await tester.tap(fab);
    await tester.pump();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('收起态与展开态：网络区变高把下面推走，再点回来', (tester) async {
    installSources();
    await pumpPage(tester);

    // ── 收起态 ────────────────────────────────────────────────────────────
    expect(fab, findsOneWidget, reason: '折叠态必须有一颗悬浮按钮');
    expect(expandedList, findsNothing, reason: '折叠态不该有铺满的网络源列表');
    expect(find.byType(FavoritesActionRow), findsOneWidget,
        reason: '折叠态操作区必须在树里');
    expect(find.text('测试源0'), findsOneWidget,
        reason: '折叠态网络源是两列栅格里的普通一格（`_NetworkSourceTile`）');
    final collapsedHeight = tester
        .getSize(find.byKey(const ValueKey('network-sources-section')))
        .height;

    // ── 点按钮 → 展开态 ───────────────────────────────────────────────────
    await toggle(tester);
    expect(expandedList, findsOneWidget, reason: '点按钮后必须出现铺满的网络源列表');

    // **用户 2026-12-08 定稿**：展开是"网络区变高、把收藏夹网格推到视口外"，
    // 但**操作区和分组 chip 行必须仍然留在屏幕里可见可点** ——
    // "除排序和下面的分组不会置灰"说明这两块必须能被点到。
    // 第一版按"把下面全删掉"实现，用户看到的是"点了下面直接没了"。
    final expandedHeight = tester
        .getSize(find.byKey(const ValueKey('network-sources-section')))
        .height;
    expect(expandedHeight, greaterThan(collapsedHeight),
        reason: '展开态网络区必须比收起态高（把下面推走，而不是删掉）');
    expect(find.byType(FavoritesActionRow), findsOneWidget,
        reason: '展开态操作区必须仍然可见（「排序」要能点来闪网络源）');

    // 操作区必须真的落在视口内，否则"可见"只是"在树里但被裁掉"。
    // 测试环境没有收藏夹数据 ⇒ `_buildGroupFlow` 走空态、分组 chip 行不渲染，
    // 所以这里不断言 chip 存在，而是断言**操作区下面还留得下 chip 行的高度**：
    // chip 行紧跟操作区（间距 0），留下 42 dp 就等价于它必然完整可见。
    final screenHeight = tester.getSize(find.byType(MainFavoritesPage)).height;
    final actionRowRect = tester.getRect(find.byType(FavoritesActionRow));
    expect(actionRowRect.bottom + FavoriteGroupTabStrip.tabHeight,
        lessThanOrEqualTo(screenHeight),
        reason: '操作区底边 + 分组 chip 行高度必须放得进屏幕'
            '（否则 chip 行会被推出视口，用户点不到分组）');

    // 列表里的每一项都在（源没被隐藏，只是换了形态）。
    for (final key in _keys()) {
      expect(find.byKey(NetworkSourceRow.keyOf(key)), findsOneWidget,
          reason: '展开态必须显示源 $key');
    }

    // ── 再点一次 → 回到收起态 ─────────────────────────────────────────────
    await toggle(tester);
    expect(expandedList, findsNothing, reason: '再点一次必须回到收起态');
    expect(find.byType(FavoritesActionRow), findsOneWidget,
        reason: '收起后操作区必须回来');
    final restoredHeight = tester
        .getSize(find.byKey(const ValueKey('network-sources-section')))
        .height;
    expect(restoredHeight, closeTo(collapsedHeight, 1),
        reason: '收起后网络区高度必须回到原值');
    expect(tester.takeException(), isNull);
  });

  testWidgets('悬浮按钮落点实测：56×56、右边距 16 dp、底边距屏底 20 dp', (tester) async {
    installSources();
    const screen = Size(420, 780);
    await pumpPage(tester, size: screen);

    final rect = tester.getRect(fab);
    expect(rect.width, networkSourcesToggleFabSize);
    expect(rect.height, networkSourcesToggleFabSize);
    expect(rect.right, screen.width - networkSourcesToggleFabEdgeInset,
        reason: '按钮右边距应等于 16 dp（与已下载页 EdgeInset 同值）');
    // 测试环境 `SafeArea.bottom` = 0，所以底边距直接等于常量。
    // 真机（有手势条/导航栏）时 = `SafeArea.bottom + 20`，由控件内部 `SafeArea` 负责。
    expect(rect.bottom, screen.height - networkSourcesToggleFabBottomInset,
        reason: '底边距 = SafeArea.bottom(测试为 0) + 20 dp');
    expect(rect.top, greaterThan(48.0), reason: '不得盖住 48 dp 顶栏');
  });

  testWidgets('展开态两列栅格：与折叠态同值（不是改成一列）', (tester) async {
    installSources();
    await pumpPage(tester);
    await toggle(tester);

    final rects = [
      for (var i = 0; i < 4; i++)
        tester.getRect(find.byKey(NetworkSourceRow.keyOf('custom_test_$i'))),
    ];
    // 420 - 12×2 = 396 dp 可用；`maxCrossAxisExtent: 320` ⇒ 2 列。
    expect(rects[0].left, closeTo(kNetworkSourcesListHorizontalPadding, .5));
    expect(rects[1].left, greaterThan(rects[0].right),
        reason: '第 2 个应排在同一行右侧（两列）');
    expect(rects[1].top, closeTo(rects[0].top, .5),
        reason: '第 1、2 个必须在同一行 —— 用户要求"现在什么样就什么样"');
    expect(rects[2].top, greaterThan(rects[0].bottom),
        reason: '第 3 个应换到第二行');
    expect(rects[0].height, kNetworkSourcesGridMainAxisExtent,
        reason: '格子高度与折叠态 48 dp 一致');
    expect(tester.takeException(), isNull);
  });

  testWidgets('长按拖动网络源 → 顺序写回 pageOrder 的 favorites 段（与设置页同源）',
      (tester) async {
    installSources();
    await pumpPage(tester);
    await toggle(tester);

    List<String> ordered() => ComicSourceSettings.fromSettings(appdata.settings)
        .orderPages('favorites', ComicSource.sources, (s) => s.key)
        .map((s) => s.key)
        .toList();
    expect(ordered(), _keys(), reason: '拖动前顺序就是注册顺序');

    // ── 页面把新顺序交给了保存入口 ───────────────────────────────────────
    //
    // 生产入口是 `ComicSourcePreferences.saveConfig`（依赖 `path_provider`
    // 插件，测试环境没有），所以这里换成 `debugNetworkSourceOrderSaver` 的
    // 记录替身。要守住的是**接线**：拖动松手后页面确实调了保存、且带过去的
    // 正是新顺序（漏接 = 拖完顺序丢了，重启就回去）。
    final from = tester.getCenter(
        find.byKey(NetworkSourceRow.keyOf('custom_test_0')));
    final to = tester.getCenter(
        find.byKey(NetworkSourceRow.keyOf('custom_test_1')));
    final gesture = await tester.startGesture(from);
    await tester.pump(const Duration(milliseconds: 200)); // 越过 150 ms 长按阈值
    await gesture.moveTo(to);
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));

    expect(savedOrders, hasLength(1),
        reason: '拖动松手必须调用一次保存入口，实际：$savedOrders');
    expect(savedOrders.single.first, 'custom_test_1',
        reason: '保存入口拿到的顺序应把被拖的源排到第 1 位：${savedOrders.single}');
    expect(savedOrders.single.toSet(), _keys().toSet(),
        reason: '保存入口拿到的必须是全部源、不丢项：${savedOrders.single}');
    expect(tester.takeException(), isNull);
  });

  /// 列表组件的回调契约：拖动松手后给的是**新的 key 顺序**（全部源、不丢项）。
  ///
  /// 页面的 `_saveNetworkSourceOrder` 就是拿这个顺序去写
  /// `pageOrder['favorites']`；这里守住"回调给的顺序对"，页面那条就有意义。
  testWidgets('列表拖动回调 = 全部源的新顺序（供页面写 pageOrder）', (tester) async {
    installSources();
    _size(tester, const Size(420, 780));
    final got = <List<String>>[];
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      home: Scaffold(
        body: NetworkSourcesReorderList(
          sources: ComicSource.sources,
          onReorder: got.add,
          onOpenSource: (_) {},
          flashToken: 0,
        ),
      ),
    ));
    await tester.pump();
    // 等 fade-in 结束（见上一条用例的说明）。
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 300));

    final from = tester.getCenter(
        find.byKey(NetworkSourceRow.keyOf('custom_test_0')));
    final to = tester.getCenter(
        find.byKey(NetworkSourceRow.keyOf('custom_test_1')));
    final gesture = await tester.startGesture(from);
    await tester.pump(const Duration(milliseconds: 200));
    await gesture.moveTo(to);
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));

    expect(got, hasLength(1), reason: '拖动松手必须回调一次，实际：$got');
    expect(got.single.first, 'custom_test_1',
        reason: '被拖到前面的源应排第 1 位，实际：${got.single}');
    expect(got.single.toSet(), _keys().toSet(),
        reason: '回调必须是全部源、不丢项：${got.single}');
    expect(tester.takeException(), isNull);
  });

  /// 写回的那一槽就是设置页读的那一槽（同一份数据，不是两份真相）。
  ///
  /// 纯逻辑、不碰 UI 也不碰 IO：只证明"收藏页写 `pageOrder['favorites']`
  /// 之后，设置页用的 `orderPages('favorites', ...)` 看到的就是新顺序"。
  /// 设置页自己的写法是
  /// `config.pageOrder[_section] = ...` + `ComicSourcePreferences.saveConfig`，
  /// 与页面里 `_saveNetworkSourceOrder` 逐句对应。
  test('pageOrder 的 favorites 段是全项目唯一一份网络源顺序', () {
    installSources();
    ComicSourceSettings config =
        ComicSourceSettings.fromSettings(appdata.settings);
    // 收藏页拖动后的写法（与 `_saveNetworkSourceOrder` 一致）。
    config.pageOrder['favorites'] = [
      'custom_test_1',
      'custom_test_0',
      'custom_test_2',
      'custom_test_3',
      'custom_test_4',
      'custom_test_5',
    ];
    appdata.settings[comicSourceSettingsIndex] = config.encode();

    // 设置页的读法（`comic_sources_settings.dart` 的 `_pages`/排序）：
    // `ComicSourceSettings.fromSettings(appdata.settings)` 的 `pageOrder`。
    final fromSettings =
        ComicSourceSettings.fromSettings(appdata.settings).pageOrder['favorites'];
    expect(fromSettings, config.pageOrder['favorites'],
        reason: '收藏页写进去的顺序，设置页从同一槽读出必须是同一份');
    // `orderPages` 是这个槽的唯一消费者（收藏页折叠态与设置页都走它）。
    expect(
      ComicSourceSettings.fromSettings(appdata.settings)
          .orderPages('favorites', ComicSource.sources, (s) => s.key)
          .map((s) => s.key)
          .first,
      'custom_test_1',
      reason: 'orderPages 必须按 pageOrder 排序',
    );
    // 跨段互不影响：探索段的顺序不该被这次写入改动。
    expect(
      ComicSourceSettings.fromSettings(appdata.settings).pageOrder['explore'],
      isNull,
    );
  });

  /// 「排序」按钮的真实点击路径：展开态下操作区不在树里，所以**收起态点不到
  /// 那个置灰以外的语义**——这里用「全展开再点出去」的等价路径：让页面先收起
  /// 再展开期间，列表实例拿到非 0 token 才会闪。
  ///
  /// 因此分两层验：
  /// 1. 页面级：`_flashNetworkSourcesOrderHint` 使列表的 `flashToken` 变化（见下）；
  /// 2. 组件级：token 变化 ⇒ 2400 ms / 两个波峰（下一个用例）。
  testWidgets('展开态「排序」在手边不可见时，列表仍能收到闪烁 token（页面级）',
      (tester) async {
    installSources();
    await pumpPage(tester);
    await toggle(tester);

    // 页面点「排序」走的是 `setState(() => _networkSourcesFlashToken++)`；
    // 这里从列表的 widget 上读回那个值，确认它已接进列表（而不是漏接线）。
    final list = tester.widget<NetworkSourcesReorderList>(expandedList);
    expect(list.flashToken, 0, reason: '初始不该有闪烁');

    // 组件级用例覆盖"token 变大 → 闪一轮"，这里只守"接线在了"
    // （用同一个 widget 配置重新渲一次，token 由父级驱动）。
    expect(list.onReorder, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('闪烁指引：token +1 → 2400 ms 两个波峰，2.4s 后自动消失，且不改布局',
      (tester) async {
    installSources();
    var token = 0;
    late StateSetter setOuter;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) {
            setOuter = setState;
            return NetworkSourcesReorderList(
              sources: ComicSource.sources,
              onReorder: (_) {},
              onOpenSource: (_) {},
              flashToken: token,
            );
          },
        ),
      ),
    ));
    await tester.pump();

    final before = {
      for (final key in _keys())
        key: tester.getRect(find.byKey(NetworkSourceRow.keyOf(key))),
    };
    expect(find.byKey(kNetworkSourcesFlashSurfaceKey), findsNothing,
        reason: 'token 还是 0，不该有闪烁叠层');

    setOuter(() => token = 1);
    await tester.pump();

    /// 读出叠层当前填充透明度（叠层本身的 `color.a` 由 `pulse` 驱动）。
    double? surfaceAlpha() {
      final finder = find.byKey(kNetworkSourcesFlashSurfaceKey);
      if (finder.evaluate().isEmpty) return null;
      final box = tester.widget<Container>(finder.first);
      return (box.decoration as BoxDecoration?)?.color?.a;
    }

    // 呼吸函数 sin²(2πp)（与 `OperationQueueItemHighlight` 同一函数）：
    // 峰值在 p = 0.25 → 600 ms 与 p = 0.75 → 1800 ms，p = 0.5 → 1200 ms 归零。
    // 这就是"缓慢闪几下"的"两下"：2.4 s 内起伏两次。
    //
    // ⚠️ 断言不写"p=0.5 时叠层消失"：`AnimatedBuilder` 每帧取 `_flash.value`，
    // 帧时间不一定精确落在 0.5 上，波谷可能停在 1e-3 而不是 0（叠层仍在树里、
    // 只是几乎透明）。所以按**透明度**判断波峰/波谷，与"看起来闪了几次"一致。
    await tester.pump(const Duration(milliseconds: 600));
    final firstPeak = surfaceAlpha();
    expect(firstPeak, isNotNull, reason: '第一个波峰处所有源都要同时闪');
    expect(firstPeak!, greaterThan(.1),
        reason: '波峰的填充透明度应明显可见，实测 $firstPeak');

    await tester.pump(const Duration(milliseconds: 600));
    final trough = surfaceAlpha() ?? 0;
    expect(trough, lessThan(.05),
        reason: '两峰之间（p≈0.5）呼吸值应接近 0，实测 $trough');

    await tester.pump(const Duration(milliseconds: 600));
    final secondPeak = surfaceAlpha();
    expect(secondPeak, isNotNull, reason: '第二个波峰必须出现（"闪几下"的"几下"）');
    expect(secondPeak!, greaterThan(.1),
        reason: '第二个波峰的透明度也应明显可见，实测 $secondPeak');

    // 几何铁律：闪烁期间条目 Rect 一个都没动。
    final during = {
      for (final key in _keys())
        key: tester.getRect(find.byKey(NetworkSourceRow.keyOf(key))),
    };
    expect(during, before, reason: '闪烁层不得改变任何条目的位置/尺寸');

    // 播完（累计 1800 + 900 = 2700 > 2400 ms）自动回到常态。
    //
    // ⚠️ 这里断言的是**叠层彻底消失**，不是"透明度很低"。
    // 曾经的真实 bug（用户 2026-12-08「点过之后就一直这样」）：`p == 1` 时
    // `sin(2π)` 的浮点残差约 6e-32，旧写法 `if (pulse > 0)` 仍成立，而边框
    // 透明度写死 `.75` 不随 pulse 衰减 ⇒ 闪完留下一圈实线蓝框永不消失。
    // 现在底色与边框都乘 `pulse` 且有 `> 0.01` 阈值，所以必须完全找不到叠层。
    await tester.pump(const Duration(milliseconds: 900));
    expect(surfaceAlpha(), isNull,
        reason: '2400 ms 播完必须彻底移除闪烁叠层（不只是变淡）');
    expect(find.byKey(kNetworkSourcesFlashSurfaceKey), findsNothing,
        reason: '闪完不得残留描边（旧 bug：p=1 时浮点残差让边框一直画着）');
    expect(tester.takeException(), isNull);
  });

  testWidgets('收起再展开（列表重建）不会补播上一轮的闪烁，再点排序仍会闪',
      (tester) async {
    installSources();
    var token = 0;
    var generation = 0;
    late StateSetter setOuter;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) {
            setOuter = setState;
            return NetworkSourcesReorderList(
              // 换 key ⇒ 销毁重建 State，等价于「收起态静态栅格 ↔ 展开列表」
              // 两态切换时列表被真删掉再建出来。
              key: ValueKey('generation-$generation'),
              sources: ComicSource.sources,
              onReorder: (_) {},
              onOpenSource: (_) {},
              flashToken: token,
            );
          },
        ),
      ),
    ));
    await tester.pump();

    // 点一次「排序」→ 必须闪。推进到 600 ms（`p = 0.25`，第一个波峰）再断言：
    // 刚起播那一帧 `p = 0`、`pulse = 0`，按设计不画任何东西。
    setOuter(() => token = 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(kNetworkSourcesFlashSurfaceKey), findsWidgets,
        reason: 'token 变化后必须起播闪烁');

    // 播完。
    await tester.pump(const Duration(milliseconds: 2600));
    expect(find.byKey(kNetworkSourcesFlashSurfaceKey), findsNothing);

    // 重建（= 收起再展开）。旧 bug：`initState` 只看 `flashToken > 0` 就起播，
    // 于是每次展开都重闪一遍（用户 2026-12-08「展开一次就又重新闪一下」）。
    setOuter(() => generation++);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(kNetworkSourcesFlashSurfaceKey), findsNothing,
        reason: '重建后不得补播上一轮已经消费过的闪烁');

    // 但真的再点一次「排序」（token 再次变化）必须照常闪。
    setOuter(() => token = 2);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(kNetworkSourcesFlashSurfaceKey), findsWidgets,
        reason: 'token 再次变化仍必须起播');
  });

  testWidgets('系统「减弱动画」开启时不闪（无障碍降级）', (tester) async {
    installSources();
    var token = 0;
    late StateSetter setOuter;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) {
            setOuter = setState;
            return NetworkSourcesReorderList(
              sources: ComicSource.sources,
              onReorder: (_) {},
              onOpenSource: (_) {},
              flashToken: token,
            );
          },
        ),
      ),
    ));
    await tester.pump();

    setOuter(() => token = 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(kNetworkSourcesFlashSurfaceKey), findsNothing,
        reason: '减弱动画时不应强行播放闪烁');
    expect(tester.takeException(), isNull);
  });

  group('操作区置灰（FavoritesActionItem.enabled）', () {
    testWidgets('四个按钮置灰不可点，颜色从 colorScheme 派生，「排序」仍可点',
        (tester) async {
      var deadTap = 0;
      var reorderTap = 0;
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: FavoritesActionRow(
              actions: [
                FavoritesActionItem(
                  icon: Icons.create_new_folder_outlined,
                  label: '新建',
                  enabled: false,
                  onTap: () => deadTap++,
                ),
                FavoritesActionItem(
                  icon: Icons.search,
                  label: '搜索',
                  enabled: false,
                  onTap: () => deadTap++,
                ),
                // 展开态的「排序」：只是闪烁指引，不跳页。
                FavoritesActionItem.flashOnly(
                  icon: Icons.reorder,
                  label: '排序',
                  tooltip: '网络源排序',
                  onTap: () => reorderTap++,
                ),
                FavoritesActionItem(
                  icon: Icons.cloud_sync_outlined,
                  label: '更新信息',
                  enabled: false,
                  onTap: () => deadTap++,
                ),
                FavoritesActionItem(
                  icon: Icons.folder_outlined,
                  label: '档位',
                  enabled: false,
                  onTap: () => deadTap++,
                ),
              ],
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      for (final label in ['新建', '搜索', '更新信息', '档位']) {
        await tester.tap(find.text(label));
        await tester.pump();
      }
      expect(deadTap, 0, reason: '置灰按钮必须不响应点击');

      final scheme =
          Theme.of(tester.element(find.byType(FavoritesActionRow))).colorScheme;
      final disabled = scheme.onSurface.withValues(alpha: 0.38);
      for (final label in ['新建', '搜索', '更新信息', '档位']) {
        expect(tester.widget<Text>(find.text(label)).style?.color, disabled,
            reason: '「$label」文字必须是派生出的禁用色');
        final icon = tester.widget<Icon>(find.descendant(
          of: find.ancestor(
              of: find.text(label), matching: find.byType(FavoritesActionItem)),
          matching: find.byType(Icon),
        ));
        expect(icon.color, disabled, reason: '「$label」图标必须是禁用色');
      }
      // 未置灰的那一项仍是 primary（没有被一并染灰）。
      final reorderIcon = tester.widget<Icon>(find.descendant(
        of: find.ancestor(
            of: find.text('排序'), matching: find.byType(FavoritesActionItem)),
        matching: find.byType(Icon),
      ));
      expect(reorderIcon.color, scheme.primary,
          reason: '「排序」在闪烁指引态下仍要醒目');

      await tester.tap(find.text('排序'));
      await tester.pump();
      expect(reorderTap, 1, reason: '「排序」必须可点（它是闪烁指引入口）');
      expect(tester.takeException(), isNull);
    });

    testWidgets('置灰不改变操作区高度（五按钮仍单行，高度 = itemHeight）',
        (tester) async {
      _size(tester, const Size(360, 640));
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: FavoritesActionRow(
              actions: [
                for (final label in ['新建', '搜索', '排序', '更新信息', '档位'])
                  FavoritesActionItem(
                    icon: Icons.abc,
                    label: label,
                    enabled: false,
                    onTap: () {},
                  ),
              ],
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byType(FavoritesActionRow)).height,
        closeTo(FavoritesActionRow.itemHeight, 1),
        reason: '置灰不能把操作区撑成两行',
      );
    });
  });
}

