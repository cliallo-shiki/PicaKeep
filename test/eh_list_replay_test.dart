/// EH 列表页**真实响应体回放**回归。
///
/// 目的（对应计划 004 阶段三）：
/// 1. 用**与真实站点同形**的夹具回放解析——真实 e-hentai 搜索页源码里
///    **没有** `<tbody>`（隐式补全只是 html5lib 的实现细节），旧夹具却都
///    手写了 `<tbody>`，于是"改选择器会不会归零"根本无法被测试发现；
/// 2. 覆盖三种实际形态：无 `tbody` / 含表头行 / 绝对链接，以及零结果页；
/// 3. **误报回归**：含 `table.itg` 但无数据行、非列表页特征（例如搜索只命中
///    一本时 302 到的画廊详情页），断言**不再**报"页面结构已变化"。
///
/// 夹具按站点真实排版手工重写（无网络）。所有断言都直接打在解析结果与
/// 请求层判定的**公共契约**上，不依赖内部实现细节。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart' show Element;
import 'package:html/parser.dart' as html_parser;
import 'package:picakeep/network/eh_network/eh_list_parsing.dart';

/// 真实站点特征：`<table class="itg gltc">` 下**直接**是 `<tr>`，没有 `tbody`。
///
/// 表头行（含 `<th>` 与 `.glhide`）会被显式跳过而不计入失败行——旧实现靠
/// "行内没有 `/g/` 链接"让它隐式失败，使 `failedRowCount` 恒定 +1。
String compactNoTbodyHtml({
  required String href,
  required String title,
  String postTime = '2026-01-01 00:00',
  String stars = 'background-position:0px -1px',
}) =>
    '''
<html><body>
<table class="itg gltc">
<tr>
  <th class="glh1">Type</th>
  <th class="glh2 glhide">Pages</th>
</tr>
<tr class="gtr0">
  <td><div class="cs">Doujinshi</div></td>
  <td><div><a href="$href"><div><img src="https://ehgt.org/1.jpg"></div></a></div></td>
  <td><div>$postTime</div><div class="ir" style="$stars;"></div></td>
  <td><a href="$href"><div><div class="glink">$title</div><div><div title="artist:foo"></div></div></div></a></td>
  <td><div><a>uploader</a></div><div>12 pages</div></td>
</tr>
</table>
<a id="dnext" href="/?p=1">Next</a>
</body></html>
''';

/// 搜索只命中一本时站点 302 到的**画廊详情页**。
///
/// 真实 e-hentai 画廊详情页里**没有** `table.itg`：缩略图挂在 `div#gdt`，
/// 标题挂 `div#gn`，两者都不是列表容器。旧判据把 `div#gdt` 算成"列表容器
/// 存在"+ 零数据行 → 误报"页面结构已变化"；`div#gdt` 移出探测后本条即消除。
///
/// **夹具刻意不摆 `table.itg`**：那是列表页的签名词。详情页里若真有
/// `table.itg`，`containerRowCount > 0 && rawRowCount == 0` 会（正确地）判成
/// "容器在、行却读不出"，那属于"站点改版"而非"拿到详情页"——
/// 后者由请求层的 `classifyEhListPage` 前置识别按落点拦掉（`/g/` 路径的
/// 响应不会走到解析器）。两条防线各管各的，不该指望解析器替落点分类兜底。
const detailPageHtml = '''
<html><body>
<div id="gdt"><div id="gd1"><div><a href="https://e-hentai.org/s/abc/1"><img src="https://ehgt.org/p.jpg"></a></div></div></div>
<div id="gd2"><h1 id="gn">Only one hit</h1></div>
<div id="gdd"><table><tr><td>Gallery info</td></tr></table></div>
</body></html>
''';

/// **站点真实形态**（2026-10-16 实测首页与搜索页两处一致）的 compact 列表。
///
/// 与上面 [compactNoTbodyHtml] 的关键差别，也是本组用例存在的理由：
/// **`glhide` 挂在数据行的第 4 格上**（`<td class="gl4c glhide">`，站点用它
/// 隐藏"上传者"列），而不是只挂在表头 `<th>` 上。旧实现用
/// `row.querySelector('.glhide')` 查**整行后代**判表头，于是每一行真实数据都
/// 被判成表头、在 `rawRows++` **之前**被 `continue` 跳过，日志同时出现
/// `rows=0` 与 `failed=0`——而旧夹具把 `glhide` 只挂在表头，正好复刻了实现里的
/// 同一个错误假设，所以缺陷一直测试全绿。
///
/// 表头行形态：`<tr><th></th><th>Published</th><th>Title</th><th class="glhide">Uploader</th></tr>`。
/// 表格下**直接**是 `<tr>`，没有 `tbody`。
///
/// [dataRowCount] 默认 25（实测条数）；[withAdRow] 默认 true——真实页面第 14 行是
/// 一条无 `/g/` 链接、无 `th`、无 `.glhide` 的广告行，它合理地进 `rawRowCount`
/// 又解析失败。
String compactRealShapeHtml({int dataRowCount = 25, bool withAdRow = true}) {
  final rows = StringBuffer();
  for (var i = 0; i < dataRowCount; i++) {
    final gid = 1000000 + i;
    final token = (i + 1).toRadixString(16).padLeft(8, '0');
    rows.write('''
<tr class="gtr${i % 2}">
  <td class="gl1c glcat"><div class="cs">Doujinshi</div></td>
  <td class="gl2c"><div class="glthumb"><div><a href="/g/$gid/$token/"><img src="https://ehgt.org/t/$gid.jpg" data-src="https://ehgt.org/t/$gid.jpg"></a></div></div></td>
  <td class="gl3c glname"><div><a href="/g/$gid/$token/"><div class="glink">真实形态标题 $i</div><div><div title="artist:foo$i"></div><div title="language:chinese"></div></div></a></div></td>
  <td class="gl4c glhide"><div><a href="/uploader/xyz">uploader$i</a></div><div>12 pages</div></td>
  <td class="gl5c"><div class="gltime">2026-10-16 00:15</div><div class="ir" style="background-position:0px -1px;"></div></td>
</tr>
''');
  }
  final ad = withAdRow
      ? '''
<tr><td colspan="5"><script>(adsbyjuicy = window.adsbyjuicy || []).push({'adzone':671616});</script></td></tr>
'''
      : '';

  return '''
<html><body>
<table class="itg gltc">
<tr><th></th><th>Published</th><th>Title</th><th class="glhide">Uploader</th></tr>
$rows$ad</table>
<a id="dnext" href="/?p=1">Next</a>
</body></html>
''';
}

/// 从一小段 HTML 里取出首个 `tr`，供 [isEhListHeaderRow] 的**直接单元用例**使用。
///
/// 直接用 `package:html`（仓库既有依赖，不新增依赖）解析，保证被测的
/// `dom.Element` 与 `parseEhGalleryList` 内部拿到的是同一套 DOM 语义
/// （含 html5lib 的隐式 `tbody` 补全），避免测试自己搭假 DOM 而掩盖真实差异。
Element _firstRow(String html) =>
    html_parser.parse(html).querySelector('tr')!;

void main() {
  group('EH 列表解析回放（真实形态）', () {
    test('无 tbody 的真实搜索页：后代选择器仍能命中数据行', () {
      final parsed = parseEhGalleryList(
        compactNoTbodyHtml(href: '/g/1/aaaa/', title: '真实标题'),
        responseUri: 'https://e-hentai.org/?f_search=test',
      );
      expect(parsed.galleries, hasLength(1));
      expect(parsed.galleries.single.title, '真实标题');
      expect(parsed.galleries.single.tags, <String>['artist:foo']);
      expect(parsed.galleries.single.pages, 12);
      expect(parsed.galleries.single.uploader, 'uploader');
      // 表头行被显式跳过：它既不算数据行，也不算失败行。
      expect(parsed.rawRowCount, 1);
      expect(parsed.failedRowCount, 0);
      expect(parsed.isParseFailure, isFalse);
    });

    test('含表头行时不污染失败计数（旧实现恒定 +1）', () {
      final parsed = parseEhGalleryList(
        compactNoTbodyHtml(href: '/g/2/bbbb/', title: '带表头'),
        responseUri: 'https://e-hentai.org/?f_search=test',
      );
      // 表头（1 行）不得进入 rawRowCount，也不得进入 failedRowCount。
      expect(parsed.rawRowCount, 1);
      expect(parsed.failedRowCount, 0);
    });

    test('真实站点形态（glhide 挂在数据行第 4 格）：25 条全部解出，不被当表头跳过', () {
      // 这是缺陷 022 的**真实形态**回归。实测首页与搜索页各为 27 个 tr：
      // 1 条表头 + 25 条数据行（第 4 格均带 `class="gl4c glhide"`）+ 1 条广告行。
      // 旧实现逐行 `querySelector('.glhide')` 命中数据行 → 25 条全被跳过，
      // 表现为 galleries=0 且 isParseFailure=true。
      final parsed = parseEhGalleryList(
        compactRealShapeHtml(),
        responseUri: 'https://e-hentai.org/?f_search=test',
      );
      expect(parsed.galleries, hasLength(25));
      expect(parsed.isParseFailure, isFalse);
      // 表头行既不进 rawRowCount 也不进 failedRowCount（004 契约）：
      // 26 = 25 条数据行 + 1 条广告行。
      expect(parsed.rawRowCount, 26);
      // 唯一失败行是那条广告行（无 /g/ 链接、无 th、无 .glhide），属正常。
      expect(parsed.failedRowCount, 1);
      expect(parsed.allRowsFailed, isFalse);
      // 顺带锁住字段取值层没有被行筛除的修法波及。
      final first = parsed.galleries.first;
      expect(first.title, '真实形态标题 0');
      expect(first.link, 'https://e-hentai.org/g/1000000/00000001/');
      expect(first.uploader, 'uploader0');
      expect(first.pages, 12);
      expect(first.time, '2026-10-16 00:15');
      expect(first.tags, contains('artist:foo0'));
    });

    test('真实形态去掉广告行：rawRowCount 随夹具内容变为 25、失败 0', () {
      // 上一条的 `failedRowCount == 1` 来自夹具里那条广告行，不是解析缺陷。
      // 去掉它即验证"失败计数只反映夹具实际内容"。
      final parsed = parseEhGalleryList(
        compactRealShapeHtml(withAdRow: false),
        responseUri: 'https://e-hentai.org/?f_search=test',
      );
      expect(parsed.galleries, hasLength(25));
      expect(parsed.rawRowCount, 25);
      expect(parsed.failedRowCount, 0);
      expect(parsed.isParseFailure, isFalse);
    });

    test('绝对链接的原样保留（不重复解析成相对地址）', () {
      final parsed = parseEhGalleryList(
        compactNoTbodyHtml(
          href: 'https://e-hentai.org/g/3/cccc/',
          title: '绝对链接',
        ),
        responseUri: 'https://e-hentai.org/?f_search=test',
      );
      expect(parsed.galleries.single.link, 'https://e-hentai.org/g/3/cccc/');
      expect(parsed.galleries.single.id, 'https://e-hentai.org/g/3/cccc/');
    });

    test('零结果页：无任何列表容器，既非失败也非误报', () {
      final parsed = parseEhGalleryList(
        '<html><body><p>No hits found</p></body></html>',
        responseUri: 'https://e-hentai.org/?f_search=zzzznotexist',
      );
      expect(parsed.galleries, isEmpty);
      expect(parsed.rawRowCount, 0);
      expect(parsed.containerFound, isFalse);
      expect(parsed.containerRowCount, 0);
      expect(parsed.isParseFailure, isFalse);
    });

    test('模拟真实改版仍是 parse 失败（收紧判定不能漏报）', () {
      // 容器还在、里面**有行**，但每行的链接都指向非画廊地址 → 全部解析失败。
      // 这是"同容器内矛盾"的正例，必须继续报错（风险 4）。
      final revised = compactNoTbodyHtml(href: '/g/9/ffff/', title: '改版')
          .replaceAll('/g/9/ffff/', 'https://example.com/not-a-gallery');
      final parsed = parseEhGalleryList(
        revised,
        responseUri: 'https://e-hentai.org/?f_search=test',
      );
      expect(parsed.galleries, isEmpty);
      expect(parsed.rawRowCount, greaterThan(0));
      expect(parsed.allRowsFailed, isTrue);
      expect(parsed.isParseFailure, isTrue);
    });
  });

  group('误报回归：含 table.itg 却非列表页', () {
    test('详情页（div#gdt，无数据行）不再被判"结构已变化"', () {
      final parsed = parseEhGalleryList(
        detailPageHtml,
        responseUri: 'https://e-hentai.org/g/42/abc/',
      );
      expect(parsed.galleries, isEmpty);
      expect(parsed.rawRowCount, 0);
      // 关键：`div#gdt` 已移出列表容器探测。
      expect(parsed.containerFound, isFalse);
      expect(parsed.isParseFailure, isFalse);
    });

    test('容器存在但一行都没有（空表）不算结构变化', () {
      // 旧判据把"有容器 + 零行"当改版；新判据要求**容器内真的有 tr**。
      final parsed = parseEhGalleryList(
        '<html><body><table class="itg"><tbody></tbody></table></body></html>',
        responseUri: 'https://e-hentai.org/?p=0',
      );
      expect(parsed.containerFound, isTrue);
      expect(parsed.containerRowCount, 0);
      expect(parsed.isParseFailure, isFalse);
    });

    test('容器里有行但全部不匹配排版选择器 → 仍报结构变化', () {
      // `table.itg` 里的行不是 `gltc/glte/gltm` 任一排版：容器有 tr、零命中，
      // 这正是"站点改了表格类名/层级"的特征，必须报错。
      final parsed = parseEhGalleryList(
        '<html><body><table class="itg"><tr><td>unknown layout</td></tr></table></body></html>',
        responseUri: 'https://e-hentai.org/?p=0',
      );
      expect(parsed.rawRowCount, 0);
      expect(parsed.containerRowCount, greaterThan(0));
      expect(parsed.isParseFailure, isTrue);
    });
  });

  group('非预期页面分类（纯函数）', () {
    test('论坛跳转与 remoteapi 归为非列表页', () {
      expect(
        classifyEhListPage(
          finalUri: 'https://forums.e-hentai.org/index.php',
          body: 'x' * 4000,
        ),
        EhListPageKind.unexpectedEndpoint,
      );
      expect(
        classifyEhListPage(
          finalUri: 'https://forums.e-hentai.org/remoteapi.php?ex=1',
          body: 'x' * 4000,
        ),
        EhListPageKind.unexpectedEndpoint,
      );
    });

    test('?poni=no 自环落点归为非列表页', () {
      expect(
        classifyEhListPage(
          finalUri: 'https://exhentai.org/?poni=no',
          body: 'x' * 4000,
        ),
        EhListPageKind.unexpectedEndpoint,
      );
    });

    test('登录跳转页与空/过短正文归为需要登录', () {
      expect(
        classifyEhListPage(
          finalUri: 'https://e-hentai.org/bounce_login.php',
          body: 'x' * 4000,
        ),
        EhListPageKind.loginRequired,
      );
      expect(
        classifyEhListPage(
          finalUri: 'https://e-hentai.org/?f_search=test',
          body: '',
        ),
        EhListPageKind.loginRequired,
      );
      expect(
        classifyEhListPage(
          finalUri: 'https://e-hentai.org/?f_search=test',
          body: 'short',
        ),
        EhListPageKind.loginRequired,
      );
    });

    test('正常列表页（含真实零结果页体量）归为 normal', () {
      // 实测零结果页 5372 字节 → 下限 2048 不会把它误判成异常页。
      expect(
        classifyEhListPage(
          finalUri: 'https://e-hentai.org/?f_search=zzzz',
          body: 'x' * 5372,
          statusCode: 200,
        ),
        EhListPageKind.normal,
      );
      expect(
        classifyEhListPage(
          finalUri: 'https://exhentai.org/?f_search=test',
          body: 'x' * 65139,
          statusCode: 200,
        ),
        EhListPageKind.normal,
      );
    });

    test('3xx/4xx 归为非列表页', () {
      expect(
        classifyEhListPage(
          finalUri: 'https://e-hentai.org/?f_search=test',
          body: 'x' * 4000,
          statusCode: 403,
        ),
        EhListPageKind.unexpectedEndpoint,
      );
    });
  });

  // 判据本身单独锁一遍：上面所有用例都经由 `parseEhGalleryList` **间接**覆盖
  // `isEhListHeaderRow`，判据被改错时只能看到"结果不对"，定位不到是行筛除还是
  // 字段取值。这一组把「th → 画廊链接否决 → .glhide 兜底」三段契约直接钉住。
  group('isEhListHeaderRow 判据（直接单元）', () {
    test('真实表头行（有 th、有 glhide、无画廊链接）→ 表头', () {
      final row = _firstRow(
        '<table class="itg gltc"><tr>'
        '<th></th><th>Published</th><th>Title</th>'
        '<th class="glhide">Uploader</th></tr></table>',
      );
      expect(isEhListHeaderRow(row), isTrue);
    });

    test('真实数据行（第 4 格 td.gl4c.glhide + 画廊链接）→ 不是表头', () {
      // 022 的核心：`querySelector('.glhide')` 查整行后代，而数据行自带 .glhide。
      // 画廊链接是数据行的强证据，必须否决兜底分支。
      final row = _firstRow(
        '<table class="itg gltc"><tr>'
        '<td class="gl1c"><div class="cs">Doujinshi</div></td>'
        '<td class="gl2c"><a href="/g/1/aaaa/"><img src="https://ehgt.org/1.jpg"></a></td>'
        '<td class="gl3c"><a href="/g/1/aaaa/"><div class="glink">标题</div></a></td>'
        '<td class="gl4c glhide"><a href="/uploader/x">uploader</a><div>12 pages</div></td>'
        '</tr></table>',
      );
      expect(row.querySelector('.glhide'), isNotNull, reason: '夹具前提：数据行自带 .glhide');
      expect(isEhListHeaderRow(row), isFalse);
    });

    test('广告行（无 th、无 glhide、无画廊链接）→ 不是表头', () {
      // 真实页面第 14 行。它应进 rawRowCount 且解析失败（即 failedRowCount +1），
      // 不能被这里当成表头静默跳过，否则诊断日志会失真。
      final row = _firstRow(
        '<table class="itg gltc"><tr><td colspan="5">'
        "(adsbyjuicy = window.adsbyjuicy || []).push({'adzone':671616});"
        '</td></tr></table>',
      );
      expect(row.querySelector('th'), isNull);
      expect(row.querySelector('.glhide'), isNull);
      expect(row.querySelector('a[href*="/g/"]'), isNull);
      expect(isEhListHeaderRow(row), isFalse);
    });

    test('仅带 glhide、无 th 也无画廊链接的行 → 仍视为表头（兜底分支不被误删）', () {
      // extended(glte)/minimal(gltm) 的表头真实形态**未实测**：万一它们不带
      // <th>，这条 .glhide 兜底是最后一道防线。该分支被删会让那类页面的表头
      // 重新计入 failedRowCount。
      final row = _firstRow(
        '<table class="itg glte"><tr>'
        '<td class="glhide">Uploader</td><td>Published</td></tr></table>',
      );
      expect(row.querySelector('th'), isNull);
      expect(row.querySelector('a[href*="/g/"]'), isNull);
      expect(isEhListHeaderRow(row), isTrue);
    });
  });
}
