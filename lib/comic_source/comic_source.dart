import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:picakeep/comic_source/favorite_data.dart';
import 'package:picakeep/comic_source/js_source/models.dart';
import 'package:picakeep/comic_source/js_source/runtime_ops.dart';
import 'package:picakeep/comic_source/js_source/sources.dart';
import 'package:picakeep/comic_source/js_source/storage_handlers.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/log.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/comic_source_settings.dart';
import 'package:picakeep/network/base_comic.dart';
import 'package:picakeep/network/res.dart';
import 'package:picakeep/pages/online_comic/js_comic_page.dart';
import 'package:picakeep/pages/online_comic/js_source_webview_login.dart';
import 'declarative/bindings.dart';
import 'search_query.dart';
export 'search_query.dart';


import 'built_in/picacg.dart';
import 'built_in/jm.dart';
import 'built_in/ehentai.dart';
import 'built_in/nhentai.dart';
// 第十八轮新增在线源。
import 'built_in/pixiv.dart';
import 'built_in/komiic.dart';

typedef SearchQuerySession = Future<Res<List<BaseComic>>> Function(int page, {bool refresh});

typedef LoginHandler = Future<Res<bool>> Function(
  String username,
  String password,
);

typedef LogoutHandler = FutureOr<void> Function();

typedef ReloginHandler = Future<Res<bool>> Function();

typedef AccountInfoLoader = Future<Res<List<AccountInfoItem>>> Function();

typedef OnlineSearchLoader = Future<Res<List<BaseComic>>> Function(
  String keyword,
  int page,
  String option,
);

typedef OnlineComicPageBuilder = Widget Function(BaseComic comic);

/// 源级别的封面/图片请求头钩子。返回 `null` 表示该源不需要自定义请求头,
/// 消费端应回退到裸 `NetworkImage`。picacg / jm 不实现它(保持 `null`),
/// ehentai 等需要 Cookie/Referer/User-Agent 鉴权的源在源注册时填上。
typedef ImageHeadersBuilder = Map<String, String>? Function(BaseComic comic);

/// 源级别的「作者页」构造钩子：由 ID 直跳区的输入构造**App 内的作者页**。
///
/// 与 [OnlineComicPageBuilder] **同形**（都吃一个轻量 BaseComic、都返回 Widget），
/// 因为这两个入口消费的是同一份输入：搜索页 ID 直跳区里那个 `cleanId`。
/// 差别只在语义——`comicPageBuilder` 是"这个 id 是作品 id"，
/// `authorPageBuilder` 是"这个 id 是作者 uid"。
///
/// 为什么需要"并排两个入口"：纯数字输入**无法区分**作品 id 与作者 uid
/// （Pixiv 两者都是数字），任何启发式猜测都必然误判，所以两个入口同时给出、
/// 由用户自己选 —— 与既有"四个源并排、用户自己选"的形态一致。
///
/// 为什么钩子返回 Widget 而不是 URL：本轮的产品决策是 **App 内打开**
/// （用户明确要求），页面由源自己提供；UI 只负责"点一下把页面 push 上去"，
/// 不知道也不需要知道页面长什么样（写死 `if (source == pixiv)` 会让"加一个源"
/// 变成"改搜索页"）。
typedef OnlineAuthorPageBuilder = Widget Function(BaseComic comic);

class ComicSource {
  ComicSource.named({
    required this.key,
    required this.name,
    this.account,
    this.favoriteData,
    this.searchPageData,
    this.comicPageBuilder,
    this.authorPageBuilder,
    this.imageHeadersBuilder,
    this.imageProviderBuilder,
    this.requiresLogin = true,
    this.sourceDataPath,
    this.onDataLoaded,
    this.idMatcher,
    Map<String, dynamic>? data,
  }) : data = data ?? <String, dynamic>{};

  /// Installed definitions remain available for accounts and offline records.
  static final List<ComicSource> sources = <ComicSource>[];
  static final ValueNotifier<int> availabilityChanges = ValueNotifier<int>(0);

  /// 只表示「已启用」；UI 是否显示还要看 [isListed]，来源列表请用 [listedSources]。
  static List<ComicSource> get availableSources =>
      sources.where((source) => source.isEnabled).toList(growable: false);
  bool get isEnabled =>
      ComicSourceSettings.fromSettings(appdata.settings).isEnabled(key);

  /// 仅表示「是否应在来源列表中显示」，不影响网络/下载的 [isEnabled] 语义。
  bool get isListed =>
      ComicSourceSettings.fromSettings(appdata.settings).isSourceListed(key);

  /// UI 列表用的来源集合：已启用且应显示。
  static List<ComicSource> get listedSources => availableSources
      .where((source) => source.isListed)
      .toList(growable: false);
  int get onlineGeneration => _onlineGeneration;
  int _onlineGeneration = 0;

  /// Called only after the authoritative preferences have persisted.
  static void notifyAvailabilityChanged([String? sourceKey, bool invalidateOnline = true]) {
    for (final source in sources) {
      if (invalidateOnline && (sourceKey == null || source.key == sourceKey)) {
        source._onlineGeneration++;
      }
    }
    availabilityChanges.value++;
  }

  static ComicSource requireOnline(String key) {
    final source = require(key);
    if (!source.isEnabled) throw StateError('漫画源已停用：${source.name}');
    return source;
  }

  static List<ComicSource> get builtIn =>
      <ComicSource>[picacg, jm, ehentai, nhentai, pixiv, komiic];

  static Future<void> init() async {
    sources
      ..clear()
      ..addAll(builtIn);
    await _loadCustomSources();
    for (final source in sources) {
      await source.loadData();
    }
  }

  static Future<void> _loadCustomSources() async {
    await DeclarativeSources.load();
    // JS 自定义源（与声明式源并存）。装载只读索引与 .data，不建引擎。
    try {
      await JsSources.load(
        dataPath: Directory(App.dataPath),
        initJs: await rootBundle.loadString('assets/js_source/init.js'),
      );
    } catch (error, stack) {
      // JS 源装载失败不能拖垮整个源列表（老用户必须照常启动）。
      Log.error('JS源', '装载失败：$error\n$stack');
    }
    // 注册已安装的 JS 源（详情页由 JsComicPage 承接）。
    refreshJsSourceRegistrations();
  }

  /// JS 源详情页入口：`comicPageBuilder` 同步而首次建引擎要 await，故用 FutureBuilder
  /// 承接；引擎已建时直接渲染，初始化失败给错误页而不是白屏。
  ///
  /// 公开：历史重开等**不走 ComicSource 注册表**的入口也要按 jsKey 直接构造详情页。
  static OnlineComicPageBuilder jsComicPageBuilderFor(String jsKey) => (comic) =>
      FutureBuilder<JsSourceRuntime?>(
        future: JsSources.runtimeFor(jsKey),
        builder: (context, snapshot) {
          final runtime = snapshot.data ?? JsSources.runtimes[jsKey];
          if (runtime == null) {
            return Scaffold(
              appBar: AppBar(),
              body: snapshot.connectionState == ConnectionState.waiting
                  ? const Center(child: CircularProgressIndicator())
                  : const Center(child: Text('JS 源初始化失败')),
            );
          }
          return JsComicPage(runtime, comic.id);
        },
      );

  /// JS 源的账号配置：把账号页的登录/登出转接到源自己的 `account.*` 能力。
  ///
  /// 挂上 [AccountConfig] 后该源会自动出现在账号页（`accounts_page` 按
  /// `source.account != null` 列源），不需要改账号页本身。
  ///
  /// 登录成功必须镜像 `data['token']`：`isLoggedIn` 只读这个键
  /// （见 [ComicSource.isLoggedIn]），而 JS 源自己的登录态存在
  /// `js_sources/<key>.data` 的 `account` 键里，两套存储不互通。
  ///
  /// ## 三种登录方式的分工
  ///
  /// venera 的 `account` 对象可能声明其中任意组合：
  /// - `login(user, pwd)`：账密登录 → [AccountConfig.login]；
  /// - `loginWithWebview`：网页登录 → [AccountConfig.onLogin]（打开 WebView，
  ///   每次页面标题变化回调源的 `checkStatus(url, title)`，命中即调
  ///   `onLoginSuccess()` 收尾）。这也是绕过 Cloudflare 的唯一可靠路径；
  /// - `loginWithCookies`：粘贴 cookie，**本轮不实现**（元信息已留存）。
  ///
  /// [AccountConfig.supportsPasswordLogin] 必须如实反映 `login` 是否存在：
  /// nhentai 这类源只有网页登录，若登录页照旧渲染账密表单，用户必然撞上
  /// 「不支持账密登录」——那是入口错了，不是登录失败。
  static AccountConfig _jsAccountConfig(String jsKey) {
    final prefixedKey = jsSourceKeyOf(jsKey);

    /// 调源自己的 account 方法；源没实现该方法时返回 null。
    Future<Object?> callAccount(String method,
        [List<Object?> args = const []]) async {
      final runtime = await JsSources.runtimeFor(jsKey);
      if (runtime == null) return null;
      final path = 'account.$method';
      if (!runtime.host.hasPath('__jsSource', path)) return null;
      runtime.beginOperation();
      // callPath 静态返回 Object?，但源的 async 方法给的是 Promise，
      // 用 Future.sync 解包（与 runtime_ops.dart 的做法一致）。
      return Future<Object?>.sync(
          () => runtime.host.callPath('__jsSource', path, args));
    }

    /// 登录成功后把本地登录态写进源数据（账密与网页登录共用）。
    ///
    /// 只写 `token` / `name`：`account` 键留给源自己（它可能是 [user, pwd]，
    /// 也可能根本没有——网页登录的凭据在 CookieJar 里）。网页登录若写进假密码，
    /// 源下次读 `loadData('account')` 会拿到一个不存在的账密。
    Future<void> mirrorLoggedIn({required String name}) async {
      final source = ComicSource.find(prefixedKey);
      if (source == null) return;
      source.data['name'] = name;
      source.data['token'] = 'logged_in';
      await source.saveData();
    }

    // 安装期登记的账号能力。这是**纯内存索引读取**（不建引擎），所以放在启动路径
    // 上也安全；但它对老版本装的源是 null（索引里没这个字段）。
    //
    // 这里不现探：本方法由 `refreshJsSourceRegistrations` 在启动路径上对每个已装源
    // 调用一次，为 30 个源逐个建引擎不可接受。老源的真实声明由
    // [accountCapabilityFor] 在用户打开它的登录入口时补上（只建那一个源的引擎）。
    final declared = JsSources.index[jsKey]?.account;

    return AccountConfig(
      login: (username, password) async {
        final Object? result;
        try {
          result = await callAccount('login', [username, password]);
        } catch (error) {
          // 源的 login 抛异常时统一转成 Res.error，与其它失败路径契约一致。
          return Res.error('登录失败：$error');
        }
        if (result == null) {
          // 到这里说明源**没有** `account.login` 方法（调用被 hasPath 挡掉），
          // 或者源的 login 明确返回了 null。两种情况要分开说：前者是入口不对，
          // 后者才真是登录失败。
          if (!await _jsSourceHasAccountMethod(jsKey, 'login')) {
            if (await _jsSourceHasAccountMethod(
                jsKey, 'loginWithWebview')) {
              return const Res.error('该源不支持账号密码登录，请改用网页登录');
            }
            return const Res.error('该源不支持账号密码登录');
          }
          return const Res.error('登录失败：源没有返回结果，请检查账号密码或网络');
        }
        final source = ComicSource.find(prefixedKey);
        if (source != null) {
          source.data['account'] = <String>[username, password];
        }
        // 显示名一律用输入的账号名：源的 login 成功返回值不可靠
        // （jm.js 固定返回 "ok"），比「账号: ok」有意义。
        await mirrorLoggedIn(name: username);
        return const Res(true);
      },
      logout: () async {
        try {
          await callAccount('logout');
        } catch (error) {
          // 源的 logout 失败不能让本地登录态卡死：断网时必须仍能退出。
          LogManager.addLog(
            LogLevel.warning,
            'JS源',
            '$jsKey 的 logout 调用失败，仍清空本地登录态：$error',
          );
        } finally {
          // 无论源侧成功与否，本地登录态一律清空——否则用户没有入口可解。
          final source = ComicSource.find(prefixedKey);
          if (source != null) {
            source.data.remove('token');
            source.data.remove('name');
            source.data.remove('account');
            await source.saveData();
          }
        }
      },
      infoItems: () async {
        final source = ComicSource.find(prefixedKey);
        final name = source?.data['name']?.toString() ?? '';
        return Res(<AccountInfoItem>[
          if (name.isNotEmpty) AccountInfoItem(title: '账号', value: name),
        ]);
      },
      // 静态字段：安装期登记过的元信息（纯内存索引读取，不建引擎，可放在启动
      // 路径上）。新装源与已重装源走这条快路径，登录页第一帧就显示正确表单。
      // 老源这里是 null —— 它只是「还不知道」，不代表「没有」，所以真正判断登录
      // 方式必须走下面的解析器，不能只看这两个字段。
      supportsPasswordLogin: declared?.hasLogin ?? true,
      webviewLoginUrl: (declared?.webviewUrl ?? '').isEmpty
          ? null
          : declared!.webviewUrl,
      // 下面两项是「用什么方式登录」的**权威**判断依据，在用户点登录时临场解析：
      //   - 新装的源：索引里有安装期登记的元信息，同步拿到，不建引擎；
      //   - 老源：索引里没有，由 [accountCapabilityFor] 建一次引擎现探（并缓存）。
      // 为什么不在构造时就定死：构造发生在启动路径上，那时不能建引擎（30 个源
      // 逐个建引擎 = 启动卡死），老源的能力此刻根本无从得知，只能猜。过去就是猜
      // 「有账密登录」，导致只声明网页登录的源（如 ehentai.js 只有
      // `loginWithWebview`）在老安装上只弹出账密表单，网页登录入口直接消失。
      resolveAccountCapability: () => accountCapabilityFor(jsKey),
      // 网页登录的实际打开动作。这里拿得到「本次解析出的 URL」，因此不挂
      // `onLogin`——两个入口（账号页、详情页「去登录」）都已改为「先解析能力、
      // 再调这里」，同时挂两套等价入口只会让语义分裂。
      openWebviewLogin: (context, capability) => _openJsWebviewLogin(
        context,
        jsKey: jsKey,
        url: capability.webviewUrl ?? '',
        sourceName: JsSources.index[jsKey]?.name ?? jsKey,
        onLoggedIn: () => mirrorLoggedIn(
            name: JsSources.index[jsKey]?.name ?? jsKey),
      ),
    );
  }

  /// 源**实际声明**的账号能力；索引里有安装期元信息时直接返回，没有才现探。
  ///
  /// ## 为什么可以在这里建引擎
  ///
  /// 调用方只有两类，都不在启动路径上：
  /// 1. 用户点某个源账号行的「登录」（`accounts_page._openLogin`）——只为**这一个**
  ///    源建引擎，量级与真正发起一次登录/搜索相同，不会拖慢启动；
  /// 2. `AccountConfig` 里那几个登录方式解析器（`resolveAccountCapability` 等），
  ///    也只在用户操作时才被调到。
  ///
  /// 「老源真实声明」之所以要走这条路，是因为安装期登记的能力只对**装源之后**的
  /// 安装生效；用户设备上那些旧版本装的源，索引里根本没有 `account` 字段。
  ///
  /// 探测失败时**不返回 null**，而是返回 [JsAccountCapability.maybe] 的保守估计
  /// （`observed == false`）：调用方据此既能继续给出可点的登录入口，也能知道
  /// 「这不是源的声明，是猜的」。
  static Future<JsAccountCapability> accountCapabilityFor(String jsKey) {
    final record = JsSources.index[jsKey];
    final declared = record?.account;
    // 快路径：安装期已登记，不建引擎。这也是新装源与已重装源的常态。
    if (declared != null) return Future<JsAccountCapability>.value(declared);
    final installedAtMs = record?.installedAt.millisecondsSinceEpoch ?? 0;
    final cached = _jsCapabilityProbes[jsKey];
    // 同一次安装才复用缓存：重装（installedAt 变）后源的能力声明可能完全变了，
    // 沿用旧结果会让用户装了新版本仍看到上一版的登录入口。
    if (cached != null && cached.installedAtMs == installedAtMs) {
      return cached.future;
    }
    final probe = _probeJsAccountCapability(jsKey);
    final entry = _JsCapabilityProbe(installedAtMs, probe);
    _jsCapabilityProbes[jsKey] = entry;
    // 只有「真的读到源声明」（observed）才留在缓存里：同一源第二次进登录页不再
    // 建引擎。猜测结果必须丢掉，否则一次临时失败（引擎正忙 / 初始化超时）会让
    // 这个源在此后整个进程里都停在猜测上，再也没有机会探到真实能力。
    // 两个回调都要传：只传 onValue 会把探测错误变成「未处理异常」。
    unawaited(probe.then<void>((capability) {
      if (!capability.observed && identical(_jsCapabilityProbes[jsKey], entry)) {
        _jsCapabilityProbes.remove(jsKey);
      }
    }, onError: (Object _, StackTrace __) {
      if (identical(_jsCapabilityProbes[jsKey], entry)) {
        _jsCapabilityProbes.remove(jsKey);
      }
    }));
    return probe;
  }

  /// jsKey → 运行期探测结果（连同探测时的安装标识）。只有 `observed == true`
  /// 的结果会留下条目（见 [accountCapabilityFor]）。
  ///
  /// 为什么是内存缓存而不是写回 installations.json：写回要重写整份索引，而探测
  /// 发生在启动之后、用户操作时，属于「顺手省下一次引擎重建」的优化，不是持久
  /// 化契约；索引里那份仍由「重新安装该源」负责变准。进程重启丢掉无损——引擎
  /// 首次使用时本来也要重建。
  static final Map<String, _JsCapabilityProbe> _jsCapabilityProbes =
      <String, _JsCapabilityProbe>{};

  /// 探测源的账号能力全貌（**只读结构，不读函数本体**）。
  ///
  /// 与安装期的 `JsSources.install` → `_readAccountCapability` 同一套读法：
  /// 用 `hasPath` 判断「某个成员是不是函数」，用 `readPath` 只取值类型字段
  /// （url / fields / registerWebsite）。**不能整包 `readPath('account')`**：
  /// `checkStatus` / `onLoginSuccess` 是 JS 函数，flutter_qjs 会转成无法序列化的
  /// `_JSFunction`。
  ///
  /// 全程吞异常：源写错 `account`（模板里的 `account = null`）只该得到「这个源
  /// 没有登录能力」，不该把整个登录入口搞崩。
  ///
  /// 会建一次引擎（`JsSources.runtimeFor` 首次调用才建），因此**只能**由
  /// [accountCapabilityFor] 在用户操作路径上调。
  static Future<JsAccountCapability> _probeJsAccountCapability(
      String jsKey) async {
    // 索引里登记过 `account` 能力吗？探测失败时用它缩小猜测范围：没登记过就
    // 说明该源本就没有账号对象，不该凭空造一个网页登录入口。
    final declaresAccount =
        JsSources.index[jsKey]?.declaredCapabilities.contains('account') ??
            false;
    JsAccountCapability fallback() =>
        JsAccountCapability.maybe(declaresAccount: declaresAccount);

    final JsSourceRuntime? runtime;
    try {
      runtime = await JsSources.runtimeFor(jsKey);
    } catch (error) {
      // runtimeFor 自身已经吞掉初始化异常并返回 null，这里兜一层防它将来改契约。
      LogManager.addLog(
          LogLevel.warning, 'JS源', '$jsKey 建引擎时抛错，登录能力按未知处理：$error');
      return fallback();
    }
    if (runtime == null) {
      LogManager.addLog(
          LogLevel.warning, 'JS源', '$jsKey 的引擎建不起来，无法探测登录能力');
      return fallback();
    }
    // 探测是一轮「用户操作」：不重置宿主预算会沿用上一次操作累计的调用数与计时，
    // 源初始化较慢时第一次探测就可能被误判「超预算」。
    runtime.beginOperation();
    final host = runtime.host;
    bool has(String path) =>
        host.hasPath('__jsSource', 'account.$path') == true;
    Object? read(String path) => host.readPath('__jsSource', 'account.$path');

    try {
      final rawAccount = read('');
      // `account` 可能是 null（源明确写了不支持登录），此时整份能力为「没有」。
      // 注意这里读的是原始值而不是 hasPath：`hasPath` 只认函数，而 `account`
      // 是对象。
      if (rawAccount == null) return const JsAccountCapability();
      String? text(Object? value) {
        final s = value == null ? '' : '$value'.trim();
        return s.isEmpty ? null : s;
      }

      final rawFields = read('loginWithCookies.fields');
      final fields = rawFields is List
          ? [
              for (final f in rawFields)
                if (f is String && f.trim().isNotEmpty) f.trim(),
            ]
          : const <String>[];

      final capability = JsAccountCapability(
        hasLogin: has('login'),
        webviewUrl: text(read('loginWithWebview.url')),
        hasWebviewCheckStatus: has('loginWithWebview.checkStatus'),
        hasWebviewOnLoginSuccess: has('loginWithWebview.onLoginSuccess'),
        cookieFields: fields,
        hasCookieValidate: has('loginWithCookies.validate'),
        registerWebsite: text(read('registerWebsite')),
        // 这是读源真实声明得到的，不是猜的。
        observed: true,
      );
      LogManager.addLog(
        LogLevel.info,
        'JS源',
        '$jsKey 的登录能力探测完成：'
            'login=${capability.hasLogin}、'
            'webview=${capability.webviewUrl != null}、'
            'cookies=${capability.hasCookies}',
      );
      return capability;
    } catch (error) {
      // 引擎建起来了但读路径失败（源实例被源自己改坏 / 执行超时）。
      LogManager.addLog(
          LogLevel.warning, 'JS源', '$jsKey 探测登录能力失败：$error');
      return fallback();
    }
  }

  /// 运行期探测：源实例上有没有某个 `account.<method>`。
  ///
  /// **只在用户点登录时**调用（会建一次引擎，不能放进渲染/注册路径）。
  static Future<bool> _jsSourceHasAccountMethod(
      String jsKey, String method) async {
    try {
      final runtime = await JsSources.runtimeFor(jsKey);
      return runtime?.host.hasPath('__jsSource', 'account.$method') ?? false;
    } catch (error) {
      LogManager.addLog(
          LogLevel.warning, 'JS源', '$jsKey 探测 account.$method 失败：$error');
      return false;
    }
  }

  /// JS 源的网页登录：打开源的登录页，由源自己的 `checkStatus` 判定登录成功。
  ///
  /// ## 为什么用 `AppWebview` + 轮询，而不是内置源的 `collectAndSubmit`
  ///
  /// `collectAndSubmit` 强绑 [AccountLoginSite] 枚举（只有 ehentai / nhentai 两个
  /// 分支：按固定域名抓固定 cookie 名、按固定标题判断），JS 源是任意站点，
  /// 硬塞一个假枚举只会让判定逻辑错乱。而 JS 源**自带**判定规则：
  ///   `checkStatus(url, title) -> boolean`（如 nhentai 是 `url === base`），
  /// 所以这里只做通用的事：把 webview 的 URL/标题喂给源，源说成了就成了。
  ///
  /// ## 轮询与收尾
  ///
  /// `AppWebview` 只在**标题变化**时回调，登录成功的判定条件往往是 URL 而非标题
  /// （nhentai 是跳回首页），标题可能不变 —— 所以额外每 400ms 主动读一次当前
  /// URL+标题再喂给 `checkStatus`。判定成功 → 调 `onLoginSuccess()`（源的登录后
  /// 处理，如 EH 把论坛 cookie 复制到 exhentai）→ 写本地登录态 → 关闭窗口。
  static Future<void> _openJsWebviewLogin(
    BuildContext context, {
    required String jsKey,
    required String url,
    required String sourceName,
    required Future<void> Function() onLoggedIn,
  }) async {
    if (!context.mounted) return;
    // 先建引擎：checkStatus / onLoginSuccess 都要在源自己的实例上执行。
    final runtime = await JsSources.runtimeFor(jsKey);
    if (!context.mounted) return;
    if (runtime == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('JS 源初始化失败，无法网页登录')),
      );
      return;
    }
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute(
        builder: (_) => JsSourceWebviewLoginPage(
          runtime: runtime,
          url: url,
          sourceName: sourceName,
          onLoggedIn: onLoggedIn,
        ),
      ),
    );
  }

  /// 重新注册全部 JS 源（装/卸源后调用，免重启）；已存在 key 跳过、不重建运行时。
  static void refreshJsSourceRegistrations() {
    for (final jsKey in JsSources.index.keys) {
      final prefixedKey = 'custom_js_$jsKey';
      if (sources.any((s) => s.key == prefixedKey)) continue;
      sources.add(ComicSource.named(
        key: prefixedKey,
        // 非内置源统一加「自定-」前缀，避免与内置源同名（如 JS 的 jm 与内置 jm
        // 都叫「禁漫天堂」，来源列表里无法分辨）。
        name: '自定-${JsSources.index[jsKey]!.name}',
        // JS 源的登录态存在 JsSources 自己的存储里（`account` 键），
        // 而 [isLoggedIn] 只看 `data['token']`，两者当前不互通：置 true 会让该源
        // 永久停在「未登录」，用户没有入口可解。声明的 `account` 能力只表示
        // 「支持登录」、不等于「必须登录」，故与声明式源一致——没有显式声明
        // 就按不需要登录处理，登录与否交给 JS 源自身（isLogged/account 数据）判断。
        requiresLogin: false,
        account: _jsAccountConfig(jsKey),
        comicPageBuilder: jsComicPageBuilderFor(jsKey),
        searchPageData: SearchPageData(
          loadPage: (keyword, page, option) async {
            final runtime = await JsSources.runtimeFor(jsKey);
            if (runtime == null) throw StateError('JS 源 $jsKey 初始化失败');
            final result =
                await runtime.search(keyword, option: option, page: page);
            if (result == null) throw StateError('JS 源 $jsKey 搜索失败');
            return Res<List<BaseComic>>(result.comics,
                subData: result.maxPage);
          },
          // JS 源的搜索选项由源自己在 search.load 里解析，P0 不声明选项。
          searchOptions: const [],
          defaultOption: '',
        ),
      ));
    }
    // 移除已卸载的源；其运行时已由 JsSources.remove 释放。
    final alive = {
      for (final jsKey in JsSources.index.keys) 'custom_js_$jsKey',
    };
    sources.removeWhere(
        (s) => s.key.startsWith('custom_js_') && !alive.contains(s.key));
  }

  static ComicSource? find(String key) {
    for (final source in sources) {
      if (source.key == key) {
        return source;
      }
    }
    return null;
  }

  static ComicSource require(String key) {
    final source = find(key);
    if (source == null) {
      throw StateError('ComicSource not found: $key');
    }
    return source;
  }

  final String key;
  final String name;
  final AccountConfig? account;
  final FavoriteData? favoriteData;
  final SearchPageData? searchPageData;
  final OnlineComicPageBuilder? comicPageBuilder;

  /// 可选:「作者页」构造钩子。默认 `null`，此时搜索页不为该源渲染
  /// 「打开作者页」入口（其它源保持既有行为，不受本钩子影响）。
  /// 目前只有 pixiv 声明它。
  final OnlineAuthorPageBuilder? authorPageBuilder;

  /// 可选:源级别封面/图片请求头钩子。默认 `null`,消费端回退裸 `NetworkImage`。
  final ImageHeadersBuilder? imageHeadersBuilder;
  final ImageProvider Function(String url)? imageProviderBuilder;
  final bool requiresLogin;
  final String? sourceDataPath;
  final FutureOr<void> Function(ComicSource source)? onDataLoaded;

  /// 可选:ID 直跳正则。搜索页检测到输入文本匹配时，建议列表出现「打开漫画」条目。
  /// 匹配后搜索页将文本传给 [comicPageBuilder]（前缀剥离由源自行处理）。
  final RegExp? idMatcher;


  final Map<String, dynamic> data;

  /// 同一实例正在进行的保存任务；null 表示空闲。
  Future<void>? _saveTask;

  /// 本轮保存期间是否又发生了新修改（需要再写一轮）。
  bool _saveAgain = false;

  String get filePath => sourceDataPath ?? '${App.dataPath}${Platform.pathSeparator}comic_source'
      '${Platform.pathSeparator}$key.data';

  /// 文件写入接缝：默认写 [filePath]，测试可替换为受控实现。
  @visibleForTesting
  Future<void> Function(String path, String contents) writeDataFile =
      _writeDataFile;

  static Future<void> _writeDataFile(String path, String contents) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsString(contents, flush: true);
  }

  bool get isLoggedIn {
    final token = data['token']?.toString() ?? '';
    return token.isNotEmpty;
  }

  Future<void> loadData() async {
    final file = File(filePath);
    if (!await file.exists()) {
      await onDataLoaded?.call(this);
      return;
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        data
          ..clear()
          ..addAll(
              decoded.map((key, value) => MapEntry(key.toString(), value)));
      }
    } catch (error, stackTrace) {
      LogManager.addLog(
        LogLevel.error,
        'ComicSource',
        key.startsWith('custom_')
            ? 'Custom source account data could not be loaded'
            : 'Failed to load $key data: $error\n$stackTrace',
      );
    }
    await onDataLoaded?.call(this);
  }

  /// 保存源数据，并在返回时保证"调用者此前的修改已经落盘"。
  ///
  /// 同一实例的并发调用共享同一个保存任务：保存期间发生的调用**不会提前返回**，
  /// 而是等待包含自己这次修改的最后一轮写入结束；任一轮写入失败都会把错误传播给
  /// 本轮所有等待者，并释放任务状态以便重试。数据格式与文件位置保持不变。
  Future<void> saveData() {
    final pending = _saveTask;
    if (pending != null) {
      // 保存进行中：登记"还有新修改"，等待当前任务把这一轮补写完。
      _saveAgain = true;
      return pending;
    }
    // 占位必须早于序列化/调用 writer，避免同步异常清理后又挂回失败任务。
    final completer = Completer<void>();
    _saveTask = completer.future;
    unawaited(_runSaveLoop().then<void>(
      (_) => completer.complete(),
      onError: completer.completeError,
    ));
    return completer.future;
  }

  Future<void> _runSaveLoop() async {
    try {
      do {
        _saveAgain = false;
        // jsonEncode 在 await 之前同步取快照，保证写出的正是本轮的数据。
        await writeDataFile(filePath, jsonEncode(data));
      } while (_saveAgain);
    } finally {
      // 失败或完成后都释放任务状态，使后续保存可以重新开始（可重试）。
      _saveTask = null;
      _saveAgain = false;
    }
  }

  Future<Res<bool>> reLogin() async {
    final handler = account?.reLogin;
    if (handler == null) {
      return const Res.error('No relogin handler');
    }
    return handler();
  }
}

/// 一条账号能力探测缓存：探测时的安装标识 + 探测结果。
///
/// 带 [installedAtMs] 是为了让缓存跟着「这一次安装」失效：重装同一 key 的源之后
/// 能力声明可能完全变了，沿用旧结果会让用户装上修好的新版本仍看到上一版的登录
/// 入口。用安装时间而不是版本号，是因为版本号可以不改（手工装同一份文件）。
class _JsCapabilityProbe {
  const _JsCapabilityProbe(this.installedAtMs, this.future);

  /// `JsSourceRecord.installedAt` 的毫秒时间戳；源不在索引里时为 0。
  final int installedAtMs;

  final Future<JsAccountCapability> future;
}

class AccountConfig {
  const AccountConfig({
    required this.login,
    this.logout,
    this.reLogin,
    this.infoItems,
    this.onLogin,
    this.registerWebsite,
    this.allowReLogin = true,
    this.supportsPasswordLogin = true,
    this.webviewLoginUrl,
    this.resolveAccountCapability,
    this.openWebviewLogin,
  });

  final LoginHandler login;
  final LogoutHandler? logout;
  final ReloginHandler? reLogin;
  final AccountInfoLoader? infoItems;

  /// 可选:自定义登录入口(纯增量)。源若提供该回调,账号页应调用它跳转到源自有的
  /// 登录页面,而非走默认的账密 [login] 表单。picacg / jm 不设置(保持 null,
  /// 走默认账密登录);ehentai 等 cookie 登录源在此挂自己的登录页。
  /// 返回 Future,账号页 await 它(登录页关闭)后再刷新账号信息区。
  final Future<void> Function(BuildContext context)? onLogin;

  /// 可选:注册入口 URL。仅当非 null 时,通用登录页显示注册入口并外部打开。
  /// 目前只有 jm 声明(取自原项目 `built_in/jm.dart`);picacg 无注册接口。
  final String? registerWebsite;

  /// 是否允许账号页显示"重新登录"。默认 true。
  /// ehentai / nhentai 无账号页重登能力,显式置 false;
  /// UI 需同时要求 [reLogin] 非 null,两者同时满足才显示。
  final bool allowReLogin;

  /// 该源是否真的支持「账号 + 密码」表单登录。默认 true（内置源都是）。
  ///
  /// 为什么需要它：venera 的 JS 源里，有些只声明了网页登录（`loginWithWebview`，
  /// 如 nhentai）或 cookie 登录，根本没有 `login(username, password)`。
  /// 若登录页仍按默认渲染账密表单，用户填完必然收到「不支持账密登录」——
  /// 这是**错误的入口**，不是登录失败。登录页据此收掉表单、只留可用的方式。
  ///
  /// ⚠️ 这个值只在**用户当场决定登录方式**时用（[resolveLoginCapability]），
  /// 内置源仍直接用它；不要把「这个值」当静态事实到处查。
  final bool supportsPasswordLogin;

  /// 该源网页登录的起始 URL（`loginWithWebview.url`）；null 表示不支持网页登录。
  ///
  /// 只给登录页做「用什么方式登录」的分支判断用；真正驱动网页登录的仍是
  /// [onLogin] / [openWebviewLogin]（它们负责打开 WebView、轮询登录状态、收尾）。
  final String? webviewLoginUrl;

  /// 登录方式的**异步解析器**（只有 JS 源用，可选）。
  ///
  /// 为什么不能像内置源那样把 [supportsPasswordLogin] / [webviewLoginUrl] 在构造时
  /// 定死：这两个值来自「源声明的账号能力」，而老版本装的 JS 源索引里没有这份
  /// 元信息，构造 [AccountConfig] 时（`refreshJsSourceRegistrations`，在启动路径上）
  /// 既不能为每个源建引擎去读，也无从得知。于是老源只能被猜成「有账密登录」，
  /// 只声明网页登录的源（如 `ehentai.js`）就只剩账密表单、网页入口消失。
  ///
  /// 给了解析器时，UI 在用户点开登录入口的那一刻调它（只建那一个源的引擎，
  /// 结果缓存），拿到真实能力后再决定渲染哪张表单。为 null（内置源与没声明账号
  /// 元信息的场景）时直接用 [supportsPasswordLogin] / [webviewLoginUrl]。
  ///
  /// 返回值可以带 `observed == false`（探测失败的保守估计），调用方不必再判空；
  /// 类型仍可空是为了让将来可能出现的「完全不知道」有表达方式。
  final Future<JsAccountCapability?> Function()? resolveAccountCapability;

  /// 网页登录的实际打开动作（只有 JS 源用，和 [resolveAccountCapability] 配套）。
  ///
  /// 为什么不让 [onLogin] 自己再解析一次：网页登录 URL 来自解析结果，而构造
  /// [AccountConfig] 时还不知道它。把「打开」抽象成吃 capability 的动作，UI 与
  /// [resolveAccountCapability] 就只需各调一次，也不会出现「解析出一套、打开用另
  /// 一套」的不一致。
  final Future<void> Function(
    BuildContext context,
    JsAccountCapability capability,
  )? openWebviewLogin;

  /// 同步版解析：只在内置源（没有 [resolveAccountCapability]）时可用，返回 null
  /// 表示必须走异步 [resolveLoginCapability]。
  ///
  /// 为什么单独给一个同步入口：内置源的能力是静态字段，登录页应当**第一帧就渲染
  /// 出正确表单**，不该先闪一个加载圈；只有 JS 源（能力要现探）才需要等。
  AccountLoginCapability? resolveLoginCapabilitySync() {
    if (resolveAccountCapability != null) return null;
    return AccountLoginCapability(
      supportsPasswordLogin: supportsPasswordLogin,
      webviewLoginUrl:
          (webviewLoginUrl ?? '').isEmpty ? null : webviewLoginUrl,
      registerWebsite: registerWebsite,
    );
  }

  /// 解析「这次该显示哪种登录入口」。
  ///
  /// - 没有 [resolveAccountCapability]（内置源 / 已登记元信息的 JS 源）：直接返回
  ///   静态字段 [supportsPasswordLogin] + [webviewLoginUrl]，不涉及异步。
  /// - 有解析器但解析失败（探测不到）：回退到 [JsAccountCapability.maybe] 的保守
  ///   估计——保留账密表单，不弹错误、不打断用户。
  Future<AccountLoginCapability> resolveLoginCapability() async {
    final staticResult = resolveLoginCapabilitySync();
    if (staticResult != null) return staticResult;
    final resolver = resolveAccountCapability;
    if (resolver == null) {
      // 理论上到不了这里（staticResult 非 null 时已返回），兜底给账密表单。
      return const AccountLoginCapability(supportsPasswordLogin: true);
    }
    JsAccountCapability? probed;
    try {
      probed = await resolver();
    } catch (error) {
      // 解析器已经吞过一次异常；这里再兜一层，保证 UI 永远拿得到结果。
      LogManager.addLog(LogLevel.warning, 'ComicSource', '解析登录能力失败：$error');
      probed = null;
    }
    final capability = probed ??
        JsAccountCapability.maybe(declaresAccount: true);
    return AccountLoginCapability.fromJs(capability);
  }

  /// 网页登录的打开动作：优先 [openWebviewLogin]（JS 源，吃解析出的能力），
  /// 其次 [onLogin]（内置源自带登录页）。都没有则返回 null，账号页应改开账密表单。
  ///
  /// [capability] 由调用方传入本次 [resolveLoginCapability] 的结果。JS 源靠它拿
  /// 网页登录 URL；内置源不用解析结果，其 [onLogin] 与 capability 无关。
  Future<void> Function(BuildContext context)? webviewLoginActionFor(
    AccountLoginCapability? capability,
  ) {
    final open = openWebviewLogin;
    if (open != null) {
      final url = capability?.webviewLoginUrl;
      // 解析结果里没有网页登录 URL 时不挂入口：拿空地址开网页只会白屏。
      if (url == null || url.isEmpty) return null;
      return (context) => open(
            context,
            JsAccountCapability(
              hasLogin: capability?.supportsPasswordLogin ?? false,
              webviewUrl: url,
              hasWebviewCheckStatus: capability?.webviewCheckStatus ?? false,
              hasWebviewOnLoginSuccess:
                  capability?.webviewOnLoginSuccess ?? false,
              registerWebsite: capability?.registerWebsite,
              cookieFields: capability?.cookieFields ?? const <String>[],
            ),
          );
    }
    return onLogin;
  }

  /// 有没有任何可用的登录方式（只看静态字段，同步）。
  ///
  /// JS 源的真实情况要看 [resolveLoginCapability]；这里对 JS 源恒为 true（挂了解析器
  /// 与 `openWebviewLogin`），只用于「内置源该不该给登录按钮」这类同步判断。
  bool get supportsAnyLogin =>
      supportsPasswordLogin || onLogin != null || openWebviewLogin != null;
}

/// 一次「该显示哪种登录入口」的判断结果（[AccountConfig.resolveLoginCapability]）。
///
/// 独立于 [AccountConfig]：内置源按静态字段构造，JS 源按运行期探测结果构造，
/// 登录页只需要这一个纯数据对象来决定渲染哪张表单。
class AccountLoginCapability {
  const AccountLoginCapability({
    required this.supportsPasswordLogin,
    this.webviewLoginUrl,
    this.webviewCheckStatus = false,
    this.webviewOnLoginSuccess = false,
    this.registerWebsite,
    this.cookieFields = const <String>[],
  });

  /// 由 JS 源实际声明的能力映射。
  factory AccountLoginCapability.fromJs(JsAccountCapability capability) =>
      AccountLoginCapability(
        supportsPasswordLogin: capability.hasLogin,
        webviewLoginUrl: (capability.webviewUrl ?? '').isEmpty
            ? null
            : capability.webviewUrl,
        webviewCheckStatus: capability.hasWebviewCheckStatus,
        webviewOnLoginSuccess: capability.hasWebviewOnLoginSuccess,
        registerWebsite: capability.registerWebsite,
        cookieFields: capability.cookieFields,
      );

  /// 账密表单该不该显示。
  final bool supportsPasswordLogin;

  /// 网页登录入口的地址；null 表示该源没有网页登录。
  final String? webviewLoginUrl;
  /// 源是否声明了 `loginWithWebview.checkStatus`（判定网页登录是否完成）。
  final bool webviewCheckStatus;

  /// 源是否声明了 `loginWithWebview.onLoginSuccess`（登录后的收尾处理）。
  final bool webviewOnLoginSuccess;

  /// 注册页 URL。
  final String? registerWebsite;

  /// 源声明的 cookie 字段名（暂无 UI，留给将来的「粘贴 cookie」入口）。
  final List<String> cookieFields;

  /// 是否有网页登录入口。
  bool get hasWebview => (webviewLoginUrl ?? '').isNotEmpty;

  /// 是否一种登录方式都没有（此时登录页只能给出说明）。
  bool get isEmpty => !supportsPasswordLogin && !hasWebview;
}

class AccountInfoItem {
  const AccountInfoItem({
    required this.title,
    this.value = '',
    this.builder,
  });

  final String title;
  final String value;

  /// 可选:自定义渲染(例如 EH 的 cookies 折叠管理区)。
  /// 非 null 时账号页优先使用它,忽略 [value]。
  final WidgetBuilder? builder;
}

class SearchPageData {
  const SearchPageData({
    required this.loadPage,
    this.searchOptions = const <SearchOption>[],
    this.defaultOption = '',
    this.enableTagsSuggestions = false,
    this.supportsEmptyKeyword = false,
    this.supportsLanguage = false,
    this.supportsEhFilters = false,
    this.createSession,
    this.supportsRandomAccess = true,
    this.stopsOnEmptyPage = true,
  });

  final OnlineSearchLoader loadPage;
  final List<SearchOption> searchOptions;
  final String defaultOption;

  /// 是否在搜索框输入时显示标签建议列表。
  /// eh/nh 源设为 true；picacg/jm 保持默认 false。
  final bool enableTagsSuggestions;
  final bool supportsEmptyKeyword, supportsLanguage, supportsEhFilters;
  final bool supportsRandomAccess, stopsOnEmptyPage;
  final SearchQuerySession Function(SearchQuery query)? createSession;
  SearchQuerySession openSession(SearchQuery query) => createSession?.call(query)
    ?? ((page, {bool refresh = false}) => loadPage(query.effectiveKeyword, page, query.option));
}

class SearchOption {
  const SearchOption({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;
}
