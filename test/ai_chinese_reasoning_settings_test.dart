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

class _FailOnceSettingsStore extends InMemorySharedPreferencesStore {
  _FailOnceSettingsStore(List<String> previous)
      : super.withData({'flutter.settings': previous});
  bool failed = false;
  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (key == 'flutter.settings' && !failed) {
      failed = true;
      return false;
    }
    return super.setValue(valueType, key, value);
  }
}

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
    directory =
        await Directory.systemTemp.createTemp('pk_ai_chinese_reasoning_');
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

  test('default and old short settings remain off; only exact1 enables', () {
    expect(aiChineseReasoningSettingIndex, 174);
    expect(Appdata().settings[aiChineseReasoningSettingIndex], '0');
    expect(isAiChineseReasoningEnabled, isFalse);
    expect(readAiChineseReasoningEnabled(const []), isFalse);
    expect(readAiChineseReasoningEnabled(List.filled(95, '1')), isFalse);
    for (final value in [null, '', '0', 'true', '1 ', 'unknown']) {
      expect(normalizeAiChineseReasoningEnabled(value), '0');
    }
    expect(normalizeAiChineseReasoningEnabled('1'), '1');
  });

  test('awaited save reloads from disk and preserves thinking/display switches',
      () async {
    appdata.settings[aiThinkingEnabledSettingIndex] = '0';
    appdata.settings[aiShowReasoningSettingIndex] = '1';
    await setAiChineseReasoningEnabled(true);
    expect(isAiChineseReasoningEnabled, isTrue);
    expect(readDisk()[aiChineseReasoningSettingIndex], '1');
    final prefs = await SharedPreferences.getInstance();
    expect(
        prefs.getStringList('settings')![aiChineseReasoningSettingIndex], '1');
    final loaded = Appdata();
    await loaded.readSettings(prefs);
    expect(readAiChineseReasoningEnabled(loaded.settings), isTrue);
    expect(loaded.settings[aiThinkingEnabledSettingIndex], '0');
    expect(loaded.settings[aiShowReasoningSettingIndex], '1');
    await setAiChineseReasoningEnabled(false);
    expect(isAiChineseReasoningEnabled, isFalse);
    expect(readDisk()[aiChineseReasoningSettingIndex], '0');
    expect(appdata.settings[aiThinkingEnabledSettingIndex], '0');
    expect(appdata.settings[aiShowReasoningSettingIndex], '1');
  });

  test('cold read of short old disk resets absent preference to default',
      () async {
    final old = Appdata().settings.take(95).toList();
    await File('${App.dataPath}/settings').writeAsString(jsonEncode(old));
    final loaded = Appdata();
    loaded.settings[aiChineseReasoningSettingIndex] = '1';
    await loaded.readSettings(await SharedPreferences.getInstance());
    expect(loaded.settings.length, Appdata().settings.length);
    expect(readAiChineseReasoningEnabled(loaded.settings), isFalse);
    expect(readDisk()[aiChineseReasoningSettingIndex], '0');
  });

  test(
      'normal update fills short array and rejects invalid language preference',
      () async {
    appdata.settings = appdata.settings.take(95).toList();
    await appdata.updateSettings();
    expect(appdata.settings.length, Appdata().settings.length);
    expect(isAiChineseReasoningEnabled, isFalse);
    appdata.settings[aiChineseReasoningSettingIndex] = 'true';
    await appdata.updateSettings();
    expect(appdata.settings[aiChineseReasoningSettingIndex], '0');
    expect(readDisk()[aiChineseReasoningSettingIndex], '0');
  });

  test(
      'authoritative preferences failure restores live, disk and preferences values',
      () async {
    final previous = List<String>.from(appdata.settings);
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = _FailOnceSettingsStore(previous);
    await expectLater(setAiChineseReasoningEnabled(true), throwsStateError);
    expect(appdata.settings, previous);
    expect(isAiChineseReasoningEnabled, isFalse);
    expect(readDisk(), previous);
    expect((await SharedPreferences.getInstance()).getStringList('settings'),
        previous);
  });

  test(
      'same-version backup restores explicit174 and old backup retains current value',
      () async {
    await setAiChineseReasoningEnabled(true);
    final path = '${directory.path}/language.picadata';
    expect((await UserDataTransfer.export(outFile: path)).ok, isTrue);
    await setAiChineseReasoningEnabled(false);
    expect((await UserDataTransfer.import(path)).ok, isTrue);
    expect(readDisk()[aiChineseReasoningSettingIndex], '1');
    final loaded = Appdata();
    await loaded.readSettings(await SharedPreferences.getInstance());
    expect(readAiChineseReasoningEnabled(loaded.settings), isTrue);
    final beforeLegacy = readDisk();
    await File(path)
        .writeAsBytes(_package(Appdata().settings.take(95).toList()));
    expect((await UserDataTransfer.import(path)).ok, isTrue);
    expect(readDisk()[aiChineseReasoningSettingIndex], '1');
    expect(readDisk()[aiThinkingEnabledSettingIndex],
        beforeLegacy[aiThinkingEnabledSettingIndex]);
    expect(readDisk()[aiShowReasoningSettingIndex],
        beforeLegacy[aiShowReasoningSettingIndex]);
  });

  test(
      'same-version explicitoff/invalid normalize; unlisted high field stays current',
      () async {
    final unknown = Appdata().settings.length;
    final current = [...Appdata().settings, 'keep-unlisted'];
    current[aiChineseReasoningSettingIndex] = '1';
    await File('${App.dataPath}/settings').writeAsString(jsonEncode(current));
    final path = '${directory.path}/explicit-language.picadata';
    for (final value in ['0', 'bad-value']) {
      final incoming = [...Appdata().settings, 'overwrite-unlisted'];
      incoming[aiChineseReasoningSettingIndex] = value;
      await File(path).writeAsBytes(_package(incoming));
      expect((await UserDataTransfer.import(path)).ok, isTrue);
      expect(readDisk()[aiChineseReasoningSettingIndex], '0');
      expect(readDisk()[unknown], 'keep-unlisted');
    }
  });
}
