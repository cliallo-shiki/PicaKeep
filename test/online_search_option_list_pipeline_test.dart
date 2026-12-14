// 91 号计划：JS 源 `search.optionList` 从声明到搜索页的完整链路 + 搜索源管理页。
//
// ## 为什么不能只测解析器
//
// 解析器测试（`option_chip_and_source_naming_test.dart`）只证明「一段 JSON 能被
// 解析成 Declaration」。真正会坏的是**中间两跳**：
//
//   JsSourceRecord.declaredSearchOptions
//     → ComicSource 注册时填进 SearchPageData.searchOptions / defaultOption
//     → OnlineSearchLogic 把它传给 `searchPageData.loadPage(..., option)`
//
// 这两跳任何一处漏了，用户看到的都是「有选项但点了没用」。所以这里用假引擎
// （`flutter_qjs` 原生库在测试环境不可用，见 `source_setting_callback_test.dart`）
// 直接验证：索引里有声明 → 注册出来的 SearchPageData 带着选项 → 选中值原样
// 传到 loadPage。
//
// 另外覆盖「老源升级」：索引里没有声明时 `upgradeLegacyJsSearchOptions` 会建引擎
// 现探、写回索引、刷新注册。
//
// ## 搜索源管理页
//
// 只验「勾选 / 取消 → 写进 ComicSourceSettings.pageOrder['search']」，以及
// `OnlineSearchLogic.searchableSources` 跟着变。页面自身的排版不在本测试范围。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/comic_source/js_source/engine.dart';
import 'package:picakeep/comic_source/js_source/search_option_list.dart';
import 'package:picakeep/comic_source/js_source/sources.dart';
import 'package:picakeep/comic_source/js_source/store.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/comic_source_settings.dart';
import 'package:picakeep/foundation/log_file_service.dart';
import 'package:picakeep/foundation/settings_commit_coordinator.dart';
import 'package:picakeep/foundation/settings_layout_map.dart';
import 'package:picakeep/network/base_comic.dart';
import 'package:picakeep/network/res.dart';
import 'package:picakeep/pages/online_search/online_search_logic.dart';
import 'package:picakeep/pages/online_search/search_sources_settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationCachePath() async => '$root/cache';
  @override
  Future<String?> getApplicationSupportPath() async => '$root/support';
}

/// 只回答 `search.optionList` 的假引擎。
///
/// `_readSearchOptions` 会调 `readPath('__jsSource', 'search.optionList')`，
/// 这里按 path 返回预置数据；其它路径统一返回 null（源没声明）。
class _OptionListHost extends JsEngineHost {
  _OptionListHost(this.optionList) : super(sourceKey: '__test__');

  final Object? optionList;
  int readCount = 0;

  @override
  Object? readPath(String globalName, String path) {
    readCount++;
    if (path == 'search.optionList') return optionList;
    return null;
  }

  @override
  Object? eval(String code, {String name = '<eval>'}) => null;
}

/// 把假引擎挂成「已建好引擎的运行时」，`runtimeFor` 会直接拿到它。
void _installRuntime(String jsKey, _OptionListHost host) {
  JsSources.runtimes[jsKey] = JsSourceRuntime(
    record: JsSourceRecord(
      key: jsKey,
      name: '选项测试源',
      version: '1.0.0',
      minAppVersion: '0.0.0',
      url: '',
      installedAt: DateTime.utc(2026),
    ),
    host: host,
    store: JsSourceStore(Directory.systemTemp),
  );
}

JsSourceRecord _record(String jsKey,
        {List<SearchOptionDeclaration> options = const []}) =>
    JsSourceRecord(
      key: jsKey,
      name: '选项测试源',
      version: '1.0.0',
      minAppVersion: '0.0.0',
      url: '',
      installedAt: DateTime.utc(2026),
      declaredSearchOptions: options,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory workspace;
  final originalPaths = PathProviderPlatform.instance;
  late List<ComicSource> originalSources;
  late List<String> originalSettings;

  setUpAll(() async {
    workspace = await Directory.systemTemp.createTemp('search_sources_91_');
    PathProviderPlatform.instance = _Paths(workspace.path);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await App.init(dataPathOverride: '${workspace.path}/data');
  });
  tearDownAll(() async {
    await LogFileService.instance.dispose();
    PathProviderPlatform.instance = originalPaths;
    for (var attempt = 0; attempt < 4 && await workspace.exists(); attempt++) {
      try {
        await workspace.delete(recursive: true);
      } on FileSystemException {
        if (attempt == 3) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });
  setUp(() async {
    // `ComicSourcePreferences.saveConfig` 走「协调器 + shared_preferences +
    // 真实 settings 文件」这条生产路径；这里按 r18 开关测试的做法把它复位成
    // 干净初始态，避免上一个用例写下的设置串到下一个。
    SharedPreferences.resetStatic();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    SettingsCommitCoordinator.debugResetAllPathState();
    final settingsFile = File('${App.dataPath}/settings');
    if (await settingsFile.exists()) await settingsFile.delete();
    appdata = Appdata();
    appdata.settings[kSettingsLayoutVersionSlot] =
        kCurrentSettingsLayoutVersion;
    appdata.settings[comicSourceSettingsIndex] =
        '{"version":1,"r18SourcesVisible":true}';
    originalSources = List.of(ComicSource.sources);
    originalSettings = List.of(appdata.settings);
    JsSources.index = {};
    JsSources.runtimes.clear();
    JsSources.resetSearchOptionProbesForTesting();
    ComicSource.resetJsOptionGroupCacheForTesting();
  });
  tearDown(() {
    JsSources.runtimes.clear();
    JsSources.index = {};
    JsSources.resetSearchOptionProbesForTesting();
    ComicSource.resetJsOptionGroupCacheForTesting();
    ComicSource.sources
      ..clear()
      ..addAll(originalSources);
    appdata.settings = originalSettings;
  });

  group('JsSourceRecord：searchOptions 落盘往返', () {
    test('有声明时写进 toJson、读回来一致', () {
      final declarations = SearchOptionDeclaration.fromJs([
        {
          'type': 'select',
          'options': ['mr-最新', 'mv-總排行'],
          'label': '排序',
        }
      ]);
      final record = _record('demo', options: declarations);
      final json = record.toJson();
      expect(json.containsKey('searchOptions'), isTrue);

      final restored = JsSourceRecord.tryParse(json)!;
      expect(restored.declaredSearchOptions, hasLength(1));
      expect(restored.declaredSearchOptions.single.options,
          {'mr': '最新', 'mv': '總排行'});
      expect(restored.declaredSearchOptions.single.label, '排序');
    });

    test('没有声明时不写这个键（索引里不出现空数组噪声）', () {
      expect(_record('demo').toJson().containsKey('searchOptions'), isFalse);
      // 老索引（没有这个键）解析出来是空列表，不是 null。
      final restored = JsSourceRecord.tryParse(_record('demo').toJson())!;
      expect(restored.declaredSearchOptions, isEmpty);
    });
  });

  group('ComicSource 注册：声明 → SearchPageData.searchOptions', () {
    test('索引里的声明变成 SearchPageData 的选项与默认值', () async {
      ComicSource.sources.clear();
      JsSources.index = {
        'demo': _record('demo',
            options: SearchOptionDeclaration.fromJs([
              {
                'type': 'select',
                'options': ['mr-最新', 'mv-總排行'],
                'label': '排序',
              }
            ])),
      };
      ComicSource.refreshJsSourceRegistrations();
      final source = ComicSource.find('custom_js_demo')!;
      final data = source.searchPageData!;
      expect(data.searchOptions.map((o) => o.value), ['mr', 'mv']);
      expect(data.searchOptions.map((o) => o.label), ['最新', '總排行']);
      // 只有一条声明 → 默认值取它的第一项（venera 同规则）。
      expect(data.defaultOption, 'mr');
    });

    test('源声明了多条 optionList 时只取第一条（单值契约的限制）', () async {
      ComicSource.sources.clear();
      JsSources.index = {
        'demo': _record('demo',
            options: SearchOptionDeclaration.fromJs([
              {
                'type': 'multi-select',
                'options': ['0-Misc', '1-Doujinshi'],
                'label': 'Category',
                'default': ['0'],
              },
              {
                'type': 'dropdown',
                'options': ['-<none>', '5-5'],
                'label': 'Min Stars',
              },
            ])),
      };
      ComicSource.refreshJsSourceRegistrations();
      final data = ComicSource.find('custom_js_demo')!.searchPageData!;
      // 只出现第一条声明的选项，不会把三条声明混成一排。
      expect(data.searchOptions.map((o) => o.value), ['0', '1']);
      // 多条声明时不给默认值（无法把多维默认值合成一个字符串）。
      expect(data.defaultOption, '');
    });

    test('索引里没有声明 → 选项为空（降级，不崩）', () {
      ComicSource.sources.clear();
      JsSources.index = {'demo': _record('demo')};
      ComicSource.refreshJsSourceRegistrations();
      final data = ComicSource.find('custom_js_demo')!.searchPageData!;
      expect(data.searchOptions, isEmpty);
      expect(data.defaultOption, '');
    });

    test('选中值原样传到 loadPage 的 option 实参', () async {
      ComicSource.sources.clear();
      JsSources.index = {
        'demo': _record('demo',
            options: SearchOptionDeclaration.fromJs([
              {
                'options': ['mr-最新', 'mv-總排行'],
              }
            ])),
      };
      ComicSource.refreshJsSourceRegistrations();
      final data = ComicSource.find('custom_js_demo')!.searchPageData!;
      // loadPage 内部会去建引擎；这里不关心引擎（会失败），只关心它收到了什么。
      final captured = <String>[];
      final logic = OnlineSearchLogic();
      final source = ComicSource.named(
        key: 'custom_js_demo',
        name: '选项测试源',
        requiresLogin: false,
        searchPageData: SearchPageData(
          loadPage: (keyword, page, option) async {
            captured.add(option);
            return const Res(<BaseComic>[]);
          },
          searchOptions: data.searchOptions,
          defaultOption: data.defaultOption,
        ),
      );
      ComicSource.sources
        ..clear()
        ..add(source);
      final query = logic.prepare(
          source,
          SearchQuery(
              sourceKey: source.key, inputKeyword: 'x', option: 'mv'));
      expect(query.option, 'mv');
      await source.searchPageData!.loadPage('x', 1, query.option);
      expect(captured, ['mv']);
    });
  });

  group('老源升级：索引里没有声明时现探并写回', () {
    test('探到声明后写进索引并刷新注册', () async {
      ComicSource.sources.clear();
      JsSources.index = {'legacy': _record('legacy')};
      // 假的存储层：`recordSearchOptions` 要落盘。这里用临时目录。
      JsSources.installStoreForTesting(JsSourceStore(workspace));
      _installRuntime(
          'legacy',
          _OptionListHost([
            {
              'type': 'select',
              'options': ['mr-最新'],
              'label': '排序',
            }
          ]));
      ComicSource.refreshJsSourceRegistrations();
      expect(ComicSource.find('custom_js_legacy')!.searchPageData!.searchOptions,
          isEmpty);

      await ComicSource.upgradeLegacyJsSearchOptions();

      expect(JsSources.index['legacy']!.declaredSearchOptions, hasLength(1));
      final data = ComicSource.find('custom_js_legacy')!.searchPageData!;
      expect(data.searchOptions.single.value, 'mr');
      JsSources.resetStoreForTesting();
    });

    test('源什么都没声明时保持空列表（下次冷启动还能再试）', () async {
      ComicSource.sources.clear();
      JsSources.index = {'legacy': _record('legacy')};
      JsSources.installStoreForTesting(JsSourceStore(workspace));
      _installRuntime('legacy', _OptionListHost(const []));
      ComicSource.refreshJsSourceRegistrations();

      await ComicSource.upgradeLegacyJsSearchOptions();

      expect(JsSources.index['legacy']!.declaredSearchOptions, isEmpty);
      JsSources.resetStoreForTesting();
    });

    test('已经登记过的源不会被重复探测', () async {
      ComicSource.sources.clear();
      JsSources.index = {
        'legacy': _record('legacy',
            options: SearchOptionDeclaration.fromJs([
              {
                'options': ['mr-最新'],
              }
            ])),
      };
      final host = _OptionListHost(const []);
      _installRuntime('legacy', host);
      ComicSource.refreshJsSourceRegistrations();

      await ComicSource.upgradeLegacyJsSearchOptions();

      expect(host.readCount, 0, reason: '索引里已有声明，不该再建引擎去探');
      expect(JsSources.index['legacy']!.declaredSearchOptions, hasLength(1));
    });
  });

  group('搜索源管理：pageOrder["search"]', () {
    /// 造 3 个可搜索源，避免依赖真实内置源。
    ComicSource fakeSource(String key, String name) => ComicSource.named(
          key: key,
          name: name,
          requiresLogin: false,
          searchPageData: SearchPageData(
            loadPage: (_, __, ___) async => const Res(<BaseComic>[]),
          ),
        );

    setUp(() {
      ComicSource.sources
        ..clear()
        ..addAll([
          fakeSource('alpha', 'Alpha'),
          fakeSource('beta', 'Beta'),
          fakeSource('gamma', 'Gamma'),
        ]);
    });

    test('没配置过时三个源都可见', () {
      expect(OnlineSearchLogic().searchableSources.map((s) => s.key),
          ['alpha', 'beta', 'gamma']);
    });

    test('配置后只显示勾选的源', () {
      final config = ComicSourceSettings.fromSettings(appdata.settings);
      config.pageOrder[comicSourceSearchSection] = ['alpha', 'gamma'];
      appdata.settings[comicSourceSettingsIndex] = config.encode();
      expect(OnlineSearchLogic().searchableSources.map((s) => s.key),
          ['alpha', 'gamma']);
    });

    testWidgets('取消勾选写回配置，源从可搜索列表里消失', (tester) async {
      await tester.pumpWidget(
          const MaterialApp(home: SearchSourcesSettingsPage()));
      await tester.pumpAndSettle();

      final beta = find.byKey(const ValueKey('search-source-beta'));
      expect(beta, findsOneWidget);
      await tester.tap(beta);
      // _saving 期间有 LinearProgressIndicator（无限循环动画），pumpAndSettle 会超时。
      await tester.pump();
      // 等到「配置里出现了一条有序列表」（= 真的落过盘），而不是等空列表：
      // 没配置过时 `pageOrder['search']` 也是空的，那个条件一开始就成立。
      await _waitForSearchSources(
          tester, (keys) => keys.isNotEmpty && !keys.contains('beta'));

      final saved = ComicSourceSettings.fromSettings(appdata.settings)
              .pageOrder[comicSourceSearchSection] ??
          const <String>[];
      expect(saved, containsAll(['alpha', 'gamma']));
      expect(saved, isNot(contains('beta')));
      expect(OnlineSearchLogic().searchableSources.map((s) => s.key),
          ['alpha', 'gamma']);
    });

    testWidgets('最后一个源不能被取消（至少保留一个）', (tester) async {
      final config = ComicSourceSettings.fromSettings(appdata.settings);
      config.pageOrder[comicSourceSearchSection] = ['alpha'];
      appdata.settings[comicSourceSettingsIndex] = config.encode();
      await tester.pumpWidget(
          const MaterialApp(home: SearchSourcesSettingsPage()));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('search-source-alpha')));
      await tester.pumpAndSettle();

      expect(find.text('至少保留一个搜索源'), findsOneWidget);
      expect(
          ComicSourceSettings.fromSettings(appdata.settings).pageOrder[
              comicSourceSearchSection]!,
          ['alpha']);
    });

    testWidgets('「全部显示」清空配置', (tester) async {
      final config = ComicSourceSettings.fromSettings(appdata.settings);
      config.pageOrder[comicSourceSearchSection] = ['alpha'];
      appdata.settings[comicSourceSettingsIndex] = config.encode();
      await tester.pumpWidget(
          const MaterialApp(home: SearchSourcesSettingsPage()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('全部显示'));
      await tester.pump();
      await _waitForSearchSources(tester, (keys) => keys.isEmpty);

      expect(
          ComicSourceSettings.fromSettings(appdata.settings).pageOrder[
              comicSourceSearchSection]!,
          isEmpty);
      expect(OnlineSearchLogic().searchableSources, hasLength(3));
    });
  });
}

/// 等异步 `ComicSourcePreferences.saveConfig` 把 live settings 发布出来。
///
/// settings 提交走真实文件 IO（fake clock 推不动 dart:io 的 Future），所以用
/// `runAsync` 给 IO 真实时间窗口；最多等 5 秒（与 r18 开关测试同一做法）。
Future<void> _waitForSearchSources(
  WidgetTester tester,
  bool Function(List<String> keys) settled,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    final keys = ComicSourceSettings.fromSettings(appdata.settings)
            .pageOrder[comicSourceSearchSection] ??
        const <String>[];
    if (settled(keys)) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
  fail('等待 pageOrder["search"] 写盘超时：当前 '
      '${ComicSourceSettings.fromSettings(appdata.settings).pageOrder[comicSourceSearchSection]}');
}

