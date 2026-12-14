import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 同一部 JS 作品的三种标识。源只接收 [comicId]，历史与本地收藏保留
/// [target]，下载库以 [downloadId] 区分不同源下的同号作品。
class JsComicIdentity {
  const JsComicIdentity(this.sourceKey, this.comicId);

  final String sourceKey;
  final String comicId;

  String get target => 'js:$sourceKey:$comicId';
  String get downloadId => 'js_${sha256.convert(utf8.encode('$sourceKey:$comicId'))}';

  static const _sourcePrefix = 'custom_js_';
  static const _targetPrefix = 'js:$_sourcePrefix';

  /// 只识别宿主写入的格式。作品 ID 可以是完整 URL，保留其中所有冒号。
  static JsComicIdentity? parseTarget(String target) {
    if (!target.startsWith(_targetPrefix)) return null;
    final separator = target.indexOf(':', _targetPrefix.length);
    if (separator <= _targetPrefix.length) return null;
    final id = target.substring(separator + 1).trim();
    if (id.isEmpty) return null;
    return JsComicIdentity(target.substring(3, separator), id);
  }

  /// 历史重开与直接进详情共用。普通站点 ID 原样通过。遇到宿主包装时，
  /// 仅允许原 JS 源或同站点的内置实现取出 ID，残缺、串源时终止请求。
  static String? comicIdFor(String sourceKey, String input) {
    var id = input.trim();
    while (id.startsWith(_targetPrefix)) {
      final ref = parseTarget(id);
      if (ref == null) return null;
      if (sourceKey != ref.sourceKey &&
          (sourceKey.startsWith('custom_') ||
              sourceKey.toLowerCase() !=
                  ref.sourceKey.substring(_sourcePrefix.length).toLowerCase())) {
        return null;
      }
      id = ref.comicId;
    }
    return id.isEmpty ? null : id;
  }
}
