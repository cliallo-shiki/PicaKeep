// ignore_for_file: depend_on_referenced_packages

import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

final tagTranslationChanges = ValueNotifier<int>(0);
Future<void>? _twLoading;
bool _twReady = false;
int _tableRevision = 0;
final _displayTagCache = <String, String>{};

/// [tagAliasesForTag] 的查询缓存（key 为 trim+lower 后的标签词）。
///
/// 英文搜索现在也会触发全表遍历（双向反查），命中一次后复用结果避免重复
/// 扫 1.26MB 的简繁两张表。容量 64，按插入序先进先出淘汰；表替换/重置时
/// 由 [_tableChanged] 整体清空，保证不会返回旧表的别名。
final _aliasCache = <String, List<String>>{};
void _tableChanged() {
  _tableRevision++;
  _displayTagCache.clear();
  _aliasCache.clear();
}

const _pathCN = "assets/tags.json";
const _pathTW = "assets/tags_tw.json";

Map<String, Map<String, String>> _tagTranslations = {};
Map<String, Map<String, String>> _tagTranslationsTW = {};
TagTranslationLoadState _tagTranslationLoadState =
    TagTranslationLoadState.notLoaded;
Future<void>? _tagTranslationLoadFuture;

enum TagTranslationLoadState { notLoaded, loading, ready, failed }

class TagTranslationLookupResult {
  const TagTranslationLookupResult({
    required this.displayText,
    required this.found,
    required this.normalizedNamespace,
    required this.normalizedRawTag,
    required this.matchedNamespace,
    required this.translationReady,
  });

  final String displayText;
  final bool found;
  final String normalizedNamespace;
  final String normalizedRawTag;
  final String matchedNamespace;
  final bool translationReady;

  bool get missing => translationReady && !found;
  bool get translated => found;
}

Future<void> loadTagTranslations() {
  if (_tagTranslationLoadState == TagTranslationLoadState.ready) {
    return Future<void>.value();
  }
  final pending = _tagTranslationLoadFuture;
  if (pending != null) {
    return pending;
  }
  final future = _loadTagTranslationsInternal();
  _tagTranslationLoadFuture = future;
  return future.whenComplete(() {
    if (identical(_tagTranslationLoadFuture, future)) {
      _tagTranslationLoadFuture = null;
    }
  });
}

Future<void> _loadTagTranslationsInternal() async {
  _tagTranslationLoadState = TagTranslationLoadState.loading;
  Future<void>.microtask(() => tagTranslationChanges.value++);
  try {
    _tagTranslations = await _loadTagTranslationFile(_pathCN);
    _tagTranslationLoadState = TagTranslationLoadState.ready;
    _tableChanged();
    tagTranslationChanges.value++;
  } catch (_) {
    _tagTranslations = {};
    _tagTranslationLoadState = TagTranslationLoadState.failed;
    _tableChanged();
    tagTranslationChanges.value++;
    rethrow;
  }
}

Future<void> loadTagTranslationsTW() {
  if (_twReady) return Future.value();
  return _twLoading ??= _loadTagTranslationFile(_pathTW).then((value) {
    _tagTranslationsTW = value;
    _twReady = true;
    _tableChanged();
    tagTranslationChanges.value++;
  }).whenComplete(() => _twLoading = null);
}

/// Pure display adaptation. Raw tags remain untouched for every action/store.
String displayOnlineTag(String rawTag, String sourceKey, Locale locale) {
  if (locale.languageCode != 'zh' ||
      !{'ehentai', 'nhentai'}.contains(sourceKey)) {
    return rawTag;
  }
  final traditional = locale.scriptCode == 'Hant' ||
      {'TW', 'HK', 'MO'}.contains(locale.countryCode);
  final colon = sourceKey == 'ehentai' ? rawTag.indexOf(':') : -1;
  final namespace = colon < 0 ? 'tags' : rawTag.substring(0, colon);
  final raw = colon < 0 ? rawTag : rawTag.substring(colon + 1);
  if (RegExp(r'^\d+$').hasMatch(raw)) return rawTag;
  final cacheKey =
      '$sourceKey/${locale.toLanguageTag()}/$_tableRevision/$rawTag';
  final cached = _displayTagCache[cacheKey];
  if (cached != null) return cached;
  final lookup = lookupTagTranslationInTables(raw, namespace,
      translations: traditional ? _tagTranslationsTW : _tagTranslations,
      translationReady: traditional ? _twReady : tagTranslationsReady);
  final display =
      lookup.translationReady && lookup.found ? lookup.displayText : rawTag;
  if (lookup.translationReady) {
    if (_displayTagCache.length >= 2048) {
      _displayTagCache.remove(_displayTagCache.keys.first);
    }
    _displayTagCache[cacheKey] = display;
  }
  return display;
}

Future<Map<String, Map<String, String>>> _loadTagTranslationFile(
    String path) async {
  // The table has its own ready cache. An asset-bundle cached failed future
  // would make the explicit retry fail forever even after the asset recovers.
  final data = jsonDecode(await rootBundle.loadString(path, cache: false));
  final result = <String, Map<String, String>>{};
  if (data is! Map) return result;
  for (final categoryEntry in data.entries) {
    final category = categoryEntry.key.toString();
    final values = categoryEntry.value;
    if (values is! Map) continue;
    result[category] = {
      for (final tagEntry in values.entries)
        tagEntry.key.toString().toLowerCase(): tagEntry.value.toString(),
    };
  }
  return result;
}

Map<String, Map<String, String>> get tagTranslations => _tagTranslations;

Map<String, Map<String, String>> get tagTranslationsTW => _tagTranslationsTW;

TagTranslationLoadState get tagTranslationLoadState => _tagTranslationLoadState;

bool get tagTranslationsReady =>
    _tagTranslationLoadState == TagTranslationLoadState.ready;

String normalizeTagNamespace(String namespace) {
  final lower = namespace.trim().toLowerCase();
  const plural2Ns = <String, String>{
    'parodies': 'parody',
    'characters': 'character',
    'artists': 'artist',
    'groups': 'group',
    'languages': 'language',
    'categories': 'reclass',
  };
  return plural2Ns[lower] ?? (lower.isEmpty ? 'tags' : lower);
}

String normalizeTagValue(String value) => value.trim().toLowerCase();

TagTranslationLookupResult lookupTagTranslation(String key, String namespace) {
  return lookupTagTranslationInTables(
    key,
    namespace,
    translations: _tagTranslations,
    translationReady: tagTranslationsReady,
  );
}

final _translationIndexes = Expando<_TranslationIndex>();

class _TranslationIndex {
  _TranslationIndex(Map<String, Map<String, String>> tables) {
    for (final table in tables.entries) {
      final ns = normalizeTagNamespace(table.key);
      final values = namespaces.putIfAbsent(ns, () => {});
      for (final tag in table.value.entries) {
        values[tag.key] = tag.value;
        flat.putIfAbsent(tag.key, () => (value: tag.value, namespace: ns));
      }
    }
  }
  final namespaces = <String, Map<String, String>>{};
  final flat = <String, ({String value, String namespace})>{};
}

TagTranslationLookupResult lookupTagTranslationInTables(
  String key,
  String namespace, {
  required Map<String, Map<String, String>> translations,
  bool translationReady = true,
}) {
  final rawKey = key.trim();
  final normalizedRawTag = normalizeTagValue(rawKey);
  final normalizedNamespace = normalizeTagNamespace(namespace);

  final index =
      _translationIndexes[translations] ??= _TranslationIndex(translations);
  final scoped = index.namespaces[normalizedNamespace]?[normalizedRawTag];
  final any = index.flat[normalizedRawTag];
  final translated = scoped ?? any?.value;
  final matchedNamespace =
      scoped != null ? normalizedNamespace : any?.namespace ?? '';
  return TagTranslationLookupResult(
    displayText: translated ?? rawKey,
    found: translated != null,
    normalizedNamespace: normalizedNamespace,
    normalizedRawTag: normalizedRawTag,
    matchedNamespace: matchedNamespace,
    translationReady: translationReady,
  );
}

/// Test-only injection keeps lookup tests independent from Flutter asset loading.
///
/// [tw] / [twReady] 用于把繁体表也注入成测试 fixture（不读 `assets/tags_tw.json`）。
/// 与 [loadTagTranslationsTW] 一样，注入后清空显示缓存；**不广播**
/// `tagTranslationChanges`，需要触发页面重放的用例自行递增（真实加载路径会广播）。
void setTagTranslationsForTesting(
  Map<String, Map<String, String>> value, {
  bool ready = true,
  Map<String, Map<String, String>>? tw,
  bool twReady = true,
}) {
  _tagTranslations = {
    for (final entry in value.entries)
      entry.key: {
        for (final tag in entry.value.entries)
          tag.key.trim().toLowerCase(): tag.value,
      },
  };
  _tagTranslationsTW = {
    for (final entry in (tw ?? const <String, Map<String, String>>{}).entries)
      entry.key: {
        for (final tag in entry.value.entries)
          tag.key.trim().toLowerCase(): tag.value,
      },
  };
  _twReady = twReady;
  _tagTranslationLoadState =
      ready ? TagTranslationLoadState.ready : TagTranslationLoadState.notLoaded;
  _tableChanged();
}

void resetTagTranslationsForTesting() {
  _tagTranslations = {};
  _tagTranslationLoadState = TagTranslationLoadState.notLoaded;
  _tagTranslationLoadFuture = null;
  _tableChanged();
  _tagTranslationsTW = {};
  _twReady = false;
  _twLoading = null;
}

// ─────────────────────────────────────────────────────────────────────────────
//  翻译辅助函数
// ─────────────────────────────────────────────────────────────────────────────

/// namespace 名 → 中文分类标题。
/// 用于详情页标签区分类 chip 显示，例如 "female" → "女性"。
/// 若 [namespace] 不在映射表中则原样返回（如 JM/Picacg 的中文key "作者" 等）。
String tagTranslateCategory(String namespace) =>
    _tagCategoryZh[namespace.toLowerCase()] ?? namespace;

/// 按 namespace 查具体标签的中文译名。
/// 例如 tagTranslateWithNs("witch", "female") → "女巫装"。
/// 若找不到则全表兜底（nhentai "Tags" 类别无固定 namespace，需跨表查）。
String tagTranslateWithNs(String key, String namespace) {
  return lookupTagTranslation(key, namespace).displayText;
}

/// 输入中文分类名（如“作者/画师/标签/女性”）时，返回对应 namespace 列表。
/// 搜索建议用它把“作者”映射到 artist/group/cosplayer 等 namespace。
List<String> tagNamespacesForChineseCategory(String input) {
  final text = input.trim();
  if (text.isEmpty) return const [];
  final exact = <String>[];
  final partial = <String>[];
  for (final entry in _tagCategoryZh.entries) {
    final ns = entry.key;
    final cn = entry.value;
    if (cn == text || ns == text.toLowerCase()) {
      exact.add(ns);
    } else if (cn.contains(text) || text.contains(cn)) {
      partial.add(ns);
    }
  }
  return {...exact, ...partial}.toList(growable: false);
}

const _tagCategoryZh = <String, String>{
  // 单数（ehentai / 通用）
  'language': '语言',
  'artist': '画师',
  'male': '男性',
  'female': '女性',
  'mixed': '混合',
  'other': '其它',
  'parody': '原作',
  'character': '角色',
  'group': '团队',
  'cosplayer': 'Coser',
  'reclass': '重新分类',
  'rows': '分类',
  'tag': '标签',
  'tags': '标签',
  'series': '原作',
  'category': '分类',
  'categories': '分类',
  // nhentai 特有字段
  'pages': '页数',
  'page': '页数',
  // nhentai HTML 返回的首字母大写复数形式
  'parodies': '原作',
  'characters': '角色',
  'artists': '画师',
  'groups': '团队',
  'languages': '语言',
  // 自然中文输入映射
  'author': '作者',
  'uploader': '上传者',
};

/// 本地 tag 的跨语言别名集合（不含自身；冒号前缀先剥离）。
/// 正向：英文 key → 中文译名；反向：中文译名 → 英文 key。
/// eh 的 "namespace:tag" 会额外产出纯 tag 别名。
///
/// 同时遍历简体（`assets/tags.json`）与繁体（`assets/tags_tw.json`）两张表：
/// 中文标签名搜索既要能用简体译名反查，也要能用繁体译名反查。
/// 繁体表尚未就绪时跳过它（不阻塞首帧），就绪后由调用方重放。
///
/// 保护：关键词 trim 后不足 2 字符直接返回空——单字（如「女」）几乎命中半张表，
/// 会产生数百别名并让本地搜索把结果放得过宽；返回别名截断到 64 条控制
/// `matchesLocalDownloadedItem` 的「条目 × 别名」开销。
List<String> tagAliasesForTag(String tag) {
  final t = tag.trim().toLowerCase();
  if (t.length < 2) return const [];
  final cached = _aliasCache[t];
  if (cached != null) return cached;
  final postColon = t.contains(':') ? t.split(':').last.trim() : '';
  final aliases = <String>{};
  if (postColon.isNotEmpty && postColon != t) aliases.add(postColon);
  for (final table in _allTagTables()) {
    for (final entry in table.entries) {
      for (final tagEntry in entry.value.entries) {
        if (tagEntry.key == t ||
            (postColon.isNotEmpty && tagEntry.key == postColon)) {
          aliases.add(tagEntry.value.trim());
        } else {
          final v = tagEntry.value.toLowerCase();
          if (v.contains(t) ||
              (postColon.isNotEmpty && v.contains(postColon))) {
            aliases.add(tagEntry.key);
          }
        }
      }
    }
  }
  // 返回不可变列表：调用方拿到的是缓存引用，必须防止就地修改污染缓存。
  final out = List<String>.unmodifiable(aliases.take(64));
  if (_aliasCache.length >= 64) {
    // 先进先出：LinkedHashMap 保持插入序，淘汰最早一条。
    _aliasCache.remove(_aliasCache.keys.first);
  }
  _aliasCache[t] = out;
  return out;
}

/// 简体 + 繁体标签表的统一迭代入口。
///
/// 繁体表未就绪时只产出简体表；调用方在 [tagTranslationChanges] 后重算即可。
Iterable<Map<String, Map<String, String>>> _allTagTables() sync* {
  yield _tagTranslations;
  if (_twReady) yield _tagTranslationsTW;
}

/// 把 `namespace:value` 形式的已下载/收藏标签转换为展示文案。
///
/// 行为与旧私有实现（曾位于 `download_page.dart` / `lost_downloads_page.dart`）
/// **逐字符等价**：trim → 第一个 `:` 前视为 namespace（无则 `tags`）→ 剥离尾部
/// ` ♀` / ` ♂` 性别后缀 → 查表翻译 value → 命中则回填译名 + 后缀，未命中则
/// 回填剥离前缀后的 value + 后缀；异常回退原始串。
///
/// 只做展示适配，**不改数据层 `tags` 原始值**：`resolveDownloadedAuthors`、
/// 转存、标签编辑等仍按原串工作。调用方必须自行做来源/语言门控
/// （EH/NH + 中文，见 `shouldTranslateLocalDetailTags`），JM/Picacg 的中文
/// 标签不能被二次处理。
String translatePrefixedTagLabel(String tag) {
  try {
    var value = tag.trim();
    final separator = value.indexOf(':');
    final namespace = separator > 0 ? value.substring(0, separator) : 'tags';
    if (separator > 0) value = value.substring(separator + 1).trim();
    var suffix = '';
    if (value.endsWith(' ♀')) {
      suffix = '♀';
      value = value.substring(0, value.length - 2).trim();
    } else if (value.endsWith(' ♂')) {
      suffix = '♂';
      value = value.substring(0, value.length - 2).trim();
    }
    final result = lookupTagTranslation(value, namespace);
    if (result.found) {
      return '${result.displayText}$suffix';
    }
    return '$value$suffix';
  } catch (_) {}
  return tag;
}
