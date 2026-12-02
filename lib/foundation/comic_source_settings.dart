import 'dart:convert';

/// Versioned source preferences. Source identities are independent of registry
/// position, translated labels, credentials and offline provenance.
/// 18 计划 §6.3 步骤 2.3：新布局索引 221（原旧 171）。
const comicSourceSettingsIndex = 221;
const builtInComicSourceKeys = <String>[
  'picacg',
  'jm',
  'ehentai',
  'nhentai',
  'pixiv',
  'komiic',
];

/// 关闭 R18 内置源可见性时隐藏的内置源 key。
/// 只包含内置非 Pixiv/Komiic 源；声明式源 key 必须以 `custom_` 开头，不会命中。
const Set<String> builtInR18ComicSourceKeys = <String>{
  'picacg',
  'jm',
  'ehentai',
  'nhentai',
};

class ComicSourceSettings {
  ComicSourceSettings({
    Map<String, bool>? enabled,
    this.defaultSearchSource = 'picacg',
    Map<String, List<String>>? pageOrder,
    Map<String, bool>? pageVisibility,
    Map<String, bool>? automaticCheckIn,
    this.picacgDefaultSort = 'dd',
    this.r18SourcesVisible = false,
  })  : enabled = enabled ?? {},
        pageOrder = pageOrder ?? {},
        pageVisibility = pageVisibility ?? {},
        automaticCheckIn = automaticCheckIn ?? {};

  final Map<String, bool> enabled;
  String defaultSearchSource;
  final Map<String, List<String>> pageOrder;
  final Map<String, bool> pageVisibility;

  /// Only explicit values here authorize account writes. Legacy default slots
  /// do not silently grant permission for newly introduced background tasks.
  final Map<String, bool> automaticCheckIn;
  final String picacgDefaultSort;

  /// 是否显示内置 R18 源（picacg / jm / ehentai / nhentai）。
  ///
  /// 默认关闭。只控制 UI 可见性，不改变 [isEnabled] 的网络/下载语义。
  /// 非 final：导入合并（本机已开 OR 导入已开）需要在归一化时改写。
  bool r18SourcesVisible;

  static ComicSourceSettings fromSettings(List<String> settings,
      {bool preferLegacy = false}) {
    String read(int i) => i < settings.length ? settings[i] : '';
    Map? json;
    if (!preferLegacy) {
      try {
        final decoded = jsonDecode(read(comicSourceSettingsIndex));
        if (decoded is Map && decoded['version'] == 1) json = decoded;
      } catch (_) {}
    }
    final enabled = <String, bool>{};
    // Original positions: Pica, EH, JM, Hitomi, HtManga, NH.
    const legacyKeys = ['picacg', 'ehentai', 'jm', '', '', 'nhentai'];
    final bits = read(82);
    for (var i = 0; i < legacyKeys.length; i++) {
      if (legacyKeys[i].isNotEmpty &&
          i < bits.length &&
          (bits[i] == '0' || bits[i] == '1')) {
        enabled[legacyKeys[i]] = bits[i] == '1';
      }
    }
    if (json?['enabled'] case final Map map) {
      for (final entry in map.entries) {
        if (entry.value is bool) enabled[entry.key.toString()] = entry.value;
      }
    }
    final orders = <String, List<String>>{};
    if (json?['pageOrder'] case final Map map) {
      for (final entry in map.entries) {
        if (entry.value is List) {
          orders[entry.key.toString()] =
              (entry.value as List).whereType<String>().toSet().toList();
        }
      }
    } else {
      for (final entry in {'category': 67, 'favorites': 68}.entries) {
        orders[entry.key] = read(entry.value)
            .split(',')
            .where(builtInComicSourceKeys.contains)
            .toSet()
            .toList();
      }
      const legacyExplore = {
        'picacg': 'picacg/picacg.home',
        'Eh主页': 'ehentai/eh.home',
        'Eh热门': 'ehentai/eh.popular',
        '禁漫主页': 'jm/jm.home',
        '禁漫最新': 'jm/jm.latest',
        'nhentai': 'nhentai/nh.home',
      };
      orders['explore'] = read(77)
          .split(',')
          .map((key) => legacyExplore[key])
          .whereType<String>()
          .toList();
    }
    final visibility = <String, bool>{};
    final checkIn = <String, bool>{};
    if (json == null) {
      for (final section in {'category': 67, 'favorites': 68}.entries) {
        final legacy = read(section.value).split(',');
        if (!legacy.any(builtInComicSourceKeys.contains)) continue;
        for (final key in ['picacg', 'ehentai', 'jm', 'nhentai']) {
          visibility['${section.key}/$key'] = legacy.contains(key);
        }
      }
      const oldExplore = {
        'picacg': 'picacg/picacg.home',
        'Eh主页': 'ehentai/eh.home',
        'Eh热门': 'ehentai/eh.popular',
        '禁漫主页': 'jm/jm.home',
        '禁漫最新': 'jm/jm.latest',
        'nhentai': 'nhentai/nh.home'
      };
      final legacy = read(77).split(',');
      if (legacy.any(oldExplore.containsKey)) {
        for (final entry in oldExplore.entries) {
          visibility['explore/${entry.value}'] = legacy.contains(entry.key);
        }
      }
    }
    for (final pair in [
      ('pageVisibility', visibility),
      ('automaticCheckIn', checkIn)
    ]) {
      if (json?[pair.$1] case final Map map) {
        for (final entry in map.entries) {
          if (entry.value is bool) pair.$2[entry.key.toString()] = entry.value;
        }
      }
    }
    final legacyDefaultRaw = read(63);
    final legacyDefault = int.tryParse(legacyDefaultRaw);
    const oldSearch = ['picacg', 'ehentai', 'jm', 'nhentai'];
    final defaultKey = json?['defaultSearchSource'];
    final r18Raw = json?['r18SourcesVisible'];
    return ComicSourceSettings(
      enabled: enabled,
      defaultSearchSource: defaultKey is String && defaultKey.isNotEmpty
          ? defaultKey
          : legacyDefaultRaw.isNotEmpty &&
                  RegExp(r'^[A-Za-z][A-Za-z0-9_.-]*$')
                      .hasMatch(legacyDefaultRaw)
              ? legacyDefaultRaw.toLowerCase()
              : legacyDefault != null &&
                      legacyDefault >= 0 &&
                      legacyDefault < oldSearch.length
                  ? oldSearch[legacyDefault]
                  : 'picacg',
      pageOrder: orders,
      pageVisibility: visibility,
      automaticCheckIn: checkIn,
      picacgDefaultSort:
          const ['dd', 'da', 'ld', 'vd'].contains(read(1)) ? read(1) : 'dd',
      r18SourcesVisible: r18Raw == true,
    );
  }

  bool isEnabled(String key) => enabled[key.toLowerCase()] ?? true;

  /// 来源是否应出现在 UI 列表中。
  ///
  /// 开关关闭（默认）时，只有四个内置 R18 源隐藏；Pixiv/Komiic 与所有
  /// 声明式自定义源始终显示。**所有页面必须走这一个谓词，禁止复制 key 集合。**
  bool isSourceListed(String key) {
    final k = key.toLowerCase();
    if (r18SourcesVisible) return true;
    if (!builtInComicSourceKeys.contains(k)) return true;
    return !builtInR18ComicSourceKeys.contains(k);
  }

  bool isPageVisible(String section, String key) =>
      pageVisibility['$section/$key'] ??
      pageVisibility['$section/${key.split('/').first}'] ??
      true;
  String? resolveDefaultSearchSource(Iterable<String> availableKeys) {
    final keys = availableKeys.toList();
    if (keys.contains(defaultSearchSource)) return defaultSearchSource;
    return keys.isEmpty ? null : keys.first;
  }

  List<T> orderPages<T>(
      String section, Iterable<T> pages, String Function(T) keyOf) {
    final list = pages.where((p) => isPageVisible(section, keyOf(p))).toList();
    final order = pageOrder[section] ?? const [];
    final positions = {for (var i = 0; i < order.length; i++) order[i]: i};
    int? position(String key) =>
        positions[key] ?? positions[key.split('/').first];
    final original = {for (var i = 0; i < list.length; i++) keyOf(list[i]): i};
    list.sort((a, b) => (position(keyOf(a)) ??
            order.length + original[keyOf(a)]!)
        .compareTo(position(keyOf(b)) ?? order.length + original[keyOf(b)]!));
    return list;
  }

  /// 保持 `version: 1`：旧版本 [fromSettings] 只接受 version == 1，
  /// 升版本会让降级用户丢失全部来源配置；新增字段是加法兼容（旧版本会忽略它）。
  String encode() => jsonEncode({
        'version': 1,
        'enabled': enabled,
        'defaultSearchSource': defaultSearchSource,
        'pageOrder': pageOrder,
        'pageVisibility': pageVisibility,
        'automaticCheckIn': automaticCheckIn,
        'r18SourcesVisible': r18SourcesVisible,
      });
  void writeTo(List<String> settings) {
    while (settings.length <= comicSourceSettingsIndex) {
      settings.add('');
    }
    settings[comicSourceSettingsIndex] = encode();
  }
}

String normalizeComicSourceSettings(List<String> settings) =>
    ComicSourceSettings.fromSettings(settings).encode();
