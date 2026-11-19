/// `_UserDataTransferTiles` 的两个导出入口（Android）与导入入口文案。
///
/// 用户诉求是“导出要能选保存位置”，并明确 Android 上**两个入口并存**：
/// 应用内目录选择器（需存储权限）+ 系统「保存到…」（SAF，不需要权限），
/// 且**不保留分享入口**。这里按平台注入点渲染真实 tile 并断言按钮集合，
/// 防止以后有人把某个入口删了/把分享加回来。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/pages/settings/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);

  final Directory root;

  Future<String> _dir(String name) async =>
      (await Directory(p.join(root.path, name)).create(recursive: true)).path;

  @override
  Future<String?> getApplicationCachePath() => _dir('cache');

  @override
  Future<String?> getApplicationSupportPath() => _dir('support');
}

void main() {
  late Directory workspace;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    workspace = await Directory.systemTemp.createTemp('picakeep_userdata_ui_');
    PathProviderPlatform.instance = _Paths(workspace);
    await App.init(
      dataPathOverride: p.join(workspace.path, 'data'),
      cachePathOverride: p.join(workspace.path, 'cache'),
    );
  });

  tearDownAll(() async {
    if (workspace.existsSync()) {
      await workspace.delete(recursive: true);
    }
  });

  setUp(UserDataTransferPlatformOverride.reset);
  tearDown(UserDataTransferPlatformOverride.reset);

  Future<void> pumpTiles(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: buildUserDataTransferTilesForTest(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Android：两个导出入口并存，且没有分享入口', (tester) async {
    UserDataTransferPlatformOverride.android = true;
    UserDataTransferPlatformOverride.desktop = false;
    await pumpTiles(tester);

    expect(find.text('选择位置导出'), findsOneWidget);
    expect(find.text('系统保存…'), findsOneWidget);
    expect(find.text('分享'), findsNothing);
  });

  testWidgets('桌面：只有一个「保存到…」', (tester) async {
    UserDataTransferPlatformOverride.android = false;
    UserDataTransferPlatformOverride.desktop = true;
    await pumpTiles(tester);

    expect(find.text('保存到…'), findsOneWidget);
    expect(find.text('选择位置导出'), findsNothing);
    expect(find.text('系统保存…'), findsNothing);
  });

  testWidgets('其它平台：保留分享兜底', (tester) async {
    UserDataTransferPlatformOverride.android = false;
    UserDataTransferPlatformOverride.desktop = false;
    await pumpTiles(tester);

    expect(find.text('分享'), findsOneWidget);
  });

  testWidgets('Android：导入入口说明走应用内 .picadata 选择', (tester) async {
    UserDataTransferPlatformOverride.android = true;
    UserDataTransferPlatformOverride.desktop = false;
    await pumpTiles(tester);

    expect(find.textContaining('.picadata'), findsWidgets);
  });

  testWidgets('导出按钮点击会先弹确认框（不会静默开始导出）', (tester) async {
    UserDataTransferPlatformOverride.android = true;
    UserDataTransferPlatformOverride.desktop = false;
    await pumpTiles(tester);

    await tester.tap(find.text('系统保存…'));
    await tester.pumpAndSettle();
    // 列表项的标题和确认框的标题都叫「导出用户数据」：用对话框专属的正文
    // 断言确认框真的出现（不静默开始导出）。
    expect(find.textContaining('不含已下载的漫画'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    expect(find.text('导出'), findsOneWidget);
  });
}