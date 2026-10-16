/// 列表请求的"非预期页面"前置识别的**端到端**回归（计划 004 阶段二）。
///
/// 纯函数分类器（含论坛域 / remoteapi / `?poni=no` 三种落点）在
/// `eh_list_replay_test.dart` 已单独覆盖：那些落点难以用 HttpClientAdapter
/// 伪造，因为 dio 的 `realUri` 取自 `redirects.last.location`，而替身适配器
/// 只回一个 200 就是"无重定向"。这里锁的是**接线**——`getGalleries` →
/// `requestWithUri(requireListPage: true)` → 错误码分类必须真的走到，
/// 否则"登录态失效"依然会在界面上显示成"页面结构已变化"。
///
/// 用 `dioFactoryOverride` 挂替身回放，不联网。
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/network/eh_network/eh_main_network.dart';
import 'package:picakeep/network/res.dart';
import 'package:sqlite3/open.dart';

/// `App.init` 即便传了 `dataPathOverride` 也仍要先解析 cachePath
/// （`getApplicationCacheDirectory`），没有这个替身会在 `setUpAll` 就抛
/// `MissingPluginException`，测试体一条都跑不到。
class _Paths extends PathProviderPlatform {
  _Paths(this.root);

  final String root;

  @override
  Future<String?> getApplicationCachePath() async => '$root/cache';

  @override
  Future<String?> getApplicationSupportPath() async => '$root/support';
}

/// 返回固定响应体 / 状态码的替身适配器。
class _FixedWire implements HttpClientAdapter {
  _FixedWire(this.body, {this.statusCode = 200});

  final String body;
  final int statusCode;

  @override
  Future<ResponseBody> fetch(
    RequestOptions request,
    Stream<Uint8List>? body,
    Future<void>? cancel,
  ) async =>
      ResponseBody.fromString(
        this.body,
        statusCode,
        headers: {
          Headers.contentTypeHeader: ['text/html; charset=utf-8']
        },
      );

  @override
  void close({bool force = false}) {}
}

/// 与真实站点同形：`<table class="itg gltc">` 下直接是 `<tr>`（无 tbody），
/// 首行是表头行，**第 4 格带 `glhide`**。
///
/// **表头行与数据行都必须按实测形态摆**（022 的教训）：真实表头是
/// `<tr><th></th><th>Published</th><th>Title</th><th class="glhide">Uploader</th></tr>`，
/// 而真实**数据行**的第 4 格同样带 `class="gl4c glhide"`（站点用它隐藏"上传者"列）。
/// 旧的 `_realShapeListPage` 把 `glhide` 只挂在表头 `<th>` 上、数据行一个都不带，
/// 于是"用 `querySelector('.glhide')` 判表头"这个缺陷在本文件里**永远测不出来**——
/// 夹具与实现共享了同一个错误假设。
///
/// **必须超过 `classifyEhListPage` 的正文下限（2048 字节）**：真实搜索页是
/// 6 万字节量级（零结果页也有 5372 字节），几百字节的响应在分类器看来与
/// "登录跳转页"无法区分。夹具因此带上真实的页头/页脚外壳，否则这条用例
/// 测的就不是"守卫不过度拦截列表页"，而是"夹具太短被当异常页"。
final String _realShapeListPage = '''
<html><head><title>Search Results</title></head><body>
<div id="nb"><div id="logo"><a href="/"><img src="https://ehgt.org/logo.png"></a></div>
<div id="searchbox"><form><input name="f_search"><input type="submit" value="Search"></form></div>
<div id="nbar">${'<a href="/">Home</a><a href="/favorites.php">Favorites</a><a href="/watched">Watched</a>' * 8}</div>
</div>
<div id="gd"><div id="gdt">Search results for "test"</div></div>
<table class="itg gltc">
<tr><th></th><th>Published</th><th>Title</th><th class="glhide">Uploader</th></tr>
<tr class="gtr0">
  <td class="gl1c glcat"><div class="cs">Doujinshi</div></td>
  <td class="gl2c"><div class="glthumb"><a href="/g/1/aaaa/"><div><img src="https://ehgt.org/1.jpg"></div></a></div></td>
  <td class="gl3c glname"><a href="/g/1/aaaa/"><div><div class="glink">回放标题</div></div></a></td>
  <td class="gl4c glhide"><div><a href="/uploader/xyz">uploader</a></div><div>12 pages</div></td>
  <td class="gl5c"><div>2026-01-01 00:00</div><div class="ir" style="background-position:0px -1px;"></div></td>
</tr>
</table>
<table class="ptt"><tr><td><a href="/?p=1">1</a></td><td><a href="/?p=2">2</a></td></tr></table>
<div id="footer">${'<p>e-hentai.org — gallery index. Powered by the E-Hentai codebase. This site does not host any files.</p>' * 12}</div>
</body></html>
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late List<String> originalSettings;
  final PathProviderPlatform originalPaths = PathProviderPlatform.instance;

  setUpAll(() async {
    if (Platform.isWindows) {
      open.overrideFor(
          OperatingSystem.windows,
          () => DynamicLibrary.open(
              p.join(Directory.current.path, 'windows', 'sqlite3.dll')));
    }
    root = Directory.systemTemp.createTempSync('eh_list_guard_');
    PathProviderPlatform.instance = _Paths(root.path);
    await App.init(dataPathOverride: '${root.path}/data');
    originalSettings = List<String>.of(appdata.settings);
    // 显式选表站，避免依赖运行环境的历史设置值。
    appdata.settings[20] = '0';
  });

  tearDownAll(() async {
    EhNetwork().dioFactoryOverride = null;
    EhNetwork().cookieJar.dispose();
    appdata.settings = originalSettings;
    PathProviderPlatform.instance = originalPaths;
    await root.delete(recursive: true);
  });

  tearDown(() => EhNetwork().dioFactoryOverride = null);

  test('过短正文（登录跳转页特征）→ loginRequired，不是 parse', () async {
    // 注意不能用完全空的 body：那条路径在更早的 `data.isEmpty` 分支就被
    // 抛成 network 错误（上游既有行为），走不到分类器。这里用"非空但过短"
    // 覆盖真正的分类分支。
    EhNetwork().dioFactoryOverride = (_) => Dio()
      ..httpClientAdapter = _FixedWire('<html>short</html>');
    final res =
        await EhNetwork().getGalleries('https://e-hentai.org/?f_search=test');
    expect(res.error, isTrue);
    expect(res.errorCode, ResErrorCode.loginRequired,
        reason: res.errorMessage ?? '');
    expect(res.errorMessage, contains('登录'));
  });

  test('403 非列表页 → 明确错误，绝不再是 parse"结构已变化"', () async {
    EhNetwork().dioFactoryOverride = (_) => Dio()
      ..httpClientAdapter =
          _FixedWire('<html><body>denied</body></html>', statusCode: 403);
    final res =
        await EhNetwork().getGalleries('https://e-hentai.org/?f_search=test');
    expect(res.error, isTrue);
    expect(res.errorCode, isNot(ResErrorCode.parse));
  });

  test('真实形态列表页仍正常返回条目（守卫不过度拦截）', () async {
    // 夹具的数据行带 `td.gl4c.glhide`：若解析器又把"行内有 .glhide"当成表头，
    // 这一行会在 rawRowCount++ 之前被跳过 → galleries=0 且 isParseFailure=true，
    // 本用例随即失败。这就是 022 缺陷被本文件漏掉的原因已补上。
    EhNetwork().dioFactoryOverride = (_) => Dio()
      ..httpClientAdapter = _FixedWire(_realShapeListPage);
    final res =
        await EhNetwork().getGalleries('https://e-hentai.org/?f_search=test');
    expect(res.error, isFalse, reason: res.errorMessage ?? '');
    expect(res.data.galleries, hasLength(1));
    expect(res.data.galleries.single.title, '回放标题');
    // 数据行确实被当作数据行读完——且**字段取自那个带 glhide 的格子**：
    // 上传者与页数都在 `td.gl4c.glhide` 内部。旧实现把这一格的存在当成
    // "整行是表头"，该行会被静默丢弃，上面两条断言同时崩。
    expect(res.data.galleries.single.uploader, 'uploader');
    expect(res.data.galleries.single.pages, 12);
  });
}
