import 'package:picakeep/foundation/pixiv_library.dart';
// ignore_for_file: depend_on_referenced_packages

import 'dart:async';
import 'dart:convert';
import 'package:picakeep/foundation/query_collections.dart';
import 'dart:io';

import 'foundation/archive/archive_memory_cache.dart';
import 'foundation/archive/archive_password_store.dart';
import 'foundation/ai/ai_prompt_tags.dart';
import 'foundation/ai/ai_settings.dart';
import 'foundation/app.dart';
import 'foundation/comic_source_settings.dart';
import 'foundation/jm_download_image_encoding.dart';
import 'foundation/jm_recombine_memory.dart';
import 'foundation/favorite_query_display.dart';
import 'foundation/app_runtime_mode.dart';
import 'foundation/illust_card_info_config.dart';
import 'foundation/local_data_source.dart';
import 'foundation/local_library_illust_view.dart';
import 'foundation/local_library_settings.dart';
import 'foundation/log.dart';
import 'foundation/explore/explore_cache_policy.dart';
import 'foundation/explore/explore_selection_state.dart';
import 'foundation/pixiv_download_naming.dart';
import 'foundation/pixiv_bookmark_feedback_settings.dart';
import 'foundation/pixiv_detail_feed_settings.dart';
import 'foundation/reader_background.dart';
import 'foundation/reader_image_quality.dart';
import 'foundation/history.dart';
import 'foundation/history_open_mode.dart';
import 'foundation/local_favorite_group_service.dart';
import 'foundation/settings_commit_coordinator.dart';
import 'tools/io_tools.dart' as io_tools;
import 'package:shared_preferences/shared_preferences.dart';

import 'foundation/def.dart';
import 'foundation/download.dart';
export 'foundation/def.dart';

String get pathSep => Platform.pathSeparator;

var downloadManager = DownloadManager();

class Appdata {
  List<String> searchHistory = [];
  Set<String> favoriteTags = {};
  Map<String, FavoriteQueryMetadata> favoriteQueryMetadata = {};

  var history = HistoryManager();

  List<String> settings = [
    "1", //0
    "dd", //1
    "1", //2
    "0", //3
    "1", //4
    "1", //5
    "1", //6
    "1", //7
    "", //8 代理地址 host:port，空=不使用手动代理（自动跟随系统代理）
    "1", //9
    "0", //10
    "0", //11
    "0", //12
    "0", //13
    "1", //14
    "1", //15
    "0", //16
    "0", //17
    "0", //18
    "0", //19
    "0", //20
    "111111", //21
    "", //22
    "0", //23
    "1111111111", //24
    "0", //25
    "00", //26
    "0", //27
    "2", //28
    "0", //29
    "1", //30
    "https://www.wnacg.com", //31
    "0", //32
    "5", //33
    "1000", //34
    "500", //35
    "1", //36
    "0", //37
    "0", //38
    "0", //39
    "25", //40
    "0", //41
    "0", //42
    "1", //43
    "0,1.0", //44
    "", //45
    "0", //46
    "0", //47
    "https://nhentai.net", //48
    "1", //49
    "", //50
    "", //51
    "0", //52
    "0", //53
    "0", //54
    "1", //55
    "https://18comic.vip", //56
    "1", //57
    "0", //58
    "012345678", //59
    "0", //60
    "0", //61
    "10000", //62
    "0", //63
    "0", //64
    "0", //65
    "0", //66
    "picacg,ehentai,jm,htmanga,nhentai", //67
    "picacg,ehentai,jm,htmanga,nhentai", //68
    "0", //69
    "0", //70
    "1", // 71
    "1", //72
    "0", //73
    "1.0", //74
    "0", //75
    "0", //76
    "picacg,Eh主页,Eh热门,禁漫主页,禁漫最新,hitomi,绅士漫画,nhentai", //77
    "0", //78
    "6", //79
    "1", //80
    "2", //81 readerBackground: 0=白(旧值)/1=黑(旧值)/2=跟随深色(默认)/3=主题色/4=自定义[#RRGGBB]
    "111111", //82
    "1", //83
    "0", //84
    "www.cdntwice.org,www.cdnsha.org,www.cdnaspa.cc,www.cdnntr.cc", //85
    "https://cdn-msp.jmapiproxy3.cc", //86
    "gold-usergeneratedcontent.net", //87
    "0", //88
    "2.0.11", //89
    "", //90 原应用下载目录
    "[]", //91 本地漫画路径列表
    "0", //92 本地图集图片排序
    "time_desc", //93 本地图集列表排序
    "1", //94 本地图集页仅显示图集
    "0", //95 本地详情页相关推荐模式
    "0", //96 无论有无文件都按下载数据库显示
    "client", //97 运行模式
    "", //98 客户端服务端地址
    "mdns", //99 局域网发现方式
    "9527", //100 服务端后台端口（默认值应与 defaultServiceAdminPort 保持一致）
    "0", //101 安卓 Root 浏览模式
    "0", //102 安卓 Shizuku 浏览模式
    "local", //103 已下载页来源视图
    "local", //104 资源库页来源视图
    "trash", //105 删除行为
    '["service_info","local_files","app_capabilities","trash"]', //106 外显工具顺序
    '["service_info","local_files","app_capabilities","trash"]', //107 外显工具显示
    '[]', //108 压缩包默认密码列表
    '1', //109 压缩包自动解密开关
    '32', //110 压缩包阅读缓存上限 MB
    '0', //111 压缩包章节使用序号
    'local', //112 收藏页来源视图
    'local', //113 图片收藏页来源视图
    '6', //114 阅读时远程图片并发上限
    '8', //115 浏览时远程图片并发上限
    '980', //116 阅读最大显示宽度 px
    '1', //117 mDNS 失败时自动网段扫描
    '{}', //118 图集合集外壳目录识别
    '2', //119 App 字号（0跟随系统/1小/2标准/3大/4特大）
    '0', //120 showAiTab
    '0', //121 aiCapabilitySearchOnline
    '0', //122 aiCapabilityDownloadComic
    '0', //123 aiCapabilitySearchLocal
    '0', //124 aiCapabilityQueryLocalLibrary
    '0', //125 aiCapabilityResolveLocalItems
    '0', //126 aiCapabilityGetDownloadStatus
    '', //127 aiProviderTemplate
    '', //128 aiBaseUrl
    '', //129 aiApiKey
    '', //130 aiModelId
    '{}', //131 aiModelParams
    '[]', //132 aiPromptTemplates
    '0', //133 aiCapabilityQueryRemoteLibrary
    '0', //134 aiCapabilityDisplayResultList
    '0', //135 aiCapabilityManageFavorites
    '0', //136 aiPromptTagsLongTerm
    '0', //137 aiPromptTemplatesInitialized
    '5', //138 aiMaxToolRounds
    '0', //139 aiCapabilityGetComicDetail
    '[]', //140 服务发现自定义端口 JSON
    '1', //141 aiIndexUserOnly 消息索引仅显示用户对话
    '6', //142 aiIndexBarMaxTicks 迷你索引条刻度上限，'0'=不限制
    '0', //143 aiModelSupportsVision 当前模型支持图片识别（视觉）
    '{}', //144 aiOcrConfig OCR 接口配置 JSON
    '0', //145 aiCapabilitySearchByImage 以图搜源
    '1', //146 aiThinkingEnabled 开启思考（关=请求带 thinking:disabled）
    '1', //147 aiShowReasoning 会话中显示思考过程（纯 UI，不影响接收与存档）
    '0', //148 aiPersistentCardDismissed 已了解长期状态卡片（1=永久隐藏）
    '0', //149 aiAutoDownloadEnabled AI自动下载（0=关闭=工具不暴露给AI；1=允许AI自行入队）
    '{}', //150 comicTileDisplayConfig 卡片信息显示配置 JSON，结构 {"local":{...},"online":{...},"search":{"<源key>":{...}}}，每个节点 {"tagRows":2,"showTags":true,"showId":true}（tagRows 0=不限行）；读写见 foundation/comic_tile_display_config.dart
    '0', //151 originalDirUsageMode 原应用下载目录的使用方式：0=直接使用（原地读取，默认，不占额外空间）；1=复制到本应用下载目录后再使用（摆脱对原目录与权限的依赖，但占用双倍空间）
    '', //152 pixivDownloadDir Pixiv 专属下载目录；空=跟随「本应用下载目录」（settings[22]）。Pixiv 是单图作品，与漫画混在一个目录里不好翻，所以允许单独指定
    kDefaultPixivDirNameTemplate, //153 pixivDirNameTemplate 默认标题 + 作品 ID；见 foundation/pixiv_download_naming.dart
    '0', //154 pixivMultiPageZip Pixiv 多图打包：1=多图打成一个 zip（仅存储不加密）、单图直接放图片文件；0=一个作品一个目录（默认，与改动前逐字节一致）。读取侧必须同时认两种形态，见 local_library_static.dart
    'album', //155 illustLibraryView 图集页当前视图：album=图集（默认，与改动前一致）／illust=Pixiv 插画瀑布流。与三档来源（settings[104]）**正交**，见 foundation/local_library_illust_view.dart
    '3', //156 illustWaterfallColumns 插画瀑布流列数（2 或 3）
    'right', //157 illustViewSwitcherPosition 视图切换悬浮按钮位置：right（默认，与既有 FAB 一致）／left
    '{title}\n{author}', //158 illustCardInfo 插画卡片底部信息模板，支持 {title} / {author} / {pages} / {size}；默认 `{title}`+换行+`{author}`，与改动前"标题、作者各占一行"逐字一致（分隔符默认是换行，见 foundation/illust_card_info_config.dart）
    '0', //159 readerHighQualityComic 漫画阅读高清模式：1=按图片自身分辨率解码（原图）；0=按屏幕宽度降采样（默认，省内存）。见 foundation/reader_image_quality.dart
    '1', //160 readerHighQualityIllust 插画/图集阅读高清模式：1=原图（**默认开**）；0=降采样。与 159 分开是用户要求两类内容各自控制，默认值方向也相反
    'ask', //161 pixivTransferPolicy
    'ask', //162 pixivFolderDeletePolicy
    '0', //163 illustSearchMatchTags 插画搜索关键词是否同时匹配作品标签：0=只匹配标题/作者（默认，与 56 号搜索面板行为一致）；1=标题/作者/标签任一命中。见 foundation/local_library_illust_view.dart
    '{}', //164 exploreSelectionState Pixiv 探索页分区/入口/榜单范围选择状态 JSON
    '', //165 readerImagePipelineSettings: versioned original-file reader policy
    '0', //166 pixivBookmarkQueueCounts: 显示收藏队列数量（默认关闭）
    '', //167 保留，不改变后续设置的固定索引
    '5', //168 pixivAuthorPreviewCount: 详情作者横排作品数（1..30）
    '5', //169 pixivRelatedBatchSize: 相关推荐自定义每轮数量（1..18），Pixiv 模式保留此值
    pixivRelatedModePixiv, //170 pixivRelatedMode: 默认由 Pixiv 返回，custom 使用 169
    '', //171 versioned comic source management
    'jpeg-original100', //172 JM download image encoding; default = original project JPEG q100; task snapshots this value
    'type-content-source', //173 favorite query display field order
    '0', //174 request Chinese AI reasoning; independent of thinking/display
    '0', //175 explore page cache policy: 0=off 1=session 2=persistent，见 foundation/explore/explore_cache_policy.dart
    '0', //176 aiCapabilityReadAppLogs 读取应用日志（默认关闭；049 号计划）
    '', //177 保留：048 衍生的「下载后自动刷新」计划（049 已预留，本计划不占号）
    '0', //178 historyOpenMode 历史记录点击打开方式：0=详情页优先（默认，与 044 一致）/1=直接阅读/2=每次询问；见 foundation/history_open_mode.dart（052）
    '128', //179 JM image recombine memory ceiling (MiB), default 128; 见 foundation/jm_recombine_memory.dart（056）
    '0', //180 AI 默认提示词标签迁移版本：0=未处理，1=本机已完成「解id」等内置项补装；见 foundation/ai/ai_prompt_tags.dart（06 S1）
  ];

  /// 当前设置数组的默认值（长度即“本版本完整数组”的长度）。
  ///
  /// 缓存一份，避免每处补齐/比对都新建一个 [Appdata]（那会连带建历史库管理器）。
  static List<String> get defaultSettingsValues =>
      _cachedDefaultSettings ??= Appdata().settings;
  static List<String>? _cachedDefaultSettings;

  /// 冷读恢复失败时保留原错误；AI 标签初始化必须先 await ensureSettingsReady。
  Object? settingsReadinessError;
  bool get settingsReady => settingsReadinessError == null;

  Future<void> ensureSettingsReady({
    SettingsCommitResetToken? resetToken,
  }) async {
    try {
      await settingsCommit.recoverPending(resetToken: resetToken);
      if (resetToken == null) settingsReadinessError = null;
    } catch (error) {
      settingsReadinessError = error;
      rethrow;
    }
  }

  /// 设置提交的唯一入口：disk 权威、prefs 镜像、按 settings 文件路径串行。
  ///
  /// 为什么挂在 `Appdata` 上：调用方（AI 标签控制器、来源偏好、导入导出）本来
  /// 就拿得到 `appdata`，不必再引入全局单例；而队列/待恢复状态本身挂在**规范化
  /// 文件路径**上（见 [SettingsCommitCoordinator]），所以重建 `Appdata` 也不会
  /// 产生第二个写者。
  ///
  /// `late final` + 字段初始化器：首次访问时才建，且此时 `App.dataPath` 可能尚未
  /// 就绪——协调器对此是容错的（降级为只写 prefs），不会在构造期抛异常。
  late final SettingsCommitCoordinator settingsCommit =
      SettingsCommitCoordinator(
    settingsPath: () => '${App.dataPath}/settings',
    readLiveSettings: () => settings,
    defaultsProvider: () => defaultSettingsValues,
  );

  List<String> implicitData = [
    "1;;",
    "0",
    "0",
    webUA,
  ];

  void writeImplicitData() async {
    var s = await SharedPreferences.getInstance();
    await s.setStringList("implicitData", implicitData);
  }

  void readImplicitData() async {
    var s = await SharedPreferences.getInstance();
    var data = s.getStringList("implicitData");
    if (data == null) {
      writeImplicitData();
      return;
    }
    for (int i = 0; i < data.length && i < implicitData.length; i++) {
      implicitData[i] = data[i];
    }
  }

  List<String> blockingKeyword = [];

  List<String> firstUse = [
    "1",
    "1",
    "1",
    "0",
    "1",
  ];

  int getSearchMode() {
    var modes = ["dd", "da", "ld", "vd"];
    return modes.indexOf(settings[1]);
  }

  /// 切换搜索模式（settings[1]）。
  ///
  /// 06 S1：改走共享设置提交协调器——只提交槽 1 的 patch，与最新 disk 权威合并，
  /// 成功后由协调器发布 live。**不再**直接用整份内存数组覆盖 prefs，否则会回滚
  /// 别人刚提交成功、而本地快照还没看到的设置。
  ///
  /// 返回值可等待：调用方需要“落盘成功才提示成功”时 await 它；不需要时忽略即可
  /// （失败会以异常形式从返回的 Future 冒出来，而不是静默丢写）。
  Future<void> setSearchMode(int mode) {
    var modes = ["dd", "da", "ld", "vd"];
    if (mode < 0 || mode >= modes.length) {
      throw RangeError.range(mode, 0, modes.length - 1, 'mode');
    }
    return settingsCommit.commitPatch({1: modes[mode]}, reason: 'searchMode');
  }

  Future<void> readSettings(
    SharedPreferences s, {
    SettingsCommitResetToken? resetToken,
  }) async {
    _ensureCurrentSettingsLength();
    Object? pendingRecoveryError;
    try {
      await ensureSettingsReady(resetToken: resetToken);
    } catch (error) {
      pendingRecoveryError = error;
      AppStartupTrace.log('appdata.readSettings.pendingRecoveryFailed: $error');
    }
    var settingsFile = File("${App.dataPath}/settings");
    List<String> st;
    if (settingsFile.existsSync()) {
      var json = jsonDecode(await settingsFile.readAsString());
      if (json is List) {
        st = List.from(json);
      } else {
        st = [];
      }
    } else {
      st = s.getStringList("settings") ?? [];
    }
    final unknownPromptTagState =
        pendingRecoveryError != null && settingsCommit.protectedSlotsUnknown;
    if (pendingRecoveryError != null && !unknownPromptTagState) {
      // 合法 prepared/committed 记录的 phase 能证明应使用旧槽或新槽。
      st = settingsCommit.applyProvisionalProtectedSlots(st);
    }
    final hadMissingSettings = st.length < settings.length;
    for (int i = 0; i < st.length && i < settings.length; i++) {
      if (unknownPromptTagState && settingsPromptTagFamilySlots.contains(i)) {
        continue;
      }
      settings[i] = st[i].toString();
    }
    final loadedSettings = List<String>.from(settings);
    settings[readerImagePipelineSettingIndex] =
        normalizeReaderImagePipelineSettings(
      st.length > readerImagePipelineSettingIndex
          ? st[readerImagePipelineSettingIndex]
          : null,
      legacyComic: st.length > readerHighQualityComicSettingIndex
          ? st[readerHighQualityComicSettingIndex]
          : null,
      legacyIllust: st.length > readerHighQualityIllustSettingIndex
          ? st[readerHighQualityIllustSettingIndex]
          : null,
    );
    if (settings[26].length < 2) {
      settings[26] += "0";
    }
    settings[managedDataSourceModeSettingIndex] =
        normalizeManagedDataSourceMode(
            settings[managedDataSourceModeSettingIndex]);
    settings[originalDownloadDirSettingIndex] =
        settings[originalDownloadDirSettingIndex].trim();
    settings[localComicPathsSettingIndex] = encodeLocalComicPathList(
      decodeLocalComicPathList(settings[localComicPathsSettingIndex]),
    );
    settings[localLibraryCollectionShellSettingIndex] =
        encodeLocalCollectionShellPathMap(
      decodeLocalCollectionShellPathMap(
          settings[localLibraryCollectionShellSettingIndex]),
    );
    settings[localAlbumImageSortSettingIndex] =
        normalizeLocalAlbumImageSort(settings[localAlbumImageSortSettingIndex]);
    settings[localLibraryListSortSettingIndex] = normalizeLocalLibraryListSort(
        settings[localLibraryListSortSettingIndex]);
    if (settings[localLibraryAlbumOnlySettingIndex] != "0") {
      settings[localLibraryAlbumOnlySettingIndex] = "1";
    }
    settings[localDetailRecommendationSettingIndex] =
        normalizeLocalDetailRecommendationMode(
            settings[localDetailRecommendationSettingIndex]);
    settings[localLibraryShowAllDatabaseRecordsSettingIndex] =
        normalizeLocalLibraryShowAllDatabaseRecords(
            settings[localLibraryShowAllDatabaseRecordsSettingIndex]);
    settings[downloadedLibraryViewSettingIndex] =
        normalizeDownloadedLibraryView(
            settings[downloadedLibraryViewSettingIndex]);
    settings[localLibraryViewSettingIndex] =
        normalizeLocalLibraryView(settings[localLibraryViewSettingIndex]);
    settings[favoritesLibraryViewSettingIndex] =
        normalizeTwoWayLibraryView(settings[favoritesLibraryViewSettingIndex]);
    settings[imageFavoritesLibraryViewSettingIndex] =
        normalizeTwoWayLibraryView(
            settings[imageFavoritesLibraryViewSettingIndex]);
    settings[appRuntimeModeSettingIndex] =
        normalizeAppRuntimeMode(settings[appRuntimeModeSettingIndex]);
    settings[remoteServerAddressSettingIndex] =
        settings[remoteServerAddressSettingIndex].trim();
    settings[serviceDiscoveryModeSettingIndex] = normalizeServiceDiscoveryMode(
        settings[serviceDiscoveryModeSettingIndex]);
    settings[serviceDiscoveryMdnsFallbackSettingIndex] =
        normalizeServiceDiscoveryMdnsFallback(
            settings[serviceDiscoveryMdnsFallbackSettingIndex]);
    settings[serviceAdminPortSettingIndex] =
        normalizeServiceAdminPortValue(settings[serviceAdminPortSettingIndex]);
    settings[serviceScanCustomPortsSettingIndex] = encodeServiceScanCustomPorts(
      decodeServiceScanCustomPorts(
        settings[serviceScanCustomPortsSettingIndex],
      ),
    );
    settings[androidRootModeSettingIndex] =
        normalizeAndroidRootMode(settings[androidRootModeSettingIndex]);
    settings[androidShizukuModeSettingIndex] =
        normalizeAndroidShizukuMode(settings[androidShizukuModeSettingIndex]);
    settings[deleteBehaviorSettingIndex] =
        normalizeDeleteBehavior(settings[deleteBehaviorSettingIndex]);
    settings[externalToolOrderSettingIndex] = normalizeExternalToolOrderSetting(
        settings[externalToolOrderSettingIndex]);
    settings[externalToolVisibilitySettingIndex] =
        normalizeExternalToolVisibilitySetting(
            settings[externalToolVisibilitySettingIndex]);
    // Pixiv 多图打包开关（`settings[154]`）：值不是 '1' 就落回 '0'（关）——
    // 产物形态是兼容性变更，默认保持现状最安全。
    settings[pixivMultiPageZipSettingIndex] =
        normalizePixivMultiPageZip(settings[pixivMultiPageZipSettingIndex]);
    // 图集页「图集 / 插画」视图维度（settings[155..157]）。
    // 全部走归一化：这三个值是**页面级 UI 状态**，脏值会让图集页落到
    // "不认识的视图"或"0 列瀑布流"这类难排查的状态。
    settings[illustLibraryViewSettingIndex] =
        normalizeIllustLibraryView(settings[illustLibraryViewSettingIndex]);
    settings[illustWaterfallColumnsSettingIndex] =
        normalizeIllustWaterfallColumnsSetting(
            settings[illustWaterfallColumnsSettingIndex]);
    settings[illustViewSwitcherPositionSettingIndex] =
        normalizeIllustViewSwitcherPosition(
            settings[illustViewSwitcherPositionSettingIndex]);
    // 插画卡片底部信息模板（settings[158]）：空白（含未设置）回落到默认
    // `{title}\n{author}` —— 与改动前写死的"标题 + 作者"观感一致。
    settings[illustCardInfoSettingIndex] =
        normalizeIllustCardInfoTemplate(settings[illustCardInfoSettingIndex]);
    // 阅读清晰度两套开关（settings[159..160]）。归一化方向**刻意相反**：
    // 漫画缺省即关（只认 '1'），插画/图集缺省即开（只认 '0'）——
    // 直接写 `== '1'` 会让未设置落到关，与"默认打开"矛盾。
    settings[readerHighQualityComicSettingIndex] =
        normalizeReaderHighQualityComic(
            settings[readerHighQualityComicSettingIndex]);
    settings[readerHighQualityIllustSettingIndex] =
        normalizeReaderHighQualityIllust(
            settings[readerHighQualityIllustSettingIndex]);
    settings[pixivTransferPolicyIndex] =
        normalizePixivTransferPolicy(settings[pixivTransferPolicyIndex]);
    settings[pixivFolderDeletePolicyIndex] = normalizePixivFolderDeletePolicy(
        settings[pixivFolderDeletePolicyIndex]);
    // 插画搜索是否同时匹配标签（settings[163]，19 号）：只认 '1'，其余回落 '0'。
    settings[illustSearchMatchTagsSettingIndex] =
        normalizeIllustSearchMatchTags(
            settings[illustSearchMatchTagsSettingIndex]);
    settings[exploreSelectionSettingIndex] =
        normalizeExploreSelectionJson(settings[exploreSelectionSettingIndex]);
    settings[pixivBookmarkQueueCountsSettingIndex] =
        normalizePixivBookmarkQueueCounts(
            st.elementAtOrNull(pixivBookmarkQueueCountsSettingIndex));
    settings[pixivAuthorPreviewCountSettingIndex] =
        normalizePixivAuthorPreviewCount(
                st.elementAtOrNull(pixivAuthorPreviewCountSettingIndex))
            .toString();
    settings[pixivRelatedBatchSizeSettingIndex] =
        normalizePixivRelatedBatchSize(
                st.elementAtOrNull(pixivRelatedBatchSizeSettingIndex))
            .toString();
    // Missing modes come from the incoming array, never a stale live value.
    // Legacy numeric values cannot reveal whether the old default was chosen.
    settings[pixivRelatedModeSettingIndex] = normalizePixivRelatedMode(
        st.elementAtOrNull(pixivRelatedModeSettingIndex));
    settings[comicSourceSettingsIndex] = normalizeComicSourceSettings(settings);
    settings[jmDownloadImageEncodingSettingIndex] =
        normalizeJmDownloadImageEncoding(
            settings[jmDownloadImageEncodingSettingIndex]);
    settings[favoriteQueryDisplayOrderSettingIndex] =
        FavoriteQueryDisplayOrder.fromValue(
                st.elementAtOrNull(favoriteQueryDisplayOrderSettingIndex))
            .value;
    settings[aiChineseReasoningSettingIndex] =
        normalizeAiChineseReasoningEnabled(
            st.elementAtOrNull(aiChineseReasoningSettingIndex));
    // 探索页缓存策略（settings[175]）：三档 `'0'`/`'1'`/`'2'`，非法回落 `'0'`。
    // 与导入路径 `readDataFromJson` 共用同一个归一化函数 —— **两处都要接**。
    settings[exploreCachePolicySettingIndex] = normalizeExploreCachePolicy(
        st.elementAtOrNull(exploreCachePolicySettingIndex));
    // 049：读取应用日志开关（settings[176]）同样走归一化，旧盘缺失/空串都落 `'0'`。
    settings[aiCapabilityReadAppLogsSettingIndex] =
        normalizeAiCapabilityReadAppLogs(
            st.elementAtOrNull(aiCapabilityReadAppLogsSettingIndex));
    // 052：历史点击打开方式（方案 A = settings[178]）三档归一化；与导入路径共用同一函数。
    settings[historyOpenModeSettingIndex] = normalizeHistoryOpenMode(
        st.elementAtOrNull(historyOpenModeSettingIndex));
    // 056：JM 图片重组内存上限（settings[179]）三档归一化；旧盘缺失/空串落 128。
    settings[jmRecombineMemorySettingIndex] = normalizeJmRecombineMemoryLimit(
        st.elementAtOrNull(jmRecombineMemorySettingIndex));
    // 059：阅读器背景色（settings[81]）五档归一化。旧 0/1 原样保留不迁移，
    // 只有缺失/空/非法值才落 '2'（跟随深色）。
    settings[readerBackgroundSettingIndex] = normalizeReaderBackgroundSetting(
        st.elementAtOrNull(readerBackgroundSettingIndex));
    // 冷读：把 settings[75] 应用到 runtime 的受管根指针。
    //
    // 06 §5.4：这一步只允许“幂等初始化”，不能重开在飞上下文。冷读发生在任何
    // 收藏上下文打开之前（main → readEssentialData → readSettings），此刻
    // `LocalFavoriteGroupService` 还没 ready，所以这里不申请 root 租约、也不
    // 触碰任何已打开的句柄，只把指针设成盘上值；真正的换根一律走
    // `LocalFavoriteGroupService.requestManagedDataRootSwitch`（导入、设置页）。
    setManagedDataSourceMode(settings[managedDataSourceModeSettingIndex]);
    _syncArchiveRuntimeSettings();
    var settingsChanged = hadMissingSettings;
    for (var i = 0; i < settings.length; i++) {
      if (settings[i] != loadedSettings[i]) {
        settingsChanged = true;
        break;
      }
    }
    // 仅在恢复依据足够时登记归一化前快照；未知标签 journal 不能伪造已提交基线。
    if (!unknownPromptTagState) {
      settingsCommit.registerColdReadBaseline(
        loadedSettings,
        resetToken: resetToken,
      );
    }
    if (pendingRecoveryError != null) {
      LogManager.addLog(LogLevel.warning, 'Appdata.readSettings',
          '设置待恢复记录尚未完成，标签 readiness 未就绪：$pendingRecoveryError');
      return;
    }
    if (settingsChanged && resetToken == null) {
      await updateSettings();
    }
  }

  void _syncArchiveRuntimeSettings() {
    ArchivePasswordStore.instance.configureFromRawSettings(
      defaultPasswordsJson: settings[archiveDefaultPasswordsSettingIndex],
      autoUnlockEnabledValue: settings[archiveAutoUnlockEnabledSettingIndex],
      persist: (defaultPasswords, autoUnlockEnabled) async {
        settings[archiveDefaultPasswordsSettingIndex] =
            ArchivePasswordStore.encodeDefaultPasswords(defaultPasswords);
        settings[archiveAutoUnlockEnabledSettingIndex] =
            autoUnlockEnabled ? '1' : '0';
        await updateSettings(false);
      },
    );
    ArchiveMemoryCache.instance.setLimitMB(
      int.tryParse(settings[archiveReadingCacheLimitMbSettingIndex]) ?? 32,
    );
  }

  /// Both settings UIs merge the latest configuration, never a stale snapshot.
  Future<void> setReaderLargeImagePolicy(ReaderLargeImagePolicy policy) {
    _ensureCurrentSettingsLength();
    final config = ReaderImagePipelineSettings.tryParse(
          settings[readerImagePipelineSettingIndex],
        ) ??
        const ReaderImagePipelineSettings();
    settings[readerImagePipelineSettingIndex] =
        config.withLargeImagePolicy(policy).encode();
    return updateSettings();
  }

  Future<void> updateSettings([bool syncData = true]) =>
      _updateSettings(syncData);

  Future<void> _updateSettings(bool syncData) async {
    // 06 S1：**在第一次 await 之前**同步捕获“本次快照相对已发布基线的非保护槽
    // 变更”。捕获之后再入队：排队期间别的代码可能又改了 live，那部分属于下一次
    // 提交，不能算进这一次（否则会把“别人还没提交的新值”当成自己的写下去）。
    //
    // 受保护三槽（132/137/180）永远不进 delta：它们的写权限只属于标签提交协议。
    final delta = settingsCommit.captureSnapshotDelta();
    // Settings may still be an old, short array when a component writes before
    // normal startup/import. Capture missing legacy facts before appending the
    // new defaults, and preserve every value already present.
    final readerPolicy =
        settings.elementAtOrNull(readerImagePipelineSettingIndex);
    final legacyComic =
        settings.elementAtOrNull(readerHighQualityComicSettingIndex);
    final legacyIllust =
        settings.elementAtOrNull(readerHighQualityIllustSettingIndex);
    _ensureCurrentSettingsLength();
    settings[pixivBookmarkQueueCountsSettingIndex] =
        normalizePixivBookmarkQueueCounts(
            settings[pixivBookmarkQueueCountsSettingIndex]);
    settings[pixivAuthorPreviewCountSettingIndex] =
        normalizePixivAuthorPreviewCount(
                settings[pixivAuthorPreviewCountSettingIndex])
            .toString();
    settings[pixivRelatedBatchSizeSettingIndex] =
        normalizePixivRelatedBatchSize(
                settings[pixivRelatedBatchSizeSettingIndex])
            .toString();
    settings[pixivRelatedModeSettingIndex] =
        normalizePixivRelatedMode(settings[pixivRelatedModeSettingIndex]);
    settings[readerImagePipelineSettingIndex] =
        normalizeReaderImagePipelineSettings(
      readerPolicy,
      legacyComic: legacyComic,
      legacyIllust: legacyIllust,
    );
    settings[serviceScanCustomPortsSettingIndex] = encodeServiceScanCustomPorts(
      decodeServiceScanCustomPorts(
          settings[serviceScanCustomPortsSettingIndex]),
    );
    settings[comicSourceSettingsIndex] = normalizeComicSourceSettings(settings);
    settings[jmDownloadImageEncodingSettingIndex] =
        normalizeJmDownloadImageEncoding(
            settings[jmDownloadImageEncodingSettingIndex]);
    settings[favoriteQueryDisplayOrderSettingIndex] =
        FavoriteQueryDisplayOrder.fromSettings(settings).value;
    settings[aiChineseReasoningSettingIndex] =
        normalizeAiChineseReasoningEnabled(
            settings[aiChineseReasoningSettingIndex]);
    // 写回也归一化：磁盘上的 settings 可能短于当前数组（老用户第一次导入），
    // `_ensureCurrentSettingsLength` 补进来的是空串而不是 `'0'` —— 不在这里
    // 归一化，那个空串会一直留在盘上（读的时候虽然也会被归一化，但"盘上值
    // 与默认值不一致"是后续误判的来源）。
    settings[exploreCachePolicySettingIndex] =
        normalizeExploreCachePolicy(settings[exploreCachePolicySettingIndex]);
    settings[aiCapabilityReadAppLogsSettingIndex] =
        normalizeAiCapabilityReadAppLogs(
            settings[aiCapabilityReadAppLogsSettingIndex]);
    settings[historyOpenModeSettingIndex] =
        normalizeHistoryOpenMode(settings[historyOpenModeSettingIndex]);
    settings[jmRecombineMemorySettingIndex] = normalizeJmRecombineMemoryLimit(
        settings[jmRecombineMemorySettingIndex]);
    // 059：写回也走同一归一化，短数组补进来的空串不会长期留在盘上。
    settings[readerBackgroundSettingIndex] = normalizeReaderBackgroundSetting(
        settings[readerBackgroundSettingIndex]);
    _syncArchiveRuntimeSettings();
    // 归一化也可能改到某些槽（例如老盘里的空串被补成默认值），这些同样属于
    // 本次改动，必须一并提交；否则盘上会留下“内存已归一化、文件还是脏值”的
    // 分裂状态。
    //
    // **必须替换，不能累加**：归一化可能是把 live 改回**已发布权威**（例如 174 被
    // 写成 `'true'`、规范成 `'0'`）。这种槽在第二次 capture 里会被判定“与权威一致”
    // 而从 pending 中**移除**，所以它返回的权威 pending 已经不含该槽；`addAll` 只会
    // 往里加，于是首次捕获的 `'true'` 留在 delta 里、原样写盘——规范化反而被绕过。
    //
    // 替换不丢别的调用方的差量：capture 返回的是共享 pending 的**完整副本**（含此前
    // 捕获但尚未成功落盘的本地差量），而两次 capture 之间没有 `await`，live 不会被
    // peer 插入改写。这正是“第一次 await 之前同步捕获”这条不变量成立的前提。
    delta
      ..clear()
      ..addAll(settingsCommit.captureSnapshotDelta());
    if (syncData) {}
    // 实际落盘交给共享协调器：只提交 delta 涉及的槽，与最新 disk 权威合并，
    // disk 同目录替换 + flush，再写 prefs 镜像，成功后发布 live。
    //
    // 与改动前“尽力而为写盘、prefs 失败才抛”的差别：这里 disk 写失败会回滚本次
    // 涉及的槽并抛 [SettingsCommitException]（继承 StateError），不再静默吞掉
    // ——“改完开关看起来成功、重启却回到旧值”正是本次要消灭的分裂。
    await settingsCommit.commitCapturedSnapshot(
      delta,
      reason: 'updateSettings',
    );
  }

  void _ensureCurrentSettingsLength() {
    final defaults = Appdata().settings;
    if (settings.length >= defaults.length) return;
    settings = [
      ...settings,
      ...defaults.skip(settings.length),
    ];
  }

  void writeFirstUse() async {
    var s = await SharedPreferences.getInstance();
    await s.setStringList("firstUse", firstUse);
  }

  Future<void> writeHistory() async {
    await QueryCollections.persistAppdata(this);
  }

  Future<void> writeData([bool sync = true]) async {
    await updateSettings();
    await writeHistory();
  }

  Future<bool> readEssentialData({
    SettingsCommitResetToken? resetToken,
  }) async {
    var s = await SharedPreferences.getInstance();
    try {
      AppStartupTrace.log('appdata.readEssentialData.start');
      await readSettings(s, resetToken: resetToken);
      if (s.getStringList("firstUse") != null) {
        var st = s.getStringList("firstUse")!;
        for (int i = 0; i < st.length; i++) {
          firstUse[i] = st[i];
        }
      }
      AppStartupTrace.log('appdata.readEssentialData.done');
      return firstUse[3] == "1";
    } catch (e) {
      AppStartupTrace.log('appdata.readEssentialData.failed: $e');
      return false;
    }
  }

  Future<void> readDeferredData() async {
    var s = await SharedPreferences.getInstance();
    try {
      AppStartupTrace.log('appdata.readDeferredData.start');
      searchHistory = s.getStringList("search") ?? [];
      favoriteTags = (s.getStringList("favoriteTags") ?? []).toSet();
      favoriteQueryMetadata = QueryCollections.metadataForFavorites(
          QueryCollections.decodeMetadata(
              s.getStringList(QueryCollections.metadataPreferenceKey) ?? []),
          favoriteTags);
      blockingKeyword = s.getStringList("blockingKeyword") ?? [];
      readImplicitData();
      AppStartupTrace.log('appdata.readDeferredData.done');
    } catch (e) {
      AppStartupTrace.log('appdata.readDeferredData.failed: $e');
    }
  }

  Future<bool> readData({SettingsCommitResetToken? resetToken}) async {
    try {
      final result = await readEssentialData(resetToken: resetToken);
      await readDeferredData();
      return result;
    } catch (e) {
      return false;
    }
  }

  Map<String, dynamic> toJson() => {
        "settings": settings,
        "firstUse": firstUse,
        "blockingKeywords": blockingKeyword,
        "favoriteTags": favoriteTags.toList(),
        QueryCollections.metadataPreferenceKey: QueryCollections.encodeMetadata(
            QueryCollections.metadataForFavorites(
                favoriteQueryMetadata, favoriteTags)),
      };

  bool readDataFromJson(Map<String, dynamic> json) {
    try {
      final rawSettings = json["settings"];
      if (rawSettings is! List) {
        return false;
      }
      final newSettings = rawSettings.map((value) => value.toString()).toList();
      final existingReaderPolicy =
          settings.elementAtOrNull(readerImagePipelineSettingIndex);
      _ensureCurrentSettingsLength();
      var downloadPath = settings[22];
      var authRequired = settings[13];
      for (var i = 0; i < settings.length && i < newSettings.length; i++) {
        settings[i] = newSettings[i];
      }
      settings[readerImagePipelineSettingIndex] =
          normalizeReaderImagePipelineSettings(
        newSettings.length > readerImagePipelineSettingIndex
            ? newSettings[readerImagePipelineSettingIndex]
            : existingReaderPolicy,
        // Old backups may include schema2 but predate this global field.
        // Explicit (even invalid) incoming fields are normalized on their own.
        missingLargeImagePolicy:
            ReaderImagePipelineSettings.tryParse(existingReaderPolicy)
                    ?.largeImagePolicy ??
                ReaderLargeImagePolicy.safeWhole,
        legacyComic: newSettings.length > readerHighQualityComicSettingIndex
            ? newSettings[readerHighQualityComicSettingIndex]
            : null,
        legacyIllust: newSettings.length > readerHighQualityIllustSettingIndex
            ? newSettings[readerHighQualityIllustSettingIndex]
            : null,
      );
      settings[managedDataSourceModeSettingIndex] =
          normalizeManagedDataSourceMode(
              settings[managedDataSourceModeSettingIndex]);
      settings[originalDownloadDirSettingIndex] = downloadPath;
      settings[localComicPathsSettingIndex] = encodeLocalComicPathList(
        decodeLocalComicPathList(settings[localComicPathsSettingIndex]),
      );
      settings[localLibraryCollectionShellSettingIndex] =
          encodeLocalCollectionShellPathMap(
        decodeLocalCollectionShellPathMap(
            settings[localLibraryCollectionShellSettingIndex]),
      );
      settings[localAlbumImageSortSettingIndex] = normalizeLocalAlbumImageSort(
          settings[localAlbumImageSortSettingIndex]);
      settings[localLibraryListSortSettingIndex] =
          normalizeLocalLibraryListSort(
              settings[localLibraryListSortSettingIndex]);
      settings[localDetailRecommendationSettingIndex] =
          normalizeLocalDetailRecommendationMode(
              settings[localDetailRecommendationSettingIndex]);
      settings[localLibraryShowAllDatabaseRecordsSettingIndex] =
          normalizeLocalLibraryShowAllDatabaseRecords(
              settings[localLibraryShowAllDatabaseRecordsSettingIndex]);
      settings[downloadedLibraryViewSettingIndex] =
          normalizeDownloadedLibraryView(
              settings[downloadedLibraryViewSettingIndex]);
      settings[localLibraryViewSettingIndex] =
          normalizeLocalLibraryView(settings[localLibraryViewSettingIndex]);
      settings[serviceDiscoveryModeSettingIndex] =
          normalizeServiceDiscoveryMode(
              settings[serviceDiscoveryModeSettingIndex]);
      settings[serviceDiscoveryMdnsFallbackSettingIndex] =
          normalizeServiceDiscoveryMdnsFallback(
              settings[serviceDiscoveryMdnsFallbackSettingIndex]);
      settings[appRuntimeModeSettingIndex] =
          normalizeAppRuntimeMode(settings[appRuntimeModeSettingIndex]);
      settings[remoteServerAddressSettingIndex] =
          settings[remoteServerAddressSettingIndex].trim();
      settings[serviceAdminPortSettingIndex] = normalizeServiceAdminPortValue(
          settings[serviceAdminPortSettingIndex]);
      settings[serviceScanCustomPortsSettingIndex] =
          encodeServiceScanCustomPorts(
        decodeServiceScanCustomPorts(
          settings[serviceScanCustomPortsSettingIndex],
        ),
      );
      settings[deleteBehaviorSettingIndex] =
          normalizeDeleteBehavior(settings[deleteBehaviorSettingIndex]);
      settings[externalToolOrderSettingIndex] =
          normalizeExternalToolOrderSetting(
              settings[externalToolOrderSettingIndex]);
      settings[externalToolVisibilitySettingIndex] =
          normalizeExternalToolVisibilitySetting(
              settings[externalToolVisibilitySettingIndex]);
      // Pixiv 下载设置：目录去掉首尾空白（空串 = 跟随 settings[22]）；
      // 模板空值回落到默认 `{title}`，避免设置数组里留空白串。
      settings[pixivDownloadDirSettingIndex] =
          settings[pixivDownloadDirSettingIndex].trim();
      settings[pixivDirNameTemplateSettingIndex] =
          normalizePixivDirNameTemplate(
              settings[pixivDirNameTemplateSettingIndex]);
      settings[pixivMultiPageZipSettingIndex] =
          normalizePixivMultiPageZip(settings[pixivMultiPageZipSettingIndex]);
      settings[illustLibraryViewSettingIndex] =
          normalizeIllustLibraryView(settings[illustLibraryViewSettingIndex]);
      settings[illustWaterfallColumnsSettingIndex] =
          normalizeIllustWaterfallColumnsSetting(
              settings[illustWaterfallColumnsSettingIndex]);
      settings[illustViewSwitcherPositionSettingIndex] =
          normalizeIllustViewSwitcherPosition(
              settings[illustViewSwitcherPositionSettingIndex]);
      settings[illustCardInfoSettingIndex] =
          normalizeIllustCardInfoTemplate(settings[illustCardInfoSettingIndex]);
      settings[readerHighQualityComicSettingIndex] =
          normalizeReaderHighQualityComic(
              settings[readerHighQualityComicSettingIndex]);
      settings[readerHighQualityIllustSettingIndex] =
          normalizeReaderHighQualityIllust(
              settings[readerHighQualityIllustSettingIndex]);
      settings[pixivTransferPolicyIndex] =
          normalizePixivTransferPolicy(settings[pixivTransferPolicyIndex]);
      settings[pixivFolderDeletePolicyIndex] = normalizePixivFolderDeletePolicy(
          settings[pixivFolderDeletePolicyIndex]);
      // 与 readSettings 同一行：导入路径也必须归一化（漏一处就会出现"导入后不生效"）。
      settings[illustSearchMatchTagsSettingIndex] =
          normalizeIllustSearchMatchTags(
              settings[illustSearchMatchTagsSettingIndex]);
      settings[exploreSelectionSettingIndex] =
          normalizeExploreSelectionJson(settings[exploreSelectionSettingIndex]);
      settings[pixivBookmarkQueueCountsSettingIndex] =
          normalizePixivBookmarkQueueCounts(newSettings
              .elementAtOrNull(pixivBookmarkQueueCountsSettingIndex));
      settings[pixivAuthorPreviewCountSettingIndex] =
          normalizePixivAuthorPreviewCount(newSettings
                  .elementAtOrNull(pixivAuthorPreviewCountSettingIndex))
              .toString();
      settings[pixivRelatedBatchSizeSettingIndex] =
          normalizePixivRelatedBatchSize(newSettings
                  .elementAtOrNull(pixivRelatedBatchSizeSettingIndex))
              .toString();
      settings[pixivRelatedModeSettingIndex] = normalizePixivRelatedMode(
          newSettings.elementAtOrNull(pixivRelatedModeSettingIndex));
      settings[comicSourceSettingsIndex] =
          normalizeComicSourceSettings(settings);
      // 导入路径里的 settings[75] 只做**幂等指针应用**，不在这里重开收藏上下文：
      // 真正的换根由 F2 的 root 租约（导入侧 `requestManagedDataRootSwitch`）
      // 或设置页入口负责，顺序是“租约冻结 → settle → 纯设置提交 → 换 runtime”。
      // 本函数（旧 JSON 恢复路径）只可能在无在飞上下文时被调用，因此这里是安全的
      // 初始化；若收藏上下文已经打开，`requestManagedDataRootSwitch` 会重新应用
      // 同一值（幂等），不会出现“先持久新 mode 再发现旧操作没结束”。
      setManagedDataSourceMode(settings[managedDataSourceModeSettingIndex]);
      settings[22] = downloadPath;
      settings[13] = authRequired;
      var newFirstUse = List<String>.from(json["firstUse"]);
      for (var i = 0; i < firstUse.length && i < newFirstUse.length; i++) {
        firstUse[i] = newFirstUse[i];
      }
      if (json["history"] != null) {
        history.readDataFromJson(json["history"]);
      }
      blockingKeyword = Set<String>.from(
              ((json["blockingKeywords"] ?? []) + blockingKeyword) as List)
          .toList();
      favoriteTags =
          Set.from((json["favoriteTags"] ?? []) + List.from(favoriteTags));
      favoriteQueryMetadata = QueryCollections.metadataForFavorites({
        ...favoriteQueryMetadata,
        ...QueryCollections.decodeMetadata(List<String>.from(
            json[QueryCollections.metadataPreferenceKey] ?? const <String>[])),
      }, favoriteTags);
      settings[favoriteQueryDisplayOrderSettingIndex] =
          FavoriteQueryDisplayOrder.fromSettings(settings).value;
      settings[aiChineseReasoningSettingIndex] =
          normalizeAiChineseReasoningEnabled(
              settings[aiChineseReasoningSettingIndex]);
      // 与 readSettings 同一行：导入路径也必须归一化（漏一处就会出现"导入后不生效"）。
      settings[exploreCachePolicySettingIndex] =
          normalizeExploreCachePolicy(settings[exploreCachePolicySettingIndex]);
      settings[aiCapabilityReadAppLogsSettingIndex] =
          normalizeAiCapabilityReadAppLogs(
              settings[aiCapabilityReadAppLogsSettingIndex]);
      // 052：历史点击打开方式与 readSettings 共用同一归一化函数。
      settings[historyOpenModeSettingIndex] =
          normalizeHistoryOpenMode(settings[historyOpenModeSettingIndex]);
      // 056：导入按备份值覆盖；缺失（052 之前的包）或非法值回落 128。
      settings[jmRecombineMemorySettingIndex] = normalizeJmRecombineMemoryLimit(
          newSettings.elementAtOrNull(jmRecombineMemorySettingIndex));
      // 059：阅读器背景色与 readSettings 共用同一归一化；81 属于导入前缀
      // 0..94，旧包会覆盖本机档位（既有前缀导入语义，不改白名单）。
      settings[readerBackgroundSettingIndex] = normalizeReaderBackgroundSetting(
          settings[readerBackgroundSettingIndex]);
      // 导入/恢复后，live 已经是“合并结果”的候选基线；先登记再落盘，避免
      // `writeData` 的 delta 把整份数组当成“本次改动”（那会回滚别人成功写的槽）。
      settingsCommit.registerColdReadBaseline(settings);
      // 不 await：`readDataFromJson` 是同步契约（既有调用方/测试按 bool 判断）。
      // 落盘失败会通过 [SettingsCommitCoordinator] 的阻断态与日志暴露，不会把
      // 半提交状态当成功——但这条旧 JSON 恢复路径本身不是 06 的导入入口，
      // 正式导入走 `UserDataTransfer` + `commitPatch`。
      unawaited(writeData(false));
      return true;
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "Appdata.readDataFromJson",
          "error reading appdata$e\n$s");
      readData();
      return false;
    }
  }

  final appSettings = _Settings();

  ReaderSettings readerSettings = ReaderSettings();

  bool read(dynamic key) => true;

  void save() {
    writeData();
  }
}

Appdata _createAppdata() {
  final data = Appdata();
  AiPromptTagSettingsController.instance.configureStorage(
    settingsProvider: () => data.settings,
    ensureStorageReady: () => data.ensureSettingsReady(),
    persistSettings: () => data.updateSettings(),
    // 06 S1：受保护三槽（132/137/180，含 136）的唯一提交入口。协调器负责
    // prepare/commit 两阶段、失败只撤本操作三槽、成功后才发布 live；
    // 标签控制器随后只读回并 notify，不再自己写这三槽。
    commitPromptTagSettings: (changes) =>
        data.settingsCommit.commitPromptTagPatch(changes),
  );
  return data;
}

var appdata = _createAppdata();

class ReaderSettings {
  int readerType = 0;
  int readerDirection = 0;
  int readingDirection = 0;
  double pageTurningInterval = 0.0;
  int preload = 0;
  String readingBounds = '';
}

Future<void> eraseCache({List<String>? types, bool onlyExpired = false}) =>
    io_tools.eraseCache();

Future<void> clearAppdata() async {
  // 06：组服务先冻结结构写入、恢复 pending，再依序清 legacy 与组上下文；
  // 设置重置在同一冻结窗口内执行。错误向上传播，不承诺跨库失败可以整体回滚。
  await LocalFavoriteGroupService.instance.runAppdataReset(
    persistResetCallback: () async {
      await appdata.settingsCommit.resetForAppDataClear(
        duringReset: (resetToken) async {
          var s = await SharedPreferences.getInstance();
          if (!await s.clear()) {
            throw StateError('SharedPreferences 清理失败，应用数据重置未完成');
          }
          var settingsFile = File("${App.dataPath}/settings");
          if (await settingsFile.exists()) {
            await settingsFile.delete();
          }
          appdata.history.clearHistory();
          appdata = _createAppdata();
          await appdata.readData(resetToken: resetToken);
          await eraseCache();
        },
      );
    },
  );
}

class _Settings {
  List<String> get _settings => appdata.settings;

  int get theme => int.parse(_settings[27]);

  set theme(int value) {
    appdata.settings[27] = value.toString();
  }

  int get darkMode => int.parse(appdata.settings[32]);

  set darkMode(int value) {
    appdata.settings[32] = value.toString();
  }

  int get comicTileDisplayType =>
      int.parse(appdata.settings[44].split(',').first);

  set comicTileDisplayType(int v) {
    var values = appdata.settings[44].split(',');
    if (values.length != 2) {
      values = ['0', '1.0'];
    }
    values[0] = v.toString();
    appdata.settings[44] = values.join(',');
  }

  int get comicsListDisplayType => int.parse(appdata.settings[25]);

  set comicsListDisplayType(int value) {
    appdata.settings[25] = value.toString();
  }

  String get initialSearchTarget => appdata.settings[63];

  set initialSearchTarget(String value) {
    appdata.settings[63] = value;
  }

  bool get reduceBrightnessInDarkMode => appdata.settings[18] == "1";

  set reduceBrightnessInDarkMode(bool value) {
    appdata.settings[18] = value ? "1" : "0";
  }

  bool get showPageInfoInReader => appdata.settings[57] == "1";

  set showPageInfoInReader(bool value) {
    appdata.settings[57] = value ? "1" : "0";
  }

  bool get showButtonsInReader => appdata.settings[4] == "1";

  set showButtonsInReader(bool value) {
    appdata.settings[4] = value ? "1" : "0";
  }

  bool get flipPageWithClick => appdata.settings[0] == "1";

  set flipPageWithClick(bool value) {
    appdata.settings[0] = value ? "1" : "0";
  }

  bool get fullyHideBlockedWorks => appdata.settings[83] == "1";

  set fullyHideBlockedWorks(bool value) {
    appdata.settings[83] = value ? "1" : "0";
  }

  int get cacheLimit => int.tryParse(appdata.settings[35]) ?? 500;

  set cacheLimit(int value) {
    appdata.settings[35] = value.toString();
  }
}
