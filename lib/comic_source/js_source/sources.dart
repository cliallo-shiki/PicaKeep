// 依据 venera 公开 JS API 文档（doc/js_api.md）自行实现；未复制其源码（GPL-3.0）。
// JS 源的注册表与生命周期。仿 DeclarativeSources：load() 只读索引与 .data，不建引擎；
// 引擎在源首次被使用时才建（36 个源各建一个引擎会爆内存）。

import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:picakeep/foundation/log.dart';

import 'dispatch.dart';
import 'engine.dart';
import 'category_declaration.dart';
import 'explore_declaration.dart';
import 'host/host_cookie.dart';
import 'models.dart';
import 'search_option_list.dart';
import 'storage_handlers.dart';
import 'store.dart';

// 探索声明的纯解析（探针脚本 / 源文本静态解析 / eval name）在同目录的
// `explore_declaration.dart`：它不依赖本文件的生命周期与引擎，重新导出是为了
// 让既有调用方（安装期、运行期补探、测试）继续从本文件拿到同一套 API。
export 'explore_declaration.dart';

// 分类目录的纯解析同理：安装期探针 + 老索引静态解析 + 运行期补探脚本。
export 'category_declaration.dart';

const _storageMethods = <String>{'load_setting', 'load_data', 'save_data', 'delete_data', 'isLogged'};

/// 安装期探测「设置项有没有对应 JS 函数」时用的 eval name。
///
/// 公开常量：测试用假引擎按 name 分派（`test/source_setting_callback_test.dart`），
/// 改名会让「这次 eval 走的是探测还是调用」的断言立刻失败。运行期执行走
/// `settingCallbackCallEvalName`（`settings_bridge.dart`），两者不能混用。
const String settingCallbackProbeEvalName = '<probe setting callback>';


/// 安装期（`new Class()` 期间）允许直接交给真实宿主实现处理的顶层 method。
///
/// 安装期必须执行 `new Class()`——JS 的**类字段初始化器与静态字段初始化器都在此时
/// 运行**，源作者完全可能写 `deviceId = Utils.randomInt(...)` 这类纯计算调用
/// （实测 `shonen_jump_plus.js` 的 `generateDeviceId()`）。一刀切拒绝会让整个源装不上。
///
/// 判据只有一条：**该 method 有没有副作用、会不会在安装期半可信的上下文里出错**。
/// - 有副作用却对「已装入的源」执行（存储、cookie）→ 拒绝：安装期没有可信的
///   jsKey（实例上的 `key` 本身就是安装期要读出来的值），此时读写的不是目标源，
///   落盘还会留下孤儿数据。
/// - 依赖安装期还没具备的宿主上下文（UI 没有可弹的页面、图片操作只服务阅读期
///   图片管线、compute 需要引擎上下文）→ 拒绝：执行了也没有意义。
/// - 纯计算 / 纯内存解析 → 放行：返回值就是源要的，放行比返回 null 更贴近真机语义。
///
/// ⚠️ 白名单登记的是**顶层路由键**（dispatch.dart 的 `method`）；`convert` / `html`
/// 的子操作（`func` / `op`）整体放行，因为这两个通道在 host 层就是纯计算与纯内存：
/// - `convert`：encodeUtf8 / decodeUtf8 / encodeBase64 / decodeBase64 / hexEncode /
///   md5 / sha1 / sha256 / sha512 / hmac / hmacString / decryptAesEcb·Cbc·Cfb·Ofb /
///   decryptRsa。全部同步、无 I/O、不落盘。
/// - `html`：parse / querySelector / querySelectorAll / getElementById / dispose /
///   nodeType / text / attributes / children / nodes / parent / innerHtml /
///   classNames / id / localName / previousSibling / nextSibling。只读写宿主内存里的
///   句柄表（host_html 的 `_nodes`），不触网、不落盘。
///
/// 逐个 review 过的排除项（不在此集合里，故一律返回 null + warning）：
/// 存储类 `load_data` / `save_data` / `delete_data` / `load_setting` / `isLogged`
/// （见 [_storageMethods]；安装期 key 尚不可信，且 `load_setting` 的回退值依赖
/// 已登记的 declaredSettings，此时还是空的）；
/// `http`（网络副作用：安装期会让半可信的源打开任意网络行为）；
/// `cookie`（CookieJar 落盘副作用，且同样按 jsKey 归属）；
/// `UI`（安装期没有可弹的宿主页面，showMessage / showDialog / launchUrl 等全部无意义）；
/// `image`（只服务阅读期 modifyImage 管线，安装期产出的句柄活不过这次安装）；
/// `compute`（依赖本源引擎的 evaluate，安装期尚未注入，dispatch 会明确抛错）；
/// `setClipboard` / `getClipboard`（系统副作用 / 需要真实平台通道，安装期不必要）。
///
/// 注意 `getImageSize` 不是宿主方法——图片尺寸由阅读期管线提供，这里没有可放行的同名通道。
const _installPhaseAllowedMethods = <String>{
  // 随机：纯计算，`randomInt` / `randomDouble` 都收敛到这一个 method。
  'random',
  // 哈希 / 编解码 / 加解密：纯计算，无副作用（host_convert 全同步）。
  'convert',
  // HTML 解析：只操作宿主内存里的 DOM 句柄表，不碰网络与磁盘。
  'html',
  // 纯计算工具：uuid / 平台 / 区域名同样只读宿主自身信息。
  'uuid',
  'getLocale',
  'getPlatform',
  // 日志：安装期的日志对排查「源装不上」有直接价值，放行。
  'log',
  // 延时：底层是 Timer，无副作用；安装期的 `async init()` 可能 await delay。
  'delay',
};

/// JS 源运行时（引擎 + 存储绑定）；search / explore 等方法由 75 号计划在 runtime.dart 提供。
class JsSourceRuntime {
  JsSourceRuntime({
    required this.record,
    required this.host,
    required this.store,
  });

  final JsSourceRecord record;
  final JsEngineHost host;
  final JsSourceStore store;

  String get jsKey => record.key;

  /// 注册进 ComicSource 用的 key（`custom_js_<key>`）。
  String get prefixedSourceKey => jsSourceKeyOf(record.key);

  void dispose() {
    host.dispose();
    disposeBudget(record.key);
  }
}

/// 持有每个源的运行时（建引擎 / 释放）与源数据缓存，只对外暴露源列表与安装管理。
///
/// `compute` 需要在本源自己的引擎里求值函数源码，而 dispatch 层拿不到引擎实例；
/// 这里在分发时把 `host.eval` 作为 evaluate 注入，既保持 dispatch 与 engine 解耦，
/// 也保证「哪个源的 compute 用哪个引擎」。
class JsSources {
  /// 源内部 key → 运行时（只含已建引擎的源）。
  static final Map<String, JsSourceRuntime> runtimes = {};

  /// 源内部 key → 安装记录（load() 后全量可用，不依赖引擎）。
  static Map<String, JsSourceRecord> index = {};

  /// 索引变化（装成功 / 卸成功）后的回调。
  ///
  /// 为什么需要它：`foundation` 层的导入链路会装源，但那一层不认识上层的来源
  /// 注册表（`ComicSource.sources`）。由 `ComicSource` 在装载 JS 源时把
  /// `refreshJsSourceRegistrations` 挂过来，导入装上的源就能立刻出现在来源列表
  /// 里，不用等用户重启应用；卸载也走同一个口子，否则会留下找不到源的空壳项。
  ///
  /// 回调里不要抛错：它运行在装/卸已经成功之后，抛错会让调用方误判失败。
  static void Function()? onIndexChanged;

  static JsSourceStore? _store;
  static final Map<String, JsSourceData> _dataCache = {};
  static String? _initJs;

  /// 存储根目录；load() 之前为 null。
  static Directory? get rootDir => _store?.rootDir;

  /// 源数据的存储层（`load()` 之后可用）；设置面板保存用户设置时用它落盘。
  ///
  /// 只读暴露：调用方不得绕过 [JsSourceStore] 的串行队列自行写文件。
  static JsSourceStore? get store => _store;

  /// 某个源的 `.data` 内存缓存（唯一真源，落盘由本类负责）。
  ///
  /// ## 为什么要暴露它
  ///
  /// 有两处外部读取是**必须有**的、且都不该另建一份缓存：
  /// - 设置面板读 `settings` 键显示"当前值"；
  /// - 账号页判 JS 源登录态（源的登录态在 `account` 键里，与 `ComicSource.data`
  ///   的 `token` 是两套存储，见 `accounts_page.dart` 的 `_accountLoggedIn`）。
  ///
  /// ## 语义：懒创建
  ///
  /// 与内部的 `_dispatch` 一致（`putIfAbsent`）：拿到的永远是缓存里那一份，
  /// 写入必须经本类的落盘路径（`save_data` 或 [JsSourceStore.writeDataValue]），
  /// 否则只改了内存。未 `load()` 时调用只会建一份空表，不会碰磁盘。
  static JsSourceData dataOf(String jsKey) =>
      _dataCache.putIfAbsent(jsKey, () => <String, dynamic>{});

  /// 仅测试用：接入一个存储层（不读盘、不动索引）。
  ///
  /// 为什么不直接调 [load]：`load()` 会覆盖 `index` 与全部 `.data` 缓存，
  /// 测试里通常已经有夹具数据；这里只补"存储"这一半，让设置落盘路径可测。
  @visibleForTesting
  static void installStoreForTesting(JsSourceStore store) {
    _store = store;
  }

  /// 仅测试用：卸掉接入的存储层，恢复"未初始化"状态。
  @visibleForTesting
  static void resetStoreForTesting() {
    _store = null;
    _initJs = null;
    _dataCache.clear();
  }

  /// 仅测试用：清空「搜索选项探测」的去重记录。
  ///
  /// 探测结果会按 `jsKey` 记住「是否已探过」，避免同一进程内反复建引擎。
  /// 用例之间要重置，否则上一个用例探过的源在下一个用例里会被当成「已探过」。
  ///
  /// ⚠️ 选项组缓存本体在 `ComicSource`（上层持有 UI 形态的组），本层清不到，
  /// 只能通过 [onSearchOptionCachesReset] 回调转告。**测试里调完本方法后，
  /// 还要调 `ComicSource.resetJsOptionGroupCacheForTesting()`**——两者分属不同
  /// 的类，一个静态方法清不了另一边的私有字段。
  @visibleForTesting
  static void resetSearchOptionProbesForTesting() {
    _searchOptionProbes.clear();
    onSearchOptionCachesReset?.call();
  }

  /// 「已探过搜索选项」的源集合（按 `installedAt` 判定，重装自动失效）。
  ///
  /// 放在这一层是因为探测本身在这里发起（`runtimeFor` 归本类管）；
  /// UI 形态的组仍在 `ComicSource` 缓存。两者用同一把「是否探过」的尺子。
  static final Map<String, int> _searchOptionProbes = <String, int>{};

  /// 清空上层（`ComicSource`）选项组缓存的回调，由上层在静态初始化时接上。
  ///
  /// 为什么用回调而不是直接 import：`ComicSource` 在 `comic_source.dart`
  /// （上层），本文件在 `js_source/` 内层，反向依赖会成环。
  static void Function()? onSearchOptionCachesReset;

  /// 该源在本次安装下是否已经探过搜索选项。
  static bool hasProbedSearchOptions(String jsKey) {
    final installedAt =
        index[jsKey]?.installedAt.millisecondsSinceEpoch ?? 0;
    return _searchOptionProbes[jsKey] == installedAt;
  }

  /// 标记某源已探过（`installedAt` 变化后自动失效）。
  static void markSearchOptionsProbed(String jsKey) {
    final installedAt =
        index[jsKey]?.installedAt.millisecondsSinceEpoch ?? 0;
    _searchOptionProbes[jsKey] = installedAt;
  }

  /// `load()` 是否**成功**执行过。
  ///
  /// 为什么 `foundation` 层需要它：收藏来源名要在同步 getter 里把 type 反查回
  /// `custom_<源key>`，而 `load()` 之前 [index] 是空的。调用方据此决定「能不能
  /// 先查内存索引、要不要自己兜底」。注意它与 [rootDir] 不等价：`rootDir` 在
  /// `load()` 一进来就被赋值，索引读盘失败时它非空而这里是 false。
  static bool get isLoaded => _loaded;

  /// 索引里记录的「源内部 key → 源声明名」，供同步调用方按 key 取显示名。
  ///
  /// 不直接遍历 [index] 是因为 `foundation` 层的来源名 getter 会在列表滚动时每帧
  /// 被调用几百次，每个 key 现取一次 `record.name` 比查一张扁平 Map 更费；
  /// 本表随 [index] 一起替换，`get` 是 O(1)。
  static Map<String, String> get installedSourceNames => _installedSourceNames;

  static bool _loaded = false;

  /// [index] 的扁平视图，由 [_commitIndex] 统一维护（与 [index] 同时替换）。
  static Map<String, String> _installedSourceNames = const {};

  /// 用新表替换 [index]，并同步刷新派生的只读视图。
  ///
  /// 统一入口：`load()` / `install()` / `remove()` 三处都必须走这里，否则名称视图
  /// 会与索引不一致（新增源显示旧名 / 卸载后仍能查到名字）。
  static void _commitIndex(Map<String, JsSourceRecord> next) {
    index = next;
    _installedSourceNames = Map<String, String>.unmodifiable(
        <String, String>{for (final e in next.entries) e.key: e.value.name});
  }

  /// 初始化（不建引擎）：读索引与全部 .data 到内存。
  /// [dataPath] 应用数据目录（实际根 `<dataPath>/js_sources`）；[initJs] 由调用方传入。
  static Future<void> load({
    required Directory dataPath,
    required String initJs,
  }) async {
    _initJs = initJs;
    final store = JsSourceStore(
        Directory('${dataPath.path}${Platform.pathSeparator}js_sources'));
    _store = store;
    // cookie 落盘目录跟着数据目录走：`<dataPath>/js_sources/cookies/<key>/`。
    // 必须在任何源建引擎之前设好，否则首个 jar 会退化（或落到旧路径）。
    configureCookieStorage(store.rootDir);
    _commitIndex(await store.loadIndex());
    _dataCache.clear();
    for (final key in index.keys) {
      _dataCache[key] = await store.readData(key);
    }
    // 老索引没有 `explorePages` / `category` 字段：从磁盘上的 `.js` 文本里静态
    // 补出结构。必须在这里（而不是 `ExploreBindings.install()`）做：install 是
    // 同步启动路径，不能为几十个源各建一个引擎；而本方法本来就是异步装载、
    // 且已经在读盘。
    await _upgradeLegacyDeclarations(store);
    _loaded = true;
    Log.info('JS源', '已装载 ${index.length} 个源（惰性，未建引擎）');
  }

  /// 为老版本安装的源补齐探索页 / 分类目录结构（**不建引擎**，只读 `.js` 文本）。
  ///
  /// ## 为什么必须补
  ///
  /// `explorePages` / `category` 都是后加的索引字段，用户已有的源在
  /// `installations.json` 里没有。不补的话这些源在探索页永远没有分类页签
  /// （除非重装），而「重装全部源」不该是升级的唯一出路。
  ///
  /// ## 为什么可以静态解析
  ///
  /// 只需要字面量结构：探索页是 `{title, type}`、分类是分组名/分类名/选项，
  /// 真实源里这些基本都是字面量。静态解析只覆盖字面量部分，表达式/动态 loader
  /// 一律标成「需要运行期补探」，由 `JsExploreProvider` 在首次打开该页时用引擎
  /// 补齐并写回。**不建引擎**是硬要求：31 个源各建一个会把启动拖垮。
  ///
  /// 解析失败/不确定时**保持 `null`（未知）**，不写空结果：注册层会按「未知」
  /// 给源占位入口（能力位声明了对应能力时），运行期首次打开时再补探。把
  /// 「解析不了」写成空数组会把一个源永久判成「没有」。
  static Future<void> _upgradeLegacyDeclarations(JsSourceStore store) async {
    final pending = <String>[
      for (final entry in index.entries)
        if (entry.value.explorePages == null || entry.value.category == null)
          entry.key,
    ];
    if (pending.isEmpty) return;
    final next = Map<String, JsSourceRecord>.from(index);
    var changed = false;
    for (final jsKey in pending) {
      final record = next[jsKey];
      if (record == null) continue;
      final String? text;
      try {
        text = await store.readSource(jsKey);
      } catch (error) {
        Log.warning('JS源', '$jsKey 读取源文件失败，探索页/分类结构保持未知：$error');
        continue;
      }
      if (text == null) continue;
      // 一次读盘同时补两个字段：两个字段都是后加的，老索引大概率都缺。
      var updated = record;
      var recordChanged = false;
      if (record.explorePages == null) {
        final parsed =
            parseExplorePagesFromSource(text, fallbackTitle: record.name);
        if (parsed == null) {
          // 找到了 `explore` 但一条都没解析出来 → 结构未知，留给运行期补探。
          Log.warning('JS源', '$jsKey 的 explore 声明无法静态解析，探索页结构待运行期补齐');
        } else {
          updated = updated.copyWith(explorePages: parsed);
          recordChanged = true;
        }
      }
      if (record.category == null) {
        final parsed = parseCategoryDeclarationFromSource(text);
        if (parsed == null) {
          Log.warning('JS源', '$jsKey 的 category 声明无法静态解析，分类结构待运行期补齐');
        } else {
          updated = updated.copyWith(category: parsed);
          recordChanged = true;
        }
      }
      if (recordChanged) {
        next[jsKey] = updated;
        changed = true;
      }
    }
    if (!changed) return;
    _commitIndex(next);
    try {
      await store.saveIndex(index);
    } catch (error) {
      // 索引写失败只影响下次冷启动（会再解析一次），不该让启动失败。
      Log.warning('JS源', '探索页/分类结构写回索引失败（下次冷启动会重试）：$error');
    }
  }
  /// 取运行时；首次调用才建引擎并初始化，返回 null 表示未安装或初始化失败。
  static Future<JsSourceRuntime?> runtimeFor(String jsKey) async {
    final existing = runtimes[jsKey];
    if (existing != null) return existing;
    final store = _store, initJs = _initJs, record = index[jsKey];
    if (store == null || initJs == null || record == null) return null;
    final sourceText = await store.readSource(jsKey);
    if (sourceText == null) {
      Log.warning('JS源', '$jsKey 的源文件缺失');
      return null;
    }
    final host = JsEngineHost(sourceKey: jsKey);
    try {
      await host.init(
        initJs: initJs,
        dispatchMessage: (message) => _dispatch(message, jsKey),
      );
      host.eval(sourceText, name: '<$jsKey>');
      final className = _classNameOf(sourceText);
      if (className == null) {
        throw JsSourceError('$jsKey 里找不到 extends ComicSource 的类');
      }
      host.installInstance(className);
      // 源可有可无的 init()：venera 在实例化后调用它做静态数据准备
      // （如 jm 的 apiDomains）。不调用会导致源内部状态未初始化，
      // 表现为 "cannot read property of undefined"。
      if (host.hasPath('__jsSource', 'init')) {
        // callPath 的返回类型是 Object?（静态不是 Future），但 JS 的 async init
        // 会返回 Promise → 用 Future.sync 解包，语义等价于 await。
        await Future<Object?>.sync(() => host.callPath('__jsSource', 'init'));
      }
      budgetFor(jsKey).reset();
      final runtime = JsSourceRuntime(record: record, host: host, store: store);
      runtimes[jsKey] = runtime;
      return runtime;
    } catch (error, stack) {
      Log.error('JS源', '$jsKey 初始化失败：$error\n$stack');
      host.dispose();
      return null;
    }
  }

  static Future<void> remove(String jsKey) async {
    runtimes.remove(jsKey)?.dispose();
    _dataCache.remove(jsKey);
    // 先提交内存新索引，再落盘：`saveIndex` 读的是同一个 [index]。
    final nextIndex = Map<String, JsSourceRecord>.from(index)..remove(jsKey);
    _commitIndex(nextIndex);
    await _store?.removeSourceFiles(jsKey);
    await _store?.saveIndex(index);
    // 索引已经变了：让上层注册表同步移掉这一项，否则来源列表会留下点进去报错的空壳。
    onIndexChanged?.call();
  }

  /// 把探测到的搜索选项声明写回某个源的索引记录（内存 + 磁盘）。
  ///
  /// ## 为什么要有这个「补写」入口
  ///
  /// `searchOptions` 是后加的持久化字段，老版本装的源索引里没有。运行期探测能
  /// 探到，但**不写回索引**的话每次冷启动都要重新建引擎探测（30 个源逐个探 =
  /// 每次进搜索页卡顿）。补写一次后 [JsSourceRecord.declaredSearchOptions]
  /// 就是权威来源，搜索页首帧直读。
  ///
  /// ## 入参为什么是声明而不是 UI 形态的 `SearchOptionGroup`
  ///
  /// `SearchOptionGroup` 定义在 `comic_source.dart`（上层），本文件在
  /// `js_source/` 内层；反向 import 会成环。调用方（`ComicSource`）负责把
  /// UI 形态转成声明再传进来。
  ///
  /// 写失败（磁盘满 / 权限）只记 warning：补写是优化，不该让调用方失败——
  /// 内存里的声明仍然可用，下次冷启动再补一次即可。
  static Future<void> recordSearchOptions(
      String jsKey, List<SearchOptionDeclaration> declarations) async {    final record = index[jsKey];
    if (record == null) return;
    if (declarations.isEmpty) return;
    final updated = record.copyWith(searchOptions: declarations);
    final nextIndex = Map<String, JsSourceRecord>.from(index)..[jsKey] = updated;
    _commitIndex(nextIndex);
    try {
      await _store?.saveIndex(index);
    } catch (error) {
      Log.warning('JS源', '$jsKey 的搜索选项声明写回索引失败（下次冷启动再试）：$error');
    }
    onIndexChanged?.call();
  }

  /// 把运行期补探到的探索页结构写回某个源的索引记录（内存 + 磁盘）。
  ///
  /// ## 为什么需要「补写」入口
  ///
  /// `explorePages` 是后加的持久化字段，老索引里没有；`JsSources.load()` 会先尝试
  /// 静态解析（见 [_upgradeLegacyDeclarations]），但个别源可能写得让静态
  /// 解析无法确定（例如 type 由表达式拼出）。这种源在探索页首次被打开时由
  /// `JsExploreProvider` 用引擎补探一次，结果经本方法落盘 —— 下次冷启动就是
  /// 纯内存读取，不必再探。
  ///
  /// 与 `recordSearchOptions` 的区别：这里**允许写空数组**。空数组的语义是
  /// 「明确探过，没有可用 explore 页」，与「字段缺失（未知）」不是一回事。
  ///
  /// 写失败（磁盘满 / 权限）只记 warning：补写是优化，不该让调用方失败。
  ///
  /// ⚠️ **刻意不调 `onIndexChanged`**：那个回调的用途是「让上层来源列表重建」，
  /// 而探索页结构不参与 `ComicSource` 的注册与搜索选项注册，调了只会白白触发
  /// 一次全量重建 —— 若此刻正好有探索请求在途，Provider 实例被换掉会被
  /// `ExploreRegistry` 判成「上下文已变化」，把一次本可成功的加载变成报错。
  /// 新结构在页面下一次 `refreshContext()` 时自然生效。
  static Future<void> recordExplorePages(
      String jsKey, List<JsExplorePageRecord> pages) async {
    final record = index[jsKey];
    if (record == null) return;
    final updated = record.copyWith(explorePages: pages);
    final nextIndex = Map<String, JsSourceRecord>.from(index)..[jsKey] = updated;
    _commitIndex(nextIndex);
    try {
      await _store?.saveIndex(index);
    } catch (error) {
      Log.warning('JS源', '$jsKey 的探索页结构写回索引失败（下次冷启动再试）：$error');
    }
  }

  /// 把运行期补探到的分类结构写回某个源的索引记录（内存 + 磁盘）。
  ///
  /// 与 [recordExplorePages] 同因：`category` 是后加的持久化字段，老索引没有；
  /// 静态解析覆盖不到的部分（表达式分类、动态 loader）由
  /// `JsExploreProvider` 在用户首次打开分类页时补探一次，结果经本方法落盘。
  ///
  /// 写入前先做 [JsCategoryDeclaration.persistedForm]：动态分组的条目会随
  /// 运行环境变化，**不能**落盘成静态真相；保留动态标记，下次冷启动再运行期现算。
  ///
  /// 同样**刻意不调 `onIndexChanged`**，理由见 [recordExplorePages] 的说明：
  /// 分类结构不参与来源列表注册，重建 Provider 只会让在途请求被判上下文变化。
  static Future<void> recordCategoryDeclaration(
      String jsKey, JsCategoryDeclaration declaration) async {
    final record = index[jsKey];
    if (record == null) return;
    final updated = record.copyWith(category: declaration.persistedForm());
    final nextIndex = Map<String, JsSourceRecord>.from(index)..[jsKey] = updated;
    _commitIndex(nextIndex);
    try {
      await _store?.saveIndex(index);
    } catch (error) {
      Log.warning('JS源', '$jsKey 的分类结构写回索引失败（下次冷启动再试）：$error');
    }
  }

  static Future<void> disposeAll() async {
    for (final runtime in runtimes.values) {
      runtime.dispose();
    }
    runtimes.clear();
  }

  /// 安装一个源：静态解析类名 → 用临时引擎读出元信息 → 写盘 → 登记索引。
  /// 失败时不留半成品（全部解析成功才写文件与索引）；返回 null 表示失败（已记日志）。
  ///
  /// [refuseExistingKey] 为 true 时，key 已存在就**不覆盖**，改抛 [JsSourceKeyConflict]。
  ///
  /// 为什么需要这个开关：本方法默认对同 key 是**静默覆盖**，这与手工安装的语义
  /// 一致（同名重装＝升级，venera 的「重新加载」也是这个语义），但备份导入绝不能
  /// 这样——`nhentai` 的六个文件共用同一 key，静默覆盖会把用户已装好的源换掉，
  /// 还让用户以为都导入成功了（88 号计划 §9.3）。导入链路传 true，手工安装传
  /// false（默认）。
  ///
  /// [onFailure] 在安装失败（不含 [JsSourceKeyConflict]）时把原始错误交给调用方。
  /// 为什么需要：本方法的既有契约是「吞错只返回 null + 记日志」，不让单个源拖垮
  /// 调用方；但导入要逐条给出失败原因，只拿到 null 就只剩「安装失败」四个字。
  /// 回调里**不要抛错**，它运行在安装的 catch 分支上。
  static Future<String?> install(
    String jsText, {
    String? sourceUrl,
    Map<String, dynamic>? initialData,
    bool refuseExistingKey = false,
    void Function(Object error, StackTrace stack)? onFailure,
  }) async {
    final store = _store, initJs = _initJs;
    if (store == null || initJs == null) {
      Log.error('JS源', '存储未初始化，无法安装');
      return null;
    }

    final className = _classNameOf(jsText);
    if (className == null) {
      Log.error('JS源', '源文件里找不到 extends ComicSource 的类');
      return null;
    }

    final host = JsEngineHost(sourceKey: '__install__');
    // 已写盘的源文件 key，失败时用它回滚，避免留下索引里没有的孤儿文件。
    String? writtenKey;
    try {
      await host.init(
        initJs: initJs,
        // 安装期要执行 `new Class()`，类字段初始化器会调用宿主方法，不能一刀切拒绝。
        dispatchMessage: (message) =>
            _installPhaseDispatch(message, sourceKey: '__install__'),
      );
      host.eval(jsText, name: '<install>');
      // ⚠️ 全仓唯一的 `new <源类>()` 入口（engine.dart:79 只在这一处被调用）。
      host.installInstance(className);

      final key = _asString(host.readPath('__jsSource', 'key'));
      if (key == null || key.isEmpty) {
        Log.error('JS源', '源未声明 key');
        return null;
      }
      // 同 key 覆盖检查必须放在**任何写盘之前**：本方法默认覆盖，而备份导入要求
      // 「保留原有源」。在这里（读完 key、还没读元信息与写文件）拦掉，既不产生
      // 任何磁盘副作用，也不让冲突源白跑一遍字段解析。
      if (refuseExistingKey && index.containsKey(key)) {
        throw JsSourceKeyConflict(key);
      }
      final name = _asString(host.readPath('__jsSource', 'name')) ?? key;
      final version = _asString(host.readPath('__jsSource', 'version')) ?? '0.0.0';
      final minAppVersion = _asString(host.readPath('__jsSource', 'minAppVersion')) ?? '0.0.0';
      final url = _asString(host.readPath('__jsSource', 'url')) ?? '';

      // settings 里可能含 callback 函数（_JSFunction），必须净化后才能落盘。
      final rawSettings = host.readPath('__jsSource', 'settings');
      final declaredSettings = <String, Map<String, dynamic>>{};
      if (rawSettings is Map) {
        for (final entry in rawSettings.entries) {
          final settingKey = '${entry.key}';
          final setting = _sanitizeSetting(entry.value);
          if (setting == null) continue;
          // callback 项的函数本体在净化时被丢掉（无法序列化进索引），但「源里
          // 到底有没有这个函数」要留一位给面板：只有这一位能让面板区分「点了
          // 会报错」和「老源可能还能用」。探测失败（抛错）不写 false，见
          // [probeSettingCallback] 的三态说明。
          if (setting['type'] == 'callback') {
            final hasCallback = probeSettingCallback(host, settingKey);
            if (hasCallback != null) setting['hasCallback'] = hasCallback;
          }
          declaredSettings[settingKey] = setting;
        }
      }

      // 能力探测：源把能力对象挂在实例上，null 表示不支持。
      const capabilityNames = ['search', 'explore', 'comic', 'account', 'favorites', 'category'];
      final declaredCapabilities = [
        for (final cap in capabilityNames)
          if (host.readPath('__jsSource', cap) != null) cap,
      ];

      // 账号能力元信息：只读「有没有 + 结构性数据」，**不读函数本体**
      // （函数无法序列化，读出来会让 saveIndex 抛错）。装源时存一次，
      // 之后账号页 / 登录页不必为了知道「这个源能不能网页登录」而先建引擎。
      final account = _readAccountCapability(host);

      // 探索页结构：同样**只读静态字段**。装源时登记一次，探索页首帧就能直接
      // 建描述符；否则 30 多个源各建一次引擎会把探索页拖垮。
      //
      // 探测失败（引擎还在但 eval 抛错）返回 null = 结构未知，不影响安装：
      // 老索引升级路径（`JsSources.load` 的静态解析）与运行期补探都能接上。
      final explorePages = _readExplorePages(host);

      // 分类目录结构：与探索页同理，**只读静态字段**（分组名/分类名/选项/
      // 榜单标记），绝不把 loader 或 load 函数读回来。`category` 对象不存在
      // （能力位没声明）时写 `none`（明确没有）；能力位声明了却探不到结构时
      // 写 null（未知），让注册层先占位、运行期补探——这两种语义不能合并。
      final category = declaredCapabilities.contains('category')
          ? (_readCategoryDeclaration(host) ?? JsCategoryDeclaration.unknown)
          : JsCategoryDeclaration.none;

      final record = JsSourceRecord(
        key: key,
        name: name,
        version: version,
        minAppVersion: minAppVersion,
        url: url,
        installedAt: DateTime.now(),
        sourceUrl: sourceUrl,
        declaredSettings: declaredSettings,
        declaredCapabilities: declaredCapabilities,
        account: account,
        explorePages: explorePages,
        category: category,
      );

      // 全部解析成功后才写盘。顺序：.js → .data → 索引 → 最后才提交内存。
      // 索引写成功前不改内存，避免失败时留下「内存有、磁盘无」的半成品。
      await store.writeSource(key, jsText);
      writtenKey = key;
      if (initialData != null && initialData.isNotEmpty) {
        for (final entry in initialData.entries) {
          await store.writeDataValue(key, entry.key, entry.value);
        }
      }
      final nextIndex = Map<String, JsSourceRecord>.from(index)..[key] = record;
      await store.saveIndex(nextIndex);
      // 到这里磁盘全部成功，才提交内存。
      _commitIndex(nextIndex);
      _dataCache[key] = initialData == null
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(initialData);
      Log.info('JS源', '已安装 $key（$name）v$version');
      // 索引已经提交：通知上层注册表把新源加进来源列表（导入后无需重启）。
      onIndexChanged?.call();
      return key;
    } on JsSourceKeyConflict {
      // 冲突不是「安装过程出错」：此时还什么都没写，无需回滚；也不能被下面的兜底
      // catch 吞成 null —— 调用方要据此把「key 被占用、原有源保留」和「源本身
      // 装不上」分开报给用户。
      rethrow;
    } catch (error, stack) {
      Log.error('JS源', '安装失败：$error\n$stack');
      // 先把真实原因交给调用方（导入要逐条给原因），再做回滚。
      onFailure?.call(error, stack);
      // 回滚：失败时删掉可能已写的源文件，避免留下孤儿（索引里没有它）。
      if (writtenKey != null) {
        try {
          await store.removeSourceFiles(writtenKey);
        } catch (_) {
          // 回滚失败不影响返回，只记日志。
          Log.warning('JS源', '安装失败后清理残留文件时出错');
        }
      }
      return null;
    } finally {
      // 本轮安装的预算窗口收尾：不清理会让 __install__ 的预算器常驻预算表，
      // 且下一次安装会撞在上一次累计的计数上。
      _installPhaseBudgetOpen = false;
      disposeBudget('__install__');
      host.dispose();
    }
  }

  /// 把 JS 侧读回来的值转成字符串；非字符串返回 null。
  static String? _asString(Object? value) => value == null ? null : '$value';

  /// 不可序列化的值的占位标记（内部用，不出现在结果里）。
  static const Object _dropValue = Object();

  /// 把 JS 侧读回来的值转成可 JSON 序列化的 Dart 值。
  ///
  /// settings 里的 callback 项是函数，flutter_qjs 转成 _JSFunction 后 jsonEncode
  /// 会抛 "Instance of '_JSFunction'"；这类值整项丢弃、不落盘。
  static Object? _sanitizeValue(Object? value) {
    if (value == null || value is String || value is num || value is bool) {
      return value;
    }
    if (value is List) {
      final out = <Object?>[];
      for (final item in value) {
        final sanitized = _sanitizeValue(item);
        if (!identical(sanitized, _dropValue)) out.add(sanitized);
      }
      return out;
    }
    if (value is Map) {
      final out = <String, dynamic>{};
      for (final entry in value.entries) {
        final sanitized = _sanitizeValue(entry.value);
        if (!identical(sanitized, _dropValue)) out['${entry.key}'] = sanitized;
      }
      return out;
    }
    return _dropValue;
  }

  /// 把一个 settings 声明项净化；整项不可用时返回 null。
  static Map<String, dynamic>? _sanitizeSetting(Object? value) {
    final sanitized = _sanitizeValue(value);
    return sanitized is Map<String, dynamic> ? sanitized : null;
  }

  /// 安装期探测：源实例的 `settings[settingKey].callback` 是不是函数。
  ///
  /// 返回 `true` / `false`；**探测本身抛错时返回 null**（「不知道」），不冒充
  /// 「没有」——例如 `wnacg.js` 的 `settings` 是 getter，可能在安装期上下文里
  /// 抛错，把它当 false 会永久跳过本来能用的按钮。
  ///
  /// ## 为什么用字符串下标，而不是 `hasPath` 或点号路径
  ///
  /// 设置键来自不可信的外部源文件，可能含 `.`（如 `a.b`）或引号。`hasPath`
  /// 按 `.` 拆路径：`settings.a.b` 会被当成两级属性，指向根本不存在的对象；
  /// 带引号的键更会直接拼出 `SyntaxError`。这里用 [jsStringKeyLiteral] 编码成
  /// JS **双引号字符串字面量**再作下标，键内容不会改变表达式结构。
  ///
  /// ## 只取布尔，不读函数本体
  ///
  /// 表达式只返回 `typeof item.callback === "function"` 的布尔结果。把函数读到
  /// Dart 侧会得到 `_JSFunction`，既无法序列化（落盘会抛），也没有调用价值。
  ///
  /// 成本：每个 callback 项一次 eval。真实源里 callback 项通常 0–2 个（`jm`
  /// 两个），而安装本身就要建引擎并执行整个源文件，这点开销可以忽略。
  static bool? probeSettingCallback(JsEngineHost host, String settingKey) {
    try {
      final result = host.eval(
        '(() => {'
        ' const settings = globalThis.__jsSource && globalThis.__jsSource.settings;'
        ' if (!settings || typeof settings !== "object") return false;'
        ' const item = settings[${jsStringKeyLiteral(settingKey)}];'
        ' return !!item && typeof item.callback === "function";'
        ' })()',
        name: settingCallbackProbeEvalName,
      );
      // 引擎把 JS 布尔转成 Dart bool；其它形态说明表达式没按预期求值（引擎
      // 版本差异 / 被源改写了全局），按「不知道」处理，不硬猜成 true/false。
      return result is bool ? result : null;
    } catch (error) {
      Log.warning('JS源', '探测设置项「$settingKey」的 callback 失败（按未知处理）：$error');
      return null;
    }
  }

  /// 读取源的账号能力元信息（安装期，临时引擎仍在）。
  ///
  /// ## 为什么是「逐项 typeof 探测」而不是整包读回来再筛
  ///
  /// `account.loginWithWebview.checkStatus` 这类值是 JS 函数，`readPath` 整包读回
  /// 会带上 `_JSFunction`（无法序列化）；而且 `account` 可能是 `null` 或只写了
  /// 一部分字段。这里逐个路径用 `hasPath` 探测，再用 `readPath` 只取值类型的
  /// 字段（url / fields / registerWebsite），最后用 `_sanitizeValue` 兜一层。
  ///
  /// 全程吞异常：源写错 `account`（比如模板里的 `account = null`）只该导致
  /// 「这个源没有登录能力」，不该让整个源装不上。
  static JsAccountCapability? _readAccountCapability(JsEngineHost host) {
    bool has(String path) {
      try {
        return host.hasPath('__jsSource', 'account.$path');
      } catch (_) {
        return false;
      }
    }

    Object? read(String path) {
      try {
        // ⚠️ 空 path 必须单独处理：`readPath` 是直接拼 `globalThis.<global>.<path>`，
        // 传 `''` 会拼出 `globalThis.__jsSource.account.`（末尾多一个点），
        // JS 引擎报 `SyntaxError: expecting field name`，整段探测被吞成 null。
        // 这个坑曾让**所有** JS 源的账号元信息读不到（安装期吞异常后落成
        // `account = null`，运行期探测失败后回退成「有账密登录」），表现为
        // 只声明 `loginWithWebview` 的源（如 ehentai）永远不显示网页登录入口。
        return host.readPath('__jsSource',
            path.isEmpty ? 'account' : 'account.$path');
      } catch (_) {
        return null;
      }
    }

    try {
      if (read('') == null) return null;
      final rawUrl = read('loginWithWebview.url');
      final url = rawUrl is String && rawUrl.trim().isNotEmpty
          ? rawUrl.trim()
          : null;
      final rawFields = read('loginWithCookies.fields');
      final fields = rawFields is List
          ? [
              for (final f in rawFields)
                if (f is String && f.trim().isNotEmpty) f.trim(),
            ]
          : const <String>[];
      final rawRegister = read('registerWebsite');
      final registerWebsite =
          rawRegister is String && rawRegister.trim().isNotEmpty
              ? rawRegister.trim()
              : null;
      final capability = JsAccountCapability(
        hasLogin: has('login'),
        webviewUrl: url,
        hasWebviewCheckStatus: has('loginWithWebview.checkStatus'),
        hasWebviewOnLoginSuccess: has('loginWithWebview.onLoginSuccess'),
        cookieFields: fields,
        hasCookieValidate: has('loginWithCookies.validate'),
        registerWebsite: registerWebsite,
      );
      return capability.isEmpty ? null : capability;
    } catch (error) {
      Log.warning('JS源', '读取账号能力声明失败：$error');
      return null;
    }
  }

  /// 读取源声明的探索页结构（安装期，临时引擎仍在）。
  ///
  /// ## 为什么用一段 eval 只取 `{title, type}`，而不是 `readPath('explore')`
  ///
  /// `explore` 数组里每个条目都带 `load` / `loadNext` 函数。整包 `readPath` 会把
  /// 这些函数转成 `_JSFunction` 读回 Dart 侧 —— 既没有调用价值（运行期按 index
  /// 现取），又会污染索引：`jsonEncode` 遇到 `_JSFunction` 直接抛，`saveIndex`
  /// 失败会让**整个源装不上**。账号能力元信息已经踩过同一个坑。
  ///
  /// 返回 `null` 表示「结构未知」（源没有 explore、或探测本身抛错）——与空列表的
  /// 区别见 [JsSourceRecord.explorePages]。源没有 explore 时脚本返回 `null`，
  /// 这里也统一返回 `null`；`declaredCapabilities` 里有 `explore` 时，注册层会把
  /// 「null + 有 explore 能力」当作未知处理。
  static List<JsExplorePageRecord>? _readExplorePages(JsEngineHost host) {
    // ⚠️ 不能用 `hasPath('__jsSource', 'explore')` 判存在：它要求末节点是
    // `typeof === "function"`，而 `explore` 是数组。脚本自己用 `Array.isArray`
    // 判存在并返回 null，这个判断必须在 JS 侧做（读回数组就会带上 load 函数）。
    try {
      final raw =
          host.eval(buildExploreProbeScript(), name: exploreProbeEvalName);
      final pages = JsExplorePageRecord.parseProbe(raw);
      // 探到结构但一条合法页都没有（type 全不认识）→ 结构未知，不写空数组，
      // 免得把「解析不了」永久记成「没有探索页」。
      return pages.isEmpty ? null : pages;
    } catch (error) {
      Log.warning('JS源', '读取探索页声明失败（按未知处理）：$error');
      return null;
    }
  }

  /// 读取源声明的分类目录静态结构（安装期，临时引擎仍在）。
  ///
  /// 解析用 [buildCategoryProbeScript]：只取静态字段，**绝不调用动态 loader、
  /// 绝不把 load 函数读回来**（函数无法序列化，读回来会让 `saveIndex` 抛错、
  /// 整个源装不上）。
  ///
  /// 返回 `null` 表示读不到（源没有 category 或探测抛错）——调用方结合
  /// `declaredCapabilities.contains('category')` 决定写「未知」还是「明确没有」。
  static JsCategoryDeclaration? _readCategoryDeclaration(JsEngineHost host) {
    try {
      final raw = host.eval(buildCategoryProbeScript(),
          name: categoryProbeEvalName);
      final declaration = JsCategoryDeclaration.fromProbe(raw);
      if (declaration == null || !declaration.producesEntries) return null;
      return declaration;
    } catch (error) {
      Log.warning('JS源', '读取分类声明失败（按未知处理）：$error');
      return null;
    }
  }

  /// 安装期分发器：安装流程里那个临时引擎的 `dispatchMessage`。
  ///
  /// 为什么不能沿用运行期的 [_dispatch]：运行期的存储分支要求 jsKey 指向**已装好的
  /// 源**（`_dataCache` / `index`），安装期这条链路两者都还没有（`__install__` 也不在
  /// 索引里）。预算器仍复用 dispatch 的 `budgetFor`，但由 install() 的 finally 负责
  /// `disposeBudget('__install__')`，不会在预算表里留下常驻条目。
  ///
  /// 分流规则（白名单见 [_installPhaseAllowedMethods]）：
  /// - 纯计算 / 纯内存解析 / 日志 → 交给真实宿主实现，返回值与真机一致；
  /// - 存储、网络、Cookie、UI、图片、compute、未知 method → 返回 null + 记 warning。
  ///
  /// 为什么返回 null 而不是抛异常：安装期的目标是拿到 `key` 与 `declaredSettings`，
  /// 被忽略的调用最多让某个字段是 undefined（如 `deviceId` 为空，不影响元信息解析）；
  /// 抛异常则整个源装不上。宿主实现**自身**的异常（参数非法等）照常上抛，不在这里
  /// 吞掉——那是源写错了，应该在安装日志里看得见。
  static Object? _installPhaseDispatch(
    Map<dynamic, dynamic> message, {
    required String sourceKey,
  }) {
    final method = message['method'];
    if (method is! String) {
      throw ArgumentError('sendMessage 缺少 method 字段');
    }
    // 先把预算窗口打开：HostBudget 从首次 tick 起计时、不清零就跨安装累计。
    // 只在这里 reset 一次（不能每条消息都 reset，否则 20000 次上限永远撞不到）。
    if (!_installPhaseBudgetOpen) {
      _installPhaseBudgetOpen = true;
      budgetFor(sourceKey).reset();
    }

    // 白名单外一律拒绝：存储、网络、Cookie、UI、图片、compute 与任何未登记的新方法。
    // 用「不命中白名单就拒绝」而不是「不命中黑名单才拒绝」——默认放行会让将来某个
    // 带副作用的通道悄悄在安装期生效。
    if (!_installPhaseAllowedMethods.contains(method)) {
      Log.warning('JS源', '$sourceKey 安装期调用了 $method，已忽略并返回 null');
      return null;
    }
    return dispatchMessage(message, sourceKey: sourceKey);
  }

  /// 本轮安装是否已经打开过预算窗口；install() 结束（含失败）时必须复位。
  static bool _installPhaseBudgetOpen = false;

  static Object? _dispatch(Map<dynamic, dynamic> message, String jsKey) {
    if (_storageMethods.contains(message['method'])) {
      return handleStorageMessage(
        message,
        dataOf: (key) => _dataCache.putIfAbsent(key, () => <String, dynamic>{}),
        declaredSettingsOf: (key) => index[key]?.declaredSettings ?? const {},
        persist: (key, data) => persistSafely(() => _persistData(key, data)),
      );
    }
    final runtime = runtimes[jsKey];
    if (runtime == null) {
      // 正常流程不会走到这里（dispatch 只在已建引擎的源里触发，安装期那条链路走
      // _installPhaseDispatch），兜底注入一个明确报错的 evaluate，而不是让 dispatch 自己猜。
      return dispatchMessage(message, sourceKey: jsKey);
    }
    return dispatchMessage(message, sourceKey: jsKey, evaluate: runtime.host.eval);
  }

  /// .data 当不透明 JSON：先删磁盘上已不存在的键，再逐键写回，保留自定义键。
  static Future<void> _persistData(String jsKey, JsSourceData data) async {
    final store = _store;
    if (store == null) return;
    for (final key in (await store.readData(jsKey)).keys) {
      if (!data.containsKey(key)) await store.deleteDataValue(jsKey, key);
    }
    for (final entry in data.entries) {
      await store.writeDataValue(jsKey, entry.key, entry.value);
    }
  }
}

/// 安装时 key 已被占用（仅在 [JsSources.install] 传 `refuseExistingKey: true` 时抛）。
///
/// 为什么要有独立类型：本方法默认对同 key 是**静默覆盖**（手工安装＝升级语义），
/// 但备份导入必须「保留原有源」。调用方要能把「key 被占用、原有源保留」和
/// 「源本身装不上」分开报给用户，所以冲突不能混在 `null` 返回值里——那两者
/// 在调用方看来就都是「安装失败」了（88 号计划 §9.3）。
class JsSourceKeyConflict implements Exception {
  const JsSourceKeyConflict(this.key);

  /// 已经被占用的 source key。
  final String key;

  @override
  String toString() => 'JsSourceKeyConflict($key)';
}

/// 把设置键编码成 JS **双引号**字符串字面量（用于 `settings["..."]` 下标）。
///
/// 为什么不用点号路径 / `jsonEncode` 凑合：
/// - 点号路径会被引擎按 `.` 拆成多级属性，键里的点号与引号都会拼坏表达式；
/// - 键来自外部源文件，直接拼进 eval 源码等于允许源注入代码，必须完整转义。
///
/// 转义顺序不能反：先处理反斜杠，再处理引号；`U+2028` / `U+2029` 在旧版 JS
/// 里会被当成换行，一并转义。返回的字符串两侧带双引号，可直接拼进下标。
String jsStringKeyLiteral(String value) {
  final buffer = StringBuffer('"');
  for (final unit in value.codeUnits) {
    switch (unit) {
      case 0x5C: // \
        buffer.write(r'\\');
      case 0x22: // "
        buffer.write(r'\"');
      case 0x0A: // 换行
        buffer.write(r'\n');
      case 0x0D: // 回车
        buffer.write(r'\r');
      case 0x09: // 制表符
        buffer.write(r'\t');
      case 0x2028: // JS 里的行分隔符
        buffer.write(r'\u2028');
      case 0x2029:
        buffer.write(r'\u2029');
      default:
        buffer.writeCharCode(unit);
    }
  }
  buffer.write('"');
  return buffer.toString();
}

/// 正则静态提取类名：venera 的源不导出任何东西，运行时没法反射。
String? _classNameOf(String jsText) {
  final match =
      RegExp(r'class\s+(\w+)\s+extends\s+ComicSource').firstMatch(jsText);
  return match?.group(1);
}
