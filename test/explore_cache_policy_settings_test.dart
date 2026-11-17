/// 探索页缓存策略（`settings[175]`）的持久化与归一化测试。
///
/// 覆盖**两条**读写路径（这是本项目踩过的坑：只接一条会出现"导入后不生效"）：
/// * `Appdata.readSettings` —— 启动读盘 / SharedPreferences；
/// * `Appdata.readDataFromJson` —— 「导入配置」路径。
///
/// 以及"数组变长后旧用户升级能拿到默认值并被写回"这个升级前提。
library;

// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/explore/explore_cache_policy.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  final previousStore = SharedPreferencesStorePlatform.instance;

  setUpAll(() async {
    directory =
        await Directory.systemTemp.createTemp('pk_explore_cache_policy_');
    await App.init(
        dataPathOverride: '${directory.path}/data',
        cachePathOverride: '${directory.path}/cache');
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    appdata = Appdata();
    await File('${App.dataPath}/settings')
        .writeAsString(jsonEncode(appdata.settings), flush: true);
  });

  tearDownAll(() async {
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = previousStore;
    await directory.delete(recursive: true);
  });

  List<String> readDisk() =>
      (jsonDecode(File('${App.dataPath}/settings').readAsStringSync()) as List)
          .cast<String>();

  test('下标与默认值：175 是新增项，默认关闭，且数组长度为 181', () {
    expect(exploreCachePolicySettingIndex, 175);
    final defaults = Appdata().settings;
    // 181 = 0..180；180 是 06 的 AI 默认标签迁移版本槽，追加在末尾。
    expect(defaults.length, 181);
    expect(defaults[exploreCachePolicySettingIndex], exploreCachePolicyOff);
    // 上一项（174，AI 中文思考）仍在原位，说明是**追加**不是插入。
    expect(defaults[174], '0');
    // 049：176 是 AI 读取应用日志开关（默认关闭），进一步证明 175 是追加项。
    expect(defaults[176], '0');
  });

  test('归一化：只认精确的三档，其余一律回落关闭', () {
    expect(normalizeExploreCachePolicy('0'), '0');
    expect(normalizeExploreCachePolicy('1'), '1');
    expect(normalizeExploreCachePolicy('2'), '2');
    for (final value in [null, '', '3', '-1', '1 ', ' 1', 'true', 'session']) {
      expect(normalizeExploreCachePolicy(value), exploreCachePolicyOff,
          reason: '非法值 "$value" 必须回落关闭，不能把默认状态意外打开');
    }
  });

  test('保活判定：只有关闭档不算保活', () {
    expect(exploreCachePolicyKeepsAlive(exploreCachePolicyOff), isFalse);
    expect(exploreCachePolicyKeepsAlive(exploreCachePolicySession), isTrue);
    // 档位 2 在本计划内等同档位 1 —— 也必须算保活（否则三档里有一档什么都不做）。
    expect(exploreCachePolicyKeepsAlive(exploreCachePolicyPersistent), isTrue);
    expect(exploreCachePolicyKeepsAlive(null), isFalse);
    expect(exploreCachePolicyKeepsAlive('junk'), isFalse);
  });

  test('readSettings 路径：非法值归一为关闭，合法值原样保留', () async {
    for (final (raw, expected) in [
      ('2', '2'),
      ('1', '1'),
      ('0', '0'),
      ('bogus', '0'),
      ('9', '0'),
    ]) {
      final stored = List<String>.from(Appdata().settings);
      stored[exploreCachePolicySettingIndex] = raw;
      await File('${App.dataPath}/settings')
          .writeAsString(jsonEncode(stored), flush: true);
      final loaded = Appdata();
      await loaded.readSettings(await SharedPreferences.getInstance());
      expect(loaded.settings[exploreCachePolicySettingIndex], expected,
          reason: 'readSettings 必须归一化 "$raw"');
    }
  });

  test('readDataFromJson 导入路径：非法值同样归一为关闭', () async {
    Map<String, dynamic> fixture(List<Object?> incoming) =>
        jsonDecode(jsonEncode(<String, dynamic>{
          'settings': incoming,
          'firstUse': const <String>[],
          'blockingKeywords': const <String>[],
          'favoriteTags': const <String>[],
        })) as Map<String, dynamic>;

    for (final (raw, expected) in [
      ('2', '2'),
      ('garbage', '0'),
    ]) {
      final data = Appdata();
      // 先让内存里留一个相反的值，确认结果来自**导入内容**而不是残留。
      data.settings[exploreCachePolicySettingIndex] = raw == '2' ? '0' : '2';
      final incoming = List<Object?>.from(Appdata().settings)
        ..[exploreCachePolicySettingIndex] = raw;
      expect(data.readDataFromJson(fixture(incoming)), isTrue);
      expect(data.settings[exploreCachePolicySettingIndex], expected,
          reason: '导入路径必须与 readSettings 用同一个归一化函数（"$raw"）');
    }
  });

  test('旧用户的短数组升级：新项拿到默认值并被写回盘', () async {
    // 179 项是**旧输入**（0..178，056 之前的老盘）：保留旧长度以继续测升级。
    final short = Appdata().settings.take(179).toList();
    await File('${App.dataPath}/settings')
        .writeAsString(jsonEncode(short), flush: true);
    // 让内存里先有个"错"的值，确认升级不是沿用内存残留。
    final loaded = Appdata();
    loaded.settings[exploreCachePolicySettingIndex] = '2';
    await loaded.readSettings(await SharedPreferences.getInstance());
    expect(loaded.settings.length, Appdata().settings.length);
    expect(
        loaded.settings[exploreCachePolicySettingIndex], exploreCachePolicyOff);
    expect(readDisk()[exploreCachePolicySettingIndex], exploreCachePolicyOff);
  });

  test('删除该项后重开：回落默认关闭，不崩、不留空', () async {
    final without = List<String>.from(Appdata().settings);
    without[exploreCachePolicySettingIndex] = '';
    await File('${App.dataPath}/settings')
        .writeAsString(jsonEncode(without), flush: true);
    final loaded = Appdata();
    await loaded.readSettings(await SharedPreferences.getInstance());
    expect(
        loaded.settings[exploreCachePolicySettingIndex], exploreCachePolicyOff);
    expect(readDisk()[exploreCachePolicySettingIndex], exploreCachePolicyOff);
  });

  test('档位变更广播：通知计数自增，监听者收到一次', () {
    var hits = 0;
    void listener() => hits++;
    exploreCachePolicyVersion.addListener(listener);
    addTearDown(() => exploreCachePolicyVersion.removeListener(listener));
    final before = exploreCachePolicyVersion.value;
    notifyExploreCachePolicyChanged();
    expect(exploreCachePolicyVersion.value, before + 1);
    expect(hits, 1);
  });
}
