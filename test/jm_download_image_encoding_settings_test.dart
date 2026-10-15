// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/jm_download_image_encoding.dart';
import 'package:picakeep/foundation/comic_source_preferences.dart';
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

class _FailSettingsStore extends InMemorySharedPreferencesStore {
  _FailSettingsStore() : super.empty();
  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      key == 'flutter.settings'
          ? false
          : await super.setValue(valueType, key, value);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  final paths = PathProviderPlatform.instance;
  final originalPreferences = SharedPreferencesStorePlatform.instance;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('jm_encoding_settings_');
    PathProviderPlatform.instance = _Paths(directory.path);
    SharedPreferences.setMockInitialValues({});
    await App.init(dataPathOverride: '${directory.path}/app');
  });
  tearDownAll(() async {
    PathProviderPlatform.instance = paths;
    SharedPreferencesStorePlatform.instance = originalPreferences;
    await directory.delete(recursive: true);
  });
  test('missing and invalid legacy policy retain lossless default', () {
    expect(readJmDownloadImageEncoding(const []),
        JmDownloadImageEncoding.losslessPng);
    expect(JmDownloadImageEncoding.parse('unknown'),
        JmDownloadImageEncoding.losslessPng);
    expect(Appdata().settings[jmDownloadImageEncodingSettingIndex],
        'png-lossless');
  });
  test('failed persistence retains both authoritative disk and live choice',
      () async {
    appdata = Appdata();
    final prior = List<String>.from(appdata.settings);
    await File('${App.dataPath}/settings').writeAsString(jsonEncode(prior));
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = _FailSettingsStore();
    await expectLater(
        ComicSourcePreferences.save(
            {jmDownloadImageEncodingSettingIndex: 'jpeg-original100'}),
        throwsStateError);
    expect(appdata.settings, prior);
    expect(jsonDecode(await File('${App.dataPath}/settings').readAsString()),
        prior);
    SharedPreferences.setMockInitialValues({});
  });
  testWidgets(
      'production download settings save JPEG selection and reload without rewriting existing files',
      (tester) async {
    appdata = Appdata();
    final existing = File('${directory.path}/old-page.png');
    await tester.runAsync(() => existing.writeAsBytes([137, 80, 78, 71]));
    await tester.pumpWidget(MaterialApp(
        home: SettingsPage(
            initialPage: 8,
            packageInfoLoader: () async => PackageInfo(
                appName: 'Fixture',
                packageName: 'fixture',
                version: '1',
                buildNumber: '1'))));
    await tester.pumpAndSettle();
    final tile = find.byKey(const ValueKey('jm-download-image-encoding'));
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.textContaining('只影响新建下载任务'), findsOneWidget);
    expect(find.textContaining('重排后有损保存'), findsOneWidget);
    await tester
        .runAsync(() => tester.tap(find.text('原项目方式：JPEG（质量 100）').last));
    for (var n = 0;
        n < 60 &&
            readJmDownloadImageEncoding(appdata.settings) !=
                JmDownloadImageEncoding.legacyJpeg;
        n++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(readJmDownloadImageEncoding(appdata.settings),
        JmDownloadImageEncoding.legacyJpeg);
    final saved = jsonDecode((await tester.runAsync(
        () => File('${App.dataPath}/settings').readAsString()))!) as List;
    expect(saved[jmDownloadImageEncodingSettingIndex], 'jpeg-original100');
    expect(
        (await SharedPreferences.getInstance())
            .getStringList('settings')![jmDownloadImageEncodingSettingIndex],
        'jpeg-original100');
    final loaded = Appdata();
    await tester.runAsync(loaded.readData);
    expect(readJmDownloadImageEncoding(loaded.settings),
        JmDownloadImageEncoding.legacyJpeg);
    expect(await tester.runAsync(existing.readAsBytes), [137, 80, 78, 71]);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
}
