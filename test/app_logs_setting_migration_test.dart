/// 049 号计划：`settings[176]`（AI 读取应用日志）的升级/导入迁移测试。
///
/// 覆盖三条路径：启动读盘（`readSettings`）、导入配置（`readDataFromJson`）、
/// `.picadata` 导入（`UserDataTransfer.import`，只覆盖前 95 项）。
library;

// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/ai/ai_settings.dart';
import 'package:picakeep/foundation/app.dart';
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
    directory = await Directory.systemTemp.createTemp('pk_app_logs_setting_');
    await App.init(
      dataPathOverride: '${directory.path}/data',
      cachePathOverride: '${directory.path}/cache',
    );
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

  test('默认值：数组 181 项，176 是新增且默认关闭，175 探索缓存仍在原位', () {
    expect(aiCapabilityReadAppLogsSettingIndex, 176);
    expect(aiCapabilitySettingIndex('read_app_logs'), 176);
    final defaults = Appdata().settings;
    // 181 = 0..180；180 是 06 的 AI 默认标签迁移版本槽（默认 '0'），
    // 追加在末尾，本文件负责的 176 与 175 都不动。
    expect(defaults.length, 181);
    expect(defaults[176], '0');
    expect(defaults[175], '0');
  });

  test('readSettings：旧 179 项数组升级到当前默认长度，176=0 且写回盘', () async {
    // 179 项是**旧输入**（0..178，052 之后、056 之前的老盘），故意保留旧长度以继续测升级。
    final old = Appdata().settings.take(179).toList();
    await File('${App.dataPath}/settings')
        .writeAsString(jsonEncode(old), flush: true);

    final loaded = Appdata();
    await loaded.readSettings(await SharedPreferences.getInstance());

    expect(loaded.settings.length, Appdata().settings.length);
    expect(loaded.settings[176], '0');
    expect(readDisk().length, Appdata().settings.length);
    expect(readDisk()[176], '0');
  });

  test('readDataFromJson：旧 179 项配置导入后补齐到当前默认长度，176=0', () {
    // 179 项仍是旧包输入，本用例测的是"补齐到当前默认长度"，不跟随历史值。
    final old = Appdata().settings.take(179).toList();
    final data = Appdata();
    final ok = data.readDataFromJson(<String, dynamic>{
      'settings': old,
      'firstUse': const <Object?>[],
      'blockingKeywords': const <Object?>[],
      'favoriteTags': const <Object?>[],
    });
    expect(ok, isTrue);
    expect(data.settings.length, Appdata().settings.length);
    expect(data.settings[176], '0');
  });

  test('UserDataTransfer.import：旧 179 项包不影响 176 开关，readSettings 归一为 0',
      () async {
    // 模拟老用户盘只有 179 项：导入补空串，下一次 readSettings 必须归一为 '0'。
    final oldDisk = Appdata().settings.take(179).toList();
    await File('${App.dataPath}/settings')
        .writeAsString(jsonEncode(oldDisk), flush: true);
    final path = '${directory.path}/old176.picadata';
    await File(path).writeAsBytes(_package(oldDisk));

    final result = await UserDataTransfer.import(path);
    expect(result.ok, isTrue);
    // 导入只补槽位、不落默认值：补齐目标是当前默认长度，不是历史 180。
    expect(readDisk().length, Appdata().settings.length);

    final loaded = Appdata();
    await loaded.readSettings(await SharedPreferences.getInstance());
    expect(loaded.settings[176], '0');
    expect(readDisk()[176], '0');
  });

  test('updateSettings / readDataFromJson 对 176 的脏值归一为 0', () async {
    appdata.settings[176] = 'true';
    await appdata.updateSettings();
    expect(appdata.settings[176], '0');
    expect(readDisk()[176], '0');

    final data = Appdata();
    final incoming = List<String>.from(Appdata().settings)..[176] = 'garbage';
    final ok = data.readDataFromJson(<String, dynamic>{
      'settings': incoming,
      'firstUse': const <Object?>[],
      'blockingKeywords': const <Object?>[],
      'favoriteTags': const <Object?>[],
    });
    expect(ok, isTrue);
    expect(data.settings[176], '0');
  });

  test('UserDataTransfer.import：本机该开关为默认关闭时导入旧包仍保持关闭', () async {
    final diskWithOff = List<String>.from(Appdata().settings);
    diskWithOff[176] = '0';
    await File('${App.dataPath}/settings')
        .writeAsString(jsonEncode(diskWithOff), flush: true);
    final path = '${directory.path}/old176b.picadata';
    await File(path).writeAsBytes(
      _package(Appdata().settings.take(179).toList()),
    );

    final result = await UserDataTransfer.import(path);
    expect(result.ok, isTrue);
    expect(readDisk()[176], '0');
  });
}
