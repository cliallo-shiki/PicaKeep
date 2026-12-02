/// 探索能力的 Flutter 应用绑定层。
///
/// 这是纯契约层与真实网络/账号之间**唯一**的连接点：把 `ComicSource` 的登录态、
/// 站点设置与网络单例注入四个 Provider，并对"身份/站点变了"做会话失效。
///
/// 页面与未来 AI 工具都只拿 `ExploreRegistry`，不直接 new 网络单例。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/comic_source/declarative/bindings.dart';
import 'package:picakeep/comic_source/declarative/adapter.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/comic_source_settings.dart';
import 'package:picakeep/foundation/explore/explore_models.dart';
import 'package:picakeep/foundation/explore/explore_registry.dart';
import 'package:picakeep/foundation/explore/explore_snapshot_store.dart';
import 'package:picakeep/foundation/explore/providers/eh_explore_provider.dart';
import 'package:picakeep/foundation/explore/providers/jm_explore_provider.dart';
import 'package:picakeep/foundation/explore/providers/komiic_explore_provider.dart';
import 'package:picakeep/foundation/explore/providers/nhentai_explore_provider.dart';
import 'package:picakeep/foundation/explore/providers/picacg_explore_provider.dart';
import 'package:picakeep/foundation/explore/providers/pixiv_explore_provider.dart';
import 'package:picakeep/network/eh_network/eh_main_network.dart';
import 'package:picakeep/network/komiic_network/komiic_network.dart';
import 'package:picakeep/network/nhentai_network/nhentai_main_network.dart';
import 'package:picakeep/network/picacg_network/picacg_network.dart';
import 'package:picakeep/network/pixiv_network/pixiv_network.dart';
import 'package:picakeep/network/jm_network/jm_network.dart';

/// 应用级探索注册表（进程内单例，在 `_initializeOnlineFoundation` 组装）。
class ExploreBindings {
  ExploreBindings._(this.registry, this._fingerprints);

  /// 测试接缝：用**现成的**注册表组装实例，不触碰任何真实网络单例。
  ///
  /// 为什么需要它：`install()` 会构造四源的真实网络单例（EH 的 `CookieJarSql`
  /// 需要 `sqlite3` 动态库），在 `flutter test` 环境下无法加载，页面级测试因此
  /// 无法覆盖"四源 / 三页签可达"。用这个构造 + [debugSetInstance] 注入一个全部
  /// 由 fake provider 组成的注册表，就能在不起网络、不碰磁盘的前提下测页面行为。
  @visibleForTesting
  ExploreBindings.forTesting(
    this.registry, {
    Map<String, String>? fingerprints,
  }) : _fingerprints = fingerprints ?? const <String, String>{};

  static ExploreBindings? _instance;

  static ExploreBindings? get instance => _instance;

  /// 测试接缝：注入/清空进程级实例（传 `null` 即复位）。
  ///
  /// 只应在测试的 `setUp`/`tearDown` 里使用；生产代码唯一的组装入口是 [install]。
  @visibleForTesting
  static void debugSetInstance(ExploreBindings? bindings) {
    _instance = bindings;
  }

  final ExploreRegistry registry;

  /// 上次观察到的上下文指纹（源 key → 指纹），用于判定身份/站点变化。
  Map<String, String> _fingerprints;

  /// 组装注册表。**不发任何网络请求**。
  ///
  /// `ComicSource.init()` 之后调用；未初始化时调用方必须保持旧的探索实例不变。
  static ExploreBindings install({ExploreRegistry? registry}) {
    final target = registry ?? ExploreRegistry();
    // 探索页签只展示「已启用且应显示」的源：R18 内置源开关关闭时，
    // 四个内置 R18 源不出现在探索注册表中（isEnabled 的网络语义不受影响）。
    target.sourceEnabled = (key) {
      final source = ComicSource.find(key);
      return source != null && source.isEnabled && source.isListed;
    };
    final descriptorCache = <String, (String, ExploreSourceDescriptor)>{};
    target.transformDescriptor = (descriptor) {
      final config = ComicSourceSettings.fromSettings(appdata.settings);
      final identity = jsonEncode([
        config.pageOrder,
        config.pageVisibility,
        descriptor.sourceKey == 'picacg' ? config.picacgDefaultSort : null
      ]);
      final cached = descriptorCache[descriptor.sourceKey];
      if (cached?.$1 == identity) return cached!.$2;
      final entries = <ExploreEntry>[];
      for (final kind in ExploreSectionKind.values) {
        final section =
            kind == ExploreSectionKind.category ? 'category' : 'explore';
        entries.addAll(config.orderPages(
            section,
            descriptor.entriesOf(kind).map((entry) {
              if (descriptor.sourceKey != 'picacg' ||
                  entry.optionById('dd') == null) { return entry; }
              return ExploreEntry(
                  id: entry.id,
                  label: entry.label,
                  kind: entry.kind,
                  options: entry.options,
                  defaultOptionId: config.picacgDefaultSort,
                  description: entry.description,
                  singlePage: entry.singlePage,
                  supportsRefresh: entry.supportsRefresh,
                  availableAsTab: entry.availableAsTab,
                  directoryAsTab: entry.directoryAsTab);
            }),
            (entry) => '${descriptor.sourceKey}/${entry.id}'));
      }
      final transformed = ExploreSourceDescriptor(
          sourceKey: descriptor.sourceKey,
          name: descriptor.name,
          entries: entries,
          requiresLogin: descriptor.requiresLogin);
      descriptorCache[descriptor.sourceKey] = (identity, transformed);
      return transformed;
    };
    target.orderSources = (sources) =>
        ComicSourceSettings.fromSettings(appdata.settings)
            .orderPages('sources', sources, (source) => source.sourceKey);
    target
      ..register(JmExploreProvider(
        isLoggedInGetter: () => _sourceLoggedIn('jm'),
        contextFingerprintGetter: () => _jmFingerprint(),
        network: JmNetwork(),
      ))
      ..register(PicacgExploreProvider(
        isLoggedInGetter: () => _sourceLoggedIn('picacg'),
        contextFingerprintGetter: () => _picacgFingerprint(),
        network: PicacgNetwork(),
      ))
      ..register(EhExploreProvider(
        isLoggedInGetter: () => _sourceLoggedIn('ehentai'),
        contextFingerprintGetter: () => _ehFingerprint(),
        siteBaseUrlGetter: () => EhNetwork().ehBaseUrl,
        network: EhNetwork(),
      ))
      ..register(NhentaiExploreProvider(
        isLoggedInGetter: () => _sourceLoggedIn('nhentai'),
        contextFingerprintGetter: () => _nhFingerprint(),
        network: NhentaiNetwork(),
      ))
      ..register(KomiicExploreProvider(
        isLoggedInGetter: () => _sourceLoggedIn('komiic'),
        contextFingerprintGetter: () => _komiicFingerprint(),
        network: KomiicNetwork(),
      ))
      // 第十八轮：Pixiv（推荐 / 我的收藏 / 排行榜）。
      ..register(PixivExploreProvider(
        isLoggedInGetter: () => _sourceLoggedIn('pixiv'),
        contextFingerprintGetter: () => _pixivFingerprint(),
        network: PixivNetwork(),
      ));
    for (final runtime in DeclarativeSources.runtimes.values) {
      if (runtime.definition.endpoint('browse') != null) {
        target.register(DeclarativeExploreProvider(runtime));
      }
    }
    final bindings = ExploreBindings._(target, target.contextFingerprints());
    _instance = bindings;
    return bindings;
  }

  /// 重新核对上下文：身份/站点变化时使对应源的会话失效。
  ///
  /// 返回发生变化的源 key 列表（空表示没变化）。**只有**身份或站点变化才失效
  /// 数据会话；卡片、屏蔽、翻译显示策略的变化由页面重算现有条目，不影响会话。
  List<String> refreshContext() {
    final current = registry.contextFingerprints();
    final changed = <String>[];
    for (final entry in current.entries) {
      if (_fingerprints[entry.key] != entry.value) {
        changed.add(entry.key);
      }
    }
    if (changed.isNotEmpty) {
      for (final key in changed) {
        registry.invalidateSource(key);
      }
      _fingerprints = current;
    }
    return changed;
  }

  // ── 快照判废用的上下文摘要 ─────────────────────────────────────────────────

  /// 快照判废用的**可持久化**上下文摘要（`sourceKey` → sha1 十六进制串）。
  ///
  /// 读侧（`_isSnapshotCompatible`）与写侧（`_maybeSaveSnapshotAndPinCovers`）
  /// **必须**共用本方法，否则两边口径一旦分叉就是"永远摘要不符"的静默失效。
  /// 所有取值都经过既有接缝：settings 走 [comicSourceSettingsReader]，源数据走
  /// [ComicSource.find]。不构造任何网络层对象。
  ///
  /// 为什么另造一份而不复用 [refreshContext] 的指纹：指纹服务于**会话失效**，
  /// 它应当灵敏（宁可多失效一次会话）；本摘要服务于**跨进程判废**，它应当保守
  /// （多判废一次 = 用户白等一次网络 + 丢恢复能力）。两者字段今天相同，明天任何
  /// 一个源加一个身份维度时，改指纹的人不会想到"这还改动了快照判据"。
  ///
  /// 两条硬约束（改这个函数时不得放宽）：
  /// 1. **只读已落盘数据** —— 输入只允许 `ComicSource.data` 与已持久化的 settings
  ///    项。`ComicSource.onlineGeneration` 从不落盘、冷启动恒为 0，拿它判废会让
  ///    每一份跨进程快照都被误判作废（这是它被替换掉的原因）。
  /// 2. **不构造任何网络层对象、不读实例字段** —— 本函数在 `_load` 的热路径上
  ///    同步调用；`EhNetwork()` 的构造函数即 `sqlite3.open`，且其 `id`/`igneous`
  ///    冷启动存在空串窗口。ehentai 一行因此只读 `data['token']` / `data['name']`
  ///    + `settings[20]`，不读 cookie（`data['token']` 非空与 `isLoggedIn` 同口径）。
  String contextDigestFor(String sourceKey) {
    try {
      final source = ComicSource.find(sourceKey);
      final data = source?.data ?? const <String, dynamic>{};
      final parts = <String>[
        'source=$sourceKey',
        // 源是否启用：源被停用后快照不该继续顶上来。
        'enabled=${source?.isEnabled}',
      ];
      if (sourceKey == 'picacg') {
        final user = data['user'];
        parts.addAll([
          'picacg.token=${_tokenDigest(data['token'])}',
          'picacg.user=${user is Map ? user['id']?.toString() ?? '' : ''}',
          'picacg.imageQuality=${data['imageQuality']}',
          'picacg.appChannel=${data['appChannel']}',
        ]);
      } else if (sourceKey == 'pixiv') {
        parts.addAll([
          'pixiv.token=${_tokenDigest(data['token'])}',
          'pixiv.userId=${data['userId']}',
          'pixiv.name=${data['name']}',
        ]);
      } else if (sourceKey == 'jm') {
        final account = data['account'];
        // 账号摘要：`account` 是 [账号, 密码]，只把账号名进 sha1（不带密码）。
        final accountDigest = account is List && account.isNotEmpty
            ? sha1.convert(utf8.encode(account.first.toString())).toString()
            : '';
        parts.addAll([
          'jm.token=${_tokenDigest(data['token'])}',
          'jm.account=$accountDigest',
          'jm.domainIndex=${_settingsValue(17)}',
        ]);
      } else if (sourceKey == 'ehentai') {
        parts.addAll([
          'eh.token=${_tokenDigest(data['token'])}',
          'eh.name=${data['name']}',
          'eh.site=${_settingsValue(20)}',
        ]);
      } else if (sourceKey == 'nhentai') {
        parts.addAll([
          'nh.token=${_tokenDigest(data['token'])}',
          'nh.name=${data['name']}',
        ]);
      } else if (sourceKey == 'komiic') {
        parts.addAll([
          'komiic.token=${_tokenDigest(data['token'])}',
          'komiic.name=${data['name']}',
        ]);
      } else {
        // 声明式源：落盘源定义的 revision（源被移除/更新时变化）+ token 摘要。
        // 不用 `runtime.scope`：它嵌了 installationId 与会话 identity，都不是源身份。
        final revision =
            DeclarativeSources.runtimes[sourceKey]?.definition.revision ??
                'unknown';
        parts.addAll([
          'decl.revision=$revision',
          'decl.token=${_tokenDigest(data['token'])}',
        ]);
      }
      return exploreContextDigest(parts);
    } catch (_) {
      // 判废兜底：宁可多走一次网络，也不要让快照逻辑崩掉。
      return 'error';
    }
  }

  /// token 等凭据**只进摘要、不进明文**：摘要会写进磁盘上的 JSON。
  ///
  /// 空/缺失一律为 `'none'`（稳定，且与"有 token"区分）。
  /// 为什么是 sha1 而不是 `hashCode`：`String.hashCode` 不保证跨进程稳定，
  /// 而本摘要的全部意义就是跨进程守恒；且全表只保留这一种 token 口径。
  static String _tokenDigest(Object? raw) {
    final token = raw?.toString() ?? '';
    return token.isEmpty ? 'none' : sha1.convert(utf8.encode(token)).toString();
  }

  // ── 登录态 / 指纹 ─────────────────────────────────────────────────────────

  static bool _sourceLoggedIn(String key) {
    return ComicSource.find(key)?.isLoggedIn ?? false;
  }

  /// JM：账号身份（token 是否有 + 账号名）+ 当前 API 域名索引。
  ///
  /// 指纹只做**内部比较**：不写日志、不进公开 ID。用 token + 账号摘要而不是
  /// 完整账密；域名索引变化（换活域名）不影响数据语义，故只取索引而非完整域名。
  static String _jmFingerprint() {
    final source = ComicSource.find('jm');
    if (source == null) return 'missing';
    final token = source.data['token']?.toString() ?? '';
    final account = source.data['account'];
    final accountKey = account is List && account.isNotEmpty
        ? account.first.toString().hashCode.toString()
        : '';
    final domainIndex = _settingsValue(17);
    return '${source.isEnabled}|${source.onlineGeneration}|$token|$accountKey|$domainIndex';
  }

  /// Picacg：token + 用户 id。
  static String _picacgFingerprint() {
    final source = ComicSource.find('picacg');
    if (source == null) return 'missing';
    final token = source.data['token']?.toString() ?? '';
    final user = source.data['user'];
    final userId = user is Map ? (user['id']?.toString() ?? '') : '';
    return '${source.isEnabled}|${source.onlineGeneration}|$token|$userId|${source.data['imageQuality']}|${source.data['appChannel']}';
  }

  /// EH：站点选择（表站 / 里站）+ 成员 id + igneous 摘要。
  static String _ehFingerprint() {
    final source = ComicSource.find('ehentai');
    final site = _settingsValue(20);
    final network = EhNetwork();
    // 读取前刷新 cookie 快照，使 id/igneous 是当前身份的值。
    final memberId = network.id;
    final igneousKey =
        network.igneous.isEmpty ? '' : network.igneous.hashCode.toString();
    return '${source?.isEnabled}|${source?.onlineGeneration}|${source?.isLoggedIn ?? false}|$site|$memberId|$igneousKey';
  }

  /// NH：JWT 是否存在 + 账号标记。
  static String _nhFingerprint() {
    final source = ComicSource.find('nhentai');
    if (source == null) return 'missing';
    final token = source.data['token']?.toString() ?? '';
    final name = source.data['name']?.toString() ?? '';
    return '${source.isEnabled}|${source.onlineGeneration}|$token|$name';
  }

  /// Komiic：Bearer token 是否存在 + 账号标记。
  ///
  /// 站点是单域名（`https://komiic.com`），没有"换站点"这一维，故指纹只由身份
  /// 构成。**未登录不是"缺失"**：Komiic 允许匿名浏览，因此源缺失与未登录都返回
  /// 稳定值（`loggedOut`），避免探索页把匿名状态误判成上下文变化而反复重载。
  static String _komiicFingerprint() {
    final source = ComicSource.find('komiic');
    if (source == null) return 'loggedOut';
    final token = source.data['token']?.toString() ?? '';
    if (token.isEmpty) {
      return '${source.isEnabled}|${source.onlineGeneration}|loggedOut';
    }
    final name = source.data['name']?.toString() ?? '';
    return '${source.isEnabled}|${source.onlineGeneration}|${token.hashCode}|$name';
  }

  /// Pixiv：PHPSESSID 是否存在 + userId + 账号标记。
  ///
  /// **`userId` 必须进指纹**：Pixiv 的「我的收藏」按 `userId` 取数，
  /// 换账号后若指纹不变，探索页会继续展示上一个账号的收藏（串号）。
  /// token 只存 hashCode，不把凭据写进指纹（指纹会参与日志与公开 ID 比较）。
  ///
  /// 与 Komiic 同理，**未登录不是"缺失"**：Pixiv 允许匿名浏览推荐与榜单，
  /// 源缺失与未登录都返回稳定值 `loggedOut`，避免匿名态被误判成上下文变化。
  static String _pixivFingerprint() {
    final source = ComicSource.find('pixiv');
    if (source == null) return 'loggedOut';
    final token = source.data['token']?.toString() ?? '';
    if (token.isEmpty) {
      return '${source.isEnabled}|${source.onlineGeneration}|loggedOut';
    }
    final userId = source.data['userId']?.toString() ?? '';
    final name = source.data['name']?.toString() ?? '';
    return '${source.isEnabled}|${source.onlineGeneration}|${token.hashCode}|$userId|$name';
  }

  /// 读取 settings 的容错版本（越界/未初始化返回空串）。
  static String _settingsValue(int index) {
    try {
      return comicSourceSettingsReader?.call(index) ?? '';
    } catch (_) {
      return '';
    }
  }

  /// settings 读取接缝：由调用方（`lib/main.dart`）注入 `appdata.settings` 读取，
  /// 使本文件不直接依赖 `base.dart`，也让测试能替换。
  static String Function(int index)? comicSourceSettingsReader;
}
