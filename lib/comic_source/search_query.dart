import 'dart:convert';

enum SearchLanguage {
  defaultPreference('默认'),
  unrestricted('不限'),
  chinese('中文'),
  english('英文'),
  japanese('日文');

  const SearchLanguage(this.label);
  final String label;
  String? get rawValue => switch (this) {
        chinese => 'chinese',
        english => 'english',
        japanese => 'japanese',
        _ => null,
      };
  static SearchLanguage fromLegacy(int? index) => switch (index) {
        1 => chinese,
        2 => english,
        3 => japanese,
        _ => unrestricted,
      };
}

class EhSearchFilters {
  const EhSearchFilters(
      {this.categoryMask = 1023,
      this.startPages,
      this.endPages,
      this.minStars,
      this.expunged = false});

  /// Included categories; EH's wire format uses the complement.
  final int categoryMask;
  final int? startPages, endPages, minStars;
  final bool expunged;
  int get fCats => 1023 ^ categoryMask;
  String? get validationError {
    if (categoryMask <= 0 || categoryMask > 1023) return '至少选择一个分类';
    if ((startPages ?? 0) < 0 || (endPages ?? 0) < 0) return '页数必须为非负整数';
    if (startPages != null && endPages != null && startPages! > endPages!) {
      return '起始页数不能大于结束页数';
    }
    if (minStars != null && (minStars! < 0 || minStars! > 5)) {
      return '评分须为 0 至 5';
    }
    return null;
  }

  Map<String, Object?> toJson() => {
        'categories': categoryMask,
        'from': startPages,
        'to': endPages,
        'stars': minStars,
        'deleted': expunged
      };
}

/// Raw input, display text and the effective wire keyword remain distinct.
/// Instances are snapshots; form drafts never mutate an active request.
class SearchQuery {
  const SearchQuery(
      {required this.sourceKey,
      required this.inputKeyword,
      this.option = '',
      this.language = SearchLanguage.defaultPreference,
      this.ehFilters = const EhSearchFilters(),
      this.bypassSiteFilters = false,
      String? effectiveKeyword})
      : _effectiveKeyword = effectiveKeyword;
  final String sourceKey, inputKeyword, option;
  final SearchLanguage language;
  final EhSearchFilters ehFilters;

  /// EH 站点过滤器旁路开关（默认关闭）。放在顶层而不是 [EhSearchFilters]：
  /// `OnlineSearchLogic.prepare` 在选「同人/漫画/3星/4星」时会重建 filters，
  /// 只搬五个筛选字段，放在里面的开关会被静默丢掉。
  final bool bypassSiteFilters;
  final String? _effectiveKeyword;
  String get effectiveKeyword => _effectiveKeyword ?? inputKeyword;
  String get displayLabel => inputKeyword.isEmpty ? '筛选搜索' : inputKeyword;
  SearchQuery copyWith(
          {String? sourceKey,
          String? inputKeyword,
          String? option,
          SearchLanguage? language,
          EhSearchFilters? ehFilters,
          bool? bypassSiteFilters,
          String? effectiveKeyword}) =>
      SearchQuery(
          sourceKey: sourceKey ?? this.sourceKey,
          inputKeyword: inputKeyword ?? this.inputKeyword,
          option: option ?? this.option,
          language: language ?? this.language,
          ehFilters: ehFilters ?? this.ehFilters,
          bypassSiteFilters: bypassSiteFilters ?? this.bypassSiteFilters,
          effectiveKeyword: effectiveKeyword);
  String get fingerprint => jsonEncode([
        sourceKey,
        inputKeyword,
        effectiveKeyword,
        option,
        language.name,
        // 开关变化必须让两条查询不相等，否则结果页「确认且值变化才重搜」
        // 会把只改了开关的确认当成无变化而提前 return。
        bypassSiteFilters,
        ehFilters.toJson()
      ]);
  @override
  bool operator ==(Object other) =>
      other is SearchQuery && fingerprint == other.fingerprint;
  @override
  int get hashCode => fingerprint.hashCode;
}

/// Only simple, standalone language clauses can be safely edited. Complex
/// expressions remain user-owned and produce a visible conflict.
String buildEffectiveSearchKeyword(String raw, SearchLanguage choice,
    {required bool supportsLanguage, int? defaultLanguageIndex}) {
  final text = raw.trim();
  if (!supportsLanguage) return text;
  final clause = RegExp(
      r'(?<!\S)language:(?:"(chinese|english|japanese)\$?"|(chinese|english|japanese)\$?)(?!\S)',
      caseSensitive: false);
  bool quotedAt(int offset) {
    var open = false;
    for (var i = 0; i < offset; i++) {
      if (text[i] == '"' && (i == 0 || text[i - 1] != r'\')) open = !open;
    }
    return open;
  }

  final matches =
      clause.allMatches(text).where((m) => !quotedAt(m.start)).toList();
  var remaining = text;
  for (final match in matches.reversed) {
    remaining = remaining.replaceRange(match.start, match.end, '');
  }

  final hasComplexLanguage =
      RegExp(r'language\s*:', caseSensitive: false).hasMatch(remaining) ||
          (matches.isNotEmpty &&
              RegExp(r'\bOR\b|[|()]', caseSensitive: false).hasMatch(text));
  if (hasComplexLanguage || matches.length > 1) {
    if (choice == SearchLanguage.defaultPreference) return text;
    throw const FormatException('语言条件存在复杂或冲突语法，请先修改关键词中的 language 条件');
  }
  if (choice == SearchLanguage.defaultPreference && matches.isNotEmpty) {
    return text;
  }
  final selected = choice == SearchLanguage.defaultPreference
      ? SearchLanguage.fromLegacy(defaultLanguageIndex)
      : choice;
  final keyword =
      choice == SearchLanguage.defaultPreference ? text : remaining.trim();
  final language = selected.rawValue;
  return language == null
      ? keyword
      : [keyword, 'language:$language'].where((v) => v.isNotEmpty).join(' ');
}
