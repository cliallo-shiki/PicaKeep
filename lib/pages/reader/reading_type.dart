part of pica_reader;

typedef ReadingType = ComicType;

enum ReadingMethod {
  leftToRight,
  rightToLeft,
  topToBottom,
  topToBottomContinuously,
  twoPage,
  twoPageReversed;

  bool get isTwoPage =>
      this == ReadingMethod.twoPage || this == ReadingMethod.twoPageReversed;

  bool get useComicImage =>
      this == ReadingMethod.topToBottomContinuously ||
      this == ReadingMethod.twoPage ||
      this == ReadingMethod.twoPageReversed;
}

/// 该来源是否应保留「按来源默认单页」的呈现（Pixiv / 远程库单话与无源图片收藏）。
///
/// 判据用 [ReadingData.sourceKey] 而不是 [ComicType]：`ComicType.other` 是
/// 兜底桶（Komiic / copyManga / 自定义源 / 本地图集都映射进去），按它排除会误伤；
/// 也不能用 `DownloadType`：已下载条目的 `CustomDownloadedItem.type` 恒为
/// `DownloadType.other`。`hasEp/eps` 只作兜底：下载条目在 chapters 为空时会伪造
/// `epsMap['1']='EP 1'`，单靠 hasEp 无法区分单话与多话。
///
/// 本地图集/本地压缩包（`sourceKey` 同为 `local_album`）无固定版式，但用户可在
/// 设置面板自选阅读模式，故一律尊重全局 `settings[9]`，不派生单页
/// （2026-12-05 用户要求，见 41 号计划 §10）。
///
/// 复用 [readerReadingIsComic] 的既有口径（含大小写归一），禁止另存一份来源名单。
bool readerSourcePrefersSinglePage({
  required ComicType comicType,
  required String sourceKey,
  required bool hasEp,
  required Map<String, String>? eps,
}) {
  if (comicType == ComicType.pixiv) return true;
  if (comicType != ComicType.other) return false;
  final key = sourceKey.trim().toLowerCase();
  if (readerReadingIsComic(key)) return false;
  if (key.startsWith('custom_')) return false;
  // 本地图集/本地压缩包：无固定版式，但用户可自选阅读模式，故一律尊重
  // 全局 `settings[9]`，不再派生单页（2026-12-05 用户要求，见 41 号 §10）。
  if (key == 'local_album') return false;
  return !(hasEp && eps != null && eps.length > 1);
}

/// 会话内有效阅读模式：`null` 表示沿用全局 `settings[9]`；
/// `'1'` 表示本次阅读按单页左→右呈现。
///
/// 只派生、不写 `appdata.settings`：这是修复"覆盖期把 '1' 写盘"的关键。
String? readerSessionPageModeFor({
  required ComicType comicType,
  required String sourceKey,
  required bool hasEp,
  required Map<String, String>? eps,
  required String globalPageMode,
}) {
  final preferSinglePage = readerSourcePrefersSinglePage(
    comicType: comicType,
    sourceKey: sourceKey,
    hasEp: hasEp,
    eps: eps,
  );
  if (!preferSinglePage) return null;
  if (globalPageMode == '1' || globalPageMode == '2') return null;
  return '1';
}
