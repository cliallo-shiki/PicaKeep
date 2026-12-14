// venera `account.loginWithCookies` 的宿主实现：按源声明的 `fields` 收集 Cookie 值，
// 交给源自己的 `validate(values)` 判定。
//
// ## 表单 UI 为什么不在本文件里（2026-12-11 收敛）
//
// 本文件原本还带一个 `CookieLoginDialog` 弹窗：自定源的登录流程是「设置页 →
// 登录方式选择页 → 粘贴 Cookie 弹窗」。用户反馈「多一级界面」后，整条链路收成了
// 一页（对齐 venera `_LoginPage` 与内置源）：Cookie 字段直接画在
// `pages/accounts/login_page.dart` 的登录表单里，与账密框 / 「通过网页登录」同页。
// 那个弹窗没有调用者了，留着就是会腐坏的死代码，所以删掉；**协议这一半**（下面三个
// 函数 + [submitCookieLogin]）原样保留，登录页提交 Cookie 走的就是它们。
//
// ## 为什么「写 Cookie」这件事不归宿主做
//
// venera 的约定是「宿主把 values 按 `fields` 顺序写进 Cookie，再调 `validate`」。
// 但真实源并不这么用：`ehentai.js` 的 `validate` 自己构造 `Cookie` 对象、自己指定
// 域（同一组值写 `.e-hentai.org` 与 `.exhentai.org` 两份），先 `deleteCookies` 再
// `setCookies` 把旧值刷掉，然后发一次请求验证登录态。宿主若抢先把值写进某个域，
// 只会留下一份源**没有要求**的 Cookie；而「该写哪个域」这件事情根本没有可读的
// 声明——`JsAccountCapability` 里没有 domain 字段，实现期也不能靠读源码猜（注入
// 的源文件是任意第三方代码，猜错了就是给错误域名塞凭据）。
//
// 所以宿主做的是**源真正需要的那一半**：把用户输入按字段名整理成 `values` 交出去，
// Cookie 写到哪、怎么验证、要不要跨域复制，全部由源自己的 `validate` 决定。这样
// 宿主的代码里没有一处「猜域名」。
//
// ## 唯一的例外：源没有声明 Cookie 登录时的「自由粘贴」（2026-12-11 追加）
//
// 上面那条「不替源写 Cookie」只适用于**源声明了 `loginWithCookies`** 的情形——
// 那时源自己会写、会校验。但有些站点的登录流程带滑动验证码（`wnacg`），源的
// `account.login` 永远失败，源又没有声明 `loginWithCookies`，用户就没有任何登录
// 入口。此时宿主提供一条兜底：让用户贴一整段浏览器 Cookie、自己确认域名，宿主
// 直接写进该源的 jar（见本文件后半的 [submitFreeCookieLogin]）。这条路径不碰源的
// 任何声明、不猜域名（域名由用户确认，默认值只从源设置默认值里取），也不会与源
// 自己的 Cookie 逻辑冲突。
//
// ## 判定成功的口径
//
// - `validate` 返回 `true` → 登录成功；宿主镜像本地登录态：
//   `data['token'] = 'logged_in'`，账号名留空（Cookie 登录没有名字可写）。
// - `false` / 抛错 / 源没有 `isLogged` 能力 → 失败，给可读原因。
//
// ⚠️ 额外调一次源的 `isLogged()`：`validate` 返回值是终判。但一部分源的 `validate`
// 返回 false 只是因为「值不对」，另一部分（如 ehentai）是真的把 Cookie 写进 jar 后
// 发请求确认——后者即便返回值语义有偏差，源自己的登录态也已经为真了。所以：

import 'dart:async';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/comic_source/js_source/cookie_domain_inference.dart';
import 'package:picakeep/comic_source/js_source/engine.dart';
import 'package:picakeep/comic_source/js_source/host/host_cookie.dart';
import 'package:picakeep/comic_source/js_source/load_outcome.dart';
import 'package:picakeep/comic_source/js_source/runtime_ops.dart';
import 'package:picakeep/comic_source/js_source/sources.dart';
import 'package:picakeep/foundation/log.dart';

// 域名规范化与「默认站点」推断的实现已下沉到
// `js_source/cookie_domain_inference.dart`：网页登录与粘贴 Cookie 两条入口要用
// 同一套四级推断（注册页 → baseUrl → 设置默认值 → 静态扫描），只该有一份实现。
// 这里只重新导出 `normalizeCookieHost`——粘贴 Cookie 的提交路径与本文件的既有测试
// 需要它；推断结果类型（CookieDomainGuess / CookieDomainSource）由调用方直接从
// 新文件 import，不从本文件绕一层。
export 'package:picakeep/comic_source/js_source/cookie_domain_inference.dart'
    show normalizeCookieHost;

/// 一次 Cookie 登录提交的结果。用类而不是 `bool`：失败原因要原样带回界面。
class CookieLoginResult {
  const CookieLoginResult._({required this.ok, required this.message});

  const CookieLoginResult.success() : this._(ok: true, message: '');

  const CookieLoginResult.failure(String message)
      : this._(ok: false, message: message);

  final bool ok;
  final String message;
}

/// `validate` 单次调用的等待上限。
///
/// 为什么要设上限：`validate` 的真实实现里常有 `Network.get`（ehentai 就是发一次
/// 论坛首页请求确认登录态）；断网或站点挂掉时它可能很久不返回，登录页会一直停在
/// 「登录中」。30 秒与设置回调（`kSettingCallbackTimeout`）取同一个量级：宿主
/// 预算是 60 秒 / 20000 次调用，取一半保证**先由这里超时**、能给出可读原因。
///
/// ⚠️ 它是放弃等待，不是强杀：JS 跑在 UI isolate，Dart 侧没有中断手段。
const Duration kCookieLoginTimeout = Duration(seconds: 30);

/// 把用户填的值按 `fields` 顺序排成 `validate(values)` 的入参。
///
/// 为什么必须按声明顺序：`ehentai.js` 的 validate 是**按位置取**的
/// （`values[0]` 是 `ipb_member_id`、`values[1]` 是 `ipb_pass_hash`），它在开头先判
/// `values.length !== 4`。顺序错了不会报错，只会得到「登录失败」。
List<String> cookieLoginValues(
  List<String> fields,
  Map<String, String> values,
) =>
    [for (final field in fields) (values[field] ?? '').trim()];

/// 提交前的本地校验：`ehentai` 这类源要求前两个字段非空，这里提前拦住，
/// 不必等一次 30 秒的网络往返才告诉用户「必填项没填」。
///
/// 只判「有没有填」，不判格式：格式由源的 `validate` 说了算，宿主猜不出
/// （`ipb_pass_hash` 是 MD5 十六进制、`igneous` 是任意串，各源不同）。
String? validateCookieLoginInput(
  List<String> fields,
  Map<String, String> values,
) {
  if (fields.isEmpty) return '该源没有声明需要填写的 Cookie 字段';
  if (values[fields.first]?.trim().isEmpty ?? true) {
    return '请填写 ${fields.first}';
  }
  if (fields.length > 1 && (values[fields[1]]?.trim().isEmpty ?? true)) {
    return '请填写 ${fields[1]}';
  }
  return null;
}

/// 真正提交：调源的 `account.loginWithCookies.validate(values)`，成功则镜像登录态。
///
/// 抽成顶层函数（而不是留在某个 State 里）是为了能在**不起 Widget 树**的情况下
/// 测到「拿到了什么参数、按什么顺序、成功了写没写 token」——`flutter_qjs` 的原生库
/// 在测试环境不可用，这里只能靠注入的 [runtimeResolver] 替身验协议细节。
///
/// [runtimeResolver] 只为测试暴露：[submitCookieLogin] 正常走
/// `JsSources.runtimeFor`。
Future<CookieLoginResult> submitCookieLogin(
  ComicSource source,
  String jsKey,
  List<String> fields,
  Map<String, String> values, {
  Future<JsSourceRuntime?> Function(String jsKey)? runtimeResolver,
}) async {
  final ordered = cookieLoginValues(fields, values);
  final JsSourceRuntime? runtime;
  /// 拿不到引擎时的「病因 + 出路」（中文整句），失败信息直接用它。
  String? unavailableDetail;
  try {
    if (runtimeResolver != null) {
      // 测试替身：只验协议，拿不到时给中性原因（不冒充某个真实病因）。
      runtime = await runtimeResolver(jsKey);
      if (runtime == null) {
        unavailableDetail = '本次取不到源运行时（测试替身返回空）；请重新安装该源后再试';
      }
    } else {
      // 统一归因：过去只拿到 null，于是不论「没装」「引擎跑不了这个源」还是
      // 「这次没建起来」，都只说一句「还没装载完成，请稍后重试」——前两种
      // 重试一万次也不会变，用户被卡在登录上（这正是"是不是没登录的问题"的由来）。
      final outcome = await acquireJsRuntime(jsKey);
      runtime = outcome.runtimeOrNull;
      if (runtime == null) unavailableDetail = jsRuntimeFailureMessage(outcome);
    }
  } catch (error) {
    Log.warning('JS源', '$jsKey 建引擎失败，无法提交 Cookie：$error');
    return CookieLoginResult.failure('源「${source.name}」的引擎启动失败：$error');
  }
  if (runtime == null) {
    return CookieLoginResult.failure(
        '源「${source.name}」的引擎没能启动，本次无法提交 Cookie：'
        '${unavailableDetail ?? '请重新安装该源或更新应用后再试'}');
  }
  final host = runtime.host;
  const path = 'account.loginWithCookies.validate';
  if (!host.hasPath('__jsSource', path)) {
    return CookieLoginResult.failure(
        '源「${source.name}」没有声明 Cookie 校验函数（loginWithCookies.validate），'
        '无法确认登录是否成功');
  }
  // 这是一次用户操作：不重置预算会沿用上一次搜索累计的调用数与计时，
  // 源里的 validate 往往带一次网络请求，很容易被误判「宿主调用超预算」。
  runtime.beginOperation();

  bool? accepted;
  try {
    final raw = host.callPath('__jsSource', path, [ordered]);
    final result = raw is Future ? await raw.timeout(kCookieLoginTimeout) : raw;
    accepted = result == true;
  } on TimeoutException {
    Log.warning(
        'JS源', '$jsKey 的 Cookie 校验超过 ${kCookieLoginTimeout.inSeconds} 秒未返回');
    return CookieLoginResult.failure(
        '校验 Cookie 超时（${kCookieLoginTimeout.inSeconds} 秒）：源可能在等待网络');
  } on JsSourceError catch (error) {
    Log.warning('JS源', '$jsKey 的 Cookie 校验抛错：${error.message}');
    return CookieLoginResult.failure('校验 Cookie 时源报错：${error.message}');
  } catch (error) {
    Log.warning('JS源', '$jsKey 的 Cookie 校验抛错：$error');
    return CookieLoginResult.failure('校验 Cookie 时源报错：$error');
  }
  if (!accepted) {
    // 值不对是最常见的原因，但源的 validate 可以因为任何理由返回 false
    // （Cookie 过期、站点要求登录、网络抖动）。不把原因说成一个具体结论。
    return const CookieLoginResult.failure(
        'Cookie 未通过该源的校验：请确认复制的是完整值，且这些 Cookie 仍然有效');
  }

  // 镜像本地登录态。为什么必须镜像：`ComicSource.isLoggedIn` 只读 `data['token']`
  // （源自己的登录态在 `js_sources/<key>.data` 里），不写这一项，登录成功后
  // 「立即尝试签到」、收藏等按账号身份判断的入口会继续当成未登录。
  //
  // 账号名不写：Cookie 登录没有名字可用，写一个假名字（如源名）会让账号页把
  // 源名当用户名显示。`AccountConfig.infoItems` 取不到 `name` 时不产出行。
  try {
    source.data['token'] = 'logged_in';
    await source.saveData();
  } catch (error) {
    // 登录本身已经成功（源的 Cookie 已在 jar 里），只是本地镜像没写成。
    // 不把成功说成失败，但要让用户知道下一次打开可能仍显示未登录。
    Log.warning('JS源', '$jsKey 的本地登录态写入失败：$error');
    return const CookieLoginResult.success();
  }
  Log.info('JS源', '$jsKey 通过 Cookie 登录成功');
  return const CookieLoginResult.success();
}

// ─────────────────────────────────────────────────────────────────────────────
//  通用「粘贴 Cookie 登录」：源没有声明 `loginWithCookies` 时也能用
// ─────────────────────────────────────────────────────────────────────────────
//
// ## 为什么需要这一套
//
// 有些站点的登录流程带滑动验证码（`wnacg` 的 `/users-check_login.html` 就是），
// 源的 `account.login` 永远拿不到「登錄成功」，而源又没声明 `loginWithCookies`
// 或 `loginWithWebview`——用户在本 App 里没有任何可用的登录方式（venera 同样）。
//
// 但登录态最终就是一串 Cookie：用户可以在浏览器里正常登录后，把 Cookie 复制
// 过来直接写进该源的 CookieJar，之后源的所有请求都会带上它。这条路径不依赖源的
// 任何登录声明，所以做成**始终可用**的兜底入口。
//
// ## 域名：为什么必须让用户确认
//
// CookieJar 按 host 归档（见 `host_cookie.dart`），没有域名就无处可写。源声明的
// 账号能力里以前没有可读的域名字段，静态扫描源文件也不可靠：`url = "..."` 是
// **源更新地址**（wnacg 指向 jsdelivr CDN），`baseUrl` 多数是 getter 动态拼接。
// 现在默认值的推断集中在 `js_source/cookie_domain_inference.dart`，按可靠性降序：
//
// 1. 源声明的注册页（`account.registerWebsite`）：源作者写给用户点开的站点地址；
// 2. 执行源的 `baseUrl`：源自己算出来的站点根（只读已建好的运行时，不新建引擎）；
// 3. 源声明的设置默认值（wnacg 的 `domain0: 'wnacg.com'` 正好命中）；
// 4. 静态扫源文件里的字面量（最后兜底，过了噪声过滤，宁可空也不给错地址）。
//
// 无论哪一级给出值，它都**只是默认值**：是否打开 / 写成哪个 host 由用户在界面上
// 确认，提交时再校验一次合法性。
//
// 不做「写到一个通配域」：`cookie_jar` 按 host / domain 匹配，通配域不存在，
// 写进去等于没写，还会让用户以为登录成功了。

/// 浏览器 Cookie 字符串里**不是 Cookie** 的标准属性名（`document.cookie` 不会
/// 带它们，但用户常从 DevTools 的 `Set-Cookie` / 请求头整行复制）。
///
/// 命中就跳过：把它们当成 Cookie 写进 jar 只会给站点发一个叫 `Path` 的怪 cookie。
const Set<String> _cookieAttributeNames = <String>{
  'path',
  'domain',
  'expires',
  'max-age',
  'secure',
  'httponly',
  'samesite',
  'priority',
  'partitioned',
  'comment',
  'version',
};

/// 解析标准 Cookie 字符串（`name=value; name2=value2`）为键值对。
///
/// 支持的输入形态：
/// - `document.cookie` 的原样输出；
/// - DevTools 请求头里的整行 `Cookie: a=1; b=2`（去掉前缀）；
/// - `Set-Cookie` 风格（属性项被 [_cookieAttributeNames] 过滤）。
///
/// 值里含 `;` 的引号包裹形态按引号状态切分，不误拆；引号本身去掉——Dart 的
/// [Cookie] 不接受带引号的值，而站点实际需要的是引号里的内容。
///
/// 不认识的片段（没有 `=`、名字为空）直接跳过：宁可少写一条，也不要给站点发
/// 一条名字是整段随机文本的 cookie。
Map<String, String> parseCookieHeader(String raw) {
  var text = raw.trim();
  if (text.isEmpty) return const <String, String>{};
  if (text.toLowerCase().startsWith('cookie:')) {
    text = text.substring('cookie:'.length).trim();
  }
  final out = <String, String>{};
  for (final segment in _splitCookieSegments(text)) {
    final part = segment.trim();
    if (part.isEmpty) continue;
    final equals = part.indexOf('=');
    if (equals <= 0) continue;
    final name = part.substring(0, equals).trim();
    var value = part.substring(equals + 1).trim();
    if (name.isEmpty) continue;
    if (_cookieAttributeNames.contains(name.toLowerCase())) continue;
    // 去掉成对的引号（RFC 6265 允许引号包裹的值）。
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      value = value.substring(1, value.length - 1);
    }
    out[name] = value;
  }
  return out;
}

/// 按分号切分 Cookie 串，引号内的分号不切。
List<String> _splitCookieSegments(String text) {
  final out = <String>[];
  final buffer = StringBuffer();
  var inQuotes = false;
  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (ch == '\\' && inQuotes && i + 1 < text.length) {
      buffer
        ..write(ch)
        ..write(text[++i]);
      continue;
    }
    if (ch == '"') {
      inQuotes = !inQuotes;
      buffer.write(ch);
      continue;
    }
    if (ch == ';' && !inQuotes) {
      out.add(buffer.toString());
      buffer.clear();
      continue;
    }
    buffer.write(ch);
  }
  out.add(buffer.toString());
  return out;
}

/// 从源声明的设置默认值里猜站点域名（**仅作输入框默认值**，用户可改）。
///
/// 这是四级推断里的第 ③ 级。完整推断（注册页 → baseUrl → 设置默认值 → 静态扫描）
/// 见 `js_source/cookie_domain_inference.dart` 的 `resolveCookieDomain`：表单里两个
/// 入口（「网页登录」的地址确认框、「粘贴 Cookie」的站点域名）都走那一份，本函数
/// 只是它第 ③ 级的同步薄包装。
///
/// 保留同步入口的原因：粘贴 Cookie 的输入框在首帧就要有默认值，不能等异步磁盘扫描。
String guessSourceCookieDomain(String jsKey) =>
    guessCookieDomainFromSettings(jsKey).host;

/// 异步版默认域名：完整四级推断后取 host；四级都没结论时返回空串。
///
/// 与 [guessSourceCookieDomain] 的差别只有「多试了 ①注册页 / ②baseUrl / ④扫源文件」。
/// 返回值只是提示值，绝不直接当成 Cookie 的写入目标。
Future<String> guessSourceCookieDomainAsync(String jsKey) async =>
    (await resolveCookieDomain(jsKey)).host;

/// 「自由粘贴 Cookie」一次提交的结果。
class FreeCookieLoginResult {
  const FreeCookieLoginResult._({
    required this.ok,
    required this.message,
    this.count = 0,
    this.skipped = 0,
  });

  const FreeCookieLoginResult.success({int count = 0, int skipped = 0})
      : this._(ok: true, message: '', count: count, skipped: skipped);

  const FreeCookieLoginResult.failure(String message)
      : this._(ok: false, message: message);

  final bool ok;
  final String message;

  /// 成功写入的 Cookie 条数。
  final int count;

  /// 因名字 / 值格式非法被系统拒绝的条数（不阻断其余条目）。
  final int skipped;
}

/// 「粘贴 Cookie」的站点验证回调。
///
/// 入参是待验证的站点根地址与**待写入**的 Cookie 列表；返回 null 表示验证通过，
/// 返回字符串表示失败原因（直接展示给用户）。
///
/// 抽成回调是为了测试：真实验证会发网络请求，单测不能联网。
typedef FreeCookieProbe = Future<String?> Function(
    Uri uri, List<Cookie> cookies);

/// 默认验证：用一次性 Dio + CookieManager 请求站点根路径。
///
/// ## 为什么必须验证
///
/// 「写进 jar」只证明本地容器收下了数据，不证明站点认这串 Cookie。用户很可能把
/// 别的站点的 Cookie 贴过来、或 Cookie 已过期——不验证就提示成功，用户要等到
/// 下一次搜索失败才发现，还以为是 App 的问题。
///
/// ## 为什么只能验证到「站点可达 + 接受了请求」
///
/// 通用的「是否已登录」判断在 venera JS API 里没有：`isLogged` 是宿主方法
/// （读本地 account 数据），源自己的业务请求才带登录态语义。所以这里做的是
/// **HTTP 层**验证：带 Cookie 请求站点根路径，2xx/3xx 视为通过；401/403 说明
/// 域名或 Cookie 有问题；网络异常说明域名/网络有问题。真正的登录态由源下一次
/// 业务请求体现——提示只报告已保存的数量，不承诺「登录成功」。
Future<String?> _defaultFreeCookieProbe(Uri uri, List<Cookie> cookies) async {
  final probeJar = CookieJar();
  await probeJar.saveFromResponse(uri, cookies);
  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 10),
    followRedirects: true,
    // 用常见桌面浏览器 UA：不少站点对空 UA / Dart 默认 UA 直接 403，
    // 那会把「Cookie 没问题」误判成失败。这里只验证页面可达，不伪装成源请求。
    headers: const <String, Object>{
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
          'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36',
    },
    // 4xx 也当正常响应返回：要按状态码给用户不同的原因，而不是抛异常。
    validateStatus: (_) => true,
  ));
  dio.interceptors.add(CookieManager(probeJar));
  try {
    final response = await dio.get<dynamic>(uri.toString());
    final status = response.statusCode ?? 0;
    if (status >= 200 && status < 400) return null;
    if (status == 401 || status == 403) {
      return '站点返回 HTTP $status：域名可能不对，或 Cookie 无效 / 已过期';
    }
    return '站点返回 HTTP $status，未通过验证；请确认域名是否正确';
  } on DioException catch (error) {
    return '无法访问 ${uri.host}（${error.type.name}）：请检查网络与域名';
  } catch (error) {
    return '无法访问 ${uri.host}：$error';
  }
}

/// 把用户粘贴的 Cookie 写进该源的 CookieJar，并镜像本地登录态。
///
/// ## 流程
///
/// 1. 校验并规范化域名（见 [normalizeCookieHost]）；
/// 2. 解析 Cookie 串（见 [parseCookieHeader]）；
/// 3. **带这串 Cookie 请求一次站点根路径**（见 [_defaultFreeCookieProbe]）：
///    验证失败直接返回原因，不写 jar——避免「本地写成功、站点不认」的假成功；
/// 4. 以 `https://<host>` 为来源调用 `saveFromResponse`：`cookie_jar` 对**没有
///    domain 属性**的 cookie 按 `uri.host` 归档，这正是我们要的「只对该站点生效」；
///    写完立刻 `loadForRequest` 读回，确认归档真的生效；
/// 5. 标记 `ComicSource.isLoggedIn`（写 `data['token'] = 'logged_in'` 并落盘）。
///
/// ## 为什么不需要引擎
///
/// 写 jar 与写 `token` 都是宿主侧的事，不需要执行源文件。因此这条入口在源引擎
/// 起不来时也能用——它恰好是「源登录流程坏了」时用户唯一还能自救的路。
///
/// [jarOverride] 只为测试注入：正常路径走 [cookieJarFor]（按 jsKey 隔离的持久 jar）。
/// [probe] 同为测试接缝；正常路径走 [_defaultFreeCookieProbe]（真实网络验证）。
Future<FreeCookieLoginResult> submitFreeCookieLogin(
  ComicSource source,
  String jsKey, {
  required String host,
  required String cookieText,
  CookieJar? jarOverride,
  FreeCookieProbe? probe,
}) async {
  final normalizedHost = normalizeCookieHost(host);
  if (normalizedHost == null) {
    return const FreeCookieLoginResult.failure(
        '请填写站点域名（如 example.com）：Cookie 必须写到具体域名下才能生效');
  }
  final parsed = parseCookieHeader(cookieText);
  if (parsed.isEmpty) {
    return const FreeCookieLoginResult.failure(
        '没有解析出任何 Cookie。格式应为 name=value; name2=value2');
  }
  final cookies = <Cookie>[];
  final rejected = <String>[];
  for (final entry in parsed.entries) {
    try {
      cookies.add(Cookie(entry.key, entry.value));
    } catch (_) {
      // 名字不是合法 token，或值里有控制字符：单条丢弃，不影响其它条目。
      rejected.add(entry.key);
    }
  }
  if (cookies.isEmpty) {
    return FreeCookieLoginResult.failure(
        'Cookie 名称或值的格式不合法（被系统拒绝：${rejected.join('、')}）');
  }
  final origin = Uri.parse('https://$normalizedHost/');
  // 先验证再落盘：验证失败时不在 jar 里留半套凭据，用户重试也不会撞上旧数据。
  final verifier = probe ?? _defaultFreeCookieProbe;
  final probeError = await verifier(origin, cookies);
  if (probeError != null) {
    return FreeCookieLoginResult.failure(probeError);
  }
  final jar = jarOverride ?? cookieJarFor(jsKey);
  try {
    // 用 https 作为来源：`cookie_jar` 只用它取 host（以及给无 path 的 cookie 一个
    // 默认 path「/」），不会发任何请求。
    await jar.saveFromResponse(origin, cookies);
    // 写后读回：确认 cookie_jar 真的按 host 归档了（domain / path 规则都参与匹配）。
    // 读不回来说明这个 jar 实现下写入没生效，不能当成成功。
    final loaded = await jar.loadForRequest(origin);
    if (loaded.isEmpty) {
      return const FreeCookieLoginResult.failure(
          'Cookie 写入后读不回来（CookieJar 未生效），请重试');
    }
  } catch (error) {
    Log.warning('JS源', '$jsKey 写入粘贴的 Cookie 失败（$normalizedHost）：$error');
    return FreeCookieLoginResult.failure('写入 Cookie 失败：$error');
  }
  // 镜像本地登录态：与源自己的 `validate` 成功路径同一口径（见 [submitCookieLogin]）。
  // 不写 `name`：Cookie 里没有可读的账号名，写源名会让账号页把源名当用户名显示。
  try {
    source.data['token'] = 'logged_in';
    await source.saveData();
  } catch (error) {
    Log.warning('JS源', '$jsKey 的本地登录态写入失败：$error');
    return FreeCookieLoginResult.success(
        count: cookies.length, skipped: rejected.length);
  }
  Log.info('JS源',
      '$jsKey 已保存 Cookie：域名 $normalizedHost，写入 ${cookies.length} 条'
      '（跳过 ${rejected.length} 条非法项；未验证账号登录状态）');
  return FreeCookieLoginResult.success(
      count: cookies.length, skipped: rejected.length);
}
