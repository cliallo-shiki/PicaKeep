/// 探索页快照封面 pin 表。
///
/// 被 pin 的磁盘路径不会被 [OnlineImageCache.trim] 或 [eraseCache] 删除，
/// 也不会被 [ImageDiskQuota] 的 LRU 清理掉。
///
/// 落盘位置：`App.cachePath/online_images/pinned_covers.json`
/// 与被 pin 的文件在同一目录，[eraseCache] 扫描该目录时会同时跳过此文件和
/// 被 pin 的文件，因此不会误删。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:picakeep/foundation/app.dart';

class OnlineCoverPinStore {
  OnlineCoverPinStore._([String? fileOverride]) : _fileOverride = fileOverride;

  static final OnlineCoverPinStore instance = OnlineCoverPinStore._();

  /// 测试专用构造：传入临时文件路径，避免依赖全局 [App.cachePath]。
  @visibleForTesting
  static OnlineCoverPinStore forTesting(String filePath) =>
      OnlineCoverPinStore._(filePath);

  final String? _fileOverride;

  /// 内存缓存：已 pin 的路径集合（归一化后的路径）。null 表示尚未从磁盘加载。
  Set<String>? _cache;

  String get _filePath =>
      _fileOverride ??
      '${App.cachePath}${Platform.pathSeparator}online_images'
          '${Platform.pathSeparator}pinned_covers.json';

  /// 路径归一化：Windows 下转小写并统一斜杠，其余平台保持原样。
  String _key(String path) {
    if (Platform.isWindows) {
      return path.toLowerCase().replaceAll('\\', '/');
    }
    return path;
  }

  Future<Set<String>> _load() async {
    if (_cache != null) return _cache!;
    try {
      final file = File(_filePath);
      if (!await file.exists()) {
        _cache = {};
        return _cache!;
      }
      final raw = jsonDecode(await file.readAsString());
      if (raw is! List) {
        _cache = {};
        return _cache!;
      }
      _cache = {for (final e in raw) if (e is String) _key(e)};
    } catch (_) {
      _cache = {};
    }
    return _cache!;
  }

  Future<void> _flush() async {
    try {
      final file = File(_filePath);
      await file.parent.create(recursive: true);
      final part = File('${file.path}.part');
      await part.writeAsString(
        jsonEncode((_cache ?? <String>{}).toList()),
        flush: true,
      );
      await part.rename(file.path);
    } catch (_) {}
  }

  /// 返回当前 pin 表（已从磁盘加载的副本）。
  Future<Set<String>> pinnedPaths() async {
    return Set<String>.unmodifiable(await _load());
  }

  /// 同步版本，供 isolate 调用方使用：仅在已调用过 [pinnedPaths] 或 [pin] /
  /// [pinAll] 之后有效，否则返回空集。
  Set<String> pinnedPathsSync() =>
      Set<String>.unmodifiable(_cache ?? const <String>{});

  /// 检查 [diskPath] 是否被 pin（使用内存缓存，不走磁盘 IO）。
  bool isPinned(String diskPath) =>
      (_cache ?? const <String>{}).contains(_key(diskPath));

  /// 将 [diskPath] 加入 pin 表。
  Future<void> pin(String diskPath) async {
    final pinned = await _load();
    if (pinned.add(_key(diskPath))) await _flush();
  }

  /// 批量 pin，避免多次写盘。
  Future<void> pinAll(Iterable<String> diskPaths) async {
    final pinned = await _load();
    var changed = false;
    for (final path in diskPaths) {
      if (pinned.add(_key(path))) changed = true;
    }
    if (changed) await _flush();
  }

  /// 从 pin 表移除 [diskPath]。
  Future<void> unpin(String diskPath) async {
    final pinned = await _load();
    if (pinned.remove(_key(diskPath))) await _flush();
  }

  /// 批量 unpin。
  Future<void> unpinAll(Iterable<String> diskPaths) async {
    final pinned = await _load();
    var changed = false;
    for (final path in diskPaths) {
      if (pinned.remove(_key(path))) changed = true;
    }
    if (changed) await _flush();
  }

  /// 清空 pin 表并删除落盘文件。
  Future<void> clearAll() async {
    _cache = {};
    try {
      final file = File(_filePath);
      if (await file.exists()) await file.delete();
      final part = File('${file.path}.part');
      if (await part.exists()) await part.delete();
    } catch (_) {}
  }

  /// 仅供测试：重置内存缓存，强制下次从磁盘重新读取。
  @visibleForTesting
  void resetCache() => _cache = null;
}
