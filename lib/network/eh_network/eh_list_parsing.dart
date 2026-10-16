/// EH 列表页的**纯 Dart 解析**。
///
/// 从 `eh_main_network.dart` 抽出来：那个文件依赖 Flutter 与 `base.dart`
/// （`appdata`），解析留在里面会让纯层测试无法用 `dart test` 运行。
/// 本文件只依赖 `dart:`、`package:html`（纯 Dart）与 EH 的纯模型。
library;

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart';
import 'package:picakeep/network/eh_network/eh_brief_models.dart';
import 'package:picakeep/tools/extensions.dart';

/// 列表页解析结果。
class EhParsedGalleryList {
  const EhParsedGalleryList({
    required this.galleries,
    required this.next,
    required this.rawRowCount,
    required this.failedRowCount,
    this.containerFound = false,
    this.containerRowCount = 0,
  });

  final List<EhGalleryBrief> galleries;

  /// 下一页游标（已按响应地址解析成绝对 URL）；null 表示没有下一页。
  final String? next;

  /// 识别到的列表行数（含被屏蔽 / 解析失败的坏行）。
  final int rawRowCount;

  /// 识别到但解析失败的行数。
  final int failedRowCount;

  /// 页面里**存在**列表容器（`table.itg` / `div.gl1t` / 榜单的 `table.ptt`）。
  ///
  /// 用于区分两种"0 条"：真正的"无结果页"（页面里根本没有列表容器）与
  /// "容器在、我们却一行都没解析出来"（结构变了）。后者必须报解析失败，
  /// 否则界面会显示"没有内容"，把**解析故障伪装成空结果**。
  ///
  /// **不含 `div#gdt`**：那是画廊**详情页**容器，出现在列表请求里恰恰说明
  /// "拿到的不是列表页"，把它当作"容器存在"是历史误报的来源（见 file 头部注释）。
  final bool containerFound;

  /// 探测到的列表容器内，`tr` 候选行总数（含表头行与解析失败的坏行）。
  ///
  /// [rawRowCount] 只统计**命中四排版选择器**的行；本字段统计"容器里到底有
  /// 没有行"。二者一起构成"结构变了"的**因果**判据：只有在同一个容器内部
  /// "有行可读、却一行都读不出"才是真改版；容器为空（真实无结果页）不是。
  final int containerRowCount;

  /// 识别到数据行却**全部**解析失败 —— 必须报 parse，不能伪装成空列表。
  bool get allRowsFailed => rawRowCount > 0 && galleries.isEmpty;

  /// 该页是"解析失败"而不是"真的没有内容"。
  ///
  /// 判据（收紧后）：**同一容器内的矛盾**。
  ///
  /// - [allRowsFailed]：命中了排版选择器、拿到行，但每行都取不到字段；
  /// - `containerRowCount > 0`：容器里明明有 `tr`，却没有任何一行命中四排版
  ///   选择器（站点换了表格类名/层级）。
  ///
  /// 两者都要求"容器里真的有行"。真正的无结果页（容器都不存在，或容器为空）
  /// 因此不再被误报成"页面结构已变化"。
  ///
  /// **只在此处**放宽是不够的：真正"拿到别的页面"（详情页 / 论坛跳转页）应由
  /// 请求层的 [classifyEhListPage] 前置识别按**落点**拦掉，而不是指望解析器
  /// 从正文反推。两条防线各管各的：这里管"容器在、行读不出"，那里管"落点不对"。
  bool get isParseFailure =>
      allRowsFailed || (rawRowCount == 0 && containerRowCount > 0);
}

/// EH 列表页解析（四种布局 + 榜单名次列）。
///
/// [responseUri] 用于把相对 `next` 解析成绝对地址（重定向后 origin 会变）；
/// [leaderboard] 为 true 时 compact 表格首列是**名次**，后续列整体后移一位
/// （这是普通 compact 解析在榜单页会吞异常、返回假空列表的根因）。
EhParsedGalleryList parseEhGalleryList(
  String html, {
  required String responseUri,
  bool leaderboard = false,
}) {
  final document = parse(html);
  final galleries = <EhGalleryBrief>[];
  var rawRows = 0;
  var failedRows = 0;

  // ── compact mode（gltc）─────────────────────────────────────────────────
  //
  // **按特征识别，不按列下标。** 早先的实现照抄"第 0 列是类型、第 2 列是时间"
  // 这类下标假设，一旦站点增删列（榜单页多个名次列、收藏夹页没有上传者列、
  // 站点改版）就会整行解析失败；`try/catch` 把失败吞掉后表现为"假空列表"，
  // 也就是用户看到的"EH 加载不出任何内容"。
  //
  // 现在改为在**每一行内部**按语义选择器取字段：类型找 `div.cs`、封面找
  // `img`、星级找 `div.ir` 的 style、标题找 `div.glink` / `a[href*="/g/"]`、
  // 标签找 `div[title]`、页数找含 "pages" 的 div、时间找能被 `DateTime.parse`
  // 识别的 div、上传者取"非标题、非封面"的链接文本。列序与列数因此都不再重要，
  // 榜单的名次列也就天然不需要 [leaderboard] 做偏移（该参数仍保留用于分页导航）。
  // 后代选择器（不是 `> tbody > tr`）：真实站点源码里**没有** `<tbody>`，
  // 现能命中只是因为 html5lib 的 "in table" 插入模式遇 `<tr>` 会
  // `startTagImplyTbody` 自动补出来。那是**解析器实现细节**，换解析库或
  // 升级到行为不同的版本就会静默归零。后代选择器语义等价且无此依赖。
  for (var item in document.querySelectorAll('table.itg.gltc tr')) {
    if (isEhListHeaderRow(item)) continue;
    rawRows++;
    try {
      final brief = parseEhCompactRow(item, responseUri);
      if (brief == null) {
        failedRows++;
        continue;
      }
      galleries.add(brief);
    } catch (e) {
      // 空行 / 被屏蔽行 / 结构异常
      failedRows++;
    }
  }

  // ── Thumbnail mode（gl1t）──────────────────────────────────────────────
  for (var item in document.querySelectorAll('div.gl1t')) {
    rawRows++;
    try {
      final title = item.querySelector('a')?.text ?? 'Unknown';
      final type =
          item.querySelector('div.gl5t > div > div.cs')?.text ?? 'Unknown';
      final time = item
              .querySelectorAll('div.gl5t > div > div')
              .firstWhereOrNull(
                  (element) => DateTime.tryParse(element.text) != null)
              ?.text ??
          'Unknown';
      final coverPath = item.querySelector('img')?.attributes['src'] ?? '';
      final stars = _starsFromPosition(
          item.querySelector('div.gl5t > div > div.ir')?.attributes['style'] ??
              '');
      final link = item.querySelector('a')?.attributes['href'] ?? '';
      final pages = int.tryParse(item
              .querySelectorAll('div.gl5t > div > div')
              .firstWhereOrNull((element) => element.text.contains('pages'))
              ?.text
              .nums ??
          '');
      final brief = EhGalleryBrief(
          title, type, time, '', coverPath, stars ?? 0, link, [],
          pages: pages, starsKnown: stars != null);
      final normalized = normalizeEhGalleryBrief(brief, responseUri);
      if (normalized == null) {
        failedRows++;
        continue;
      }
      galleries.add(normalized);
    } catch (e) {
      failedRows++;
    }
  }

  // ── Extended mode（glte）───────────────────────────────────────────────
  for (var item in document.querySelectorAll('table.itg.glte tr')) {
    if (isEhListHeaderRow(item)) continue;
    rawRows++;
    try {
      final title =
          item.querySelector('td.gl2e > div > a > div > div.glink')?.text ??
              'Unknown';
      final type =
          item.querySelector('td.gl2e > div > div.gl3e > div.cn')?.text ??
              'Unknown';
      final time = item
              .querySelectorAll('td.gl2e > div > div.gl3e > div')
              .firstWhereOrNull(
                  (element) => DateTime.tryParse(element.text) != null)
              ?.text ??
          'Unknown';
      final uploader =
          item.querySelector('td.gl2e > div > div.gl3e > div > a')?.text ??
              'Unknown';
      final coverPath =
          item.querySelector('td.gl1e > div > a > img')?.attributes['src'] ??
              '';
      final stars = _starsFromPosition(item
              .querySelector('td.gl2e > div > div.gl3e > div.ir')
              ?.attributes['style'] ??
          '');
      final link =
          item.querySelector('td.gl1e > div > a')?.attributes['href'] ?? '';
      final tags = item
          .querySelectorAll('div.gt, div.gtl')
          .map((e) => e.attributes['title'] ?? '')
          .where((e) => e.isNotEmpty)
          .toList();
      final pages = int.tryParse(item
              .querySelectorAll('td.gl2e > div > div.gl3e > div')
              .firstWhereOrNull((element) => element.text.contains('pages'))
              ?.text
              .nums ??
          '');
      final brief = EhGalleryBrief(
          title, type, time, uploader, coverPath, stars ?? 0, link, tags,
          pages: pages, starsKnown: stars != null);
      final normalized = normalizeEhGalleryBrief(brief, responseUri);
      if (normalized == null) {
        failedRows++;
        continue;
      }
      galleries.add(normalized);
    } catch (e) {
      failedRows++;
    }
  }

  // ── minimal mode（gltm）────────────────────────────────────────────────
  for (var item in document.querySelectorAll('table.itg.gltm tr')) {
    if (isEhListHeaderRow(item)) continue;
    rawRows++;
    try {
      final title =
          item.querySelector('td.gl3m > a > div.glink')?.text ?? 'Unknown';
      final type = item.querySelector('td.gl1m > div.cs')?.text ?? 'Unknown';
      final time = item
              .querySelectorAll('td.gl2m > div')
              .firstWhereOrNull(
                  (element) => DateTime.tryParse(element.text) != null)
              ?.text ??
          'Unknown';
      final uploader =
          item.querySelector('td.gl5m > div > a')?.text ?? 'Unknown';
      var coverPath =
          item.querySelector('td.gl2m > div > div > img')?.attributes['src'];
      final link = item.querySelector('td.gl3m > a')?.attributes['href'] ?? '';
      final stars = _starsFromPosition(
          item.querySelector('td.gl4m > div.ir')?.attributes['style'] ?? '');
      final brief = EhGalleryBrief(
          title, type, time, uploader, coverPath ?? '', stars ?? 0, link, [],
          starsKnown: stars != null);
      final normalized = normalizeEhGalleryBrief(brief, responseUri);
      if (normalized == null) {
        failedRows++;
        continue;
      }
      galleries.add(normalized);
    } catch (e) {
      failedRows++;
    }
  }

  // ── 下一页游标 ─────────────────────────────────────────────────────────
  String? next;
  if (leaderboard) {
    next = _parseToplistNext(document, responseUri);
  } else {
    next = resolveEhListCursor(
        document.getElementById('dnext')?.attributes['href'], responseUri);
  }

  // 页面里是否存在列表容器：用于把"结构变了导致一行都没解析出"与真正的
  // "无结果页"区分开（后者不该被报成解析失败）。
  //
  // **`div#gdt` 已移出探测**：它是画廊**详情页**容器。搜索词恰好只命中一本时
  // 站点会 302 到详情页，此时页面里没有 `table.itg`，但有一个 `div#gdt`；
  // 旧判据把它算成"列表容器存在"+"零数据行" → 误报"页面结构已变化"。
  // 它是**误判来源**，不是结构变化的证据。
  //
  // 探测刻意**宽**（`table.itg` 不过滤类名）：这里问的是"页面像不像列表页"，
  // 宁可多认几个容器，也不能因为类名变了就漏掉真实改版。
  final containers =
      document.querySelectorAll('table.itg, div.gl1t, table.ptt');
  final containerFound = containers.isNotEmpty;
  // 容器内 `tr` 候选行数：与 rawRows 一起构成"同容器内矛盾"的因果判据。
  final containerRowCount = containers
      .expand((container) => container.querySelectorAll('tr'))
      .length;

  return EhParsedGalleryList(
    galleries: galleries,
    next: next,
    rawRowCount: rawRows,
    failedRowCount: failedRows,
    containerFound: containerFound,
    containerRowCount: containerRowCount,
  );
}

/// 列表请求实际落在什么页面上。
///
/// 请求层在解析前用它做**前置识别**：命中非列表页时直接报"登录态/网络"，
/// 不再把详情页/跳转页塞给解析器，从源头消除"页面结构已变化"的误报。
enum EhListPageKind {
  /// 像是正常的列表页（或至少不是下面几种可明确识别的异常页）。
  normal,

  /// 拿到的是登录/跳转页（cookie 失效、里站未登录）。
  loginRequired,

  /// 拿到的是论坛/API 端点或自环落地页 —— 仍是登录态问题的表现。
  unexpectedEndpoint,
}

/// 判定列表请求的落点，**纯函数**（不触网、不依赖 Flutter）。
///
/// [minContentLength] 是"合理列表页正文下限"：真实零结果页实测 5372 字节，
/// 故下限取 2048 足够宽松——它只为拦住"空/明显截断"的响应，不参与正常判定。
///
/// 注意：`?poni=no` 自环在 dio 侧就会被判成 Redirect loop 落到 network 分支，
/// 这里对它的识别是**兜底**（例如 `followRedirects: false` 的实现下能拿到该
/// 地址的响应）。两条路径都归到"登录态/非列表页"，不冲突。
EhListPageKind classifyEhListPage({
  required String finalUri,
  required String body,
  int? statusCode,
  int minContentLength = 2048,
}) {
  final uri = Uri.tryParse(finalUri);
  if (uri == null) return EhListPageKind.unexpectedEndpoint;

  final host = uri.host.toLowerCase();
  // 论坛跳转：里站无 cookie 时 302 到 forums；`remoteapi.php` 是同一链路的
  // API 落点。两者都不是列表页。
  if (host == 'forums.e-hentai.org' || host.endsWith('.forums.e-hentai.org')) {
    return EhListPageKind.unexpectedEndpoint;
  }
  if (uri.path.contains('remoteapi.php')) {
    return EhListPageKind.unexpectedEndpoint;
  }
  if (uri.queryParameters.containsKey('poni')) {
    return EhListPageKind.unexpectedEndpoint;
  }

  // 站点明确要求登录/跳登录页。
  if (uri.path.contains('bounce_login.php')) {
    return EhListPageKind.loginRequired;
  }

  // 空/过短正文：拿到的不是列表页（详情页不会这么短，列表页必然远超下限）。
  if (body.trim().isEmpty) return EhListPageKind.loginRequired;
  if (body.length < minContentLength) return EhListPageKind.loginRequired;

  // 3xx/4xx：明确没拿到内容页；dio 默认不抛（validateStatus 放行）时靠这里兜。
  if (statusCode != null && (statusCode >= 300 && statusCode < 500)) {
    return EhListPageKind.unexpectedEndpoint;
  }

  return EhListPageKind.normal;
}

/// 该 `tr` 是否是**表头行**（不是一条画廊，不该计入 [EhParsedGalleryList.failedRowCount]）。
///
/// 真实 compact 表头行的原样形态（实测）：
/// `<tr><th></th><th>Published</th><th>Title</th><th class="glhide">Uploader</th></tr>`
/// ——它**同时**带 `<th>` 与 `class="glhide"`。旧实现靠"行内没有 `/g/` 链接"让它
/// 隐式失败，使 `failedRowCount` **恒定 +1**——那个 +1 会污染诊断日志，也会让
/// "仅 1 行且解析失败"这类边界统计偏移。
///
/// **`.glhide` 不是表头专属特征**：真实 compact **数据行**的第 4 格就是
/// `<td class="gl4c glhide">`（站点用它隐藏"上传者"列），而 `querySelector` 查的是
/// **整行后代**，于是"行内有 `.glhide`"会把**每一行数据**都判成表头——它们随即在
/// `rawRows++` **之前**被跳过，日志因此同时出现 `rows=0` 与 `failed=0`。
///
/// 判据顺序即**证据强度**顺序，不要调换：
/// 1. 行内存在 `<th>`（表头语义，站点改版时依然如此）→ 表头；
/// 2. 行内有画廊链接 `a[href*="/g/"]` → **数据行的强证据**，否决第 3 步的兜底；
/// 3. 行内有 `.glhide` → 表头（启发式兜底）。
///
/// 为什么保留 `.glhide` 兜底：extended（`glte`）与 minimal（`gltm`）排版当前站点
/// 并未发出，其表头真实形态**未实测**；万一它们的表头行没有 `<th>`，兜底仍能拦住。
/// 而表头行不含 `/g/` 链接，第 2 步的否决不会误伤它——**两条判断互不冲突**。
bool isEhListHeaderRow(dom.Element row) {
  if (row.querySelector('th') != null) return true;
  // 行内有画廊链接即为数据行的强证据，否决下面的启发式兜底：
  // 真实数据行第 4 格是 td.gl4c.glhide（站点用它隐藏上传者列），
  // querySelector('.glhide') 查的是整行后代，会把每一行数据都误判成表头。
  if (row.querySelector('a[href*="/g/"]') != null) return false;
  return row.querySelector('.glhide') != null;
}

/// 解析 compact 表格的一行（按特征，不按列下标）。
///
/// 返回 `null` 表示该行不是一条可用的画廊（空行、被屏蔽行、缺关键字段）。
/// 公开是为了让纯层测试能直接对单行夹具回归（本文件不依赖 Flutter）。
EhGalleryBrief? parseEhCompactRow(dom.Element row, String responseUri) {
  // 封面：行内第一个 img；懒加载时 src 可能是占位 data:，回退 data-src。
  final img = row.querySelector('img');
  var cover = img?.attributes['src'] ?? '';
  if (cover.isEmpty || cover.startsWith('data:')) {
    final lazy = img?.attributes['data-src'];
    if (lazy != null && lazy.isNotEmpty) cover = lazy;
  }

  // 标题 + 链接：优先 glink（compact/extended 共用），退到行内首个画廊链接。
  final galleryAnchors = row
      .querySelectorAll('a')
      .where((a) => (a.attributes['href'] ?? '').contains('/g/'))
      .toList();
  final titleAnchor = galleryAnchors.isEmpty ? null : galleryAnchors.first;
  final title =
      (row.querySelector('div.glink')?.text ?? titleAnchor?.text ?? '').trim();
  final link = titleAnchor?.attributes['href'] ?? '';

  // 类型：compact 用 div.cs。
  final type = row.querySelector('div.cs')?.text.trim() ?? '';

  // 星级：div.ir 的 background-position。
  final stars = _starsFromPosition(
      row.querySelector('div.ir')?.attributes['style'] ?? '');

  // 标签：带 title 属性的标签格（namespace:tag）。
  final tags = row
      .querySelectorAll('div[title]')
      .map((e) => e.attributes['title'] ?? '')
      .where((e) => e.isNotEmpty)
      .toList();

  // 时间：能被 DateTime.parse 识别的 div（EH 的格式是 yyyy-MM-dd HH:mm）。
  var time = '';
  for (final div in row.querySelectorAll('div')) {
    final text = div.text.trim();
    if (text.isEmpty || text.length > 24) continue;
    if (DateTime.tryParse(text) != null) {
      time = text;
      break;
    }
  }

  // 页数：含 "pages" 的 div。
  int? pages;
  for (final div in row.querySelectorAll('div')) {
    final text = div.text;
    if (!text.contains('pages')) continue;
    final parsed = int.tryParse(text.nums);
    if (parsed != null && parsed > 0) {
      pages = parsed;
      break;
    }
  }

  // 上传者：行内的**其他**链接文本（非标题、非封面）。
  //
  // 判据是"这个链接**不是**标题链接"而不是"它不等于第一个画廊链接"：真实
  // 站点里封面缩略图**也是** `/g/...` 链接，于是 `galleryAnchors.first` 是封面
  // 而不是标题，标题链接会被当成"另一个链接"从而**拿标题冒充上传者**。
  // 同时排除含 `div.glink` 的链接（标题格的显式特征）、含 `img` 的（封面）
  // 与标题链接自身。
  var uploader = '';
  for (final anchor in row.querySelectorAll('a')) {
    if (identical(anchor, titleAnchor)) continue;
    if (anchor.querySelector('img') != null) continue;
    if (anchor.querySelector('div.glink') != null) continue;
    final text = anchor.text.trim();
    if (text.isEmpty) continue;
    uploader = text;
    break;
  }

  final brief = EhGalleryBrief(
      title, type, time, uploader, cover, stars ?? 0, link, tags,
      pages: pages, starsKnown: stars != null);
  return normalizeEhGalleryBrief(brief, responseUri);
}

/// 榜单分页：`table.ptt` 里的 `>` / `Next` 链接。
///
/// 不查普通 `#dnext` —— toplist 的翻页导航是另一套 DOM。
String? _parseToplistNext(dom.Document document, String responseUri) {
  for (final anchor in document.querySelectorAll('table.ptt a')) {
    final text = anchor.text.trim();
    if (text == '>' || text == 'Next' || text == '下一頁') {
      return resolveEhListCursor(anchor.attributes['href'], responseUri);
    }
  }
  return null;
}

/// 把列表游标候选值解析成绝对地址。
///
/// 丢弃空值与自环（解析结果等于当前页地址）；相对地址按 [responseUri] 解析；
/// 非允许站点的地址直接丢弃。
String? resolveEhListCursor(String? raw, String responseUri) {
  final value = raw?.trim() ?? '';
  if (value.isEmpty) return null;
  final resolved =
      Uri.tryParse(responseUri)?.resolve(value).toString() ?? value;
  if (resolved == responseUri) return null;
  final host = Uri.tryParse(resolved)?.host.toLowerCase() ?? '';
  if (!isAllowedEhHost(host)) return null;
  return resolved;
}

/// 允许的 EH 站点 host（表站 / 里站）。
bool isAllowedEhHost(String host) {
  if (host.isEmpty) return false;
  return host == 'e-hentai.org' ||
      host == 'www.e-hentai.org' ||
      host == 'exhentai.org' ||
      host == 'www.exhentai.org' ||
      host.endsWith('.e-hentai.org') ||
      host.endsWith('.exhentai.org');
}

/// 探索列表条目的最小合法性校验。
///
/// 必须有**可识别的画廊链接**（`/g/<gid>/<token>`）与非空标题，排除空串和字面量
/// `"null"`；否则坏响应会被伪装成"空列表成功"。
///
/// 相对链接（`/g/1/abc/`）先按 [responseUri] 补成绝对地址再判断：站点偶尔返回
/// 相对 href，而条目 id 的公共契约是"完整画廊 URL"，直接放行会让详情/图片请求
/// 拿到不可用地址。
EhGalleryBrief? normalizeEhGalleryBrief(
  EhGalleryBrief brief,
  String responseUri,
) {
  final title = brief.title.trim();
  if (title.isEmpty || title == 'null') return null;
  final raw = brief.link.trim();
  if (raw.isEmpty || raw == 'null') return null;

  final uri = Uri.tryParse(raw);
  if (uri == null) return null;
  final resolved =
      uri.hasScheme ? uri : Uri.tryParse(responseUri)?.resolve(raw) ?? uri;
  final host = resolved.host.toLowerCase();
  if (!isAllowedEhHost(host)) return null;
  if (!RegExp(r'^/g/\d+/[0-9a-fA-F]+/?$').hasMatch(resolved.path)) return null;

  if (!uri.hasScheme) {
    brief.link = resolved.toString();
  }
  brief.title = title;
  return brief;
}

/// 兼容包装：只判断不做补全（供纯校验使用）。
bool isValidEhGalleryBrief(EhGalleryBrief brief) =>
    _hasEhGalleryShape(brief.link) && _hasEhTitle(brief.title);

bool _hasEhTitle(String title) {
  final value = title.trim();
  return value.isNotEmpty && value != 'null';
}

bool _hasEhGalleryShape(String link) {
  final value = link.trim();
  if (value.isEmpty || value == 'null') return false;
  final uri = Uri.tryParse(value);
  if (uri == null || !isAllowedEhHost(uri.host.toLowerCase())) return false;
  return RegExp(r'^/g/\d+/[0-9a-fA-F]+/?$').hasMatch(uri.path);
}

double? _starsFromPosition(String position) {
  final match = RegExp(r'background-position:\s*(-?\d+)px\s+(-?\d+)px')
      .firstMatch(position);
  if (match == null) return null;
  final x = int.parse(match[1]!);
  final y = int.parse(match[2]!);
  if (!{0, -16, -32, -48, -64}.contains(x) || !{-1, -21}.contains(y)) { return null; }
  return 5 + x / 16 - (y == -21 ? .5 : 0);
}
