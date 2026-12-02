import 'dart:convert';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/comic_source_settings.dart';
import 'package:picakeep/pages/settings/comic_sources_settings.dart';
import 'package:picakeep/pages/settings/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/open.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => '$root/support';
  @override
  Future<String?> getApplicationCachePath() async => '$root/cache';
}

Future<void> _saved(WidgetTester tester) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
    await tester.pump(const Duration(milliseconds: 30));
    if (find.byType(LinearProgressIndicator).evaluate().isEmpty) {
      await tester.pumpAndSettle();
      return;
    }
  }
  fail('Production source preference write did not finish');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    if (Platform.isWindows) {
      open.overrideFor(
          OperatingSystem.windows,
          () => DynamicLibrary.open(
              '${Directory.current.path}/windows/sqlite3.dll'));
    }
    directory = await Directory.systemTemp.createTemp('source_manager_ui_');
    PathProviderPlatform.instance = _Paths(directory.path);
    await App.init(dataPathOverride: '${directory.path}/data');
    await ComicSource.init();
  });
  tearDownAll(() async {
    await directory.delete(recursive: true);
  });
  setUp(() {
    appdata.settings = Appdata().settings;
    // 40 计划：本文件验的是 Picacg/E-Hentai/JM/Nhentai 的源管理 UI 工作流；
    // R18 默认关闭会隐藏这四个源，需要显式开启四源可见。
    appdata.settings[comicSourceSettingsIndex] =
        ComicSourceSettings(r18SourcesVisible: true).encode();
    for (final source in ComicSource.sources) {
      source.data.clear();
    }
  });

  for (final size in [
    const Size(360, 780),
    const Size(640, 360),
    const Size(1280, 800)
  ]) {
    for (final brightness in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
            'source manager persistence/confirmation $size $brightness $scale',
            (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          Widget app() => MaterialApp(
              theme: ThemeData(brightness: brightness),
              builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!),
              home: SettingsPage(
                  initialPage: 7,
                  packageInfoLoader: () async => PackageInfo(
                      appName: 'Fixture',
                      packageName: 'fixture',
                      version: '1',
                      buildNumber: '1')));
          await tester.pumpWidget(app());
          await tester.pumpAndSettle();
          expect(find.byType(ComicSourcesSettings), findsOneWidget);
          expect(find.text('默认搜索源'), findsOneWidget);
          final pica = ComicSource.require('picacg');
          pica.data['retained-preference'] = 'neutral';
          final generation = pica.onlineGeneration;
          await tester.ensureVisible(find.text('Picacg').last);
          await tester.pumpAndSettle();
          expect(find.text('Picacg').last.hitTestable(), findsOneWidget);
          await tester.tap(find.text('Picacg').last);
          await tester.pumpAndSettle();
          final enabled = find.widgetWithText(SwitchListTile, '启用此源').first;
          await tester.ensureVisible(enabled);
          expect(tester.getSize(enabled).height, greaterThanOrEqualTo(48));
          await tester.runAsync(() async {
            await tester.tap(enabled);
            await Future<void>.delayed(const Duration(milliseconds: 30));
          });
          // The production page remains busy while its confirmation is open.
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.text('停用 Picacg'), findsOneWidget);
          await tester.runAsync(() async {
            await tester.tap(find.text('取消').last);
            await Future<void>.delayed(const Duration(milliseconds: 30));
          });
          await tester.pumpAndSettle();
          expect(pica.isEnabled, isTrue);
          expect(pica.onlineGeneration, generation);
          await tester.runAsync(() async {
            await tester.tap(enabled);
            await Future<void>.delayed(const Duration(milliseconds: 30));
          });
          await tester.pump(const Duration(milliseconds: 350));
          await tester.runAsync(() async {
            await tester.tap(find.text('确认').last);
            await Future<void>.delayed(const Duration(milliseconds: 30));
          });
          await tester.pump();
          await _saved(tester);
          expect(pica.isEnabled, isFalse);
          expect(pica.data['retained-preference'], 'neutral');
          expect(pica.onlineGeneration, greaterThan(generation));
          final saved = await tester.runAsync(() async =>
              (jsonDecode(await File('${App.dataPath}/settings').readAsString())
                      as List)
                  .cast<String>());
          expect(ComicSourceSettings.fromSettings(saved!).isEnabled('picacg'),
              isFalse);
          expect(
              (await SharedPreferences.getInstance()).getStringList('settings'),
              saved);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpWidget(app());
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Picacg').last);
          await tester.pumpAndSettle();
          expect(find.text('Picacg').last.hitTestable(), findsOneWidget);
          await tester.tap(find.text('Picacg').last);
          await tester.pumpAndSettle();
          final restored = find.widgetWithText(SwitchListTile, '启用此源').first;
          expect(tester.widget<SwitchListTile>(restored).value, isFalse);
          await tester.ensureVisible(restored);
          await tester.runAsync(() async {
            await tester.tap(restored);
            await Future<void>.delayed(const Duration(milliseconds: 30));
          });
          await _saved(tester);
          expect(pica.isEnabled, isTrue);
          expect(pica.data['retained-preference'], 'neutral');
          // Each real built-in preference section must remain reachable.
          for (final name in ['E-Hentai', '禁漫', 'Nhentai', 'Pixiv', 'Komiic']) {
            await tester.ensureVisible(find.text(name).last);
            await tester.pumpAndSettle();
            expect(find.text(name).last.hitTestable(), findsOneWidget);
            await tester.tap(find.text(name).last);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        });
      }
    }
  }
}
