/// 在线源失败的**统一中文呈现**：分类、文案、行动集合、诊断入口。
///
/// ## 职责边界
///
/// - 本模块属于 `foundation/`，只做纯数据转换：`Res` / `ExploreError` → 可展示模型。
/// - **不 import Flutter、pages、组件**：UI 如何渲染由调用方决定；网络层只负责
///   在拿到响应时写入中文 hint 常量（见 [OnlineSourceErrorHints]），不反向依赖这里。
/// - 不修改 `Res` / `ResErrorCode` 公共契约；请求层已判定的结构化信息（`errorCode` /
///   `statusCode`）原样透传，只在缺失时按规则兜底。
///
/// ## 判定顺序（不得改动，否则行动按钮会错位）
///
/// hint 常量 → 401 → 403 → 404（按上下文档位）→ 429 → 400/422 → 5xx →
/// `ResErrorCode` → 兜底。状态码优先于错误码是**有意设计**：探索层
/// `exploreErrorFromRes` 对 404/429 会先给出 `network` 码，若改成纯 code 判断，
/// 404 会被当成网络错误、429 会被当成网络错误。
library;

import 'package:picakeep/foundation/explore/explore_models.dart';
import 'package:picakeep/network/res.dart';

import 'online_source_error_hints.dart';

/// 失败的分类。分类决定文案、行动集合与诊断 URL。
enum OnlineSourceErrorKind {
  /// 详情/阅读场景的 404：作品不存在或已删除。
  notFound,

  /// 列表/接口场景的 404/405：路由失效、应用过旧。
  endpointInvalid,

  /// 401：凭据缺失或站点明确判定未登录。
  loginRequired,

  /// 403：权限限制 / Cloudflare 拦截 / 代理节点问题（**不**断言登录失效）。
  accessDenied,

  /// 403 且站点明确要求使用新 API：旧接口已下线。
  endpointUpgraded,

  /// 429：被限流。
  rateLimited,

  /// 400/422：请求参数被站点拒绝。
  badRequest,

  /// 响应到达但不是目标页（年龄门 / 挑战页 / 站点改版）。
  pageMismatch,

  /// 连接、超时、DNS、5xx 等传输层失败。
  network,

  /// 探索续页句柄过期（列表页应「从头刷新」，不是结构错误）。
  continuationExpired,

  /// 无法归类的兜底。
  unknown,
}

/// `pageMismatch` 的细分。状态码相同（通常是 200），只有网络层的 hint 能区分。
enum OnlineSourceErrorVariant {
  none,
  ageGate,
  challenge,
  structureChanged,
}

/// 用户可执行的下一步。
enum OnlineSourceErrorAction {
  retry,
  login,
  openWebDiagnostics,
  copyDiagnostics,
}

/// 失败发生的场景，影响 404 的分类与诊断 URL 的选择。
enum OnlineSourceErrorContext { detail, reader, list, api }

/// 阅读数据加载失败的轻量异常：把请求层的结构化信息带到阅读器 UI。
///
/// 阅读器的 `ReadingData.loadEpNetwork` 以异常表达失败，若直接抛
/// `Exception(errorMessage)`，`errorCode` / `statusCode` 会在这一跳丢失，
/// 阅读页只能把原始串（可能是英文）直接显示出来。本类 additive，不改变
/// `ReadingData` 既有接口；调用方 catch 后用 [describeOnlineSourceError] 映射成
/// 中文标题/正文，原始串只进诊断详情与日志。
class OnlineComicLoadException implements Exception {
  const OnlineComicLoadException({
    required this.message,
    this.errorCode,
    this.statusCode,
  });

  /// 请求层返回的原始错误文案（可能是英文异常，只进诊断详情）。
  final String message;

  final ResErrorCode? errorCode;
  final int? statusCode;

  @override
  String toString() => message;
}

/// 一次失败的完整呈现。
class OnlineSourceError {
  const OnlineSourceError({
    required this.kind,
    required this.variant,
    required this.title,
    required this.message,
    required this.detail,
    required this.actions,
    required this.sourceKey,
    this.diagnosticUrl,
    this.statusCode,
    this.itemId,
  });

  final OnlineSourceErrorKind kind;
  final OnlineSourceErrorVariant variant;

  /// 中文标题（只说明「哪里不对」）。
  final String title;

  /// 中文正文（发生了什么 + 下一步做什么）。**不得**含英文异常栈。
  final String message;

  /// 诊断详情：原始错误、HTTP 状态、来源、作品 ID、诊断地址。
  /// 默认折叠展示，原始英文只出现在这里。
  final String detail;

  /// 建议的行动集合（已按源能力过滤：未登记诊断能力时不含 [openWebDiagnostics]）。
  final Set<OnlineSourceErrorAction> actions;

  /// 诊断网页地址；`null` 表示该源/该场景没有诊断入口。
  final String? diagnosticUrl;

  final int? statusCode;
  final String sourceKey;
  final String? itemId;

  /// 复制诊断按钮使用的整段文本（标题 + 正文 + 详情）。
  String get diagnosticText => '【$title】\n$message\n\n$detail';

  @override
  String toString() => 'OnlineSourceError(${kind.name}, $sourceKey, '
      'status: $statusCode, actions: ${actions.map((a) => a.name).join(',')})';
}

/// 把详情页/阅读页/接口调用拿到的失败转成中文呈现。
OnlineSourceError describeOnlineSourceError({
  required String sourceKey,
  required OnlineSourceErrorContext context,
  required String rawMessage,
  ResErrorCode? errorCode,
  int? statusCode,
  String? itemId,
}) {
  final raw = rawMessage.trim();
  final hint = _hintOf(raw);
  late final OnlineSourceErrorKind kind;
  late final OnlineSourceErrorVariant variant;
  if (hint != null) {
    kind = hint.kind;
    variant = hint.variant;
  } else if (statusCode == 401 || errorCode == ResErrorCode.loginRequired) {
    kind = OnlineSourceErrorKind.loginRequired;
    variant = OnlineSourceErrorVariant.none;
  } else if (statusCode == 403) {
    kind = OnlineSourceErrorKind.accessDenied;
    variant = OnlineSourceErrorVariant.none;
  } else if (statusCode == 404) {
    kind = context == OnlineSourceErrorContext.detail ||
            context == OnlineSourceErrorContext.reader
        ? OnlineSourceErrorKind.notFound
        : OnlineSourceErrorKind.endpointInvalid;
    variant = OnlineSourceErrorVariant.none;
  } else if (statusCode == 429) {
    kind = OnlineSourceErrorKind.rateLimited;
    variant = OnlineSourceErrorVariant.none;
  } else if (statusCode == 400 || statusCode == 422) {
    kind = OnlineSourceErrorKind.badRequest;
    variant = OnlineSourceErrorVariant.none;
  } else if (errorCode == ResErrorCode.accessDenied) {
    kind = OnlineSourceErrorKind.accessDenied;
    variant = OnlineSourceErrorVariant.none;
  } else if (errorCode == ResErrorCode.parse) {
    kind = OnlineSourceErrorKind.pageMismatch;
    variant = OnlineSourceErrorVariant.none;
  } else if (errorCode == ResErrorCode.invalidArgument) {
    kind = OnlineSourceErrorKind.badRequest;
    variant = OnlineSourceErrorVariant.none;
  } else if (errorCode == ResErrorCode.unsupported) {
    kind = OnlineSourceErrorKind.endpointInvalid;
    variant = OnlineSourceErrorVariant.none;
  } else if (errorCode == ResErrorCode.network ||
      (statusCode != null && statusCode >= 500) ||
      (errorCode == null && statusCode == null)) {
    kind = OnlineSourceErrorKind.network;
    variant = OnlineSourceErrorVariant.none;
  } else {
    kind = OnlineSourceErrorKind.unknown;
    variant = OnlineSourceErrorVariant.none;
  }
  return _assemble(
    sourceKey: sourceKey,
    context: context,
    kind: kind,
    variant: variant,
    rawMessage: raw,
    statusCode: statusCode,
    itemId: itemId,
    errorCode: errorCode,
  );
}

/// 探索层用：`ExploreError` 已带 code/statusCode/message，转成同一呈现。
///
/// 只服务列表/结果页上下文，因此 404 一律 `endpointInvalid`（不会出现 `notFound`）。
/// 顺序与 [describeOnlineSourceError] 一致：状态码优先，再判 `ExploreErrorCode`；
/// `expiredContinuation` 必须映射成「续页已过期」，不得被当作结构错误。
OnlineSourceError onlineSourceErrorFromExplore({
  required String sourceKey,
  required ExploreError error,
  required OnlineSourceErrorContext context,
  String? itemId,
}) {
  final raw = error.message.trim();
  final hint = _hintOf(raw);
  late final OnlineSourceErrorKind kind;
  late final OnlineSourceErrorVariant variant;
  if (hint != null) {
    kind = hint.kind;
    variant = hint.variant;
  } else if (error.statusCode == 401) {
    kind = OnlineSourceErrorKind.loginRequired;
    variant = OnlineSourceErrorVariant.none;
  } else if (error.statusCode == 403) {
    kind = OnlineSourceErrorKind.accessDenied;
    variant = OnlineSourceErrorVariant.none;
  } else if (error.statusCode == 404) {
    kind = OnlineSourceErrorKind.endpointInvalid;
    variant = OnlineSourceErrorVariant.none;
  } else if (error.statusCode == 429) {
    kind = OnlineSourceErrorKind.rateLimited;
    variant = OnlineSourceErrorVariant.none;
  } else if (error.statusCode == 400 || error.statusCode == 422) {
    kind = OnlineSourceErrorKind.badRequest;
    variant = OnlineSourceErrorVariant.none;
  } else if (error.statusCode != null && error.statusCode! >= 500) {
    kind = OnlineSourceErrorKind.network;
    variant = OnlineSourceErrorVariant.none;
  } else {
    switch (error.code) {
      case ExploreErrorCode.loginRequired:
        kind = OnlineSourceErrorKind.loginRequired;
      case ExploreErrorCode.accessDenied:
        kind = OnlineSourceErrorKind.accessDenied;
      case ExploreErrorCode.parse:
        kind = OnlineSourceErrorKind.pageMismatch;
      case ExploreErrorCode.invalidArgument:
        kind = OnlineSourceErrorKind.badRequest;
      case ExploreErrorCode.unsupported:
        kind = OnlineSourceErrorKind.endpointInvalid;
      case ExploreErrorCode.network:
        kind = OnlineSourceErrorKind.network;
      case ExploreErrorCode.expiredContinuation:
        kind = OnlineSourceErrorKind.continuationExpired;
    }
    variant = OnlineSourceErrorVariant.none;
  }
  final presentation = _assemble(
    sourceKey: sourceKey,
    context: context,
    kind: kind,
    variant: variant,
    rawMessage: raw,
    statusCode: error.statusCode,
    itemId: itemId,
  );
  // §7.1 #8 口径（G4 复审裁定）：列表/分页的 network 失败应能打开站点首页 /
  // API 文档做诊断；详情页 network 仍不给「网页排查」（T2 裁定）。行动集合是
  // UI 的唯一行动来源，因此在这里补齐，而不是让各入口各自判断 URL。
  if (presentation.kind == OnlineSourceErrorKind.network &&
      presentation.diagnosticUrl != null) {
    return _withWebDiagnostics(presentation);
  }
  return presentation;
}

/// 给已经确认可诊断的呈现补「网页排查」行动（复制其余字段，不改其它语义）。
OnlineSourceError _withWebDiagnostics(OnlineSourceError error) {
  return OnlineSourceError(
    kind: error.kind,
    variant: error.variant,
    title: error.title,
    message: error.message,
    detail: error.detail,
    actions: {...error.actions, OnlineSourceErrorAction.openWebDiagnostics},
    diagnosticUrl: error.diagnosticUrl,
    statusCode: error.statusCode,
    sourceKey: error.sourceKey,
    itemId: error.itemId,
  );
}

/// 诊断 URL 能力表。返回 `null` = 该源/该场景没有诊断入口（调用方不显示按钮）。
///
/// 登记口径：只登记**有稳定公开网页**的源。域名会漂移（JM，见 30 号计划）或
/// 没有稳定公开网页（Picacg / Komiic）的源一律返回 `null`，UI 行为与改动前一致。
/// - nhentai：详情/阅读 → 作品页；列表/接口 → API 文档或站点首页。
/// - pixiv：详情/阅读 → `https://www.pixiv.net/artworks/{id}`；列表/接口 → 站点首页。
/// - ehentai：详情/阅读 → 作品完整链接（详情页 `id` 就是 `…/g/{id}/{token}/`，
///   裸 gid 没有 token 不能拼出稳定网页）；列表/接口 → 站点首页。
String? onlineSourceDiagnosticUrl({
  required String sourceKey,
  required OnlineSourceErrorContext context,
  required OnlineSourceErrorKind kind,
  String? itemId,
}) {
  switch (sourceKey) {
    case 'nhentai':
      switch (context) {
        case OnlineSourceErrorContext.detail:
        case OnlineSourceErrorContext.reader:
          final id = itemId?.trim() ?? '';
          if (id.isEmpty) return null;
          return switch (kind) {
            OnlineSourceErrorKind.notFound ||
            OnlineSourceErrorKind.accessDenied ||
            OnlineSourceErrorKind.pageMismatch =>
              'https://nhentai.net/g/$id/',
            _ => null,
          };
        case OnlineSourceErrorContext.list:
        case OnlineSourceErrorContext.api:
          return switch (kind) {
            OnlineSourceErrorKind.endpointInvalid ||
            OnlineSourceErrorKind.endpointUpgraded ||
            OnlineSourceErrorKind.pageMismatch =>
              'https://nhentai.net/api/v2/docs',
            _ => 'https://nhentai.net/',
          };
      }
    case 'pixiv':
      switch (context) {
        case OnlineSourceErrorContext.detail:
        case OnlineSourceErrorContext.reader:
          final id = itemId?.trim() ?? '';
          if (id.isEmpty) return null;
          return switch (kind) {
            OnlineSourceErrorKind.notFound ||
            OnlineSourceErrorKind.accessDenied ||
            OnlineSourceErrorKind.pageMismatch =>
              'https://www.pixiv.net/artworks/$id',
            _ => null,
          };
        case OnlineSourceErrorContext.list:
        case OnlineSourceErrorContext.api:
          return 'https://www.pixiv.net/';
      }
    case 'ehentai':
      switch (context) {
        case OnlineSourceErrorContext.detail:
        case OnlineSourceErrorContext.reader:
          return switch (kind) {
            OnlineSourceErrorKind.notFound ||
            OnlineSourceErrorKind.accessDenied ||
            OnlineSourceErrorKind.pageMismatch =>
              _ehGalleryWebUrl(itemId),
            _ => null,
          };
        case OnlineSourceErrorContext.list:
        case OnlineSourceErrorContext.api:
          return 'https://e-hentai.org/';
      }
    default:
      return null;
  }
}

/// e-hentai 作品网页：只接受详情页传入的完整画廊链接（含 token）。
///
/// 裸 gid 拼 `https://e-hentai.org/g/{id}/` 没有 token，不能保证打开的是该作品，
/// 因此宁可不给按钮也不给错链接（URL 能力表是唯一来源，UI 不得自行拼接）。
String? _ehGalleryWebUrl(String? itemId) {
  final raw = itemId?.trim() ?? '';
  if (raw.isEmpty) return null;
  final uri = Uri.tryParse(raw);
  if (uri == null || !uri.hasScheme) return null;
  final host = uri.host.toLowerCase();
  if (host != 'e-hentai.org' && host != 'exhentai.org') return null;
  final segments = uri.pathSegments;
  if (segments.length < 3 || segments.first != 'g') return null;
  return raw;
}

/// 该源是否具备「网页排查」能力（nhentai / pixiv / ehentai）。
///
/// 未登记的源（jm / picacg / komiic）保持 `false`：探索列表不换文案、不加按钮，
/// 详情错误页也不出现「网页排查」——这是 P1-4 的防回归契约。
bool hasOnlineSourceDiagnostics(String sourceKey) =>
    sourceKey == 'nhentai' || sourceKey == 'pixiv' || sourceKey == 'ehentai';

// ============================================================
// 内部实现
// ============================================================

({OnlineSourceErrorKind kind, OnlineSourceErrorVariant variant})? _hintOf(
  String raw,
) {
  switch (raw) {
    case OnlineSourceErrorHints.nhentaiAgeGate:
      return (
        kind: OnlineSourceErrorKind.pageMismatch,
        variant: OnlineSourceErrorVariant.ageGate,
      );
    case OnlineSourceErrorHints.nhentaiChallenge:
      return (
        kind: OnlineSourceErrorKind.pageMismatch,
        variant: OnlineSourceErrorVariant.challenge,
      );
    case OnlineSourceErrorHints.nhentaiStructureChanged:
      return (
        kind: OnlineSourceErrorKind.pageMismatch,
        variant: OnlineSourceErrorVariant.structureChanged,
      );
    case OnlineSourceErrorHints.nhentaiLegacyEndpoint:
      return (
        kind: OnlineSourceErrorKind.endpointUpgraded,
        variant: OnlineSourceErrorVariant.none,
      );
  }
  return null;
}

OnlineSourceError _assemble({
  required String sourceKey,
  required OnlineSourceErrorContext context,
  required OnlineSourceErrorKind kind,
  required OnlineSourceErrorVariant variant,
  required String rawMessage,
  int? statusCode,
  String? itemId,
  ResErrorCode? errorCode,
}) {
  final copy = _copyFor(kind, variant);
  final diagnosticUrl = onlineSourceDiagnosticUrl(
    sourceKey: sourceKey,
    context: context,
    kind: kind,
    itemId: itemId,
  );
  final actions = Set<OnlineSourceErrorAction>.of(copy.actions);
  // 能力表没有诊断入口的源/场景，不保留「网页排查」行动：UI 只按行动集合渲染，
  // 这里过滤比让 UI 再判一次更不容易漏。
  if (diagnosticUrl == null) {
    actions.remove(OnlineSourceErrorAction.openWebDiagnostics);
  }
  final message = _mainMessage(kind, rawMessage, copy.message);
  return OnlineSourceError(
    kind: kind,
    variant: variant,
    title: copy.title,
    message: message,
    detail: _buildDetail(
      rawMessage: rawMessage,
      sourceKey: sourceKey,
      statusCode: statusCode,
      itemId: itemId,
      diagnosticUrl: diagnosticUrl,
      errorCode: errorCode,
    ),
    actions: actions,
    diagnosticUrl: diagnosticUrl,
    statusCode: statusCode,
    sourceKey: sourceKey,
    itemId: itemId,
  );
}

/// `network`/`unknown` 的正文：原始文案本身足够中文时直接复用（NH/Komiic 已中文化），
/// 否则统一用通用中文句，原始值只进诊断详情，避免英文栈裸奔到主文案。
String _mainMessage(
  OnlineSourceErrorKind kind,
  String rawMessage,
  String fallback,
) {
  final raw = rawMessage.trim();
  if (kind != OnlineSourceErrorKind.network &&
      kind != OnlineSourceErrorKind.unknown) {
    return fallback;
  }
  if (raw.isNotEmpty && _looksChinese(raw)) return raw;
  return fallback;
}

bool _looksChinese(String text) {
  var cjk = 0;
  var meaningful = 0;
  for (final rune in text.runes) {
    if (rune <= 0x20) continue;
    final isCjk = (rune >= 0x4E00 && rune <= 0x9FFF) ||
        (rune >= 0x3400 && rune <= 0x4DBF) ||
        (rune >= 0x3000 && rune <= 0x303F) ||
        (rune >= 0xFF00 && rune <= 0xFFEF);
    final isAsciiWord = (rune >= 0x30 && rune <= 0x39) ||
        (rune >= 0x41 && rune <= 0x5A) ||
        (rune >= 0x61 && rune <= 0x7A);
    if (isCjk) {
      cjk++;
      meaningful++;
    } else if (isAsciiWord) {
      meaningful++;
    }
    // 其他标点/符号不计入分母：否则「连接失败：…」会被英文标点拉低占比。
  }
  if (meaningful == 0) return false;
  return cjk * 10 >= meaningful * 3;
}

String _buildDetail({
  required String rawMessage,
  required String sourceKey,
  required int? statusCode,
  required String? itemId,
  required String? diagnosticUrl,
  ResErrorCode? errorCode,
}) {
  final id = itemId?.trim() ?? '';
  return [
    '原始错误：${rawMessage.isEmpty ? '（无）' : rawMessage}',
    '错误类型：${errorCode?.name ?? '未提供'}',
    'HTTP 状态：${statusCode?.toString() ?? '未知'}',
    '来源：$sourceKey',
    if (id.isNotEmpty) '作品：$id',
    '诊断地址：${diagnosticUrl ?? '无'}',
  ].join('\n');
}

/// 中文文案表（计划 64 §4.1）。措辞可微调，但语义与行动不得缩水。
({String title, String message, Set<OnlineSourceErrorAction> actions}) _copyFor(
  OnlineSourceErrorKind kind,
  OnlineSourceErrorVariant variant,
) {
  const retry = OnlineSourceErrorAction.retry;
  const login = OnlineSourceErrorAction.login;
  const web = OnlineSourceErrorAction.openWebDiagnostics;
  const copy = OnlineSourceErrorAction.copyDiagnostics;
  if (kind == OnlineSourceErrorKind.pageMismatch) {
    return switch (variant) {
      OnlineSourceErrorVariant.ageGate => (
          title: '需要年龄确认',
          message: '站点返回的是年龄确认页（18+），应用拿到的是确认页而不是作品页。'
              '可打开网页排查确认站点状态；重新登录可能刷新凭据。',
          actions: const {retry, web, login, copy},
        ),
      OnlineSourceErrorVariant.challenge => (
          title: '站点验证页',
          message: '站点返回了 Cloudflare 人机验证页。请更换代理节点或稍后重试；'
              '可在网页排查里查看验证页状态。',
          actions: const {retry, web, copy},
        ),
      OnlineSourceErrorVariant.structureChanged => (
          title: '页面结构无法识别',
          message: '站点返回的页面不是作品页（可能已改版）。请更新应用；'
              '可打开网页确认，或复制诊断信息反馈。',
          actions: const {retry, web, copy},
        ),
      OnlineSourceErrorVariant.none => (
          title: '页面结构无法识别',
          message: '站点返回的内容无法解析（可能已改版）。请更新应用或稍后重试；'
              '可复制诊断信息反馈。',
          actions: const {retry, web, copy},
        ),
    };
  }
  return switch (kind) {
    OnlineSourceErrorKind.notFound => (
        title: '作品不存在',
        message: '该作品可能已被删除或下架（HTTP 404）。'
            '可返回列表换一本，或打开网页确认作品页状态。',
        actions: const {retry, web, copy},
      ),
    OnlineSourceErrorKind.endpointInvalid => (
        title: '接口不可用',
        message: '接口地址已失效，常见于站点升级或应用版本过旧（HTTP 404/405）。'
            '请更新应用后重试，或打开接口文档确认。',
        actions: const {retry, web, copy},
      ),
    OnlineSourceErrorKind.loginRequired => (
        title: '需要登录',
        message: '登录态已失效或尚未登录（HTTP 401）。请重新登录后再打开。',
        actions: const {login, retry, copy},
      ),
    OnlineSourceErrorKind.accessDenied => (
        title: '访问被拒绝',
        message: '站点拒绝了这次请求（HTTP 403）。'
            '可能是权限限制、Cloudflare 拦截或代理节点问题；可更换节点或稍后重试。',
        actions: const {retry, web, copy},
      ),
    OnlineSourceErrorKind.endpointUpgraded => (
        title: '接口已升级',
        message: '站点已下线旧接口（HTTP 403，要求使用新 API）。'
            '请更新应用；可打开接口文档查看现状。',
        actions: const {web, copy},
      ),
    OnlineSourceErrorKind.rateLimited => (
        title: '请求过于频繁',
        message: '站点正在限流（HTTP 429）。请稍等一段时间再试；'
            '频繁切换节点也可能触发限流。',
        actions: const {retry, copy},
      ),
    OnlineSourceErrorKind.badRequest => (
        title: '请求参数无效',
        message: '请求被站点拒绝（HTTP 400）。可能是作品 ID 或参数异常；'
            '请重新进入作品页，若持续出现请复制诊断信息反馈。',
        actions: const {retry, copy},
      ),
    OnlineSourceErrorKind.network => (
        title: '网络连接失败',
        message: '无法访问站点（连接失败/超时/DNS/服务端 5xx）。'
            '请检查网络或代理后重试。',
        actions: const {retry, copy},
      ),
    OnlineSourceErrorKind.continuationExpired => (
        title: '续页已过期',
        message: '这次的分页请求已经过期，重新从头加载列表即可。',
        actions: const {retry},
      ),
    OnlineSourceErrorKind.unknown => (
        title: '加载失败',
        message: '出现了未归类的错误。请重试；若持续出现请复制诊断信息反馈。',
        actions: const {retry, copy},
      ),
    // pageMismatch 已在上方提前返回，这里只是让 switch 穷尽。
    OnlineSourceErrorKind.pageMismatch => (
        title: '页面结构无法识别',
        message: '站点返回的内容无法解析（可能已改版）。请更新应用或稍后重试；'
            '可复制诊断信息反馈。',
        actions: const {retry, web, copy},
      ),
  };
}
