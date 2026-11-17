/// 065 · 收藏夹两处选中框迁移到 `ComicSelectionFrame` 后的**页面级**回归。
///
/// `local_favorite_tile_display_test.dart` 只直接构建 `LocalFavoriteTile`，
/// **不经过**页面里的选中容器；本文件补上这一层：
/// 真实 `LocalFavoritesManager`（隔离的临时 root + 真实 sqlite）→ `createFolder`
/// → `addComic` → pump 页面 → 长按选中 → 断言装饰参数。
///
/// 守的三条：
/// 1. 两处都是 `ComicSelectionFrame`：radius 12、margin 2/4、
///    border 1.2@75%、fill .14、无阴影无渐变；
/// 2. 选中后**卡片 Rect 不变**（旧 `AnimatedContainer` 的 `decoration` 会叠
///    1.2px padding，选中时内容被挤窄 1.2/边 —— 迁移后消失，这是修复不是回归）；
/// 3. 第二处（`LocalFavoritesFolder` 的 `ReorderableBuilder`）保留
///    `Key('${type.key}_${target}')` 挂在 `ComicSelectionFrame` 根上 —— 该包
///    强转 `key as ValueKey`，丢了会运行期 TypeError。
///
/// ⚠️ 不用 `pumpAndSettle`：页面 `_loading` 期的 `CircularProgressIndicator` 是
/// 无限动画，而真实 IO（sqlite/目录扫描）在 fake-async 里不会自己推进 ——
/// 这里统一用 [`_until`] + [`_flush`]（`runAsync` 让真实事件循环跑一会儿）。
library;

import 'dart:ffi';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/components/comic_selection_frame.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/comic_tile_display_config.dart';
import 'package:picakeep/foundation/local_data_source.dart';
import 'package:picakeep/foundation/local_favorite_group_service.dart';
import 'package:picakeep/foundation/local_favorites.dart';
import 'package:picakeep/foundation/pixiv_download_naming.dart';
import 'package:picakeep/pages/favorites/local_favorites.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/open.dart';

import 'support/cover_lifecycle_fixture.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getApplicationCachePath() async => p.join(root, 'cache');
}

FavoriteItem _item(String target) => FavoriteItem(
      target: target,
      name: '收藏条目 $target',
      coverPath: '',
      author: '',
      type: FavoriteType.jm,
      tags: const <String>[],
    );

Future<void> _flush(WidgetTester tester, [int count = 1]) async {
  for (var i = 0; i < count; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _until(
    WidgetTester tester, bool Function() ready, String reason) async {
  for (var i = 0; i < 350 && !ready(); i++) {
    await _flush(tester);
  }
  expect(ready(), isTrue, reason: reason);
}

BoxDecoration _frameDecoration(WidgetTester tester, Finder frame) {
  final box = tester.widget<DecoratedBox>(frame);
  return box.decoration as BoxDecoration;
}

Finder _frameDecorationOf(Finder frame) =>
    find.descendant(of: frame, matching: find.byType(DecoratedBox)).first;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    open.overrideFor(
      OperatingSystem.windows,
      () =>
          DynamicLibrary.open('${Directory.current.path}/windows/sqlite3.dll'),
    );
  }

  final manager = LocalFavoritesManager();
  final oldPaths = PathProviderPlatform.instance;
  late Directory workspace;
  late Directory root;
  late Directory downloadRoot;
  late List<String> settings;

  setUpAll(() async {
    workspace =
        await Directory.systemTemp.createTemp('pk065_fav_frame_workspace_');
    // 页面链路会读 `App.dataPath`（Pixiv 目录探测）；widget 测试没有 path_provider
    // 的插件通道，用假实现 + `App.init(dataPathOverride:)` 把它指到临时目录。
    PathProviderPlatform.instance = _Paths(workspace.path);
    await App.init(dataPathOverride: p.join(workspace.path, 'app'));
  });

  tearDownAll(() async {
    await closeCoverLifecycleFixture();
    PathProviderPlatform.instance = oldPaths;
    // App 单例（local_favorite.db / 本地库缓存）会继续持有该目录下的文件句柄，
    // Windows 上删除会抛 PathAccessException；临时目录交给系统清理即可，
    // 这里不把"删不掉"当成测试失败。
    try {
      if (await workspace.exists()) await workspace.delete(recursive: true);
    } on FileSystemException {
      // ignore: avoid_print
      print('[065] workspace 仍被 App 单例占用，跳过删除：${workspace.path}');
    }
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    settings = List<String>.of(appdata.settings);
    // 固定成英文，避免标签翻译带来的额外异步与文本差异。
    appdata.settings[50] = 'en';
    appdata.settings[comicTileDisplayConfigSettingIndex] = '{}';
    // Pixiv 专属下载目录留空（默认位置），落在 `App.dataPath` 下的临时目录。
    appdata.settings[pixivDownloadDirSettingIndex] = '';
    root = await Directory(p.join(
            workspace.path, 'case-${DateTime.now().microsecondsSinceEpoch}'))
        .create();
    downloadRoot = await Directory(p.join(workspace.path, 'dl')).create();
    // 让页面里的 `resolveCurrentDownloadPath()` 指到空目录
    // （不落到 path_provider，也不去扫真实下载）。
    appdata.settings[22] = downloadRoot.path;
    setManagedDataRootOverride(root.path);
    setManagedDataSourceMode(managedDataSourceModeCurrentOnly);
    // 只为跨用例初始化：正常路径上一条 tearDown 已经复位过；这里再复位一次是为了
    // 把「上一例在 tearDown 中途失败/抛异常」留下的 `_disposed` 残留清掉，
    // 不动任何业务状态，也不碰 group journal。
    await LocalFavoriteGroupService.instance.debugReset();
    await manager.init(dataRoots: [root.path]);
    // 建夹与加条目都是持久完成 Future：测试也必须 await，否则断言会跑在
    // 写入之前（旧同步签名掩盖过这一点）。
    await manager.createFolder('t');
    await manager.addComic('t', _item('1472970'));
  });

  tearDown(() async {
    // 顺序是硬约束：页面链路会让组服务在本例的 `root` 下开 sidecar（含 WAL），
    // 必须先让它 settle 在飞操作并**关库**，再关 legacy 句柄，最后复位单例。
    // `dispose()` 之后 `init()` 会直接以「收藏分组服务已关闭」失败，而下一例
    // 的 setUp 还要再 init，所以复位不能省。
    await LocalFavoriteGroupService.instance.dispose();
    await manager.dispose();
    await LocalFavoriteGroupService.instance.debugReset();
    // 封面侧只关**本次真的开过**的账本。`closeCoverLifecycleFixture()` 内部的
    // `CoverLifecycleStore.forCurrentRoot()` 会顺手把
    // `App.dataPath/cover_lifecycle/ledger.db` 打开（不存在就新建），无条件调用
    // 等于给没发布过封面的用例凭空造一份 DB 和句柄。这里按账本文件存在性判定，
    // 关的动作仍走 support，不复制它的收尾逻辑。
    if (await File(p.join(App.dataPath, 'cover_lifecycle', 'ledger.db'))
        .exists()) {
      await closeCoverLifecycleFixture();
    }
    setManagedDataRootOverride(null);
    appdata.settings
      ..clear()
      ..addAll(settings);
    // 不吞 `FileSystemException`：上面有任何句柄没关干净，就该让本例红在
    // 这一步并显示阶段，而不是靠 try/catch 洗成绿。
    if (await root.exists()) await root.delete(recursive: true);
  });

  testWidgets('主入口：选中后装饰符合设计规范，且卡片 Rect 不因选中变化', (tester) async {
    final selected = <FavoriteItem>[];
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(colorSchemeSeed: Colors.purple),
      home: Scaffold(
        body: ComicsPageView(folder: 't', selectedComics: selected),
      ),
    ));
    await _until(
      tester,
      () => find.byType(ComicSelectionFrame).evaluate().isNotEmpty,
      '主入口必须用共享选中框组件（ComicSelectionFrame）',
    );

    final frame = find.byType(ComicSelectionFrame);
    expect(frame, findsOneWidget);

    // 未选中：装饰层常在但颜色透明（R13：不要用 findsNothing 判断未选中）。
    final idle = _frameDecoration(tester, _frameDecorationOf(frame));
    expect(idle.color!.a, 0);
    expect((idle.border! as Border).top.color.a, 0);
    expect((idle.border! as Border).top.width, 1.2,
        reason: '描边宽度必须常驻，否则选中瞬间会跳布局');

    final sizeBefore = tester.getSize(frame);
    // 长按进入多选（真实用户路径）。
    await tester.longPress(find.text('收藏条目 1472970'));
    await _flush(tester, 20);
    expect(selected.length, 1, reason: '长按必须真实选中该条目');

    final decoration = _frameDecoration(tester, _frameDecorationOf(frame));
    expect(decoration.borderRadius, BorderRadius.circular(12),
        reason: '收藏夹卡片圆角 12，框必须同心');
    final border = decoration.border! as Border;
    expect(border.top.width, 1.2);
    expect(border.top.color.a, moreOrLessEquals(0.75, epsilon: 0.001));
    expect(decoration.color!.a, moreOrLessEquals(0.14, epsilon: 0.001));
    expect(decoration.gradient, isNull, reason: '收藏夹选中框无渐变');
    expect(decoration.boxShadow, isNull, reason: '收藏夹选中框无阴影');

    // 选中不再挤压内容：旧 AnimatedContainer 会因 decoration 的 1.2px 把内容
    // 挤窄 1.2/边，迁移到 DecoratedBox 后卡片尺寸应逐像素不变。
    // （只比 Size：进多选态后顶部选择栏出现，整块会下移，但**尺寸**不得变化。）
    expect(tester.getSize(frame), sizeBefore,
        reason: '选中前后卡片尺寸必须完全相等（065 明确修掉的 1.2px 副作用）');

    expect(tester.takeException(), isNull);
  });

  testWidgets('第二处：ReorderableBuilder 的 item Key 移到组件根上', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      theme: null,
      home: LocalFavoritesFolder(folderName: 't'),
    ));
    await _until(
      tester,
      () => find.byType(ComicSelectionFrame).evaluate().isNotEmpty,
      '第二处也必须用共享选中框组件',
    );
    // `ReorderableBuilder` 用 `AnimatedPositioned` 摆放 children：首帧只是
    // "创建"，位置要几帧后才稳定。少了这段，长按会打到滚动层空白处
    // （读到的文本坐标是 NEEDS-PAINT 的陈旧位置）。
    await _flush(tester, 30);

    // `ReorderableBuilder._wrapChildren` 会 `child.key as ValueKey`；
    // Key 若随被删掉的 `Padding` 一起消失，这里会 TypeError。
    // Key 形态是 `'${type.key}_${target}'`，jm 的 `type.key` 是 int 2。
    final itemKey = find.byKey(const Key('2_1472970'));
    expect(itemKey, findsOneWidget,
        reason: 'item Key 必须仍在树里，且挂在 ComicSelectionFrame 根上');
    expect(tester.widget(itemKey), isA<ComicSelectionFrame>(),
        reason: 'Key 必须原样移到 ComicSelectionFrame（ReorderableBuilder 硬依赖）');

    final sizeBefore = tester.getSize(itemKey);

    await tester.longPress(find.text('收藏条目 1472970'));
    await _flush(tester, 20);

    final decoration = _frameDecoration(tester, _frameDecorationOf(itemKey));
    expect(decoration.borderRadius, BorderRadius.circular(12));
    final border = decoration.border! as Border;
    expect(border.top.width, 1.2);
    expect(border.top.color.a, moreOrLessEquals(0.75, epsilon: 0.001));
    expect(decoration.color!.a, moreOrLessEquals(0.14, epsilon: 0.001));
    expect(decoration.gradient, isNull);
    expect(decoration.boxShadow, isNull);

    expect(tester.getSize(itemKey), sizeBefore, reason: '选中前后卡片尺寸必须完全相等');
    expect(tester.takeException(), isNull);
  });
}
