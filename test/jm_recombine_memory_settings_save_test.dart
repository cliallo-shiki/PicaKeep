// 056 · 设置页「JM 图片重组内存上限」：选 256 先确认，确认后保存并重进保留。
//
// 单独一个文件：同文件内先出现过失败保存时，ComicSourcePreferences 的静态
// 保存链会在上一个 testWidgets 的 fake-async zone 里完成，后续保存在同一
// isolate 内会一直等待。拆文件 = 独立 isolate，避免测试脚手架互相污染。
library;

// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/jm_recombine_memory.dart';
import 'package:picakeep/foundation/settings_commit_coordinator.dart';
import 'package:picakeep/foundation/settings_layout_map.dart';
import 'package:picakeep/pages/settings/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getApplicationCachePath() async => '$root/cache';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  final paths = PathProviderPlatform.instance;
  final originalPreferences = SharedPreferencesStorePlatform.instance;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('jm_recombine_mem_save_');
    PathProviderPlatform.instance = _Paths(directory.path);
    SharedPreferences.setMockInitialValues({});
    await App.init(dataPathOverride: '${directory.path}/app');
  });
  tearDownAll(() async {
    PathProviderPlatform.instance = paths;
    SharedPreferencesStorePlatform.instance = originalPreferences;
    await directory.delete(recursive: true);
  });
  setUp(() async {
    SharedPreferences.resetStatic();
    SharedPreferences.setMockInitialValues({});
    SettingsCommitCoordinator.debugResetAllPathState();
    final settingsFile = File('${App.dataPath}/settings');
    if (await settingsFile.exists()) await settingsFile.delete();
    appdata = Appdata();
    // 18 计划：live 的版本章必须与当前布局一致；否则设置页保存把 226 的空串写
    // 回盘（「227 + 空章」阻断态），紧接着的 readData 会失败并读到默认值。
    appdata.settings[kSettingsLayoutVersionSlot] =
        kCurrentSettingsLayoutVersion;
  });

  File settingsFile() => File('${App.dataPath}/settings');

  Future<List<String>> readDiskSettings() async =>
      (jsonDecode(await settingsFile().readAsString()) as List).cast<String>();

  Widget settingsApp() => MaterialApp(
      home: Scaffold(
          body: SettingsPage(
              initialPage: 8,
              packageInfoLoader: () async => PackageInfo(
                  appName: 'Fixture',
                  packageName: 'fixture',
                  version: '1',
                  buildNumber: '1'))));

  Future<void> pumpUntil(WidgetTester tester, bool Function() ready,
      {String? reason}) async {
    for (var i = 0; i < 200 && !ready(); i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(ready(), isTrue, reason: reason);
  }

  JmRecombineMemoryLimit current() =>
      readJmRecombineMemoryLimit(appdata.settings);

  Future<void> openDialog(WidgetTester tester) async {
    final tile = find.byKey(const ValueKey('jm-recombine-memory'));
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
  }

  testWidgets('选 256 先弹确认；取消不改值，确认后保存并重进保留', (tester) async {
    await tester.pumpWidget(settingsApp());
    await tester.pumpAndSettle();
    await openDialog(tester);
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog), matching: find.text('256 MiB')));
    await tester.pumpAndSettle();
    final confirm = find.byType(AlertDialog);
    expect(
        find.descendant(of: confirm, matching: find.textContaining('256 MiB')),
        findsWidgets);
    await tester.tap(find.descendant(of: confirm, matching: find.text('取消')));
    await tester.pumpAndSettle();
    expect(current(), JmRecombineMemoryLimit.mib128);
    expect(find.byKey(const ValueKey('jm-recombine-memory')), findsOneWidget);

    await openDialog(tester);
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog), matching: find.text('256 MiB')));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog), matching: find.text('确认调高')));
    await tester.pump();
    await pumpUntil(tester, () => current() == JmRecombineMemoryLimit.mib256,
        reason: '确认后必须写入 256');
    final disk = await tester.runAsync(readDiskSettings);
    expect(disk![jmRecombineMemorySettingIndex], '256');
    expect(
        (await SharedPreferences.getInstance())
            .getStringList('settings')![jmRecombineMemorySettingIndex],
        '256');

    // 重进页面（新实例读盘）仍显示 256。
    final reloaded = Appdata();
    await tester.runAsync(reloaded.readData);
    expect(readJmRecombineMemoryLimit(reloaded.settings),
        JmRecombineMemoryLimit.mib256);
    await tester.pumpWidget(settingsApp());
    await tester.pumpAndSettle();
    final tile = find.byKey(const ValueKey('jm-recombine-memory'));
    await tester.ensureVisible(tile);
    expect(find.descendant(of: tile, matching: find.textContaining('256 MiB')),
        findsOneWidget);
    expect(find.descendant(of: tile, matching: find.textContaining('（默认）')),
        findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
}
