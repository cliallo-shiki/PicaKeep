/// 探索页快照**恢复路径**（021，读侧）的回归。
///
/// 019 只落了写侧：用户选「重启后仍保持」后重启仍会重新请求一次网络。这里压的是
/// 读侧的三条契约：
///
/// 1. 档位 `'2'` + 快照兼容 ⇒ **首次加载不发列表网络请求**，直接渲染快照内容；
/// 2. `meta.onlineGeneration` 与当前源不一致 ⇒ 快照作废，照常走网络；
/// 3. 档位 `'1'`（会话内保持）⇒ 即使盘上有快照也不读（该档位不跨重启）。
///
/// 「重启」在测试里的等价物是**新建一个 `ExplorePage`**（新 `_ExploreFeedState`
/// 实例，`_restoreAttempted` 归零），同时数据目录里留着上个进程写的快照文件 ——
/// 这正是真实冷启动时读侧的处境。
///
/// 三处接缝，走错会假失败或根本跑不完：
/// * `ExploreSnapshotStore.instance` 落 `App.dataPath`，所以测试必须用**同一个**
///   instance 读写、并在 `setUp` 里清基目录；换成 `forTesting` 等于读侧看不到。
/// * **所有真实文件 I/O 必须包在 `tester.runAsync` 里**：`testWidgets` 的
///   fake-async 区不会等到真正的磁盘 I/O 完成，裸 `await store.save(...)` 会挂到
///   测试超时（实测：整文件 10 分钟不返回）。生产代码里那次 `store.load` 是普通
///   `async`，在真机上正常，只有在测试里才需要这样包 —— 因此断言的计时也必须
///   让恢复分支真正跑完，见 [pumpFeedAsync]。
/// * 探索页（pixiv 榜单的浮动布局动画）**不会**进 `pumpAndSettle` 的静默态，
///   一律用有界 `pump` 推进；用 `pumpAndSettle` 会直接挂到测试超时。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/components/components.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/explore/explore_bindings.dart';
import 'package:picakeep/foundation/explore/explore_cache_policy.dart';
import 'package:picakeep/foundation/explore/explore_models.dart';
import 'package:picakeep/foundation/explore/explore_provider.dart';
import 'package:picakeep/foundation/explore/explore_registry.dart';
import 'package:picakeep/foundation/explore/explore_snapshot_store.dart';
import 'package:picakeep/network/pixiv_network/pixiv_models.dart';
import 'package:picakeep/pages/explore/explore_page.dart';
import 'package:picakeep/pages/explore/explore_route_scope.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;

  @override
  Future<String?> getApplicationCachePath() async => '$root/cache';

  @override
  Future<String?> getApplicationSupportPath() async => '$root/support';
}

class _Provider implements ExploreProvider {
  _Provider({required this.sourceKey, required this.title});

  final String sourceKey;

  /// 网络侧返回的标题；恢复路径命中时这条内容不该出现。
  final String title;

  int overviewCalls = 0;

  /// 每次列表请求的入口 id：断言要能区分"哪个入口"真的打了网络。
  final List<String> comicEntryIds = <String>[];

  int get comicCalls => comicEntryIds.length;

  int comicCallsFor(String entryId) =>
      comicEntryIds.where((id) => id == entryId).length;

  @override
  late final ExploreSourceDescriptor descriptor = ExploreSourceDescriptor(
    sourceKey: sourceKey,
    name: '测试$sourceKey',
    requiresLogin: false,
    entries: [
      ExploreEntry(
          id: '$sourceKey.home',
          label: '主页',
          kind: ExploreSectionKind.recommend),
      ExploreEntry(
          id: '$sourceKey.ranking',
          label: '榜单',
          kind: ExploreSectionKind.ranking,
          options: const [ExploreOption(id: 'day', label: '日榜')],
          defaultOptionId: 'day'),
    ],
  );

  @override
  String get contextFingerprint => '$sourceKey-offline';

  @override
  bool get isLoggedIn => true;

  @override
  Future<ExploreResult<ExploreOverview>> loadOverview(ExploreRequest r) async {
    overviewCalls++;
    return const ExploreFailure(
        ExploreError(ExploreErrorCode.unsupported, '分页'));
  }

  @override
  Future<ExploreResult<ExploreComicPage>> loadComics(ExploreRequest r) async {
    comicEntryIds.add(r.entryId);
    return ExploreSuccess(ExploreComicPage(
        sourceKey: sourceKey,
        entryId: r.entryId,
        items: [
          PixivComicBrief(
            id: 'net-1',
            title: title,
            cover: '',
            author: '作者',
            tags: const [],
            illustType: pixivIllustTypeIllust,
            pageCount: 1,
            width: 600,
            height: 900,
          )
        ]));
  }

  @override
  Future<ExploreResult<ExploreDirectory>> loadDirectory(
          ExploreRequest r) async =>
      const ExploreFailure(ExploreError(ExploreErrorCode.unsupported, '无目录'));
}

/// 快照里那一条（模拟上个进程写盘的内容）。
///
/// 目录类字段给 `null`：真实 `toSnapshot()` 在无目录入口时就是这些值。
Map<String, dynamic> _snapshotPayload({
  required String title,
  required int onlineGeneration,
}) {
  final comic = PixivComicBrief(
    id: 'snap-1',
    title: title,
    cover: '',
    author: '作者',
    tags: const [],
    illustType: pixivIllustTypeIllust,
    pageCount: 1,
    width: 600,
    height: 900,
  );
  return {
    'meta': {'onlineGeneration': onlineGeneration},
    'items': [comic.toJson()],
    'hasMore': false,
    'optionId': 'day',
    'optionValues': const <String>['day'],
    'categoryKind': null,
    'categoryValue': null,
    'categoryId': null,
  };
}

const String _rankingSnapshotId = 'pixiv|pixiv.ranking|day|anon';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory workspace;
  final originalPaths = PathProviderPlatform.instance;
  late List<ComicSource> originalSources;
  late _Provider provider;

  setUpAll(() async {
    workspace = await Directory.systemTemp.createTemp('pk_snapshot_restore_');
    PathProviderPlatform.instance = _Paths(workspace.path);
    await App.init(dataPathOverride: '${workspace.path}/data');
  });

  tearDownAll(() async {
    PathProviderPlatform.instance = originalPaths;
    // Windows 上目录句柄可能还没放掉；删不掉不是本测试的失败。
    try {
      if (await workspace.exists()) await workspace.delete(recursive: true);
    } on FileSystemException {
      // 临时目录残留交给系统清理。
    }
  });

  setUp(() async {
    // 点页签会走 `_persistPixivSelection` → `Appdata.updateSettings` →
    // `SharedPreferences`；不 mock 会以 `MissingPluginException` 直接判失败。
    SharedPreferences.setMockInitialValues(<String, Object>{});
    originalSources = List<ComicSource>.of(ComicSource.sources);
    ComicSource.sources
      ..clear()
      ..add(ComicSource.named(
        key: 'pixiv',
        name: '测试pixiv',
        data: <String, dynamic>{'token': 'token-pixiv'},
      ));
    provider = _Provider(sourceKey: 'pixiv', title: '网络内容');
    final registry = ExploreRegistry()..register(provider);
    ExploreBindings.debugSetInstance(ExploreBindings.forTesting(registry));
  });

  tearDown(() {
    ExploreBindings.debugSetInstance(null);
    ComicSource.sources
      ..clear()
      ..addAll(originalSources);
    appdata.settings[exploreCachePolicySettingIndex] = exploreCachePolicyOff;
  });

  /// 清基目录 + 写一份快照，全部走真实 I/O（必须 `runAsync`）。
  Future<void> seedSnapshot(WidgetTester tester, Map<String, dynamic> payload,
      {String id = _rankingSnapshotId}) async {
    await tester.runAsync(() async {
      await ExploreSnapshotStore.instance.clearAll();
      await ExploreSnapshotStore.instance.save(id, payload);
    });
  }

  /// 让「首次加载触发的快照读取」在真实异步里跑完，再把页面推到稳定。
  ///
  /// 只 `pump` 是不够的：恢复分支里的 `await store.load(...)`、以及命中后的
  /// `unawaited(_maybeSaveSnapshotAndPinCovers(...))` 都是真实 I/O，在 fake-async
  /// 区不会推进。这里交替"真实异步放行 + 有界 pump"，直到出现 [until] 中的文字
  /// 或轮次用尽（动画不停，不能靠 `pumpAndSettle`）。
  Future<void> pumpFeedAsync(WidgetTester tester,
      {List<String> until = const <String>[], int rounds = 12}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 150));
      if (until.isNotEmpty &&
          until.every((t) => find.text(t).evaluate().isNotEmpty)) {
        return;
      }
    }
  }

  /// 进入探索页 → pixiv 源 → 榜单页签（榜单带选项，且走列表控制器）。
  ///
  /// 全程有界 `pump`：本页的浮动布局动画不会静默，`pumpAndSettle` 会挂死。
  ///
  /// 页面**首次挂载**放在 `runAsync` 里：`_load()` 的首次快照读取是真实磁盘 I/O，
  /// 若在 fake-async 区发起，这个 await 永远不会完成，页面会一直停在转圈
  /// （实测：`loadingSpinner=1` 且 `comicCalls=0`）。
  Future<void> openRanking(WidgetTester tester,
      {List<String> until = const <String>[]}) async {
    final observer = NaviObserver();
    await tester.runAsync(() => tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: NaviPane(
          observer: observer,
          paneItems: [
            PaneItemEntry(
                label: '探索',
                icon: Icons.explore_outlined,
                activeIcon: Icons.explore),
          ],
          paneActions: const [],
          pageBuilder: (_) => Navigator(
            observers: [observer],
            onGenerateRoute: (_) => MaterialPageRoute(
              builder: (_) => ExploreRouteScope(
                observer: observer,
                child: const ExplorePage(),
              ),
            ),
          ),
        ),
      ),
    )));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.widgetWithText(Tab, '测试pixiv'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('explore-tab-榜单')));
    await tester.pump(const Duration(milliseconds: 800));
    await pumpFeedAsync(tester, until: until);
  }

  testWidgets('档位 2：榜单快照直接渲染，不再为该入口打网络请求', (tester) async {
    appdata.settings[exploreCachePolicySettingIndex] =
        exploreCachePolicyPersistent;
    await seedSnapshot(
        tester, _snapshotPayload(title: '快照内容', onlineGeneration: 0));

    await openRanking(tester, until: const ['快照内容']);

    expect(find.text('快照内容'), findsOneWidget,
        reason: '恢复路径命中时应直接渲染快照里的条目');
    expect(provider.comicCallsFor('pixiv.ranking'), 0,
        reason: '命中快照就不得再为榜单打一次网络请求（019 之后仍会打，是本次修的问题）');
    expect(tester.takeException(), isNull);
  });

  testWidgets('档位 2：onlineGeneration 不一致的快照作废，回落到网络',
      (tester) async {
    appdata.settings[exploreCachePolicySettingIndex] =
        exploreCachePolicyPersistent;
    await seedSnapshot(
        tester, _snapshotPayload(title: '快照内容', onlineGeneration: 99));

    await openRanking(tester, until: const ['网络内容']);

    expect(provider.comicCallsFor('pixiv.ranking'), greaterThan(0),
        reason: '账号/配置变过（generation 不等）时必须重拉，不能拿陈旧快照顶上');
    expect(find.text('网络内容'), findsOneWidget);
    expect(find.text('快照内容'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('档位 1：盘上有快照也不读（该档位不跨重启）', (tester) async {
    appdata.settings[exploreCachePolicySettingIndex] = exploreCachePolicySession;
    await seedSnapshot(
        tester, _snapshotPayload(title: '快照内容', onlineGeneration: 0));

    await openRanking(tester, until: const ['网络内容']);

    expect(provider.comicCallsFor('pixiv.ranking'), greaterThan(0),
        reason: '会话内保持的契约是"应用运行期间保持"，跨重启必须重拉');
    expect(find.text('网络内容'), findsOneWidget);
    expect(find.text('快照内容'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('档位 2：恢复之后的刷新仍走网络（恢复只限首次）', (tester) async {
    appdata.settings[exploreCachePolicySettingIndex] =
        exploreCachePolicyPersistent;
    await seedSnapshot(
        tester, _snapshotPayload(title: '快照内容', onlineGeneration: 0));

    await openRanking(tester, until: const ['快照内容']);
    expect(provider.comicCallsFor('pixiv.ranking'), 0,
        reason: '首次加载命中快照（榜单入口零网络）');

    // 下拉刷新：必须重新请求，而不是又读一次快照。
    // pixiv 榜单走 `_recommendList`（`CustomScrollView`），不是 `ListView`。
    await tester.fling(
        find.byType(CustomScrollView).first, const Offset(0, 320), 1200);
    await tester.pump(const Duration(milliseconds: 200));
    await pumpFeedAsync(tester, until: const ['网络内容']);

    expect(provider.comicCallsFor('pixiv.ranking'), greaterThan(0),
        reason: '刷新是用户显式要新数据（`_restoreAttempted` 已置位，不得再读快照）');
    expect(find.text('网络内容'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
