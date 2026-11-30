import 'download_model.dart';
import 'download_author_resolver.dart';
import 'local_library.dart';

/// 本地搜索关键词规范化：剥掉引号与 EH 精确匹配后缀。
///
/// 本地标签以 `namespace:value`（无引号）存储；在线搜索的 `namespace:"value"`
/// 引号语法在本地不适用。本地详情页直接点标签会构造带引号的 query
/// （见 `local_comic_detail_page.dart` 的 `namespace:"value"` 分支），
/// 不剥引号会被按空格拆成 `parody:"blue`，必然 0 命中。
///
/// 除了半角双引号，还兼容中文输入法常见的全角 `“ ”` / `＂`；引号内与整串
/// 末尾的 EH 精确匹配后缀 `$`（如 `parody:"blue archive$"`）一并剥掉——
/// `$` 是 EH 的「精确匹配」操作符，本地标签值不含它；但值中间的 `$`
/// （如 `price$5`）保留，避免误改正常文本。
String normalizeLocalSearchKeyword(String keyword) {
  final buffer = StringBuffer();
  var inQuote = false;
  for (final rune in keyword.runes) {
    final ch = String.fromCharCode(rune);
    if (ch == '"' || ch == '“' || ch == '”' || ch == '＂') {
      inQuote = !inQuote;
      continue;
    }
    if (inQuote && ch == r'$') {
      continue;
    }
    buffer.write(ch);
  }
  // 只在整串（忽略尾部空白）以 `$` 结尾时剥：`parody:blue archive$` 是 EH
  // 精确匹配语法；中间出现的 `$` 属于正常文本，不能全局删除。
  return buffer.toString().replaceFirst(RegExp(r'\$\s*$'), '');
}

Iterable<String> localSearchTagTerms(String tag) sync* {
  final raw = tag.trim();
  if (raw.isEmpty) return;
  yield raw.toLowerCase();
  if (raw.contains(':')) {
    final value = raw.split(':').last.trim();
    if (value.isNotEmpty) {
      yield value.toLowerCase();
    }
  }
}

Iterable<String> localDownloadedItemSearchTerms(DownloadedItem item) sync* {
  yield item.name.toLowerCase();
  yield resolveDownloadedAuthors(item).join(', ').toLowerCase();
  yield item.sourceDisplayName.toLowerCase();

  for (final tag in item.tags) {
    yield* localSearchTagTerms(tag);
  }

  try {
    final json = item.toJson();
    for (final key in const [
      'comicId',
      'id',
      'itemId',
      'link',
      'favoriteTarget',
      'directory',
    ]) {
      final value = json[key]?.toString().trim();
      if (value != null && value.isNotEmpty) {
        yield value.toLowerCase();
      }
    }
  } catch (_) {}

  if (item is LocalLibraryComicItem) {
    yield item.itemId.toLowerCase();
    yield item.originalId.toLowerCase();
    final favoriteTarget = item.favoriteTarget?.trim();
    if (favoriteTarget != null && favoriteTarget.isNotEmpty) {
      yield favoriteTarget.toLowerCase();
    }
    final fileSystemPath = item.fileSystemPath?.trim();
    if (fileSystemPath != null && fileSystemPath.isNotEmpty) {
      yield fileSystemPath.toLowerCase();
    }
    for (final alias in item.aliases) {
      final normalized = alias.trim();
      if (normalized.isNotEmpty) {
        yield normalized.toLowerCase();
      }
    }
    if (item.isAlbum) {
      yield '图集';
    }
  }
}

bool matchesLocalDownloadedItem(DownloadedItem item, String keyword,
    {List<String> aliases = const []}) {
  final words = normalizeLocalSearchKeyword(keyword)
      .trim()
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((e) => e.isNotEmpty)
      .toList();
  if (words.isEmpty) {
    return true;
  }
  final terms =
      localDownloadedItemSearchTerms(item).where((e) => e.isNotEmpty).toList();
  bool matchWords(List<String> ws) =>
      ws.isNotEmpty && ws.every((w) => terms.any((t) => t.contains(w)));
  if (matchWords(words)) return true;
  for (final a in aliases) {
    final aw = a
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((e) => e.isNotEmpty)
        .toList();
    if (matchWords(aw)) return true;
  }
  return false;
}
