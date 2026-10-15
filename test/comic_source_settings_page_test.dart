import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/pages/settings/comic_sources_settings.dart';
import 'package:picakeep/pages/settings/settings_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    appdata.settings = Appdata().settings;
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
}
