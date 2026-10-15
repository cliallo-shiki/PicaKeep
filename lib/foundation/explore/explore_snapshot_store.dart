/// 探索页快照的落盘与读取。
///
/// 快照 ID 格式：`sourceKey|entryId|optionId|userId`。
/// 内部按 `sourceKey` 分子目录，支持按源整体清除。
///
/// 落盘位置：`App.dataPath/explore_snapshots/<sourceKey>/<sha1(rest)>.json`
/// 不在 `eraseCache()` 扫描范围内，不会被全局清缓存误删。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:picakeep/foundation/app.dart';

const int _kSnapshotVersion = 1;

class ExploreSnapshotStore {
  ExploreSnapshotStore._([String? dirOverride]) : _dirOverride = dirOverride;

  static final ExploreSnapshotStore instance = ExploreSnapshotStore._();

  /// 测试专用构造：传入临时目录，避免依赖全局 [App.dataPath]。
  @visibleForTesting
  static ExploreSnapshotStore forTesting(String dirPath) =>
      ExploreSnapshotStore._(dirPath);

  final String? _dirOverride;

  String get _baseDir =>
      _dirOverride ?? '${App.dataPath}/explore_snapshots';

  /// 把 snapshotId 拆成 (sourceKey, restHash)。
  /// snapshotId = `sourceKey|entryId|optionId|userId`
  (String, String) _split(String snapshotId) {
    final sep = snapshotId.indexOf('|');
    if (sep < 0) {
      return ('_other', sha1.convert(utf8.encode(snapshotId)).toString());
    }
    final sourceKey = snapshotId.substring(0, sep);
    final rest = snapshotId.substring(sep + 1);
    return (sourceKey, sha1.convert(utf8.encode(rest)).toString());
  }

  File _file(String snapshotId) {
    final (sourceKey, hash) = _split(snapshotId);
    return File('$_baseDir/$sourceKey/$hash.json');
  }

  /// 读取快照；文件不存在、版本不符、JSON 损坏时均返回 null。
  Future<Map<String, dynamic>?> load(String snapshotId) async {
    try {
      final file = _file(snapshotId);
      if (!await file.exists()) return null;
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      if (decoded['version'] != _kSnapshotVersion) return null;
      return Map<String, dynamic>.from(decoded as Map);
    } catch (_) {
      return null;
    }
  }

  /// 原子写：先写 .part 再 rename，与 illust_cover_size.dart 保持一致。
  /// 写盘失败只静默放弃，不对调用方抛异常。
  Future<void> save(String snapshotId, Map<String, dynamic> data) async {
    try {
      final file = _file(snapshotId);
      await file.parent.create(recursive: true);
      final payload = <String, dynamic>{
        'version': _kSnapshotVersion,
        ...data,
      };
      final encoded = jsonEncode(payload);
      final part = File('${file.path}.part');
      await part.writeAsString(encoded, flush: true);
      await part.rename(file.path);
    } catch (_) {}
  }

  /// 清除单个快照（及对应的 .part 临时文件）。
  Future<void> clear(String snapshotId) async {
    try {
      final file = _file(snapshotId);
      if (await file.exists()) await file.delete();
      final part = File('${file.path}.part');
      if (await part.exists()) await part.delete();
    } catch (_) {}
  }

  /// 清除某个源下的所有快照（账号切换 / 源被删时调用）。
  Future<void> clearForSource(String sourceKey) async {
    try {
      final dir = Directory('$_baseDir/$sourceKey');
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  /// 清除所有快照（全局清缓存场景）。
  Future<void> clearAll() async {
    try {
      final dir = Directory(_baseDir);
      if (!await dir.exists()) return;
      await for (final entity in dir.list()) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
  }
}
