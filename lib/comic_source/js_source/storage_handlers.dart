// 依据 venera 公开 JS API 文档（doc/js_api.md）自行实现；未复制其源码（GPL-3.0）。
//
// 存储类宿主方法的实现：load_setting / load_data / save_data / delete_data / isLogged。
//
// 为什么这些必须是**同步**返回：真实源大量同步使用，例如
//   let domain = this.loadSetting('apiDomain')   // 不能是 Promise
// 所以数据放在内存缓存里同步读，写操作改缓存后异步落盘。

import 'dart:async';

import 'package:picakeep/foundation/log.dart';
import 'package:picakeep/foundation/source_setting_declaration.dart';

/// 一个源在内存里的 `.data` 内容（等价于 `<key>.data` 的 JSON）。
typedef JsSourceData = Map<String, dynamic>;

/// 源声明的设置项：{ 键: { title, type, default, ... } }。
typedef JsDeclaredSettings = Map<String, Map<String, dynamic>>;

/// 处理存储类宿主方法。
///
/// [dataOf] 取某个源的内存数据（不存在时返回空 Map）。
/// [declaredSettingsOf] 取某个源声明的设置默认值。
/// [persist] 把某个源的完整 `.data` 落盘（调用方实现，本文件不碰文件系统）。
///
/// 返回普通值 —— flutter_qjs 会同步交给 JS，源可以直接用。
Object? handleStorageMessage(
  Map<dynamic, dynamic> message, {
  required JsSourceData Function(String jsKey) dataOf,
  required JsDeclaredSettings Function(String jsKey) declaredSettingsOf,
  required void Function(String jsKey, JsSourceData data) persist,
}) {
  final method = message['method'];
  final key = message['key'];
  if (method is! String || key is! String) {
    throw ArgumentError('存储方法需要 method 与 key');
  }

  switch (method) {
    case 'load_data':
      final dataKey = message['dataKey'];
      if (dataKey is! String) throw ArgumentError('load_data 缺少 dataKey');
      // 与 venera 语义一致：没存过就是 null（不是抛错）。
      return dataOf(key)[dataKey];

    case 'save_data':
      final dataKey = message['dataKey'];
      if (dataKey is! String) throw ArgumentError('save_data 缺少 dataKey');
      final data = dataOf(key);
      data[dataKey] = message['data'];
      persist(key, data);
      return null;

    case 'delete_data':
      final dataKey = message['dataKey'];
      if (dataKey is! String) throw ArgumentError('delete_data 缺少 dataKey');
      final data = dataOf(key);
      data.remove(dataKey);
      persist(key, data);
      return null;

    case 'load_setting':
      final settingKey = message['settingKey'];
      if (settingKey is! String) throw ArgumentError('load_setting 缺少 settingKey');
      // 三级回退，顺序不能变（与 venera js_engine.dart:165-170 一致）：
      //   ① 用户保存过的值 → ② 源声明的生效值（default / 第一个选项 / 类型兜底）
      //   → ③ 抛错
      final settings = dataOf(key)['settings'];
      if (settings is Map) {
        final saved = settings[settingKey];
        if (saved != null) return saved;
      }
      // ② 交给设置面板的同一个解析器算「没存过时的生效值」。
      //
      // 为什么不再只认 `default`：真实源大量省略 `default`（picacg.js 的
      // imageQuality 只有 options，jm.js 的 refreshDomains 是 callback），
      // venera 的前端面板对这类项按「第一个选项 / false / ''」显示；若这里仍
      // 抛错，用户在面板上看到「低」、源执行时却崩在 loadSetting 上。两处口径
      // 必须一致，所以共用 `resolveSourceSettingValue`（见其文件头注释）。
      final declared = declaredSettingsOf(key)[settingKey];
      if (declared != null) {
        final declaration = parseSourceSettings({settingKey: declared}).firstOrNull;
        if (declaration != null) {
          final resolved = resolveSourceSettingValue(declaration, null);
          if (resolved != null) return resolved;
        }
      }
      throw StateError('Setting not found: $settingKey');

    case 'isLogged':
      // P0 简化：有 account 数据即视为已登录；真实登录态由 P1 接管。
      final account = dataOf(key)['account'];
      return account != null;

    default:
      throw UnsupportedError('未实现的存储方法：$method');
  }
}

/// JS 源的 `ComicSource.key` 统一前缀。
///
/// 必须是 `custom_` 开头：`base_comic_codec.dart:27` 的 kind 分发只认内置源 +
/// `declarative` + `custom_` 前缀，其它一律抛 ArgumentError；
/// `download_model.dart:1079` 也只对 `custom_` 映射收藏类型。
String jsSourceKeyOf(String jsKey) => 'custom_js_$jsKey';

/// 写操作的异步落盘辅助：吞掉异常只记日志，不打断源。
///
/// 源不该因为磁盘写失败而整个搜索失败，所以这里不向上抛。
void persistSafely(Future<void> Function() write) {
  unawaited(write().catchError((Object error) {
    Log.warning('JS源存储', '落盘失败：$error');
  }));
}