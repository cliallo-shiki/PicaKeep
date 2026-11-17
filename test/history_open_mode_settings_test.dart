/// 052 · 历史点击打开方式（`settings[178]`）的持久化 / 归一化 / 升级 / 导入测试。
///
/// 覆盖三条读写路径（本项目踩过的坑：只接一条会出现"导入后不生效"）：
/// * `Appdata.readSettings` —— 启动读盘 / SharedPreferences；
/// * `Appdata.readDataFromJson` —— 「导入配置」路径；
/// * `Appdata.updateSettings` —— 设置页写回与脏值归一；
/// 以及「老用户短数组升级拿默认值」「`.picadata` 导入不覆盖该槽」两个升级前提。
library;

// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/history_open_mode.dart';
import 'package:picakeep/foundation/user_data_transfer.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

Uint8List _package(List<String> settings) {
  final bytes = utf8.encode(jsonEncode(settings));
  return Uint8List.fromList(ZipEncoder()
      .encode(Archive()..addFile(ArchiveFile('appdata', bytes.length, bytes))));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  final previousStore = SharedPreferencesStorePlatform.instance;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('pk_history_open_mode_');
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

  Future<List<String>> writeDiskWith(int index, String value) async {
    final stored = List<String>.from(Appdata().settings);
    stored[index] = value;
    await File('${App.dataPath}/settings')
        .writeAsString(jsonEncode(stored), flush: true);
    return stored;
  }

  Map<String, dynamic> fixture(List<Object?> incoming) =>
      jsonDecode(jsonEncode(<String, dynamic>{
        'settings': incoming,
        'firstUse': const <String>[],
        'blockingKeywords': const <String>[],
        'favoriteTags': const <String>[],
      })) as Map<String, dynamic>;

  test('默认值：数组 181 项，178 默认 0，177 空占位、179 为 056 默认 128', () {
    expect(historyOpenModeSettingIndex, 178);
    final defaults = Appdata().settings;
    // 181 = 0..180；180 是 06 的 AI 默认标签迁移版本槽（默认 '0'），追加在末尾。
    expect(defaults.length, 181);
    expect(defaults[178], historyOpenModeDetailFirst);
    expect(defaults[177], '');
    expect(defaults[179], '128');
    // 上一批设置仍在原位 → 证明是**追加**不是插入。
    expect(defaults[175], '0');
    expect(defaults[176], '0');
  });

  test('readSettings：合法三档原样保留，非法值归一为 0', () async {
    for (final (raw, expected) in [
      ('2', '2'),
      ('1', '1'),
      ('0', '0'),
      ('bogus', '0'),
      ('9', '0'),
    ]) {
      await writeDiskWith(historyOpenModeSettingIndex, raw);
      final loaded = Appdata();
      await loaded.readSettings(await SharedPreferences.getInstance());
      expect(loaded.settings[historyOpenModeSettingIndex], expected,
          reason: 'readSettings 必须归一化 "$raw"');
    }
  });

  test('readDataFromJson（导入配置）：同样归一，且结果来自导入内容', () async {
    for (final (raw, expected) in [
      ('2', '2'),
      ('1', '1'),
      ('0', '0'),
      ('garbage', '0'),
    ]) {
      final data = Appdata();
      // 先让内存留一个相反值，确认结果来自**导入内容**而不是残留。
      data.settings[historyOpenModeSettingIndex] = raw == '2' ? '0' : '2';
      final incoming = List<Object?>.from(Appdata().settings)
        ..[historyOpenModeSettingIndex] = raw;
      expect(data.readDataFromJson(fixture(incoming)), isTrue);
      expect(data.settings[historyOpenModeSettingIndex], expected,
          reason: '导入路径必须与 readSettings 用同一个归一化函数（"$raw"）');
    }
  });

  test('旧用户短数组（179 项）升级：178 拿到 0、179 拿到 128 并写回盘到当前长度', () async {
    // 179 项 = 0..178（含 052 的 177 空占位与 178 打开方式），故意让 179 缺位。
    // 这是**旧输入** fixture：保持 179 项不动，继续测升级，不随默认长度上浮。
    final short = Appdata().settings.take(179).toList();
    await File('${App.dataPath}/settings')
        .writeAsString(jsonEncode(short), flush: true);
    // 让内存里先有个"错"的值，确认升级不是沿用内存残留。
    final loaded = Appdata();
    loaded.settings[historyOpenModeSettingIndex] = '2';
    await loaded.readSettings(await SharedPreferences.getInstance());
    expect(loaded.settings.length, Appdata().settings.length);
    expect(loaded.settings[historyOpenModeSettingIndex],
        historyOpenModeDetailFirst);
    expect(loaded.settings[179], '128');
    expect(readDisk().length, Appdata().settings.length);
    expect(readDisk()[historyOpenModeSettingIndex], historyOpenModeDetailFirst);
    expect(readDisk()[179], '128');
  });

  test('盘上空串/脏值：readSettings 后内存与盘上都是 0', () async {
    for (final raw in ['', 'true']) {
      await writeDiskWith(historyOpenModeSettingIndex, raw);
      final loaded = Appdata();
      await loaded.readSettings(await SharedPreferences.getInstance());
      expect(loaded.settings[historyOpenModeSettingIndex],
          historyOpenModeDetailFirst);
      expect(
          readDisk()[historyOpenModeSettingIndex], historyOpenModeDetailFirst);
    }
  });

  test('updateSettings：写回前同样归一化', () async {
    appdata.settings[historyOpenModeSettingIndex] = 'true';
    await appdata.updateSettings();
    expect(appdata.settings[historyOpenModeSettingIndex],
        historyOpenModeDetailFirst);
    expect(readDisk()[historyOpenModeSettingIndex], historyOpenModeDetailFirst);
  });

  test('冷启动保留（设置层代理）：写入 2 后新实例读盘仍为 2', () async {
    appdata.settings[historyOpenModeSettingIndex] = historyOpenModeAsk;
    await appdata.updateSettings();

    final restarted = Appdata();
    await restarted.readSettings(await SharedPreferences.getInstance());
    expect(restarted.settings[historyOpenModeSettingIndex], historyOpenModeAsk);
    expect(readDisk()[historyOpenModeSettingIndex], historyOpenModeAsk);
  });

  test('UserDataTransfer.import：旧 .picadata 不覆盖本档', () async {
    // 本机选择「每次询问」并落盘。
    await writeDiskWith(historyOpenModeSettingIndex, historyOpenModeAsk);
    // 导一份老包：内容取 179 项（不包含 179 号槽）。
    final oldPack = Appdata().settings.take(179).toList();
    final path = '${directory.path}/old179.picadata';
    await File(path).writeAsBytes(_package(oldPack));

    final result = await UserDataTransfer.import(path);
    expect(result.ok, isTrue, reason: result.message);
    expect(readDisk()[historyOpenModeSettingIndex], historyOpenModeAsk,
        reason: 'UserDataTransfer 只覆盖前 95 项，本档必须原样保留');

    final loaded = Appdata();
    await loaded.readSettings(await SharedPreferences.getInstance());
    expect(loaded.settings[historyOpenModeSettingIndex], historyOpenModeAsk);
  });
}
