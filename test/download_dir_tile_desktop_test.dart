/// 「本应用下载目录」tile 的桌面端显示行为（计划 35 / P0+P1）。
///
/// 桌面端 `settings[22]` 为空时必须显示实际默认位置（`<AppSupport>/download`），
/// 不再显示「未设置 (应用内)」；Windows 上 POSIX 路径要出警告。整页
/// `SettingsPage` 会拉起下载库/迁移面板等重 IO，这里只挂载单个 tile。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/pages/settings/settings_page.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);

  final Directory root;

  Future<String> _dir(String name) async => p.join(root.path, name);

  @override
  Future<String?> getApplicationCachePath() => _dir('cache');

  @override
  Future<String?> getApplicationSupportPath() => _dir('support');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory workspace;
  late PathProviderPlatform savedPaths;
  late List<String> savedSettings;

  setUpAll(() async {
    savedPaths = PathProviderPlatform.instance;
    savedSettings = List.of(appdata.settings);
    workspace = await Directory.systemTemp.createTemp('picakeep_download_tile_');
    PathProviderPlatform.instance = _Paths(workspace);
    await App.init(
      dataPathOverride: p.join(workspace.path, 'data'),
      cachePathOverride: p.join(workspace.path, 'cache'),
    );
  });

  tearDownAll(() async {
    appdata.settings
      ..clear()
      ..addAll(savedSettings);
    PathProviderPlatform.instance = savedPaths;
    try {
      await workspace.delete(recursive: true);
    } catch (_) {}
  });

  setUp(() {
    appdata.settings[22] = '';
  });

  Future<void> pumpTile(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: buildDownloadDirTileForTest(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Windows 桌面空值：显示默认位置与实际默认路径，不显示「未设置 (应用内)」',
      (tester) async {
    if (!Platform.isWindows) {
      return;
    }
    await pumpTile(tester);

    final defaultRoot = p.join(workspace.path, 'support', 'download');
    expect(find.text('默认位置'), findsOneWidget);
    expect(find.text('App 数据目录：$defaultRoot'), findsOneWidget);
    expect(find.text('未设置 (应用内)'), findsNothing);
    expect(find.text('将使用应用私有目录 (文件管理器不可见)'), findsNothing);
  });

  testWidgets('Windows 桌面 POSIX 配置：显示原路径并警告实际使用默认位置',
      (tester) async {
    if (!Platform.isWindows) {
      return;
    }
    appdata.settings[22] = '/storage/emulated/0/1/pica/maga';
    await pumpTile(tester);

    final defaultRoot = p.join(workspace.path, 'support', 'download');
    expect(find.text('/storage/emulated/0/1/pica/maga'), findsOneWidget);
    expect(find.textContaining('Android 路径在 Windows 不可用'), findsOneWidget);
    expect(find.textContaining('实际使用默认位置：$defaultRoot'), findsOneWidget);
  });
}
