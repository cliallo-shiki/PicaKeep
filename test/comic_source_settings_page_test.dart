import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/foundation/comic_source_settings.dart';
import 'package:picakeep/pages/settings/comic_sources_settings.dart';
import 'package:picakeep/pages/settings/settings_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    appdata.settings = Appdata().settings;
    // 40 计划：本文件验的是 Picacg 的展开设置；R18 默认关闭会隐藏 Picacg，
    // 因此主用例夹具需显式开启四源可见。默认隐藏由下方独立用例反向覆盖。
    appdata.settings[comicSourceSettingsIndex] =
        ComicSourceSettings(r18SourcesVisible: true).encode();
    ComicSource.sources..clear()..addAll(ComicSource.builtIn);
  });
  for (final theme in [ThemeData.light(), ThemeData.dark()]) {
    for (final size in [const Size(320, 640), const Size(1400, 900)]) {
      testWidgets('source settings ${theme.brightness} $size with large text', (tester) async {
        tester.view.physicalSize=size;
        tester.view.devicePixelRatio=1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(MaterialApp(theme:theme,
          builder:(context,child)=>MediaQuery(data:MediaQuery.of(context).copyWith(textScaler:const TextScaler.linear(1.8)),child:child!),
          home:const SettingsPage(initialPage:7)));
        await tester.pumpAndSettle();
        expect(find.byType(ComicSourcesSettings),findsOneWidget);
        expect(find.text('默认搜索源'),findsOneWidget);
        expect(tester.takeException(),isNull);
        await tester.ensureVisible(find.text('Picacg').last);
        await tester.tap(find.text('Picacg').last);
        await tester.pumpAndSettle();
        expect(find.text('搜索及分类默认排序'),findsOneWidget);
        expect(find.text('立即尝试签到'),findsOneWidget);
        expect(tester.takeException(),isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('R18 内置源默认关闭时源设置只列出 Pixiv/Komiic', (tester) async {
    // 反向断言：默认 false 时四个内置 R18 源不出现在源设置列表。
    appdata.settings[comicSourceSettingsIndex] =
        ComicSourceSettings().encode();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(
      home: SettingsPage(initialPage: 7),
    ));
    await tester.pumpAndSettle();

    expect(find.byType(ComicSourcesSettings), findsOneWidget);
    expect(find.text('Picacg'), findsNothing);
    expect(find.text('E-Hentai'), findsNothing);
    expect(find.text('禁漫'), findsNothing);
    expect(find.text('Nhentai'), findsNothing);
    // Pixiv 会同时出现在「默认搜索源」选项与源列表里，只要求至少存在。
    expect(find.text('Pixiv'), findsWidgets);
    expect(find.text('Komiic'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
