/// 056 · JM 图片重组内存上限（`settings[179]`）的持久化 / 归一化 / 升级 / 导入测试。
///
/// 覆盖三条读写路径（本项目踩过的坑：只接一条会出现"导入后不生效"）：
/// * `Appdata.readSettings` —— 启动读盘 / SharedPreferences；
/// * `Appdata.readDataFromJson` —— 「导入配置」路径（按备份值覆盖，缺失/非法回落 128）；
/// * `Appdata.updateSettings` —— 设置页写回与脏值归一；
/// 以及「老用户短数组升级」「`.picadata` 只覆盖前 95 项，不改 179」两个升级前提。
library;

// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/jm_recombine_memory.dart';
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
    directory = await Directory.systemTemp.createTemp('pk_jm_recombine_mem_');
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

  Future<Appdata> reload() async {
    final loaded = Appdata();
    await loaded.readSettings(await SharedPreferences.getInstance());
    return loaded;
  }

  Map<String, dynamic> fixture(List<Object?> incoming) =>
      jsonDecode(jsonEncode(<String, dynamic>{
        'settings': incoming,
        'firstUse': const <String>[],
        'blockingKeywords': const <String>[],
        'favoriteTags': const <String>[],
      })) as Map<String, dynamic>;

  test('三档定义与默认：128 / 192 / 256 MiB，缺失/非法一律回落 128', () {
    expect(jmRecombineMemorySettingIndex, 179);
    expect(defaultJmRecombineMemoryBytes, 128 << 20);
    expect(maximumJmRecombineMemoryBytes, 256 << 20);
    expect(JmRecombineMemoryLimit.values.map((e) => e.mib), [128, 192, 256]);
    expect(JmRecombineMemoryLimit.values.map((e) => e.bytes),
        [128 << 20, 192 << 20, 256 << 20]);
    expect(JmRecombineMemoryLimit.values.map((e) => e.value),
        ['128', '192', '256']);
    for (final limit in JmRecombineMemoryLimit.values) {
      expect(limit.label, '${limit.mib} MiB');
      expect(limit.warning, isNotEmpty);
      expect(parseJmRecombineMemoryLimit(limit.value), limit);
      expect(encodeJmRecombineMemoryLimit(limit), limit.value);
    }
    for (final raw in [null, '', '128.0', '999', 'abc', ' 192 ', 192]) {
      expect(parseJmRecombineMemoryLimit(raw), JmRecombineMemoryLimit.mib128,
          reason: 'raw=$raw');
      expect(normalizeJmRecombineMemoryLimit(raw), '128', reason: 'raw=$raw');
    }
    expect(readJmRecombineMemoryLimit(const []), JmRecombineMemoryLimit.mib128);
    expect(
        readJmRecombineMemoryLimit(
            List<String>.filled(jmRecombineMemorySettingIndex, '')),
        JmRecombineMemoryLimit.mib128);
    expect(
        readJmRecombineMemoryLimit(
            List<String>.filled(jmRecombineMemorySettingIndex + 1, '192')),
        JmRecombineMemoryLimit.mib192);
  });

  test('默认值：数组 181 项，179=128，177/178 保持 052 的落点，180 为迁移槽', () {
    final defaults = Appdata().settings;
    // 181 = 0..180；180 是 06 的 AI 默认标签迁移版本槽（默认 '0'），
    // 追加在 179 之后：本项仍是 179，前面的旧槽一个都不偏移。
    expect(defaults.length, 181);
    expect(defaults[jmRecombineMemorySettingIndex], '128');
    expect(defaults[177], '');
    expect(defaults[178], '0');
    expect(defaults[176], '0');
    // 末位新槽默认 '0'：这里只钉"它排在末尾且默认未迁移"，迁移逻辑归 A/I。
    expect(defaults[180], '0');
  });

  test('readSettings：旧 179 项数组（052 后）补齐到当前默认长度，179=128 且写回盘', () async {
    // 179 项是**旧输入**（0..178，052 之后、056 之前的老盘），保留旧长度以继续测升级。
    final old = Appdata().settings.take(179).toList();
    expect(old, hasLength(179));
    await File('${App.dataPath}/settings')
        .writeAsString(jsonEncode(old), flush: true);

    final loaded = Appdata();
    // 内存里先放一个相反值，确认升级不是沿用内存残留。
    loaded.settings[jmRecombineMemorySettingIndex] = '256';
    await loaded.readSettings(await SharedPreferences.getInstance());

    expect(loaded.settings.length, Appdata().settings.length);
    expect(loaded.settings[jmRecombineMemorySettingIndex], '128');
    expect(readDisk().length, Appdata().settings.length);
    expect(readDisk()[jmRecombineMemorySettingIndex], '128');
  });

  test('readSettings：052 之前的 177 项数组也补齐到当前默认长度，179=128', () async {
    final old = Appdata().settings.take(177).toList();
    expect(old, hasLength(177));
    await File('${App.dataPath}/settings')
        .writeAsString(jsonEncode(old), flush: true);

    final loaded = await reload();
    expect(loaded.settings.length, Appdata().settings.length);
    expect(loaded.settings[177], '');
    expect(loaded.settings[178], '0');
    expect(loaded.settings[jmRecombineMemorySettingIndex], '128');
    expect(readDisk(), hasLength(Appdata().settings.length));
  });

  test('readSettings：合法档位原样保留，空串/垃圾/越界值归一为 128', () async {
    for (final (raw, expected) in [
      ('128', '128'),
      ('192', '192'),
      ('256', '256'),
      ('', '128'),
      ('999', '128'),
      ('abc', '128'),
    ]) {
      final stored = List<String>.from(Appdata().settings);
      stored[jmRecombineMemorySettingIndex] = raw;
      await File('${App.dataPath}/settings')
          .writeAsString(jsonEncode(stored), flush: true);
      final loaded = await reload();
      expect(loaded.settings[jmRecombineMemorySettingIndex], expected,
          reason: 'readSettings 必须归一化 "$raw"');
      expect(readDisk()[jmRecombineMemorySettingIndex], expected,
          reason: '写回盘也必须归一化 "$raw"');
    }
  });

  test('readDataFromJson：按备份值覆盖（含 179），缺失/非法回落 128', () {
    for (final (incoming, expected) in [
      ('192', '192'),
      ('256', '256'),
      ('128', '128'),
      ('999', '128'),
      ('', '128'),
    ]) {
      final data = Appdata();
      // 先让内存留一个相反值，确认结果来自导入内容。
      data.settings[jmRecombineMemorySettingIndex] = '128';
      final list = List<Object?>.from(Appdata().settings)
        ..[jmRecombineMemorySettingIndex] = incoming;
      expect(data.readDataFromJson(fixture(list)), isTrue);
      expect(data.settings.length, Appdata().settings.length);
      expect(data.settings[jmRecombineMemorySettingIndex], expected,
          reason: 'imported=$incoming');
    }

    // 052 之后的 179 项旧备份没有 179 号槽：导入后必须落 128，
    // 不能沿用本机当前选择（否则"导入旧配置"会静默保留高内存档）。
    final data = Appdata();
    data.settings[jmRecombineMemorySettingIndex] = '256';
    final oldPack = Appdata().settings.take(179).toList();
    expect(data.readDataFromJson(fixture(oldPack)), isTrue);
    expect(data.settings.length, Appdata().settings.length);
    expect(data.settings[jmRecombineMemorySettingIndex], '128');
  });

  test('updateSettings：写回前同样归一化，盘上长度跟当前默认', () async {
    for (final (raw, expected) in [
      ('192', '192'),
      ('256', '256'),
      ('true', '128'),
      ('', '128'),
    ]) {
      appdata.settings[jmRecombineMemorySettingIndex] = raw;
      await appdata.updateSettings();
      expect(appdata.settings[jmRecombineMemorySettingIndex], expected);
      expect(readDisk()[jmRecombineMemorySettingIndex], expected);
      expect(readDisk(), hasLength(Appdata().settings.length));
    }
  });

  test('冷启动保留：写入 192 后新实例读盘仍为 192', () async {
    appdata.settings[jmRecombineMemorySettingIndex] = '192';
    await appdata.updateSettings();

    final restarted = await reload();
    expect(restarted.settings[jmRecombineMemorySettingIndex], '192');
    expect(readDisk()[jmRecombineMemorySettingIndex], '192');
  });

  test('UserDataTransfer.import：旧 .picadata 只覆盖前 95 项，不改 179', () async {
    appdata.settings[22] = '${directory.path}/downloads';
    appdata.settings[jmRecombineMemorySettingIndex] = '192';
    await appdata.updateSettings();

    final oldPack = Appdata().settings.take(95).toList();
    final path = '${directory.path}/old95.picadata';
    await File(path).writeAsBytes(_package(oldPack));

    final result = await UserDataTransfer.import(path);
    expect(result.ok, isTrue, reason: result.message);
    expect(readDisk()[jmRecombineMemorySettingIndex], '192',
        reason: 'UserDataTransfer 只覆盖前 95 项，179 必须原样保留');

    final loaded = await reload();
    expect(loaded.settings[jmRecombineMemorySettingIndex], '192');
  });
}
