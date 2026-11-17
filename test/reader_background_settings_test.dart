/// 059 · 阅读器背景色（`settings[81]`）的持久化 / 归一化 / 升级 / 导入测试。
///
/// 覆盖本项目踩过的三条读写路径：
/// * `Appdata.readSettings` —— 启动读盘 / SharedPreferences；
/// * `Appdata.updateSettings` —— 设置页写回与脏值归一；
/// * `Appdata.readDataFromJson` —— 「导入配置」路径。
/// 以及旧 0/1 不迁移、短数组补默认、`.picadata` 前缀导入覆盖。
library;

// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/reader_background.dart';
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
    directory = await Directory.systemTemp.createTemp('pk_reader_bg_');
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

  Future<void> writeDiskWith(int index, String value) async {
    final stored = List<String>.from(Appdata().settings);
    while (stored.length <= index) {
      stored.add('');
    }
    stored[index] = value;
    await File('${App.dataPath}/settings')
        .writeAsString(jsonEncode(stored), flush: true);
  }

  Map<String, dynamic> fixture(List<Object?> incoming) =>
      jsonDecode(jsonEncode(<String, dynamic>{
        'settings': incoming,
        'firstUse': const <String>[],
        'blockingKeywords': const <String>[],
        'favoriteTags': const <String>[],
      })) as Map<String, dynamic>;

  test('默认值：81 = 2（跟随深色），旧 0/1 不入默认数组之外', () {
    expect(readerBackgroundSettingIndex, 81);
    final defaults = Appdata().settings;
    expect(defaults[readerBackgroundSettingIndex], '2');
    expect(ReaderBackgroundSetting.parse(defaults[readerBackgroundSettingIndex])
        .mode, ReaderBackgroundMode.followDark);
    // 不新增/不重排：只断言本档与相邻旧档仍在原位，不写死数组长度。
    expect(defaults[80], '1');
    expect(defaults[82], '111111');
  });

  test('旧值不迁移：盘上 0/1 读回仍是 0/1（白/黑）', () async {
    for (final raw in ['0', '1']) {
      await writeDiskWith(readerBackgroundSettingIndex, raw);
      final loaded = Appdata();
      await loaded.readSettings(await SharedPreferences.getInstance());
      expect(loaded.settings[readerBackgroundSettingIndex], raw,
          reason: '旧用户 "$raw" 必须原样保留，不得迁移成 2');
      expect(readDisk()[readerBackgroundSettingIndex], raw,
          reason: '归一化不得把旧值写回成 2');
    }
  });

  test('readSettings：合法值规范写回，非法/空值回落 2', () async {
    for (final (raw, expected) in [
      ('1', '1'),
      ('2', '2'),
      ('3', '3'),
      ('4:#aabbcc', '4:#AABBCC'),
      ('0:#aabbcc', '0:#AABBCC'),
      ('9', '2'),
      ('', '2'),
      ('4:#GGHHII', '4'),
    ]) {
      await writeDiskWith(readerBackgroundSettingIndex, raw);
      final loaded = Appdata();
      await loaded.readSettings(await SharedPreferences.getInstance());
      expect(loaded.settings[readerBackgroundSettingIndex], expected,
          reason: 'readSettings 必须归一化 "$raw"');
      expect(readDisk()[readerBackgroundSettingIndex], expected,
          reason: 'readSettings 的 settingsChanged 路径应把规范值写回盘：$raw');
    }
  });

  test('updateSettings：写回前同样归一化', () async {
    appdata = Appdata();
    appdata.settings[readerBackgroundSettingIndex] = '4:#aabbcc';
    await appdata.updateSettings();
    expect(appdata.settings[readerBackgroundSettingIndex], '4:#AABBCC');
    expect(readDisk()[readerBackgroundSettingIndex], '4:#AABBCC');

    appdata.settings[readerBackgroundSettingIndex] = 'x';
    await appdata.updateSettings();
    expect(appdata.settings[readerBackgroundSettingIndex], '2');
    expect(readDisk()[readerBackgroundSettingIndex], '2');
  });

  test('冷启动：自定义色与旧 0/1 都原样保留', () async {
    for (final raw in ['4:#112233', '0', '1']) {
      await writeDiskWith(readerBackgroundSettingIndex, raw);
      final restarted = Appdata();
      await restarted.readSettings(await SharedPreferences.getInstance());
      expect(restarted.settings[readerBackgroundSettingIndex], raw);
      expect(readDisk()[readerBackgroundSettingIndex], raw);
    }
  });

  test('短数组（81 项 = 0..80）升级：81 拿到默认 2 并写回', () async {
    final short = Appdata().settings.take(81).toList();
    await File('${App.dataPath}/settings')
        .writeAsString(jsonEncode(short), flush: true);
    final loaded = Appdata();
    // 让内存里先有个"错"的值，确认升级不是沿用内存残留。
    loaded.settings[readerBackgroundSettingIndex] = '1';
    await loaded.readSettings(await SharedPreferences.getInstance());
    expect(loaded.settings[readerBackgroundSettingIndex], '2');
    expect(readDisk()[readerBackgroundSettingIndex], '2');
  });

  test('readDataFromJson（导入配置）：归一化且 settings[22] 特例不回退', () {
    for (final (raw, expected) in [
      ('1', '1'),
      ('0', '0'),
      ('3', '3'),
      ('4:#aabbcc', '4:#AABBCC'),
      ('garbage', '2'),
    ]) {
      final data = Appdata();
      data.settings[22] = 'D:/local-download';
      // 先让内存留一个相反值，确认结果来自**导入内容**而不是残留。
      data.settings[readerBackgroundSettingIndex] = raw == '0' ? '1' : '0';
      final incoming = List<Object?>.from(Appdata().settings)
        ..[readerBackgroundSettingIndex] = raw
        ..[22] = 'Z:/imported-download';
      expect(data.readDataFromJson(fixture(incoming)), isTrue);
      expect(data.settings[readerBackgroundSettingIndex], expected,
          reason: '导入路径必须与 readSettings 用同一个归一化函数（"$raw"）');
      expect(data.settings[22], 'D:/local-download',
          reason: '既有的 22 号下载目录特例不得回退');
    }
  });

  test('readDataFromJson：短包缺失 81 时保留本机值，显式空串回落 2', () {
    final local = Appdata();
    local.settings[readerBackgroundSettingIndex] = '1';
    // 包短于 82 项：81 号槽根本没有被导入，本机值必须原样保留
    // （与 052/056 的"短包不覆盖新槽"一致；整个数组的归一化仍会执行）。
    final shortPack = List<Object?>.from(Appdata().settings).take(81).toList();
    expect(local.readDataFromJson(fixture(shortPack)), isTrue);
    expect(local.settings[readerBackgroundSettingIndex], '1',
        reason: '包内没有 81 号槽时不得凭空改写本机值');

    // 完整长度的包但 81 槽显式为空串 → 归一化为 2。
    final explicitEmpty = List<Object?>.from(Appdata().settings);
    explicitEmpty[readerBackgroundSettingIndex] = '';
    expect(local.readDataFromJson(fixture(explicitEmpty)), isTrue);
    expect(local.settings[readerBackgroundSettingIndex], '2');
  });

  test('UserDataTransfer.import：81 在前缀内会被包覆盖，旧包 >=82 项回白/黑',
      () async {
    for (final (raw, expected) in [
      ('1', '1'),
      ('0', '0'),
      ('3', '3'),
    ]) {
      // 本机先选自动义/跟随，确认导入确实覆盖了盘上的 81。
      await writeDiskWith(readerBackgroundSettingIndex, '2');
      final pack = List<String>.from(Appdata().settings);
      pack[readerBackgroundSettingIndex] = raw;
      final path = '${directory.path}/pack-$raw.picadata';
      await File(path).writeAsBytes(_package(pack));

      final result = await UserDataTransfer.import(path);
      expect(result.ok, isTrue, reason: result.message);
      expect(readDisk()[readerBackgroundSettingIndex], expected,
          reason: '81 属于导入前缀 0..94，旧包会覆盖它（既有语义）');

      final loaded = Appdata();
      await loaded.readSettings(await SharedPreferences.getInstance());
      expect(loaded.settings[readerBackgroundSettingIndex], expected);
    }
  });

  test('UserDataTransfer.import：短于 82 项的包不覆盖本机 81', () async {
    await writeDiskWith(readerBackgroundSettingIndex, '4:#112233');
    final oldPack = Appdata().settings.take(81).toList();
    final path = '${directory.path}/old81.picadata';
    await File(path).writeAsBytes(_package(oldPack));

    final result = await UserDataTransfer.import(path);
    expect(result.ok, isTrue, reason: result.message);
    expect(readDisk()[readerBackgroundSettingIndex], '4:#112233',
        reason: '包内没有 81 号槽时，本机值必须原样保留');

    final loaded = Appdata();
    await loaded.readSettings(await SharedPreferences.getInstance());
    expect(loaded.settings[readerBackgroundSettingIndex], '4:#112233');
  });
}
