/// 007：已下载页多选选中框的**几何回归网**。
///
/// ## 为什么要有这个文件
///
/// 用户反馈：「已下载页多选的选择框不好看，感觉没包住，没有内边距。」
/// 根因是纯几何的（已核实）：选中装饰层原本是 `Positioned.fill` + 圆角 16，
/// 而它所在的 `Stack` 位于 `ClipRRect(circular(16))` **内部**，
/// 于是 `Border.all(1.6)` 以路径中线为基准向外的 0.8px 落在裁切范围之外被
/// **整条切掉**（直边只剩约 0.8px），且装饰层圆角与外轮廓逐像素重合 →
/// 框与卡片之间**零留白**。
///
/// 修法：装饰层内缩 [kSelectionInset]（3px），圆角同步减到 [kSelectionRadius]
/// （13），描边外沿 13.8 < 16 不再被裁，框与卡片之间露出 3px 卡片底色。
///
/// 本文件守的就是这两条**数值契约**：任何一次退化（改回 `Positioned.fill`、
/// 圆角忘同步、内缩量被顺手改掉）都会在这里红。
/// 注意它**不是**「选中时覆盖层存在」这种修改前也是绿的假断言。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/components/selection_frame_geometry.dart';
import 'package:picakeep/foundation/download_model.dart';
import 'package:picakeep/foundation/state_controller.dart';
import 'package:picakeep/pages/download_page.dart';

void main() {
  testWidgets(
      '已下载页选中框相对卡片左右各内缩 kSelectionInset，圆角同步减小',
      (tester) async {
    // 给每件作品一个**真实存在**的封面文件：否则 `coverFor` 会一路落到
    // `DownloadManager().getCover()`，而测试环境里下载根目录未初始化，
    // `_comicPath` 会因 `path == null` 抛 null check 异常 —— 那是测试环境缺件，
    // 不是我们要测的几何。`CustomDownloadedItem.localCoverPath` 要求文件存在。
    final cover =
        File('${Directory.systemTemp.path}/pk007_cover_${DateTime.now().microsecondsSinceEpoch}.png')
          ..writeAsBytesSync(const <int>[
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
          ]);
    addTearDown(() {
      if (cover.existsSync()) cover.deleteSync();
    });

    CustomDownloadedItem item(String id) => CustomDownloadedItem(
          downloadedEps: const <int>[1],
          id: id,
          name: '作品 $id',
          subTitle: '作者',
          tags: const <String>[],
          sourceKey: 'jm',
          sourceName: 'JM',
          cover: cover.path,
          comicId: id,
        );

    await tester.pumpWidget(const MaterialApp(home: DownloadPage()));
    await tester.pump();

    final logic = StateController.find<DownloadPageLogic>();

    // 直接塞两件作品并进多选态：本文件只关心几何，不关心真实扫描/加载链路
    // （真实链路由 download_favorite_refresh_test.dart 等既有测试覆盖）。
    logic.comics = <DownloadedItem>[item('jm777'), item('jm778')];
    logic.baseComics = List<DownloadedItem>.of(logic.comics);
    logic.selected = <bool>[true, false];
    logic.selectedNum = 1;
    logic.selecting = true;
    logic.update();
    await tester.pump();
    await tester.pump();

    final overlay = find.byKey(const ValueKey('download-selection-jm777'));
    expect(overlay, findsOneWidget,
        reason: '已下载页选中层必须带 ValueKey（007 步骤 7 补的锚点）');

    final card = find
        .ancestor(of: overlay, matching: find.byType(ClipRRect))
        .first;

    final overlaySize = tester.getSize(overlay);
    final cardSize = tester.getSize(card);

    expect(
      overlaySize.width,
      moreOrLessEquals(cardSize.width - 2 * kSelectionInset, epsilon: 0.01),
      reason: '框必须比卡片左右各窄 $kSelectionInset px —— '
          '这正是用户要的「内边距/包住」；改回 Positioned.fill 就只剩零留白',
    );
    expect(
      overlaySize.height,
      moreOrLessEquals(cardSize.height - 2 * kSelectionInset, epsilon: 0.01),
      reason: '上下同样内缩，否则框会贴着卡片上下边被裁',
    );

    // 描边完整可见的几何前提：装饰层圆角 + 半个描边宽度必须仍在外轮廓圆角内。
    const strokeHalf = 1.6 / 2;
    expect(
      kSelectionRadius + strokeHalf < kSelectionOuterRadius,
      isTrue,
      reason: '圆角 13 + 半个描边 0.8 = 13.8 必须 < 外轮廓 16，'
          '否则描边外沿仍会落进 ClipRRect 的裁切区被切掉',
    );

    final decoration =
        tester.widget<DecoratedBox>(overlay).decoration as BoxDecoration;
    expect(decoration.borderRadius,
        const BorderRadius.all(Radius.circular(kSelectionRadius)),
        reason: '装饰层圆角必须与内缩量同步（16 - 3 = 13），不能各改各的');

    expect(tester.takeException(), isNull);
  });
}
