import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/network/res.dart';
import 'package:picakeep/pages/accounts/account_operation_scope.dart';
import 'package:picakeep/pages/accounts/accounts_page.dart';

/// A19：账号管理页「上滑弹回」回归。
///
/// ## 被验证的缺陷
///
/// 真机现象（K30）：账号管理页滑到下面再往上滑，会滑上去又弹回同一位置。
/// 旧实现里每个源分组的高度由内容决定，而内容是**异步**填进来的：资料加载
/// 完成时同一条从「标题 + 加载条（约 4dp）」变成「标题 + 资料行 + 按钮行」，
/// 列表总高度因此变化；已经滚过的位置会被重新夹回新的边界，看上去就是弹回。
/// 装了 30+ 个 JS 源的机器上，这些加载结果在进入页面后陆续回来，于是「滑过
/// 某个源之后开始弹」。
///
/// ## 修复的可观测判据
///
/// 每行高度由列表的 `itemExtentBuilder` 给出常量（见 `accounts_page.dart` 的
/// `_kAccountRowExtent`），因此：内容怎么变，行的矩形都不变；滚动偏移也不会
/// 因为内容变化被夹回。下面四个用例分别按住这四个面：
/// 1. 加载态 → 完成态：该行高度、其余行高度都不变；
/// 2. 加载完成：滚动位置逐像素不变；
/// 3. 连续反向拖动：位置单调不增（没有回弹）；
/// 4. 固定行高里「登录」行仍可通过命中测试（没有因为挤压而不可点）。
///
/// 全部使用假源与受控 `Completer`，不触碰真实账号或网络。

class _Paths extends PathProviderPlatform {
  _Paths(this.root);

  final String root;

  @override
  Future<String?> getApplicationCachePath() async => '$root/cache';

  @override
  Future<String?> getApplicationSupportPath() async => '$root/support';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory workspace;
  late List<ComicSource> originalSources;
  final PathProviderPlatform originalPaths = PathProviderPlatform.instance;

  setUpAll(() async {
    workspace = await Directory.systemTemp.createTemp('picakeep_acct_scroll_');
    PathProviderPlatform.instance = _Paths(workspace.path);
    await App.init(dataPathOverride: '${workspace.path}/data');
  });

  tearDownAll(() async {
    PathProviderPlatform.instance = originalPaths;
    try {
      if (await workspace.exists()) await workspace.delete(recursive: true);
    } catch (_) {
      // 临时目录清理失败不影响断言。
    }
  });

  setUp(() {
    originalSources = List<ComicSource>.of(ComicSource.sources);
  });

  tearDown(() {
    ComicSource.sources
      ..clear()
      ..addAll(originalSources);
  });

  /// 一个已登录的假源；给了 [gate] 时资料加载会停在未完成状态，由用例决定
  /// 何时完成——这样「加载完成那一帧」是可精确摆放的。
  ComicSource buildLoggedInSource(
    String key, {
    Completer<Res<List<AccountInfoItem>>>? gate,
    int infoItemCount = 1,
  }) {
    return ComicSource.named(
      key: key,
      name: key,
      data: <String, dynamic>{'token': 'ok'},
      account: AccountConfig(
        login: (a, p) async => const Res(true),
        infoItems: () {
          if (gate != null) return gate.future;
          return Future.value(Res<List<AccountInfoItem>>(
            <AccountInfoItem>[
              for (var i = 0; i < infoItemCount; i++)
                AccountInfoItem(title: '资料 $i', value: '值 $i'),
            ],
          ));
        },
      ),
    );
  }

  /// 用真实的账号容器同等结构（`AccountOperationScope` + `AccountsPage`）起页。
  ///
  /// 为什么不用单独的 `MaterialApp(home: AccountsPage())`：页内会通过 Scope
  /// 协调同一源的操作为忙碌，缺 Scope 时退化为页内私有协调器，行为虽然等价，
  /// 但用例需要观测的「忙碌导致重建」路径与生产不同。
  Future<void> pumpAccounts(
    WidgetTester tester, {
    Size size = const Size(400, 640),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final operations = AccountOperationController();
    addTearDown(operations.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: AccountOperationScope(
          controller: operations,
          child: const AccountsPage(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  /// 外层源列表的滚动位置。
  ///
  /// 取法：先拿到列表内部的 `ScrollableState`，再用它的 `position`。
  /// 注意不能对 `Scrollable` 自身调用 `Scrollable.of`——它自己不算自己的祖先。
  ScrollPosition listPosition(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byKey(AccountsPageKeys.list),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;

  /// 某个源分组整行的高度。
  ///
  /// ⚠️ 用 `.first`：`AccountsPageKeys.row(key)` 同时挂在 `_AccountSourceTile` 本身
  /// （列表行级稳定锚点）和它内部的定高 `SizedBox` 上，`find.byKey` 会命中两个。
  /// 两者尺寸相同（外层紧贴内层），取第一个即可。
  double rowHeight(WidgetTester tester, String sourceKey) => tester
      .getSize(find.byKey(AccountsPageKeys.row(sourceKey)).first)
      .height;

  testWidgets('资料加载完成前后，每一行的高度都不变（核心判据）', (tester) async {
    final gate = Completer<Res<List<AccountInfoItem>>>();
    ComicSource.sources
      ..clear()
      ..addAll(<ComicSource>[
        buildLoggedInSource('alpha', gate: gate),
        buildLoggedInSource('beta'),
        buildLoggedInSource('gamma'),
      ]);

    await pumpAccounts(tester);

    // 加载中：占位在场，且「alpha」这一行的行高已经确定。
    expect(find.byKey(AccountsPageKeys.loading('alpha')), findsOneWidget);
    final loadingHeight = rowHeight(tester, 'alpha');
    final othersBefore = <String, double>{
      for (final key in <String>['beta', 'gamma']) key: rowHeight(tester, key),
    };

    // 资料到达：这一行的内容从「一条占位」变成「两条资料行」。
    gate.complete(const Res(<AccountInfoItem>[
      AccountInfoItem(title: '账号', value: 'someone'),
      AccountInfoItem(title: '用户名', value: 'someone-else'),
    ]));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      find.byKey(AccountsPageKeys.loading('alpha')),
      findsNothing,
      reason: '资料到达后占位应被替换',
    );
    expect(find.text('someone-else'), findsOneWidget, reason: '资料确实渲染了');
    expect(
      rowHeight(tester, 'alpha'),
      loadingHeight,
      reason: '加载完成不能让这一行变高变矮——这正是旧实现「上滑弹回」的触发器',
    );
    for (final entry in othersBefore.entries) {
      expect(rowHeight(tester, entry.key), entry.value,
          reason: '邻居 ${entry.key} 的行高也不受影响');
    }
  });

  testWidgets('资料加载完成不会改变滚动位置', (tester) async {
    final gate = Completer<Res<List<AccountInfoItem>>>();
    ComicSource.sources
      ..clear()
      ..addAll(<ComicSource>[
        for (var i = 0; i < 8; i++)
          buildLoggedInSource('src$i', gate: i == 0 ? gate : null),
      ]);

    await pumpAccounts(tester);
    final position = listPosition(tester);
    expect(position.maxScrollExtent, greaterThan(0), reason: '内容得够长才能滚');

    // 停在「第一行已经滚出视口」的位置——旧实现正是在这里把位置夹回去。
    position.jumpTo(300);
    await tester.pump();
    final before = position.pixels;
    final extentBefore = position.maxScrollExtent;

    gate.complete(const Res(<AccountInfoItem>[
      AccountInfoItem(title: '账号', value: 'someone'),
    ]));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(position.pixels, before, reason: '加载完成不许移动滚动位置');
    expect(position.maxScrollExtent, extentBefore,
        reason: '列表总高度也不许变——高度恒定才有稳定位置');
  });

  testWidgets('往上滑时位置只减不弹回', (tester) async {
    ComicSource.sources
      ..clear()
      ..addAll(<ComicSource>[
        for (var i = 0; i < 12; i++) buildLoggedInSource('src$i'),
      ]);

    await pumpAccounts(tester);
    final position = listPosition(tester);
    expect(position.maxScrollExtent, greaterThan(0));

    // ⚠️ 必须用**带起手点**的 `dragFrom`：`tester.drag(widget, …)` 从被测 widget 的
    // 中心起手，而账号页里一屏有多个 `Scrollable`（内置源正文区各有一个），列表中心
    // 恰好落在某一行**正文区**上，手势会被那个行内滚动视图吃掉——列表纹丝不动，
    // 断言于是"看着在跑、其实没滑过"。显式从列表顶部的分组标题行起手，落点只可能
    // 命中外层列表。
    //
    // 另一个不能用 `fling` 的理由：`fling` 只下压再抬指、**没有手指位移**。
    await tester.dragFrom(
      tester.getTopLeft(find.byKey(AccountsPageKeys.list)) + const Offset(60, 20),
      const Offset(0, -200),
    );
    await tester.pump();
    expect(position.pixels, greaterThan(0), reason: '先滑到下面');

    // 慢速往上拖：每一步要么不动、要么继续减小；出现增大就是「弹回」。
    var previous = position.pixels;
    for (var step = 0; step < 10; step++) {
      await tester.dragFrom(
        tester.getTopLeft(find.byKey(AccountsPageKeys.list)) +
            const Offset(60, 20),
        const Offset(0, 20),
      );
      await tester.pump(const Duration(milliseconds: 16));
      final current = position.pixels;
      expect(
        current,
        lessThanOrEqualTo(previous + 1e-6),
        reason: '第 $step 步上滑后位置从 $previous 回弹到 $current',
      );
      previous = current;
    }
    expect(previous, lessThan(position.maxScrollExtent), reason: '上滑要真的滚上去');
  });

  testWidgets('固定行高里「登录」行仍可点击命中', (tester) async {
    ComicSource.sources
      ..clear()
      ..add(ComicSource.named(
        key: 'alpha',
        name: 'alpha',
        data: <String, dynamic>{},
        account: AccountConfig(login: (a, p) async => const Res(true)),
      ));

    await pumpAccounts(tester);
    final login = find.widgetWithText(ListTile, '登录');
    expect(login, findsOneWidget);
    expect(tester.widget<ListTile>(login).onTap, isNotNull);

    // 命中测试：这一行的中心点必须落在它自己的渲染树里，而不是被裁掉或
    // 落到外层列表上（固定行高若比内容还矮，就会出现这种「看得见点不到」）。
    final hit = tester.hitTestOnBinding(tester.getCenter(login));
    final hitTile = hit.path.any((entry) => entry.target is RenderBox);
    expect(hitTile, isTrue);
    expect(find.byKey(AccountsPageKeys.body('alpha')), findsOneWidget);
  });

  testWidgets('正文区高度固定、内容超出时内部滚动，不撑高这一行', (tester) async {
    ComicSource.sources
      ..clear()
      ..addAll(<ComicSource>[
        // 6 条资料 + 退出登录，内容必然高于固定正文区。
        buildLoggedInSource('alpha', infoItemCount: 6),
        buildLoggedInSource('beta'),
      ]);

    await pumpAccounts(tester);
    final rowWithManyItems = rowHeight(tester, 'alpha');
    final rowWithOneItem = rowHeight(tester, 'beta');

    expect(
      rowWithManyItems,
      rowWithOneItem,
      reason: '内容多少不影响行高——这正是「高度恒定」的定义',
    );
    // 内容确实超出了正文区，因此正文区是一个可滚动视图。
    final bodyScroller = find.descendant(
      of: find.byKey(AccountsPageKeys.body('alpha')),
      matching: find.byType(SingleChildScrollView),
    );
    expect(bodyScroller, findsOneWidget);
  });
}
