// 依据 venera 公开 JS API 文档（doc/js_api.md）自行实现；未复制其源码（GPL-3.0）。
//
// JS 源返回值的 Dart 模型。列表项直接复用 CustomComic：base_comic_codec.dart:27 的
// kind 分发只认内置源 + declarative + custom_ 前缀，新建 kind 会抛 ArgumentError。
// 字段一律容错（null / 数字 / 异构 Map 不抛错）。

import 'package:picakeep/network/base_comic.dart';

String _str(Object? v, [String fallback = '']) =>
    v == null ? fallback : '$v';

List<String> _strList(Object? v) =>
    v is List ? [for (final e in v) '$e'] : const <String>[];

/// 空串与 null 都视为「没有」。
String? _strOrNull(Object? v) => _str(v).isEmpty ? null : _str(v);

int? _intOrNull(Object? v) =>
    v is num ? v.toInt() : int.tryParse(_str(v).trim());

/// 取两个候选值中先出现的非空字符串（空串视为缺失）。
String _firstStr(Object? a, Object? b) =>
    _str(a).isNotEmpty ? _str(a) : _str(b);

/// `recommend` / `recommendation`：只保留 Map 项，键统一为字符串。
List<Map<String, dynamic>> _mapList(Object? v) {
  if (v is! List) return const [];
  return [
    for (final e in v)
      if (e is Map) {for (final entry in e.entries) _str(entry.key): entry.value},
  ];
}

/// JS 源的一条列表项 → 本仓的 [BaseComic]。
/// [prefixedSourceKey] 必须是 `custom_js_<源key>`（见 jsSourceKeyOf）。
BaseComic jsComicToBaseComic(Map<dynamic, dynamic> js,
    String prefixedSourceKey) => CustomComic(
      _str(js['title']),
      _firstStr(js['subTitle'], js['subtitle']),
      _str(js['cover']),
      _str(js['id']),
      _strList(js['tags']),
      _str(js['description']),
      prefixedSourceKey,
    );

/// 详情（对应 venera 的 ComicDetails）。
class JsComicDetail {
  const JsComicDetail({
    required this.id, required this.title, this.subTitle = '',
    this.cover = '', this.description = '',
    this.tags = const [], this.tagCategories = const {},
    this.chapters = const {}, this.chapterGroups = const {},
    this.maxPage, this.likesCount,
    this.commentCount, this.uploader, this.updateTime,
    this.recommendation = const [],
  });

  final String id, title, subTitle, cover, description;
  final List<String> tags;
  /// 分组标签：分组名 → 标签列表（详情原始形态，UI 分组用）。
  final Map<String, List<String>> tagCategories;
  /// 章节 id → 章节标题，保持 JS 里的顺序（分组形态已展平，见 [chapterGroups]）。
  final Map<String, String> chapters;
  /// 章节分组：组名 → 章节 id 列表（保持源里的顺序）。
  /// 空表示源没有分组（平铺章节）。
  final Map<String, List<String>> chapterGroups;
  final int? maxPage, likesCount, commentCount;
  final String? uploader, updateTime;
  final List<Map<String, dynamic>> recommendation;
}

/// 图片加载配置（对应 venera 的 ImageLoadingConfig）。
class JsImageLoadingConfig {
  const JsImageLoadingConfig({
    this.url, this.method, this.data, this.headers,
    this.onResponse, this.modifyImage, this.onLoadFailed,
  });

  /// 改写后的图片 URL；null 表示用原 URL。
  final String? url;
  final String? method;
  final Object? data;
  final Map<String, String>? headers;
  /// JS 脚本字符串（P1-1b 才执行）：响应处理与图片改写。
  final String? onResponse;
  final String? modifyImage;
  final String? onLoadFailed;
}

/// 从 JS 返回的 ImageLoadingConfig 构建 [JsImageLoadingConfig]；非 Map → null。
JsImageLoadingConfig? jsImageConfigFromMap(Object? js) {
  if (js is! Map) return null;
  final rawHeaders = js['headers'];
  final headers = <String, String>{};
  if (rawHeaders is Map) {
    rawHeaders.forEach((k, v) {
      if (v != null) headers[_str(k)] = _str(v);
    });
  }
  return JsImageLoadingConfig(
    url: _strOrNull(js['url']),
    method: _strOrNull(js['method']),
    data: js['data'],
    headers: headers.isEmpty ? null : headers,
    onResponse: _strOrNull(js['onResponse']),
    modifyImage: _strOrNull(js['modifyImage']),
    onLoadFailed: _strOrNull(js['onLoadFailed']),
  );
}

/// 从 JS 返回的 ComicDetails 构建 [JsComicDetail]。
///
/// 字段名以 doc/js_api.md 的 Types → ComicDetails 为准：
/// title / subtitle / subTitle / cover / description / tags / chapters /
/// recommend / commentCount / likesCount / uploader / updateTime / maxPage 等。
JsComicDetail jsDetailFromMap(Map<dynamic, dynamic> js, {String? fallbackId}) {
  final tagCategories = <String, List<String>>{};
  final tags = <String>[];
  final rawTags = js['tags'];
  if (rawTags is Map) {
    rawTags.forEach((k, v) {
      final group = _strList(v);
      if (group.isEmpty) return;
      tagCategories[_str(k)] = group;
      tags.addAll(group);
    });
  } else {
    tags.addAll(_strList(rawTags));
  }

  // venera 的 chapters 有两种形态：
  //   1) 平铺：{ chapterId: chapterTitle }
  //   2) 分组：{ 组名: { chapterId: chapterTitle } }
  // 实测 manhuagui 用分组形态（单话 / 单行本 / 番外篇）。
  // 必须展平成 chapterId→title，否则会把组名当成章节 id，
  // 导致 chapterImages(组名) 永远返回空、阅读器打不开。
  final chapters = <String, String>{};
  final chapterGroups = <String, List<String>>{};
  final rawChapters = js['chapters'];
  if (rawChapters is Map) {
    for (final entry in rawChapters.entries) {
      final outerKey = _str(entry.key);
      final value = entry.value;
      if (value is Map) {
        final ids = <String>[];
        for (final sub in value.entries) {
          final id = _str(sub.key);
          chapters[id] = _str(sub.value);
          ids.add(id);
        }
        if (ids.isNotEmpty) chapterGroups[outerKey] = ids;
      } else if (value != null) {
        chapters[outerKey] = _str(value);
      }
    }
  }

  return JsComicDetail(
    id: _firstStr(js['id'], fallbackId),
    title: _str(js['title']), cover: _str(js['cover']),
    subTitle: _firstStr(js['subtitle'], js['subTitle']),
    description: _str(js['description']),
    tags: tags,
    tagCategories: tagCategories,
    chapters: chapters,
    chapterGroups: chapterGroups,
    maxPage: _intOrNull(js['maxPage']),
    likesCount: _intOrNull(js['likesCount']),
    commentCount: _intOrNull(js['commentCount']),
    uploader: _strOrNull(js['uploader']), updateTime: _strOrNull(js['updateTime']),
    recommendation: _mapList(js['recommend'] ?? js['recommendation']),
  );
}

/// 把 venera 的「隐藏链接」标记从章节标题里剥掉，只留下方括号内的显示文本。
///
/// 源的章节值可能是 `第1话[点击跳转](https://...?onClick)` 这种 Markdown 片段：
/// 方括号里是**显示文本**，括号里是**跳转地址**外加 `onClick` 标记。原样显示
/// 会把整条 URL 塞进章节格子（实测能占满一行并被省略号截断，用户看到的是
/// 一串看不懂的地址）。
///
/// 只处理成对形式 `[文本](地址)`；格式不完整时原样返回，绝不吞内容。
///
/// 为什么放在模型层而不是各页面各写一份：详情页的章节格子、下载队列里落库的
/// 章节名、阅读器里的章节标题用的是同一批 `chapters` 值，剥法一旦分叉，用户会
/// 在三个地方看到三种标题。
String stripJsHiddenLinks(String raw) {
  if (!raw.contains('](') || !raw.contains('[')) return raw.trim();
  final buffer = StringBuffer();
  var index = 0;
  while (index < raw.length) {
    final open = raw.indexOf('[', index);
    if (open < 0) {
      buffer.write(raw.substring(index));
      break;
    }
    final close = raw.indexOf('](', open);
    if (close < 0) {
      buffer.write(raw.substring(index));
      break;
    }
    final end = raw.indexOf(')', close);
    if (end < 0) {
      buffer.write(raw.substring(index));
      break;
    }
    buffer
      ..write(raw.substring(index, open))
      ..write(raw.substring(open + 1, close));
    index = end + 1;
  }
  return buffer.toString().trim();
}

/// 章节在**下载 / 阅读列表**里的显示名：剥掉隐藏链接，仍为空时退回序号。
///
/// 为什么空标题不用「未命名章节」：同一本书里所有空标题章节会看起来完全一样，
/// 用户无法区分要下/读哪一个；用序号命名至少可以「点第几个」。
/// [oneBasedIndex] 是章节在 `chapters` 里的 1-based 序号。
String jsChapterDisplayName(String raw, int oneBasedIndex) {
  final text = stripJsHiddenLinks(raw);
  return text.isEmpty ? '第 $oneBasedIndex 话' : text;
}

/// 源声明的账号能力（对应 venera 的 `account` 对象）。
///
/// ## 为什么只存「元信息」
///
/// `account` 里的 `checkStatus` / `onLoginSuccess` / `validate` 都是 **JS 函数**，
/// flutter_qjs 把它们转成 `_JSFunction` 后无法 JSON 序列化 —— 塞进安装索引会让
/// `saveIndex` 直接抛错、整个源装不上。所以这里只留「有没有这个能力 + 结构性
/// 数据（URL、字段名）」，函数本体一律在运行期按固定路径用 `callPath` 调回源里。
///
/// 登录方式可以同时存在（如 ehentai 既有 `loginWithWebview` 也有
/// `loginWithCookies`），也可以只有一种（nhentai 只有网页登录）。
class JsAccountCapability {
  const JsAccountCapability({
    this.hasLogin = false,
    this.webviewUrl,
    this.hasWebviewCheckStatus = false,
    this.hasWebviewOnLoginSuccess = false,
    this.cookieFields = const <String>[],
    this.hasCookieValidate = false,
    this.registerWebsite,
    this.observed = true,
  }) : _unknown = false;

  /// 源声明了 `account.login(username, password)`（账密登录）。
  final bool hasLogin;

  /// 这份能力是**读源实际声明**得到的（true），还是探测失败时由调用方按老行为
  /// 推断出来的（false，见 [maybe]）。
  ///
  /// 为什么必须区分：登录页要判断「账密表单和网页登录入口各该不该显示」，而这
  /// 件事只有源自己的 `account` 对象说了算。老版本装的源索引里没有安装期登记的
  /// 账号元信息，调用方过去只能猜「有账密登录」，于是只声明网页登录的源也会弹出
  /// 账密表单。现在改走运行期探测把真实声明补上，但探测会失败（引擎起不来 /
  /// 源初始化抛错），那时必须能区分「探测说没有」与「根本不知道」——否则一次
  /// 探测失败就会把老源的账密入口也一起藏掉，比原来的问题更糟。
  ///
  /// 只在**选择登录入口**时用它（`AccountConfig.supportsPasswordLogin` /
  /// `webviewLoginUrl` / `onLogin` 的推断）。账号页的副标题只说「网页登录」这类
  /// 不需要判真假的话，不依赖它。
  final bool observed;

  /// 探测失败时的**保守估计**（[observed] == false）——只有这种构造方式会造出
  /// `observed == false` 的实例。
  ///
  /// 取值优先照顾「入口能点」：老版本行为就是账密表单，所以一律当作有账密登录，
  /// 这样一次探测失败不会把老源的登录入口整个藏掉；用户填完点提交会得到明确原因
  /// （「该源不支持账号密码登录，请改用网页登录」），而不是根本找不到入口。
  ///
  /// 为什么不猜网页登录 URL：URL 只有源自己说了算，猜不出来；空 URL 开网页只会
  /// 白屏，比不给入口更糟。
  ///
  /// [declaresAccount] 取 `JsSourceRecord.declaredCapabilities` 里有没有
  /// `account`。目前它只用于日志与将来扩展；保留参数是为了让「该源到底有没有
  /// 账号对象」这一已知事实不被丢掉。
  factory JsAccountCapability.maybe({required bool declaresAccount}) =>
      JsAccountCapability(hasLogin: declaresAccount, observed: false);

  /// 「完全未知」——**探测还没跑过 or 探测彻底失败**，连「有没有 account 对象」
  /// 都不知道。
  ///
  /// 与 [maybe] 的区别：`maybe` 至少知道源有没有声明 `account`（`declaresAccount`
  /// 来自索引里的能力位），所以能猜「大概有账密登录」；本构造连这个都不知道
  /// （索引里连 `capabilities` 都没有），此时**任何登录入口都不该显示**——给一个
  /// 猜出来的入口，用户点进去大概率撞「该源不支持此登录方式」。
  const JsAccountCapability.unknown()
      : hasLogin = false,
        webviewUrl = null,
        hasWebviewCheckStatus = false,
        hasWebviewOnLoginSuccess = false,
        cookieFields = const <String>[],
        hasCookieValidate = false,
        registerWebsite = null,
        observed = false,
        _unknown = true;

  /// 「已登录但拿不到账号资料」——网页登录成功后 CookieJar 里有凭据，但源没有
  /// 实现能读账号信息的入口，拿不到昵称/头像这类展示数据。
  ///
  /// ## 为什么 `hasLogin` 是 false、`isEmpty` 也是 true
  ///
  /// 本类描述的始终是**「源声明了哪些登录方式」**，不是「当前登没登录」。
  /// 源登录成功与否由 `ComicSource.isLoggedIn`（看 `data['token']` / 源侧
  /// `isLogged()`）判定，两者不要混。
  ///
  /// 所以这里表达的是：**源的声明里没有任何可用的登录方式**（`isEmpty == true`），
  /// 但能力是**真的探过**的（`observed == true`，而不是 `unknown` 那种「不知道」）。
  /// 账号页据此显示「已登录 + 退出登录」，同时不画「去登录」入口。
  const JsAccountCapability.loggedInWithoutProfile()
      : hasLogin = false,
        webviewUrl = null,
        hasWebviewCheckStatus = false,
        hasWebviewOnLoginSuccess = false,
        cookieFields = const <String>[],
        hasCookieValidate = false,
        registerWebsite = null,
        observed = true,
        _unknown = false;

  /// 是否是 [JsAccountCapability.unknown] 造出来的「什么都不知道」实例。
  bool get isUnknown => _unknown;

  final bool _unknown;

  /// 有没有可展示的账号资料（昵称/头像）。网页登录后源可能不实现 `account.info`，
  /// 此时只有「已登录」这一个事实，没有资料可画。
  bool get hasProfile =>
      observed && (hasLogin || (webviewUrl ?? '').isNotEmpty || cookieFields.isNotEmpty);

  /// 源声明了 `account.loginWithWebview` 时的登录页 URL。
  ///
  /// 为空表示「声明了该能力但没写 url」——调用方应视作不可用，而不是拿空串去开网页。
  final String? webviewUrl;

  /// 是否声明了 `account.loginWithWebview.checkStatus`（判断当前网页是否已登录成功）。
  final bool hasWebviewCheckStatus;

  /// 是否声明了 `account.loginWithWebview.onLoginSuccess`（登录成功后的登录后处理，
  /// 例如 ehentai 把论坛 cookie 复制到 exhentai 域）。
  final bool hasWebviewOnLoginSuccess;

  /// `account.loginWithCookies.fields` 的字段名列表（如 EH 的四个 cookie 名）。
  ///
  /// 仅供将来做「粘贴 cookie 登录」与管理界面展示；本轮不实现该登录方式。
  final List<String> cookieFields;

  /// 是否声明了 `account.loginWithCookies.validate`。
  final bool hasCookieValidate;

  /// `account.registerWebsite`：注册页 URL，登录页据此显示「去注册」入口。
  final String? registerWebsite;

  /// 是否至少有一种可用的登录方式（账密 / 网页）。
  bool get supportsLogin =>
      hasLogin || (webviewUrl != null && webviewUrl!.isNotEmpty);

  /// 是否有 cookie 登录声明（`fields` 或 `validate` 任一存在）。
  bool get hasCookies => cookieFields.isNotEmpty || hasCookieValidate;

  bool get isEmpty =>
      !hasLogin && webviewUrl == null && !hasCookies && registerWebsite == null;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'hasLogin': hasLogin,
        if (webviewUrl != null) 'webviewUrl': webviewUrl,
        if (hasWebviewCheckStatus) 'hasWebviewCheckStatus': true,
        if (hasWebviewOnLoginSuccess) 'hasWebviewOnLoginSuccess': true,
        if (cookieFields.isNotEmpty) 'cookieFields': cookieFields,
        if (hasCookieValidate) 'hasCookieValidate': true,
        if (registerWebsite != null) 'registerWebsite': registerWebsite,
      };

  /// 从容错解析：索引里这条缺失或损坏时返回 null（调用方当作「源没声明账号能力」）。
  static JsAccountCapability? tryParse(Object? raw) {
    if (raw is! Map) return null;
    String? text(Object? value) {
      final s = value == null ? '' : '$value'.trim();
      return s.isEmpty ? null : s;
    }

    final fields = raw['cookieFields'];
    return JsAccountCapability(
      hasLogin: raw['hasLogin'] == true,
      webviewUrl: text(raw['webviewUrl']),
      hasWebviewCheckStatus: raw['hasWebviewCheckStatus'] == true,
      hasWebviewOnLoginSuccess: raw['hasWebviewOnLoginSuccess'] == true,
      cookieFields: fields is List ? [for (final f in fields) '$f'] : const [],
      hasCookieValidate: raw['hasCookieValidate'] == true,
      registerWebsite: text(raw['registerWebsite']),
    );
  }
}
