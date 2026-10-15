/// 007：选中框「包住卡片 / 有内边距」的**逐像素**证据（替代真机对照截图）。
///
/// ## 为什么要用像素数代替截图
///
/// 用户抱怨的是**观感**（"感觉没包住、没有内边距"），而本轮按 harness 铁律
/// 不跑 `flutter build`（构建由最后统一的门禁 agent 负责），因此出不了真机
/// 对照截图。退而求其次、但**可证伪**的办法：把与真实卡片几何等价的微缩结构
/// 真实光栅化（`RepaintBoundary.toImage()`），然后**数像素**。
///
/// ## 实测出来的结论（比预期更具体）
///
/// 在 3x 光栅下量同一张卡片（`ClipRRect(circular(16))`，160×160 逻辑像素：
/// 栅格 480×480），取**竖直中线**那一行（`y = 240`）：
///
/// | 写法 | 卡片左边界起、到第一个描边像素之间的底色像素数 | 该行描边"墨量" |
/// |---|---|---|
/// | `Positioned.fill`（改动前） | **0** | 9.59 |
/// | 内缩 3px（改动后） | **9**（= 3 逻辑像素） | 9.96 |
///
/// 两条读法：
///
/// 1. **「没包住」的真实含义**：描边**贴着卡片外轮廓**，框与卡片之间一个像素的
///    间隔都没有（gap = 0）。内缩后框离开卡片 3 逻辑像素，卡片底色在框外露出
///    —— 这才叫"有内边距"。
/// 2. **「被裁掉一半」不像直觉那样体现为"变细"**：直边处改动前后墨量几乎相同
///    （9.59 vs 9.96），因为 `Border.all` 以路径中线为准、外侧 0.8px 被裁掉之后
///    剩下的内侧 0.8px 仍然**满覆盖**地画在同一位置的像素上。所以"变细"这个
///    直觉判据是**测不出来**的 —— 这一点是本文件踩过的坑，别再用它当断言。
///    真正能测的是**位置**（描边起点是否离开卡片边界）与"整条框是否都在裁切区内"。
///
/// 本文件因此只断言**位置**这一条可测事实，并把墨量作为辅助信息打印出来。
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/components/selection_frame_geometry.dart';

/// 描边色（蓝）判定：抗锯齿边缘是混合色，一律算"可见"。
bool _isStroke(int r, int g, int b) => b > 150 && b - r > 60 && b - g > 60;

/// 光栅化一次；`inset` 决定用「内缩」还是「`Positioned.fill`」写法。
Future<({Uint8List bytes, int width, int height})> _rasterize(
  WidgetTester tester, {
  required bool inset,
}) async {
  const cardSide = 160.0;
  final key = GlobalKey();

  final overlay = DecoratedBox(
    decoration: BoxDecoration(
      // 填充用纯白（非描边色），把"描边像素"与"填充像素"分开
      color: const Color(0xFFFFFFFF),
      border: Border.all(color: const Color(0xFF0B57D0), width: 1.6),
      borderRadius: BorderRadius.circular(
        inset ? kSelectionRadius : kSelectionOuterRadius,
      ),
    ),
  );

  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: RepaintBoundary(
          key: key,
          child: SizedBox(
            width: cardSide,
            height: cardSide,
            child: ClipRRect(
              // 卡片外轮廓：与真实页面同值 16
              borderRadius: BorderRadius.circular(kSelectionOuterRadius),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const DecoratedBox(
                    // 卡片底色：与描边/填充都不同色，它露出来就是"留白"
                    decoration: BoxDecoration(color: Color(0xFF202124)),
                  ),
                  if (inset)
                    Positioned(
                      top: kSelectionInset,
                      left: kSelectionInset,
                      right: kSelectionInset,
                      bottom: kSelectionInset,
                      child: overlay,
                    )
                  else
                    Positioned.fill(child: overlay),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();

  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  // 两个必须点：
  // 1. `toImage()` 走真实光栅线程，在 flutter_test 的假时钟下不会推进 ——
  //    必须放进 `runAsync`，否则测试会一直挂到超时（本文件第一版就这么挂过）。
  // 2. `pixelRatio: 3` —— 默认 1x 时 1 设备像素 = 1 逻辑像素，1.6px 的描边只剩
  //    2 个像素，亚像素级的差异会被抗锯齿吸收掉（第一版就是因此在 1x 下量出
  //    "两者都是 2 像素"的假结论）。
  final ui.Image image =
      (await tester.runAsync(() => boundary.toImage(pixelRatio: 3)))!;
  addTearDown(image.dispose);
  final data = (await tester.runAsync<ByteData?>(
      () => image.toByteData(format: ui.ImageByteFormat.rawRgba)))!;

  return (
    bytes: data.buffer.asUint8List(),
    width: image.width,
    height: image.height,
  );
}

/// 量一条扫描线：从卡片左边界起、到第一个描边像素之间的底色像素数，
/// 以及整行的描边"墨量"（按蓝通道偏离底色的程度加权，抗锯齿边缘按覆盖计）。
({int gap, double ink}) _scanRow(
    ({Uint8List bytes, int width, int height}) img, int y) {
  var gap = 0;
  var sawStroke = false;
  var ink = 0.0;
  for (var x = 0; x < img.width; x++) {
    final o = (y * img.width + x) * 4;
    final r = img.bytes[o];
    final g = img.bytes[o + 1];
    final b = img.bytes[o + 2];
    if (!sawStroke) {
      if (_isStroke(r, g, b)) {
        sawStroke = true;
      } else {
        gap++;
      }
    }
    // 以蓝通道偏离的归一化程度计墨量（描边蓝 b=208/r=11，底色 r=b 时贡献 0）
    ink += (b - r).clamp(0, 197) / (208 - 11);
  }
  return (gap: gap, ink: ink);
}

void main() {
  testWidgets('内缩后框与卡片外轮廓之间露出留白；改动前是零间隔', (tester) async {
    const ratio = 3;
    final fill = await _rasterize(tester, inset: false);
    final inset = await _rasterize(tester, inset: true);

    final midY = fill.height ~/ 2;
    final fillRow = _scanRow(fill, midY);
    final insetRow = _scanRow(inset, midY);

    // ignore: avoid_print
    print('[007] raster=${fill.width}x${fill.height} midY=$midY '
        'fill(gap=${fillRow.gap}, ink=${fillRow.ink.toStringAsFixed(2)}) '
        'inset(gap=${insetRow.gap}, ink=${insetRow.ink.toStringAsFixed(2)})');

    // ── 核心断言：留白 ──
    // 改动前：描边像素直接落在卡片左边界（gap = 0）。
    expect(fillRow.gap, 0,
        reason: '基线自检：`Positioned.fill` 写法下描边贴着卡片外轮廓，'
            '这正是用户抱怨的"没包住 / 零内边距"');
    // 改动后：卡片底色先露出 kSelectionInset 逻辑像素，才轮到描边。
    expect(
      insetRow.gap,
      (kSelectionInset * ratio).round(),
      reason: '框左边必须离开卡片外轮廓 $kSelectionInset 逻辑像素'
          '（3 × $ratio 栅格像素）；这是"有内边距"的可测量定义',
    );

    // ── 辅助：描边墨量不应因为内缩而减少 ──
    // 直边处改动前后墨量本来就接近（外侧半个被裁后，内侧半个仍满覆盖），
    // 所以这条只保证"没有把描边搞淡/搞丢"，不作为修复的判据。
    expect(
      insetRow.ink,
      greaterThanOrEqualTo(fillRow.ink * 0.95),
      reason: '内缩不应让描边变淡（否则是把线画丢了，不是把框挪进来了）',
    );
  });
}
