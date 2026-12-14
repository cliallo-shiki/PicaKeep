import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'package:picakeep/base.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/comic_source/js_source/lookup.dart';
import 'package:picakeep/comic_source/js_source/settings_bridge.dart';
import 'package:picakeep/comic_source/js_source/sources.dart';
import 'package:picakeep/components/circular_iot_toggle.dart';
import 'package:picakeep/components/source_settings_list.dart';
import 'package:picakeep/foundation/comic_source_settings.dart';
import 'package:picakeep/foundation/comic_source_preferences.dart';
import 'package:picakeep/foundation/eh_site_filter_preference.dart';
import 'package:picakeep/foundation/explore/explore_bindings.dart';
import 'package:picakeep/foundation/explore/explore_models.dart';
import 'package:picakeep/foundation/log.dart';
import 'package:picakeep/foundation/source_settings_host.dart';
import 'package:picakeep/network/eh_network/eh_main_network.dart';
import 'package:picakeep/network/jm_network/jm_network.dart';
import 'package:picakeep/network/nhentai_network/nhentai_main_network.dart';
import 'package:picakeep/network/cookie_jar.dart';
import 'package:picakeep/pages/accounts/accounts_page.dart';
import 'package:picakeep/pages/accounts/js_source_login_page.dart';
import 'package:picakeep/pages/settings/js_sources_page.dart';
import 'package:picakeep/pages/settings/settings_common_widgets.dart';

/// 非内置源的设置存取入口（JS 源 → 源的 `.data`）。
///
/// ## 为什么按前缀硬判，而不是"试着问一问"
///
/// `custom_` 前缀被两类非内置源共用：JS 源是 `custom_js_<key>`，声明式源是
/// `custom_<key>`（`definition.dart:56` 用 `^custom_[a-z]...` 校验）。只按
/// `custom_` 匹配会把声明式源误认成 JS 源，反过来读 `JsSources.index` 里一个
/// 不存在的 key —— 症状是「设置页显示该源没有设置」，不报错、极难发现。
/// 所以这里**先判完整前缀 `custom_js_`**（[jsSourceSettingsHost] 内部就是这么判的）。
///
/// 声明式源当前没有设置数据模型（`definition.dart` 的字段白名单里没有
/// `settings`），返回 null，由调用方渲染成"协议还不支持"的说明。
SourceSettingsHost? nonBuiltInSettingsHostFor(ComicSource source) =>
    jsSourceSettingsHost(source.key);

/// 内置源标题行上显示的版本（应用自身版本）。
///
/// 为什么不在每个源上各写一次：内置源没有"源版本"这个概念，它是随应用发版的内置
/// 实现；用户想知道的是"我这个 App 里 Picacg 的实现是哪一版"。版本号从 `pubspec`
/// 读一次放这里，**读不到时显示空串而不是 `0.0.0`**——后者会让用户以为源出错了。
///
/// 读不到的情况真实存在：桌面端 `PackageInfo` 依赖原生插件，部分场景（测试、被
/// 其它宿主嵌入）拿不到，此时 `PackageInfoPlatform` 会抛错；`App.init` 里已尽力
/// 预取，这里只是同步兜底。
String _packageVersion = '';

/// 同步取应用版本（首次调用时尝试一次，之后走缓存）。
String get packageVersion => _packageVersion;

/// 预先读取版本号；`App.init` 与设置页 `initState` 都会调，重复调用无副作用。
Future<void> primePackageVersion() async {
  if (_packageVersion.isNotEmpty) return;
  try {
    final info = await PackageInfo.fromPlatform();
    // `version` 不含 build number（`+21` 那种），对用户来说正好。
    _packageVersion = info.version;
  } catch (error) {
    Log.warning('漫画源', '读取应用版本失败，内置源不显示版本：$error');
  }
}

/// 仅测试用：直接写入版本号，免去起插件通道。
@visibleForTesting
void setPackageVersionForTesting(String version) => _packageVersion = version;

// ── 「不再提示」与版本号比较：纯函数，供页面与测试共用 ─────────────────────────

/// 「不再提示」勾选存进 settings 的槽位。
///
/// ## 为什么占 224，而不是塞进 221 的漫画源 JSON
///
/// 这里原本想复用 221（`comicSourceSettingsIndex`，版本化漫画源 JSON）加一个
/// `disableHints` 字段——听起来最省事，但那个槽是**派生槽**：`ComicSourcePreferences`
/// 每次保存都用 `ComicSourceSettings.fromSettings(merged).writeTo(merged)` 按数据模型
/// 重新编码，`UserDataTransfer` 导入时同样整份重算。任何「不在数据模型里」的字段
/// 都会在**下一次保存任何来源设置时被静默清掉**——表现为「勾了不再提示，改个默认
/// 搜索源又开始弹」，这种 bug 极难定位。
///
/// 224 是 `kSettingsLayoutReservedRanges` 里「其他/系统」段的预留槽（222–225，
/// owner 明确含「漫画源管理」，见 `settings_layout_map.dart`），默认值 `''`，正是
/// 「已登记、允许占用」的空位；本值只被本页读写，不参与任何派生重编码。
///
/// ⚠️ 记录值用**稳定的 ASCII 键名**（`disableSource` / `removeSource`）而不是中文
/// 文案：文案将来会改，键名改了会让已保存的「不再提示」全部失效。
const int confirmPreferenceIndex = 224;

const String _kDisableSourceKey = 'disableSource';
const String _kRemoveSourceKey = 'removeSource';

/// 哪一类确认支持「不再提示」。
enum ConfirmKind {
  /// 停用一个源（会暂停它的未完成联网下载）。
  disableSource,

  /// 删除一个自定源（只删源文件，不动本地内容）。
  removeSource,
}

/// 存进 settings 的稳定键名；未知类型返回 null（不写）。
String? stableKeyOf(ConfirmKind kind) => switch (kind) {
      ConfirmKind.disableSource => _kDisableSourceKey,
      ConfirmKind.removeSource => _kRemoveSourceKey,
    };

/// 一类确认当前的「不再提示」状态。
///
/// 内部用 `Set<String>` 而不是两个布尔：将来再加一类确认只要往枚举与映射里加一项，
/// 读写逻辑不用动。
class ConfirmSkipped {
  const ConfirmSkipped({this.skipped = const <String>{}});

  final Set<String> skipped;

  /// 从 settings 读；空串 / 脏值一律当作「什么都没跳过」。
  factory ConfirmSkipped.fromSettings(List<String> settings) =>
      ConfirmSkipped(skipped: decodeSkipped(settings));

  /// 解码 224 槽的值。
  ///
  /// 容错优先：值可能是手改的脏数据、也可能是旧版本用别的格式写的，任何解析失败
  /// 都退回空集合（= 全部照常提示），**不能**因为一个坏值让设置页崩掉。
  static Set<String> decodeSkipped(List<String> settings) {
    if (confirmPreferenceIndex >= settings.length) return const <String>{};
    final raw = settings[confirmPreferenceIndex].trim();
    if (raw.isEmpty) return const <String>{};
    // 形态一：逗号分隔
    if (!raw.startsWith('[')) {
      return {
        for (final part in raw.split(','))
          if (part.trim().isNotEmpty) part.trim()
      };
    }
    // 形态二：JSON 数组
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return {
          for (final item in decoded)
            if (item is String && item.isNotEmpty) item
        };
      }
    } catch (_) {
      // 落到下面返回空集合。
    }
    return const <String>{};
  }

  /// 编码回 224 槽：按枚举顺序固定输出，避免同一个集合写出两种字符串导致
  /// 「明明勾过又不生效」的比较困扰。
  static String encodeSkipped(Set<String> skipped) => [
        for (final kind in ConfirmKind.values)
          if (skipped.contains(stableKeyOf(kind))) stableKeyOf(kind),
      ].join(',');

  ConfirmSkipped withSkipped(ConfirmKind kind) {
    final next = {...skipped};
    final key = stableKeyOf(kind);
    if (key != null) next.add(key);
    return ConfirmSkipped(skipped: next);
  }
}

/// 某类确认是否已被用户要求「不再提示」。
bool _confirmSkipped(ConfirmKind kind, ConfirmSkipped state) {
  final key = stableKeyOf(kind);
  return key != null && state.skipped.contains(key);
}

/// 「不再提示」勾选框旁边的文字。
String promptTextFor(ConfirmKind kind) => switch (kind) {
      ConfirmKind.disableSource => '不再提示停用确认',
      ConfirmKind.removeSource => '不再提示删除确认',
    };

/// 停用源确认框的正文。
///
/// 原先是页面顶部常驻的一段说明；现在挪进确认框——只有真要停用的人才需要这段，
/// 平时不该占着标题下面最显眼的位置。
String disableSourceConfirmMessage(String name) =>
    '停用「$name」会暂停它未完成的联网下载。\n'
    '账号、设置与离线资料都会保留，重新启用后可手动继续下载。';

/// 删除自定源确认框的正文：把「什么会被删 / 什么一定保留」分开写清楚。
String removeSourceConfirmMessage(String name) =>
    '将删除源「$name」的安装文件，并从来源列表中移除该源。\n\n'
    '下载的漫画、收藏、历史与设置全部保留，不会因为删源被清掉。';

/// 源安装文件名里 key 的转义规则：与 `JsSourceStore._encodeKey` **逐字一致**。
///
/// 为什么不直接调 `store.readSource(key)`：这里只需要把「文件在哪」如实告诉用户，
/// 而 store 的读方法只返回内容、不暴露路径。两处转义规则必须一致，否则展示的路径
/// 会指向一个不存在的文件——所以两边用同一套 `[A-Za-z0-9_-]` 之外按 UTF-8
/// `%xx` 转义的规则，并在这里写明"改一处必须同步另一处"。
String _encodedSourceFileName(String key) {
  if (key.isEmpty) return key;
  return key.replaceAllMapped(
      RegExp(r'[^A-Za-z0-9_-]'),
      (match) => utf8
          .encode(match[0]!)
          .map((byte) => '%${byte.toRadixString(16).padLeft(2, '0')}')
          .join());
}

/// 从源文件文本里静态读出它声明的 `key`。
///
/// 为什么要在安装前单独读一遍：`JsSources.install` 只返回装好的 key，**装完之后
/// 才发现 key 不对就已经写盘了**。更新前先比对 key，才能做到「不一致就一个字节
/// 都不写」。解析方式与 `JsSources` 的安装流程一致：先静态找类名，再读类里的
/// `key = '...'` 字段——这里用正则取第一处，够用且不建引擎。
///
/// 读不出返回 null（源文件格式不对 / 没有声明 key），由调用方按「无法更新」处理。
String? declaredJsSourceKey(String jsText) {
  // 与 `js_source/sources.dart` 的 `_classNameOf` 同一形态；这里只用于定位后续
  // 字段，类名本身不参与判断。
  if (!RegExp(r'class\s+\w+\s+extends\s+ComicSource').hasMatch(jsText)) {
    return null;
  }
  for (final pattern in _jsSourceKeyPatterns) {
    final key = pattern.firstMatch(jsText)?.group(1)?.trim();
    if (key != null && key.isNotEmpty) return key;
  }
  return null;
}

/// 源里 `key` 字段的两种常见写法：`key = 'x'` 与 `get key => 'x'`。
final List<RegExp> _jsSourceKeyPatterns = <RegExp>[
  RegExp(r"""key\s*=\s*['"`]([^'"`\n]+)['"`]"""),
  RegExp(r"""get\s+key\s*(?:\(\s*\))?\s*=>\s*['"`]([^'"`\n]+)['"`]"""),
];

/// 是否是可直接请求的 http(s) 地址。
///
/// 只认 http/https：`JsSourceRecord.url` 来自源文件，是**不可信输入**，拼进 Dio
/// 之前必须过一次协议白名单，别让它变成 `file://` 之类的本地读取。
bool isHttpUrl(String value) {
  final uri = Uri.tryParse(value.trim());
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// 下载一个源文件（`JsSourceRecord.url` 指向的 `.js`）。
///
/// 单独的顶层函数是为了能在测试里整体替换：真实实现要走网络，而本仓的源更新
/// 目前没有可脱网验证的固定地址。
Future<String> fetchSourceText(String url) async {
  final fetcher = debugSourceFetcher;
  if (fetcher != null) return fetcher(url);
  final response = await Dio().get<String>(
    url,
    options: Options(
      responseType: ResponseType.plain,
      // 版本检查必须拿新内容，不能吃缓存。
      headers: const {'cache-time': 'no'},
      receiveTimeout: const Duration(seconds: 30),
    ),
  );
  final data = response.data;
  if (response.statusCode != 200 || data == null || data.trim().isEmpty) {
    throw StateError('下载源文件失败（HTTP ${response.statusCode}）');
  }
  return data;
}

/// 测试用：替换 [fetchSourceText] 的实现；传 null 恢复真实网络。
@visibleForTesting
Future<String> Function(String url)? debugSourceFetcher;

/// 版本号比较（`JsSourceRecord.version` ↔ 远端声明的版本）。
///
/// 为什么不用 `AppUpdateVersion`：那是**应用发版**的 SemVer 解析器，对 `1.0.6.1`
/// 这类四段版本、`1.1` 这类两段版本都会抛 `FormatException`——而来源里的版本号
/// 恰恰这两种都常见。源的版本号只用来判断"要不要更新"，不需要严格 SemVer 语义，
/// 所以这里按点分段、逐段数字比较，非数字段按字典序。
///
/// 返回 <0 表示 [a] 比 [b] 旧，0 相等，>0 更新。
int compareSourceVersion(String a, String b) {
  List<String> parts(String value) => value
      .trim()
      .replaceFirst(RegExp(r'^[vV]'), '')
      .split(RegExp(r'[.\-+]'))
      .where((part) => part.isNotEmpty)
      .toList();
  final left = parts(a);
  final right = parts(b);
  final length = left.length > right.length ? left.length : right.length;
  for (var i = 0; i < length; i++) {
    // 缺段按 0 处理：`1.2` 与 `1.2.0` 视为同版本。
    final l = i < left.length ? left[i] : '0';
    final r = i < right.length ? right[i] : '0';
    final ln = int.tryParse(l);
    final rn = int.tryParse(r);
    if (ln != null && rn != null) {
      if (ln != rn) return ln.compareTo(rn);
      continue;
    }
    // 数字段优先于非数字段（`1.0` > `1.0-beta`），与 SemVer 的先验式语义一致。
    if (ln != null) return 1;
    if (rn != null) return -1;
    final compared = l.toLowerCase().compareTo(r.toLowerCase());
    if (compared != 0) return compared;
  }
  return 0;
}

/// Embedded in the settings shell, so narrow back and wide split navigation
/// share the same title and route lifecycle as every other settings category.
class ComicSourcesSettings extends StatefulWidget {
  const ComicSourcesSettings({super.key});
  @override
  State<ComicSourcesSettings> createState() => _ComicSourcesSettingsState();
}

class _ComicSourcesSettingsState extends State<ComicSourcesSettings> {
  bool _busy = false;
  ComicSourceSettings get _config =>
      ComicSourceSettings.fromSettings(appdata.settings);

  /// 已经「不再提示」的确认类型（见 [ConfirmSkipped]）。
  ///
  /// 初值在 [initState] 里从 settings 同步读一次：本页是长列表，每个源标题行的
  /// 开关都要读它，放进 build 里逐项解析会比「一次读一个字符串」贵得多。
  ConfirmSkipped _skipped = const ConfirmSkipped();

  /// **可折叠**源（= 内置源）的标题行展开状态。
  ///
  /// ## 为什么只有内置源折叠（2026-12-09 用户明确要求后改）
  ///
  /// - **内置源折叠**：它们的设置项多（Picacg 有 API 分流 / 图片品质 / 两处排序 /
  ///   头像框 / 签到，E-Hentai 有站点 / 原图 / 内容警告 / 副标题 / 站点过滤器 /
  ///   Profile），一个源展开就占掉大半屏；6 个内置源如果全展开，会把下面的自定源
  ///   挤到很远。
  /// - **自定源恒展开**：每源内容通常只有「登录」一行 + 少量源自己声明的设置项，
  ///   全部平铺反而更好扫；用户也明确说过「不想每个源都折一次、不要那个箭头」
  ///   （原话：「干脆全展开吧，只有内置源是不展开的，然后这个展开的图标就不用显示了」）。
  ///
  /// 也就是说：折叠这件事**不再由用户逐个决定**，而是由源的类型决定。这个集合因此
  /// 只存内置源的 key（自定源永远不会进来，见 [_isExpanded]）。
  ///
  /// 性能前提见 `_sourceContent` 的文档（「31 个自定源全展开不会建 31 个引擎」）：
  /// 展开只是多画 `ListTile` 与内存查表，不会让进页时批量建 JS 引擎。
  final Set<String> _expanded = <String>{};

  /// 这个源的展开内容是不是「可折叠」的。
  ///
  /// 判据是**源的身份**（是不是内置源），不是 `source.key` 的字符串比较——key 的
  /// 命名规则将来会变，而「内置 / 自定」是产品语义。`ComicSource.builtIn` 是内置
  /// 源的权威清单，页面里已有多处（`_sourceContent` / `_sourceVersion` /
  /// `_editSource`）用同一判据，这里不另造一把尺子。
  bool _sourceIsCollapsible(ComicSource source) =>
      ComicSource.builtIn.contains(source);

  /// 每个源的折叠展开状态由这片页面自己持有，**不用 `ExpansionTile`**：
  /// 标题行要放开关 + 三个图标按钮，`ExpansionTile` 的 trailing 只有一个位置，
  /// 靠自定义 `controlAffinity` 再塞一排按钮会把「点标题行展开」的手势和按钮
  /// 抢来抢去。手写标题行 + 条件渲染 children，行为最直白。
  ///
  /// 不可折叠的源（自定源）恒返回 true，且**完全不读 [_expanded]**：
  /// 这样即使某次折叠留下的 key 还在集合里（例如把内置源当成自定源判定的历史
  /// 状态），也影响不到自定源。
  bool _isExpanded(ComicSource source) {
    if (!_sourceIsCollapsible(source)) return true;
    return _expanded.contains(source.key);
  }

  /// 只对可折叠源生效；自定源调用它是无操作（`onTap` 已是 null，见 `_sourceBlock`）。
  void _toggleExpanded(ComicSource source) => setState(() {
        if (!_expanded.remove(source.key)) _expanded.add(source.key);
      });

  @override
  void initState() {
    super.initState();
    _skipped = ConfirmSkipped.fromSettings(appdata.settings);
    // 内置源标题行的版本徽章是应用版本；读不到时留空（见 [packageVersion]）。
    unawaited(primePackageVersion().then((_) {
      if (mounted) setState(() {});
    }));
  }

  Future<void> _perform(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await operation();
    } catch (error) {
      if (mounted) _message('操作失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
  /// 删除 / 停用前的通用二次确认（不支持「不再提示」的场合用它，如清 Cookie）。
  Future<bool> _confirm(String title, String message) async =>
      await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
                title: Text(title),
                content: Text(message),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('确认')),
                ],
              )) ==
      true;

  /// 记下「不再提示」并落盘。
  ///
  /// ## 为什么**不 await**（调用方执行 `unawaited(_skipConfirm(kind))`）
  ///
  /// 「不再提示」只是一个偏好，用户真正等的是**这次操作本身**（删源 / 停用）。
  /// settings 的写盘走 `SettingsCommitCoordinator` 的串行队列，还会先读一次权威
  /// 设置文件；把操作押在它后面，等于让「点确定 → 源消失」多等一次磁盘往返，
  /// 慢磁盘上可感知。这里改成"内存先生效、落盘异步"，代价是写盘失败时那句提示
  /// 可能丢（下次多弹一次确认），完全可以接受。
  ///
  /// 失败只记日志、不打断用户：一次已成功的停用不该被报成"操作失败"。
  Future<void> _skipConfirm(ConfirmKind kind) async {
    // 内存立即生效：同一帧内再触发同类确认时 [ConfirmSkipped] 已经是新状态。
    setState(() => _skipped = _skipped.withSkipped(kind));
    try {
      final next = ConfirmSkipped.encodeSkipped(_skipped.skipped);
      await ComicSourcePreferences.save({confirmPreferenceIndex: next});
    } catch (error) {
      Log.warning('漫画源', '保存「不再提示」失败：$error');
    }
  }

  /// 确认类操作的统一入口：[kind] 已被「不再提示」时直接放行，否则弹对话框。
  ///
  /// 对话框里有「不再提示」勾选框；勾上并确认后立刻**异步**落盘（见 [_skipConfirm]），
  /// 下一次同类操作不再弹。这个函数只回"用户是不是点了确认"，不修改任何源状态——
  /// 真正的停用 / 删除由调用方自己做，这样"哪些操作值得等"由调用方决定。

  Future<bool> _confirmOnce({
    required ConfirmKind kind,
    required String title,
    required String message,
    String confirmLabel = '确定',
  }) async {
    if (_confirmSkipped(kind, _skipped)) return true;
    var skip = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(title),
          // 说明文字 + 「不再提示」勾选：勾选框与正文放在同一个 content 里，
          // 动作按钮保持 Material 的固定顺序（取消在左、确定在右）。
          //
          // ⚠️ 必须可滚动：320dp 宽 + 2× 字号时，正文（两三行中文）加勾选框行会
          // 超过对话框的可用高度，`Column` 直接溢出 78px（实测）。`AlertDialog`
          // 的 content 不做滚动，这里自己包一层。
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(message),
                const SizedBox(height: 8),
                InkWell(
                  onTap: () => setDialogState(() => skip = !skip),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Checkbox(
                          value: skip,
                          visualDensity: VisualDensity.compact,
                          onChanged: (value) =>
                              setDialogState(() => skip = value ?? false),
                        ),
                        Expanded(child: Text(promptTextFor(kind))),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(confirmLabel)),
          ],
        ),
      ),
    );
    if (confirmed != true) return false;
    if (skip) unawaited(_skipConfirm(kind));
    return true;
  }

  /// 启用 / 停用一个源。
  ///
  /// 停用要确认：源码里会调 `OnlineDownloadManager.pauseSource`，正在联网下载的
  /// 章节会停住（账号、设置、离线资料都保留，重新启用后可手动继续）。
  Future<void> _setSourceEnabled(ComicSource source, bool enabled) async {
    if (enabled) {
      await _perform(() => ComicSourcePreferences.setEnabled(source, true));
      return;
    }
    final ok = await _confirmOnce(
      kind: ConfirmKind.disableSource,
      title: '停用「${source.name}」？',
      message: disableSourceConfirmMessage(source.name),
    );
    if (!ok) return;
    await _perform(() => ComicSourcePreferences.setEnabled(source, false));
  }

  /// 删除一个自定源：只删该源的安装文件与内存注册，**不动任何本地内容**。
  ///
  /// 删除用的是既有的 `JsSources.remove`（删 `.js` / `.data` / 该源 cookie 目录 +
  /// 从索引移除 + 释放引擎），再 `refreshJsSourceRegistrations` 把来源列表里的
  /// 那一项摘掉，免重启。下载的漫画在下载目录、收藏 / 历史在各自数据库，都不归
  /// 源文件管，所以对话框里把这一点写死，避免用户以为「删源 = 清空收藏」。
  Future<void> _removeSource(ComicSource source) async {
    final record = jsSourceRecordFor(source.key);
    if (record == null) {
      _message('该源的安装信息缺失，无法删除');
      return;
    }
    final ok = await _confirmOnce(
      kind: ConfirmKind.removeSource,
      title: '删除源「${source.name}」',
      message: removeSourceConfirmMessage(record.name),
      confirmLabel: '删除',
    );
    if (!ok) return;
    await _perform(() async {
      await JsSources.remove(record.key);
      ComicSource.refreshJsSourceRegistrations(); // 热注册，免重启。
      _expanded.remove(source.key);
      if (mounted) setState(() {});
      _message('已删除源「${record.name}」');
    });
  }

  /// 编辑一个自定源的 `.js` 源文件。
  ///
  /// ## 为什么是「查看源码」而不是 venera 那样原地改
  ///
  /// venera 提供 `_EditFilePage` 直接改文件、退出时写回。本仓的 `.js` 并不是"用户
  /// 手写的配置"，而是**一支要装进引擎再重新解析的源**：改完必须重装（重新读取
  /// key / version / settings / account 元信息、重建索引），否则源文件与索引里的
  /// 元信息立刻不一致（典型症状：版本号变了但界面还是旧版本、设置面板按旧声明画）。
  /// 现在没有「重装同一 key 的已装源」入口，所以这里只把源码与安装路径如实展示，
  /// 并说明改动方式 —— **不做一个保存后必然让索引失真的编辑器**。
  Future<void> _showSourceCode(ComicSource source) async {
    final jsKey = jsKeyOfSourceKey(source.key);
    final store = JsSources.store;
    if (jsKey == null || store == null) {
      _message('该源的存储尚未初始化');
      return;
    }
    final file = '${store.rootDir.path}${Platform.pathSeparator}'
        '${_encodedSourceFileName(jsKey)}.js';
    final text = await store.readSource(jsKey);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final colorScheme = Theme.of(dialogContext).colorScheme;
        // 源码可能几百 KB：包一层可滚动的只读文本区，不塞进 SelectableText 直接
        // 渲染（大文件一次性排版会卡）。
        final preview = (text ?? '')
            .split('\n')
            .take(40)
            .join('\n');
        return AlertDialog(
          title: Text('${source.name} 的源文件'),
          content: SizedBox(
            width: 560,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(file,
                    style: TextStyle(
                        fontSize: 12, color: colorScheme.outline)),
                const SizedBox(height: 4),
                Text(
                  text == null
                      ? '源文件读取失败（可能已被删除），建议重新安装该源。'
                      : '共 ${text.length} 字符；下面是前 40 行。',
                  style: TextStyle(fontSize: 12, color: colorScheme.outline),
                ),
                const SizedBox(height: 8),
                if (preview.isNotEmpty)
                  Flexible(
                    child: SingleChildScrollView(
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: SelectableText(
                          preview,
                          style: const TextStyle(
                              fontFamily: 'monospace', fontSize: 11),
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                const Text(
                  '修改源请用新版本文件重新安装（JS 自定义源 → 从文件导入）：'
                  '直接改文件不会更新安装索引里的版本号与能力声明，'
                  '界面会继续显示旧信息。',
                  style: TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('关闭')),
          ],
        );
      },
    );
  }

  /// 更新一个自定源：检查更新并重装。
  ///
  /// 更新地址只有一个来源——安装时记下的 `JsSourceRecord.url`（venera 同名字段）。
  /// 没有它就没有可用的下载地址，这时**如实说明**，不去猜仓库、不去拼地址。
  /// 重装走 `JsSources.install`：同 key 覆盖即「升级」，源数据（`.data`）不动；
  /// 新文件重新解析出 key 与旧 key 不同时拒绝替换，避免把没装上的内容留在磁盘上。
  Future<void> _updateSource(ComicSource source) async {
    final record = jsSourceRecordFor(source.key);
    if (record == null) {
      _message('该源的安装信息缺失，无法更新');
      return;
    }
    final url = record.url.trim();
    if (!isHttpUrl(url)) {
      _message('该源没有声明更新地址（URL），无法在线更新');
      return;
    }
    await _perform(() async {
      final text = await fetchSourceText(url);
      final previous = JsSources.index[record.key];
      // 更新语义是「同一 key 的新文件覆盖旧文件」（与手工重装一致，`JsSources.install`
      // 对同 key 就是静默覆盖）。
      //
      // ⚠️ 这里**不传** `refuseExistingKey`：那会把"升级"变成"key 冲突"。但默认
      // 覆盖还留着一个坑——新文件声明的 key 与旧文件不同时，install 会把它当成
      // **另一个源**装进来，旧源原样留着，用户会看到两个同名（不同 key）的源。所以
      // 先看新文件自己声明的 key：不一致就整体拒绝，一个字节都不写。
      final declaredKey = declaredJsSourceKey(text);
      if (declaredKey == null) {
        throw StateError('新版本里找不到 extends ComicSource 的源类，已取消');
      }
      if (declaredKey != record.key) {
        throw StateError(
            '新版本声明的 key 是「$declaredKey」，与当前源「${record.key}」不一致，已取消');
      }
      final key = await JsSources.install(text, sourceUrl: url);
      if (key == null) throw StateError('新版本安装失败，原源保持不变');
      ComicSource.refreshJsSourceRegistrations();
      final updated = JsSources.index[key] ?? previous;
      if (mounted) setState(() {});
      _message('已更新到 v${updated?.version ?? ''}');
    });
  }

  Widget _select(String title, String value, Map<String, String> options,
          Future<void> Function(String) save) =>
      ListTile(
        title: Text(title),
        subtitle: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: DropdownButtonFormField<String>(
              initialValue:
                  options.containsKey(value) ? value : options.keys.firstOrNull,
              isExpanded: true,
              items: options.entries
                  .map((entry) => DropdownMenuItem(
                      value: entry.key, child: Text(entry.value)))
                  .toList(),
              onChanged: _busy
                  ? null
                  : (value) {
                      if (value != null) _perform(() => save(value));
                    },
            )),
      );
  Widget _slotSelect(String title, int index, Map<String, String> options) =>
      _select(title, appdata.settings[index], options,
          (value) => ComicSourcePreferences.save({index: value}));
  Widget _slotSwitch(String title, int index, {String? description}) =>
      SwitchListTile(
        title: Text(title),
        subtitle: description == null ? null : Text(description),
        value: appdata.settings[index] == '1',
        onChanged: _busy
            ? null
            : (value) => _perform(
                () => ComicSourcePreferences.save({index: value ? '1' : '0'})),
      );
  Widget _checkIn(ComicSource source) => Column(children: [
        SwitchListTile(
          title: const Text('自动签到'),
          subtitle: Text(ComicSourceCheckIn.instance.platformDescription),
          value: _config.automaticCheckIn[source.key] == true,
          onChanged: _busy || !source.isEnabled || Platform.isIOS
              ? null
              : (value) => _perform(() async {
                    final config = _config;
                    config.automaticCheckIn[source.key] = value;
                    await ComicSourcePreferences.saveConfig(config,
                        sourceKey: source.key);
                  }),
        ),
        ListTile(
          title: const Text('立即尝试签到'),
          subtitle: ValueListenableBuilder<Map<String, String>>(
            valueListenable: ComicSourceCheckIn.instance.statuses,
            builder: (_, status, __) =>
                Text(status[source.key] ?? '手动尝试会提交该账号的签到请求'),
          ),
          trailing: const Icon(Icons.today),
          onTap: _busy || !source.isEnabled || !source.isLoggedIn
              ? null
              : () => _perform(() async {
                    final res = await ComicSourceCheckIn.instance
                        .run(source.key, manual: true);
                    if (mounted) {
                      _message(res.success
                          ? res.subData?.toString() ?? '签到成功'
                          : res.errorMessageWithoutNull);
                    }
                  }),
        ),
      ]);

  /// 非内置源的设置区：venera 风格的朴素 ListTile 列表。
  ///
  /// 分两种情形，都是**如实说明**而不是统一显示"没有设置"：
  /// - JS 源：交给 [SourceSettingsList] 渲染源声明的 select / switch / input；
  /// - 声明式源：`definition.dart` 的字段白名单里**没有** `settings`，协议层面
  ///   还不存在声明式设置。若也套面板，会显示"该源没有提供可调整的设置"——
  ///   那是把"协议还没支持"说成"这个源没有设置"，误导用户。
  List<Widget> _nonBuiltInSettings(ComicSource source) {
    final host = nonBuiltInSettingsHostFor(source);
    if (host is JsSourceSettingsHost) {
      // JS 源列表尚未装载时索引是空的，`declaredSettings` 自然为空。这时渲染
      // 面板会显示"没有设置"，同样是误导——把"没装载"单独说清楚。
      if (!host.isAvailable) {
        return const [
          ListTile(
            title: Text('设置项暂不可用'),
            subtitle: Text('该源的安装信息还没装载完成，请重启应用后再试'),
          ),
        ];
      }
      return [
        SourceSettingsList(
          host: host,
          busy: _busy,
          emptyHint: '该源没有提供可调整的设置',
          onSaveError: (error) => _message('设置保存失败：$error'),
        ),
      ];
    }
    return const [];
  }

  List<Widget> _preferences(ComicSource source) => switch (source.key) {
        'picacg' => [
            _select(
                'API分流',
                source.data['appChannel']?.toString() ?? '3',
                {'1': '分流1', '2': '分流2', '3': '分流3'},
                (value) => ComicSourcePreferences.saveSourceData(
                    source, 'appChannel', value)),
            _select(
                '站点图片品质',
                source.data['imageQuality']?.toString() ?? 'original',
                {'low': '低', 'middle': '中', 'high': '高', 'original': '原图'},
                (value) => ComicSourcePreferences.saveSourceData(
                    source, 'imageQuality', value)),
            _slotSelect('搜索及分类默认排序', 1,
                {'dd': '新到旧', 'da': '旧到新', 'ld': '最多喜欢', 'vd': '最多指名'}),
            _slotSelect('网络收藏排序', 30, {'0': '旧到新', '1': '新到旧'}),
            _slotSwitch('显示头像框', 5),
            _checkIn(source),
          ],
        'ehentai' => [
            _slotSelect('画廊站点', 20, {'0': 'e-hentai.org', '1': 'exhentai.org'}),
            _slotSwitch('优先加载源站原图', 29,
                description: '原图不可用时使用站点缩放图；与阅读器显示清晰度分别设置'),
            _slotSwitch('忽略内容警告', 47),
            _slotSwitch('优先显示副标题', 78, description: '在线详情与已下载画廊的展示标题，保留原目录及ID'),
            SwitchListTile(
              title: const Text('忽略站点过滤器'),
              subtitle: const Text(ehSiteFilterBypassDescription),
              value: readEhSiteFilterBypass(source: source),
              onChanged: _busy
                  ? null
                  : (enabled) => _perform(
                      () => writeEhSiteFilterBypass(source, enabled)),
            ),
            ListTile(
                title: const Text('网页配置 Profile'),
                subtitle: const Text('读取该站点账号的真实配置；可选择不修改'),
                trailing: const Icon(Icons.chevron_right),
                onTap: source.isEnabled
                    ? () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const EhProfileSettingsPage()))
                    : null),
          ],
        'jm' => [
            _slotSwitch('自动选择API域名', 15,
                description: '关闭时保留手选线路；404不自动换域。已登录账号仍恢复会话'),
            _slotSelect('API分流', 17, {
              for (var i = 0; i < appdata.settings[85].split(',').length; i++)
                '$i': '分流${i + 1} · ${appdata.settings[85].split(',')[i]}'
            }),
            ListTile(
                title: const Text('手填API域名清单'),
                subtitle: Text(appdata.settings[85]),
                onTap: () => _editDomains()),
            _select('图片分流', appdata.settings[37], {
              '0': '分流1',
              '1': '分流2',
              '2': '分流3',
              '3': '分流4'
            }, (value) async {
              final result =
                  await JmNetwork().updateImgUrl(int.parse(value) + 1);
              if (result.error) {
                throw StateError(result.errorMessageWithoutNull);
              }
              await ComicSourcePreferences.save({37: value, 86: result.data},
                  sourceKey: 'jm');
            }),
            _slotSelect('收藏夹漫画排序', 42, {'0': '最新收藏', '1': '最新更新'}),
            ListTile(
              title: const Text('更新API域名与客户端版本'),
              subtitle: Text('当前请求版本 ${appdata.settings[89]}'),
              trailing: const Icon(Icons.update),
              onTap: _busy || !source.isEnabled
                  ? null
                  : () => _perform(() async {
                        final update =
                            await JmNetwork().prepareApiDomainUpdate();
                        if (update.error) {
                          throw StateError(update.errorMessageWithoutNull);
                        }
                        await ComicSourcePreferences.save(update.data,
                            sourceKey: 'jm');
                        if (mounted) _message('域名与客户端版本已更新');
                      }),
            ),
            _checkIn(source),
          ],
        'nhentai' => [
            ListTile(
              title: const Text('清除此源全部Cookie'),
              subtitle: const Text('仅 nhentai.net 及其子域；正常退出仍只清认证JWT'),
              trailing: const Icon(Icons.delete_outline),
              onTap: _busy
                  ? null
                  : () => _perform(() async {
                        if (!await _confirm('清除NH Cookie',
                            '将清除 nhentai.net 及子域的全部Cookie，并退出此源账号。其它源、下载与收藏保留。')) {
                          return;
                        }
                        final network = NhentaiNetwork();
                        final jar = network.cookieJar ??
                            SingleInstanceCookieJar.instance ??
                            (throw StateError('Cookie存储尚未初始化'));
                        final logged = network.logged;
                        try {
                          await ComicSourcePreferences.clearCookieFamily(
                              source, jar, 'nhentai.net', logout: () async {
                            await source.account?.logout?.call();
                          });
                        } catch (_) {
                          network.logged = logged;
                          rethrow;
                        }
                      }),
            ),
          ],
        _ => [],
      };

  Future<void> _editDomains() async {
    var domainText = appdata.settings[85];
    final value = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('API域名清单'),
              content: TextFormField(
                  initialValue: domainText,
                  onChanged: (value) => domainText = value,
                  decoration: const InputDecoration(helperText: '逗号分隔域名，不含路径'),
                  maxLines: 3),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, domainText),
                    child: const Text('保存'))
              ],
            ));
    if (value == null) return;
    await _perform(() async {
      final hosts = value
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (hosts.isEmpty ||
          hosts.any((s) => !RegExp(r'^[A-Za-z0-9.-]+$').hasMatch(s))) {
        throw StateError('请输入有效域名');
      }
      await ComicSourcePreferences.save({85: hosts.join(','), 17: '0'},
          sourceKey: 'jm');
    });
  }

  // ── 页面结构 ───────────────────────────────────────────────────────────
  //
  // 对齐 venera `comic_source_page.dart`：**添加入口在最上面**，紧贴标题栏下方；
  // 源条目每条只有一行标题（名字 + 版本徽章 + 开关 + 编辑/更新/删除），内容在
  // 展开后才画。改动前添加入口在页面最底部、每个源展开区里还有一条「启用此源」
  // 开关和三种登录方式的裸露列表——三处都在整页最高、最不明显的位置。
  @override
  Widget build(BuildContext context) {
    // R18 关闭时隐藏源的整块都不渲染（计划 §5.4 #5）；不是内置源的声明式 / JS
    // 源不受影响，与改动前同一判据。
    final builtIn = ComicSource.builtIn.where((s) => s.isListed).toList();
    final custom = ComicSource.sources
        .where((s) => s.isListed && !ComicSource.builtIn.contains(s))
        .toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (_busy) const LinearProgressIndicator(),
      _addSourceTile(),
      _select('默认搜索源', _config.defaultSearchSource, {
        // 40 号计划 §5.4 #5：只列可见源；隐藏源不应作为默认搜索源选项出现。
        for (final source in ComicSource.sources
            .where((s) => s.searchPageData != null && s.isListed))
          source.key: source.name
      }, (value) async {
        final config = _config;
        config.defaultSearchSource = value;
        await ComicSourcePreferences.saveConfig(config);
      }),
      ListTile(
          title: const Text('关联页面可见性与顺序'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => const ComicSourcePagesSettingsPage()))),
      if (builtIn.isNotEmpty) const SettingsSectionDivider(),
      if (builtIn.isNotEmpty)
        const SourceSectionHeader('内置源'),
      for (final source in builtIn) ..._sourceBlock(source),
      // 自定源这一块**总是画**（没有源时也画）：标题 + 一句「还没有自定源」。
      // 「还没有...」这类空状态的存在意义就是告诉用户"这里本该有内容"，整块不画
      // 反而让人以为页面少了一段（改动前的实现在无自定源时只留标题、不画引导）。
      const SettingsSectionDivider(),
      ..._customSection(custom),
    ]);
  }

  /// 自定源那一块：分组标题（带数量）+ 每源一行标题 + **恒展开**的内容。
  ///
  /// 「还没有自定源」时只留一句引导而不是画一个空标题：空标题会让用户以为这里
  /// 本该有内容却没加载出来。
  List<Widget> _customSection(List<ComicSource> custom) {
    if (custom.isEmpty) {
      return const [
        SourceSectionHeader('自定源'),
        ListTile(
          leading: Icon(Icons.layers_outlined),
          title: Text('还没有自定源'),
          subtitle: Text('点上面的「添加自定源」安装 venera 格式的 .js 源'),
        ),
      ];
    }
    return [
      SourceSectionHeader('自定源', count: custom.length),
      for (final source in custom) ..._sourceBlock(source),
    ];
  }

  /// 顶部「添加自定源」入口。
  ///
  /// ## 为什么这里是"一条入口"，而不是 venera 那一整块添加区
  ///
  /// venera 的添加区由四部分组成：URL 输入框 + 「漫画源列表」（`index.json` 源仓库）+
  /// 「使用配置文件」（选本地 `.js`）+ 「帮助」（打开文档）+ 「检查更新」（批量比对
  /// 源仓库版本）。这四样背后分别是 venera 自己的源仓库、文档站点与批量更新链路，
  /// **本仓一个都没有**：
  /// - 源仓库：`JsSourcesPage` 里「从仓库导入」仍是标注「P1 支持」的占位；
  /// - 配置文件：本仓真实存在（`JsSourcesPage` 的「从文件导入」）；
  /// - 帮助：本仓没有源开发文档；
  /// - 检查更新：venera 的批量更新依赖源仓库的版本表；本仓只能逐个源用它自己声明
  ///   的 `url` 检查（标题行上的「更新」按钮），没有可批量的来源。
  ///
  /// 所以这里只放**真实存在的那一条**：点进去是既有的 JS 源安装页。位置与 venera
  /// 一致——整页最上面，紧贴标题栏下方（改动前它在页面最底部）。
  Widget _addSourceTile() => ListTile(
        leading: const Icon(Icons.dashboard_customize_outlined),
        title: const Text('添加自定源'),
        subtitle: const Text('安装 venera 格式的 .js 源；声明式源走下方分类'),
        trailing: const Icon(Icons.add),
        onTap: () => _openPage(const JsSourcesPage()),
      );

  /// 一个源的完整体：venera 式标题行 + （展开时）内容。
  ///
  /// ⚠️ 内置源与自定源共用同一套标题行，**内容部分分别由 `_preferences()` /
  /// `_nonBuiltInSettings()` 产出，两者内部一个字没改**。
  ///
  /// ## 折叠只属于内置源
  ///
  /// [collapsible] 决定标题行画不画展开箭头、点标题行是否切换；[expanded] 决定
  /// 内容画不画。两者都由源的类型推出来（见 [_sourceIsCollapsible] / [_isExpanded]），
  /// 不再由用户逐个决定——自定源恒为「无箭头 + 恒展开」。
  List<Widget> _sourceBlock(ComicSource source) {
    final collapsible = _sourceIsCollapsible(source);
    final expanded = _isExpanded(source);
    return [
      _SourceHeaderRow(
        source: source,
        version: _sourceVersion(source),
        enabled: source.isEnabled,
        collapsible: collapsible,
        expanded: expanded,
        busy: _busy,
        onToggleExpanded: () => _toggleExpanded(source),
        onToggleEnabled: (enabled) => _setSourceEnabled(source, enabled),
        onEdit: () => _editSource(source),
        onUpdate: () => _updateSource(source),
        onDelete: () => _removeSource(source),
      ),
      // 内容只画一次：`expanded` 已经把「不可折叠 → true」算进去了，这里不再重复
      // 判类型。
      if (expanded) ..._sourceContent(source),
      const Divider(height: 1),
    ];
  }

  /// 展开后的内容。内置源走 `_preferences()`，自定源走登录一行 + 声明式设置。
  ///
  /// ## 为什么「31 个自定源全展开」不会建 31 个 JS 引擎
  ///
  /// 展开区里的每一块都只读**内存**，一条路上都没有 `JsSources.runtimeFor`：
  ///
  /// 1. `_loginTile` → `sourceAccountLoggedIn`：读 `ComicSource.isLoggedIn`
  ///    （`data['token']`）与 `JsSources.dataOf(jsKey)['account']`——后者是
  ///    `_dataCache` 里的内存表，`putIfAbsent` 式懒创建，不碰磁盘也不建引擎。
  ///    **账号能力探测**（`ComicSource.accountCapabilityFor`，老源才会建引擎）只在
  ///    点进 `JsSourceLoginPage` 时对**那一个**源调用，不在本页展开区里。
  /// 2. `_nonBuiltInSettings` → `JsSourceSettingsHost.declarations`：读
  ///    `JsSources.index[jsKey].declaredSettings`，即安装期登记进索引的声明；
  ///    `isAvailable` 同样只查索引。全部同步、无 IO。
  /// 3. `_sourceVersion` → `jsSourceRecordFor`：只查 `JsSources.index`，不建引擎。
  ///
  /// 所以「展开」的成本就是多构造几十个 `ListTile`，与折叠时构造标题行同一量级。
  /// ⚠️ 以后若在展开区里加了任何 `runtimeFor` / `accountCapabilityFor` 的调用，
  /// 就会退化成「进页批量建引擎」——那正是 77 号 §10 懒探测设计要避免的，别加。
  List<Widget> _sourceContent(ComicSource source) {
    final children = <Widget>[];
    // 判据与 [_sourceIsCollapsible] 必须是同一个：两处一旦分叉，就会出现「按内置源
    // 画内容、却按自定源判折叠」这种两边都半对的组合。
    if (_sourceIsCollapsible(source)) {
      // 内置源：账号入口 + 原有的定制设置项。**这一段的设置项逐字未改**。
      children
        ..add(ListTile(
          dense: true,
          title: const Text('账号管理'),
          subtitle: Text(source.isLoggedIn ? '已登录' : '未登录'),
          trailing: const Icon(Icons.manage_accounts_outlined),
          onTap: () => _openAccountsPage(source),
        ))
        ..addAll(_preferences(source));
    } else {
      // 自定源：登录收敛成一行，点进去是独立登录页（venera 的「登录 >」）。
      children
        ..add(_loginTile(source))
        ..addAll(_nonBuiltInSettings(source));
    }
    return children;
  }

  /// 内置源的「账号管理」入口：打开账号页后同步一次签到状态并刷新登录态。
  Future<void> _openAccountsPage(ComicSource source) async {
    await _openPage(const AccountsPage());
    await ComicSourceCheckIn.instance.synchronize(sourceKey: source.key);
    if (mounted) setState(() {});
  }

  /// 自定源的「登录 >」一行（venera 的形态）。
  ///
  /// 改动前三行（网页 / Cookie / 账密）直接平铺在展开区里，每行两行副标题；现在
  /// 收成一行，副标题只说明当前状态，具体方式点进去再选——
  /// 见 `pages/accounts/js_source_login_page.dart`。
  ///
  /// 已登录判据包含**源侧** `account` 数据（`sourceAccountLoggedIn`），只看本地
  /// `token` 会把「源自己登着」的源显示成未登录。
  Widget _loginTile(ComicSource source) {
    final loggedIn = sourceAccountLoggedIn(source);
    final name = source.data['name']?.toString() ?? '';
    final account = source.account;
    return ListTile(
      leading: Icon(loggedIn
          ? Icons.account_circle_outlined
          : Icons.login_outlined),
      title: const Text('登录'),
      subtitle: Text(loggedIn
          ? (name.isEmpty ? '已登录' : '已登录：$name')
          : (account == null ? '该源没有账号入口' : '未登录')),
      trailing: const Icon(Icons.chevron_right),
      // 没有账号配置的源（源没有声明 `account`）不该给一个点进去也什么都没有的
      // 入口——如实说明，而不是让用户白跑一趟。
      onTap: account == null
          ? null
          : () async {
              await _openPage(
                  JsSourceLoginPage(source: source));
              await ComicSourceCheckIn.instance
                  .synchronize(sourceKey: source.key);
              if (mounted) setState(() {});
            },
    );
  }

  Future<void> _openPage(Widget page) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => page));
  }

  /// 标题行上的版本文字。
  ///
  /// - JS 源：安装索引里源自己声明的 `version`（与 venera 的版本徽章同一来源）；
  /// - 内置源：没有「源版本」这个概念（它是随应用发版的内置实现），显示应用自身
  ///   版本——这正是用户想知道的那个版本（"我的 Picacg 实现是哪一版"）。
  /// - 索引还没装载完（`isAvailable == false`）时如实说明，不显示 `0.0.0`。
  String _sourceVersion(ComicSource source) {
    if (ComicSource.builtIn.contains(source)) {
      return packageVersion;
    }
    final record = jsSourceRecordFor(source.key);
    if (record == null) return '未装载';
    return record.version.trim().isEmpty ? '未知版本' : record.version.trim();
  }

  /// 标题行上的「编辑」按钮做什么。
  ///
  /// - 自定源（JS 源）：展示源文件位置与前 40 行源码 + 修改方式（见 [_showSourceCode]
  ///   里"为什么不是原地编辑"）；
  /// - 内置源：**不做假动作**，直接说明它由应用内置、没有可编辑的源文件，需要时
  ///   给一条通往关联页面管理的路（内置源的域名 / 排序在那一页）。以前这里打算
  ///   打开官网，但内置源的 URL 字段只有 JS 源才有，内置源永远是空——一个什么都不
  ///   做的按钮比没有按钮更糟。
  Future<void> _editSource(ComicSource source) async {
    if (!ComicSource.builtIn.contains(source)) {
      await _showSourceCode(source);
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('${source.name} 是内置源'),
        content: const Text(
          '内置源由应用内置，没有可编辑的源文件，因此不需要编辑或更新。\n\n'
          '它的关联页面（探索 / 分类 / 网络收藏的可见性与顺序）可以在'
          '「关联页面可见性与顺序」里调整。',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('关闭')),
        ],
      ),
    );
  }
}

/// 分组小标题：「内置源」/「自定源（N）」。
///
/// 用浅色小字 + 上方留白，**不是** `ListTile`：它与源标题行里的「名字 + 版本徽章」
/// 必须一眼可分，否则用户会以为分组标题也是一个源。分组之间的主分割线由页面自己
/// 画（`SettingsSectionDivider`），这里不重复。
/// 源标题行右侧的一个图标按钮（查看源文件 / 检查更新 / 删除源）。
///
/// ## 为什么不用裸 `IconButton`
///
/// 裸 `IconButton` 默认是 `padding(8)` + `constraints(minWidth/minHeight: 48)` +
/// `MaterialTapTargetSize.padded`（再往 48 撑一层），**每个按钮实际占 48dp**，
/// 三个就是 144dp——在手机的宽度预算里这是最大的一块，直接导致这一行装不下、
/// 被 `LayoutBuilder` 降级成两行（实测见 `_SourceHeaderRow` 类注释）。
///
/// ## 三件一起压，只压到 40 而不是更小
///
/// 1. `tapTargetSize: shrinkWrap`：不让 `padded` 再补一层到 48；
/// 2. `padding: EdgeInsets.zero` + `constraints(min 40)`：盒子就是 40dp；
/// 3. 图标 20dp：视觉大小跟着盒子走，否则图标仍占 24、盒子被顶回 40 以上。
/// 4. ⚠️ `visualDensity` 必须显式给 `standard` ——**踩过一次坑**：先前写成
///    `VisualDensity.compact`，它会把 `minWidth` 再缩 8dp（`IconButton` 内部对
///    constraints 调 `effectiveConstraints`），实际量到的按钮只有 32dp，既让间距
///    显得诡异，也让"一行需要多宽"的估算与渲染对不上。
///
/// 于是每个按钮 **40×40**，三个共 120dp（原 144dp，省下 24dp）。
///
/// ⚠️ 取舍：40 < Material 规范的 48。这里有意接受它——
/// - 这是列表行里的**次级操作**，主操作（展开/开关）不在这里；
/// - 「删除」有二次确认，误触不会立刻造成损失；
/// - 三个按钮相邻且图标语义差异大（编辑 / 刷新 / 垃圾桶），误点概率低；
/// - 如果按 48 保留，用户「争取一行显示完」的诉求在常见手机宽度上做不到。
///
/// 反过来，**不要学着把它压到 36 以下**：40 已经是"能一行放下"与"点得中"的交点，
/// 再小就真的会误点。
class _SourceActionButton extends StatelessWidget {
  const _SourceActionButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  /// 动作名。图标没有文字说明时是猜谜，桌面悬停 / 语音助手都靠它读出含义。
  final String tooltip;

  /// 图标。
  final IconData icon;

  /// 为 null 时禁用（`busy` 正在执行操作）。
  final VoidCallback? onPressed;

  /// 按钮盒子边长（dp）。见类注释的三件套推导。
  static const double _side = 40;

  /// 图标边长（dp）。比 Material 默认的 24 小一档，盒子才能真的停在 40。
  static const double _iconSize = 20;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: tooltip,
        icon: Icon(icon, size: _iconSize),
        onPressed: onPressed,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: _side, minHeight: _side),
        // ⚠️ 必须是 standard：compact 会把上面的 minWidth 再缩 8dp（实测只有 32dp）。
        visualDensity: VisualDensity.standard,
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      );
}

class SourceSectionHeader extends StatelessWidget {
  const SourceSectionHeader(this.label, {super.key, this.count});

  final String label;

  /// 只在「自定源」上给：数量本身就是用户判断"我装了多少源"的信息。
  final int? count;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Text(
        count == null ? label : '$label（$count）',
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 一个源的标题行（venera `comic_source_page.dart` 的 `_SliverComicSource` 同形）。
///
/// ## 两种形态：**先尝试一行，实测塞不下才降级双行**
///
/// 单行（目标形态，绝大多数源）：
///
/// ```text
/// 内置源   [▶] [名字] [版本徽章]                    [开关]
/// 自定源       [名字] [版本徽章]              [开关]  [✎][↻][🗑]
///    ↑ 只有内置源有箭头，自定源没有这一格、内容也恒展开
/// ```
///
/// 降级双行（用户指定的兜底形态：「只是在我们刚刚那个调整后还塞不下的情况才这样
/// 以窄屏显示」）：
///
/// ```text
/// 自定源       [名字]                              [开关]
///              [版本徽章]                      [✎][↻][🗑]
/// ```
///
/// 判据不是固定屏宽阈值，而是**按每个源实测**：用 `TextPainter` 按当前
/// `TextStyle` + `textScaler` 量出名字与徽章的宽度，加上固定开销，与
/// `constraints.maxWidth` 比较（详见 `build` 里的推导与 `_requiredSingleLineWidth`）。
/// 短名字（「カドコミ」）在 360dp 就能单行，长名字（「一个名字比较长的自定源哦」）
/// 到 411dp 仍会降级——**同一个列表里行高不一致是有意的**，用户已明确接受。
///
/// - **只有内置源可折叠**：名字点一下 = 展开/折叠内容，箭头跟着转。自定源的内容
///   恒定展开、**没有箭头**，点名字没有任何反应（理由见页面 `_sourceIsCollapsible`）。
/// - **版本徽章**：浅色圆角小标签，字号 11（下限，再小在高密度屏发虚）。不是
///   `Chip`——`Chip` 自带高度与内边距，在 `ListTile` 里会把行撑高、并把名字挤到换行。
/// - **开关**：`CircularIotToggle`（iOS 视觉的圆形开关，见
///   `components/circular_iot_toggle.dart`）。它用「外环 + 内环 / 竖条」的形态直接
///   表达 I/O 语义，比横向胶囊的 `Switch` 更像一个圆形的"电源键"。尺寸取
///   `compactSmall`（36dp 视觉），热区仍由组件兜到 48dp。**不再配「已启用」文字**
///   （2026-12-09 用户定，理由见 `switchCluster` 的文档）。
///   禁用（`busy` 正在执行操作）时传 `onChanged: null`，组件自己压到 38% 不透明度。
/// - **三个图标按钮只属于自定源**，带 `Tooltip`：图标在没有文字说明时是猜谜，桌面
///   悬停 / 语音助手都靠它读出动作名。尺寸 40×40（见 `_SourceActionButton`）。
///
/// ## 为什么内置源不画三个按钮（2026-12-09 用户要求）
///
/// 内置源的代码在应用内，没有"安装文件"可操作：编辑只会弹一段说明、更新提示没有
/// 更新地址、删除提示安装信息缺失。三个按钮对内置源**只有噪声**——用户对比 venera
/// 后明确说「内置源就不必这些了」。开关继续保留：内置源仍要能启用 / 停用。
///
/// ⚠️ 旧决策曾是「三个按钮对内置源保留位置但都没有实际动作，固定按钮位置是为了不让
/// 某个源少按钮导致误点」。本次按用户要求推翻它：三按钮本来就只出现在自定源上，
/// 行与行之间不会出现"同一位置的按钮含义不同"，误点风险反而更低。
///
/// ## 整行可点，但按钮不被"展开"抢走
///
/// `ListTile.onTap` 覆盖整行，图标按钮在 `trailing` 里各自吃掉自己的点击——
/// 手写标题行（而不是 `ExpansionTile`）就是为了这一点：`ExpansionTile` 的点击区域
/// 与 trailing 的关系是它自己定的，塞多个可交互控件进去必然有一个抢不到。
class _SourceHeaderRow extends StatelessWidget {
  const _SourceHeaderRow({
    required this.source,
    required this.version,
    required this.enabled,
    required this.collapsible,
    required this.expanded,
    required this.busy,
    required this.onToggleExpanded,
    required this.onToggleEnabled,
    required this.onEdit,
    required this.onUpdate,
    required this.onDelete,
  });

  final ComicSource source;
  final String version;
  final bool enabled;

  /// 这个源的展开内容是不是可折叠的（= 是不是内置源，判据见页面
  /// `_sourceIsCollapsible`）。
  ///
  /// false 时（自定源）：
  /// - **不画展开箭头**，`leading` 留空——用户要的就是"没有那个图标"；
  /// - **点标题行不折叠**，`onTap` 传 null。
  ///
  /// ⚠️ `onTap: null` 的代价是 `ListTile` 把这一行渲染成「无点击反馈」的形态
  /// （无水波纹；与 disabled 共用同一条内部路径）。这里接受它，理由是：这一行上
  /// 本来就没有可点的东西——开关与三个图标按钮是各自独立的热区，不依赖整行；而
  /// "点名字没反应"恰恰是自定源该有的行为（内容已经全展开了，再点也没有可切换的
  /// 状态）。**不要**改成"传一个 no-op 回调"：那会画出"点了有用"的水波纹。
  final bool collapsible;
  final bool expanded;
  final bool busy;
  final VoidCallback onToggleExpanded;
  final ValueChanged<bool> onToggleEnabled;
  final VoidCallback onEdit;
  final VoidCallback onUpdate;
  final VoidCallback onDelete;

  /// 版本徽章底色：与 venera 一样用 `surfaceContainerHigh`（比卡片底稍亮），
  /// 这样在浅色 / 深色主题下都不需要另外准备两套颜色。
  static Color _badgeColor(ColorScheme colorScheme) =>
      colorScheme.surfaceContainerHigh;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 停用的源整行降低不透明度：一行灰色比在名字后面加「已停用」四个字更省位置，
    // 也能让用户在长列表里一眼扫出哪几个没在用。
    final dimmed = !enabled;

    /// 版本徽章（自带内边距与圆角）。单行形态排在名字右侧；降级双行时排在第二行左侧。
    final badge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: _badgeColor(colorScheme),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        version,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        // 字号 11 是**下限**：再小在 2×/3× 高密度屏上会发虚。用户要的是"小一点"，
        // 11 号 + 6/1 内边距 + 6 圆角已经把徽章从 62dp 收到约 50dp。
        style: TextStyle(fontSize: 11, color: colorScheme.onSurface),
      ),
    );

    final nameText = Text(
      source.name,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontWeight: FontWeight.w600,
        color: dimmed ? colorScheme.outline : null,
      ),
    );

    /// 名字 + 版本徽章挤在同一行（**宽屏**的 title 形态）。
    Widget nameAndBadgeRow() => Row(
          children: [
            Flexible(child: nameText),
            const SizedBox(width: 8),
            // 徽章本身也 Flexible：版本号特别长（`1.0.0-beta.12+build`）时不挤爆行。
            Flexible(child: badge),
          ],
        );

    /// 启用开关（宽屏在 trailing 行尾，降级形态在名字右侧）。
    ///
    /// ## 为什么不再显示「已启用 / 已停用」文字（2026-12-09 用户定）
    ///
    /// 用户原话：「其实吧，那个按钮的 已启用 我也不想显示，但不放感觉又差点感觉」
    /// → 「保留又太挤了，还是很想去掉的」。权衡的结论是**去掉**：这段文字约占
    /// 42dp，而本次任务的核心目标就是「一行显示完」；留着它等于用整个布局形态去
    /// 换三个字。
    ///
    /// ⚠️ 去掉的是**文字**，不是**状态语义**。状态现在由两条路表达：
    /// 1. `CircularIotToggle` 自己的 `Semantics(toggled: …)`——组件内部已经报
    ///    `toggled / enabled / label / onTap`，屏幕阅读器读的是这个，不依赖视觉；
    /// 2. 外层 `Tooltip`（「已启用，点击停用」/「已停用，点击启用」）——长按 / 悬停
    ///    时给出可读的动作说明，桌面端尤其依赖它。
    ///
    /// 所以**不要**再加回文字，也**不要**加任何"占位"的点 / 图标去找补观感：用户
    /// 明确要的是省下这块宽度。开关与按钮之间只留 6dp 纯间距（`wideControls` 里），
    /// 那是视觉呼吸，不是语义占位。
    Widget switchCluster() => Tooltip(
          message: enabled ? '已启用，点击停用' : '已停用，点击启用',
          child: CircularIotToggle(
            value: enabled,
            // 尺寸取 `compactSmall`（36 视觉）：44 档在手机宽度下依然挤成两行
            // （实测见类注释的横向预算）。视觉变小**不影响可点性**：组件内部取
            // `max(hitTarget, size, 44)`，默认热区 48，量到的外层盒子仍是 48×48。
            size: CircularIotToggleSize.compactSmall,
            // 状态容器自己报 toggled / enabled，语义交给组件自身；不再额外朗读
            // 源名——整行的语义节点已经把名字读出来了。
            onChanged: busy ? null : onToggleEnabled,
          ),
        );

    /// 三个图标按钮（**只属于自定源**）。
    ///
    /// 内置源没有可操作的安装文件（编辑只会弹说明、更新提示没有地址、删除提示信息
    /// 缺失），画出来只是噪声——用户明确说「内置源就不必这些了」。判据复用
    /// `collapsible`（= 是不是内置源，见页面 `_sourceIsCollapsible`），**不另造一把
    /// 尺子**。内置源调用方得到的是空 `Row`（尺寸 0），排布不受影响。
    Widget actionButtons() => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!collapsible) ...[
              _SourceActionButton(
                tooltip: '查看源文件',
                icon: Icons.edit_note,
                onPressed: busy ? null : onEdit,
              ),
              _SourceActionButton(
                tooltip: '检查更新',
                icon: Icons.update,
                onPressed: busy ? null : onUpdate,
              ),
              _SourceActionButton(
                tooltip: '删除源',
                icon: Icons.delete_outline,
                onPressed: busy ? null : onDelete,
              ),
            ],
          ],
        );

    /// 单行时跟在名字后面的一整组：开关 +（自定源的）三按钮。
    ///
    /// 中间那 6dp 是**纯视觉间距**，不是给已删掉的「已启用」文字占的位：
    /// 开关的热区盒子 48 本身是方的，紧贴 40 的按钮盒子会显得两边挤在一起，
    /// 留一点呼吸让"开关"与"操作按钮"在视觉上分成两组。
    Widget wideControls() => Row(
          mainAxisSize: MainAxisSize.min,
          children: [switchCluster(), const SizedBox(width: 6), actionButtons()],
        );

    /// 降级形态的第一行（`ListTile.title` 位置）。
    ///
    /// - **自定源**（`collapsible == false`）：名字 … 开关。徽章与三按钮去第二行。
    /// - **内置源**（`collapsible == true`）：名字 + 徽章 … 开关。内置源没有三个
    ///   按钮，第二行只剩一个徽章会很怪；它又比自定源少 120dp 的按钮开销，基本上
    ///   只有极端情况（320dp + 2× 字号）才走到这里，那时把徽章收进第一行更紧凑。
    ///
    /// ⚠️ `collapsible` 的正负语义与直觉相反：它表示「**可折叠** = **内置源**」
    /// （见 [_sourceIsCollapsible]）。这里的分支按「内置源 / 自定源」写，不要只凭
    /// 变量名判断。
    Widget stackedTitle() {
      if (collapsible) {
        // 内置源：名字 + 徽章，开关在右端。
        return Row(
          children: [
            Flexible(child: nameText),
            const SizedBox(width: 6),
            Flexible(child: badge),
            const SizedBox(width: 8),
            switchCluster(),
          ],
        );
      }
      // 自定源：名字 + 开关（徽章与三按钮去第二行）。
      return Row(
        children: [
          Flexible(child: nameText),
          const SizedBox(width: 8),
          Flexible(child: switchCluster()),
        ],
      );
    }

    /// 降级形态的第二行（`ListTile.subtitle` 位置）：徽章在左，三个按钮在右。
    ///
    /// 用的就是用户配图里的排布：`[版本徽章] ────── [✎][↻][🗑]`。
    /// ⚠️ 内置源没有三按钮，不会走到这里（见 [stackedTitle]）。
    Widget stackedBottomRow() => Row(
          children: [
            // 徽章可以被压缩（版本号特别长时省略），但 `Flexible` 只包它一个，
            // 保证按钮永远排在可见的右端。
            Flexible(child: Align(alignment: Alignment.centerLeft, child: badge)),
            const Spacer(),
            actionButtons(),
          ],
        );

    return LayoutBuilder(builder: (context, constraints) {
      // ── 单行还是双行：按**实测宽度**判断，不用固定阈值 ──────────────────
      //
      // 为什么不设死阈值（`width < 420` 之类）：一行的实际需求跟**源名的长度**
      // 强相关——「包子漫画」比「カドコミ」宽一倍多，同一个屏宽下前者可能已经放
      // 不下、后者还有富余。任何固定阈值都必然在某些源上判错：宽了该降级的没降
      //（名字被截成省略号），松了不该降级的降了（多出一行）。
      //
      // 所以这里当场把「一行形态需要多宽」量出来，和可用宽度比：
      //   required = 内容区左内边距 + [箭头 + minLeadingWidth + gap] + 名字
      //              + 8 + 徽章 + 16(gap) + 开关 + 6 +（自定源的）三按钮 + 余量
      // 塞得下就单行（这次紧凑化的目标），塞不下才降级双行（用户的兜底要求：
      // 「只是在我们刚刚那个调整后还塞不下的情况才这样以窄屏显示」）。
      //
      // 名字与徽章用 `TextPainter` 按**当前真实 TextStyle 与 textScaler** 量：
      // 大字号下文字会跟着放大，量出来的宽度也一起变，判据不会失准。31 个源各量
      // 两次是纯计算（没有 IO、不建引擎），成本可以忽略。
      final textScaler = MediaQuery.textScalerOf(context);
      final titleStyle = DefaultTextStyle.of(context).style.merge(
            TextTheme.of(context).bodyLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: dimmed ? colorScheme.outline : null,
                ),
          );
      final textDirection = Directionality.of(context);

      double measure(String text, TextStyle style) => (TextPainter(
            text: TextSpan(text: text, style: style),
            textDirection: textDirection,
            textScaler: textScaler,
            maxLines: 1,
          )..layout()).width;

      // 版本徽章：文本宽 + 左右 6 内边距（见上面 `badge` 的 padding）。
      final badgeWidth = measure(
            version,
            TextTheme.of(context).bodyLarge!
                .copyWith(fontSize: 11, color: colorScheme.onSurface),
          ) +
          12;
      final nameWidth = measure(source.name, titleStyle);

      // ── 两侧固定开销 ────────────────────────────────────────────────────
      //
      // 这些常数是**按实际渲染反推**的，不是照 `_LisTileDefaultsM3` 抄的：
      // 宽 520dp 的单行渲染里量到
      //   名字.left=16 / 徽章.left=90（名字宽 66 → 间隔 8）/ 徽章.right=159.5
      //   开关.left=310.5（徽章与 trailing 之间 16 由 `horizontalTitleGap` 给出）
      //   三个按钮.left=400/440/480、right=520（按钮各 40，恰好顶到行右缘，
      //   M3 的 contentPadding 右内边距 24 在 trailing 非空时并不额外生效）
      // 逐一相减后确定下面这几项。
      const double leftPadding = 16;
      const double rightPadding = 0;
      // 有 leading（只有内置源有箭头）时：箭头 24 + minLeadingWidth 40 + gap 16。
      const double leadingCost = 24 + 40 + 16;
      // 名字与徽章之间的间隔（`nameAndBadgeRow` 的 SizedBox），以及徽章与 trailing
      // 之间的 `horizontalTitleGap`（默认 16）。
      const double nameBadgeGap = 8;
      const double titleTrailingGap = 16;
      // 开关 = 组件的方盒子，取 `max(hitTarget, size, 44)` = max(48, 36, 44) = 48。
      // 「已启用 / 已停用」文字已经按用户要求删掉，这里不再算它的宽度。
      const double switchWidth = 48;
      // 开关与按钮之间的纯视觉间距（`wideControls` 的 SizedBox）。
      const double switchActionsGap = 6;
      // 三按钮每个 40 宽（`_SourceActionButton._side`，固定 constraints），只有
      // 自定源才有。
      final actionsWidth = collapsible ? 0.0 : 40.0 * 3;

      // 余量：中文与日文在判据边界上容易差几个像素（字形宽度取整、`Flexible` 的
      // 分配略有出入）。留 4dp，避免"量出来刚好相等、实际溢出 1px"的临界抖动。
      const double safetyMargin = 4;

      final requiredWidth = leftPadding +
          (collapsible ? leadingCost : 0) +
          nameWidth +
          nameBadgeGap +
          badgeWidth +
          titleTrailingGap +
          switchWidth +
          switchActionsGap +
          actionsWidth +
          rightPadding +
          safetyMargin;

      final stacked = requiredWidth > constraints.maxWidth;
      return ListTile(
        // 可折叠 = 点整行切换；不可折叠（自定源）不挂 onTap，点标题行没有反应。
        // onTap 为 null 时 ListTile 会把整行画成 disabled 态，这在这里是**期望**
        // 的：它准确表达了"这一行不再是一个可展开的开关"。开关与三个图标按钮是
        // 各自的 `InkWell` / `IconButton`，不受整行 disabled 影响，仍可正常点。
        onTap: collapsible ? onToggleExpanded : null,
        // 箭头只在可折叠时画。自定源连缩进一起不要（`leading: null` 而不是留一个
        // `SizedBox`）：留着空位会让没有箭头的行看起来"缺了一块"，而且用户要的
        // 就是这一块不再出现；两组的名字左边缘相差一个图标位，反而让"内置源可折叠、
        // 自定源是平铺列表"这件事在视觉上一眼可分。
        leading: collapsible
            ? AnimatedRotation(
                // 展开指示：不用 ExpansionTile 自带的小箭头，统一用 chevron 跟着
                // 状态转。
                turns: expanded ? 0.25 : 0,
                duration: const Duration(milliseconds: 150),
                child: Icon(
                  Icons.chevron_right,
                  color: dimmed ? colorScheme.outline : null,
                ),
              )
            : null,
        // ── 两种形态 ────────────────────────────────────────────────────────
        //
        // **单行**（塞得下时，紧凑化的目标）：
        //   自定源：名字 徽章 ────── 开关 [✎][↻][🗑]
        //   内置源：▶ 名字 徽章 ────────────── 开关
        // **双行**（兜底，用户指定的降级形态；只有自定源会真的双行）：
        //   第一行：名字 ───────────── 开关
        //   第二行：徽章 ──────────── [✎][↻][🗑]
        //
        // 双行的第一行把开关放到名字右侧（而不是整行尾部），是为了让「名字 + 状态」
        // 仍是一个视觉单元；第二行左端是徽章、右端是三个按钮——正好是用户配图里的
        // 那种排布。
        //
        // ⚠️ 内置源没有三个按钮（见 `actionButtons`），第二行只剩一个徽章会很怪；
        // 而且它比自定源少 120dp 的按钮开销，所以塞不下时走 `stackedTitle()` 的内置源
        // 分支：名字 + 徽章 + 开关全在第一行，`subtitle` 保持 null。
        title: stacked ? stackedTitle() : nameAndBadgeRow(),
        // 单行：开关 + 三按钮都在 trailing 行尾；降级：开关跟着名字在第一行，
        // 第二行由 `stackedBottomRow` 画在 subtitle 里。
        //
        // ⚠️ 降级时**必须传 null 而不是不传**：`ListTile` 内部用 `trailing == null`
        // 决定是否给尾部留出 `horizontalTitleGap`，一个 `null` 表达式与"没传"等价，
        // 但写成显式三元让"这里确实没有 trailing"成为可读的意图。
        trailing: stacked ? null : wideControls(),
        subtitle: stacked && !collapsible ? stackedBottomRow() : null,
        // 只有真的双行（自定源降级）才需要 `isThreeLine` 的更高行高。
        isThreeLine: stacked && !collapsible,
      );
    });
  }
}

class EhProfileSettingsPage extends StatefulWidget {
  const EhProfileSettingsPage({super.key});
  @override
  State<EhProfileSettingsPage> createState() => _EhProfileSettingsPageState();
}

class _EhProfileSettingsPageState extends State<EhProfileSettingsPage> {
  Map<String, String>? _profiles;
  String? _error;
  bool _saving = false;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _profiles = null;
      _error = null;
    });
    final res = await EhNetwork().getProfiles();
    if (!mounted) return;
    setState(() {
      if (res.error) {
        _error = res.errorMessageWithoutNull;
      } else {
        _profiles = {'': '不修改', ...res.data};
      }
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('网页配置 Profile')),
        body: _error != null
            ? Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(_error!),
                TextButton(onPressed: _load, child: const Text('重试'))
              ]))
            : _profiles == null
                ? const Center(child: CircularProgressIndicator())
                : RadioGroup<String>(
                    groupValue:
                        appdata.settings[75] == '0' ? '' : appdata.settings[75],
                    onChanged: (value) async {
                      if (_saving) return;
                      setState(() => _saving = true);
                      try {
                        await ComicSourcePreferences.save({75: value ?? ''},
                            sourceKey: 'ehentai');
                      } catch (error) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('保存失败：$error')));
                        }
                      } finally {
                        if (mounted) setState(() => _saving = false);
                      }
                    },
                    child: ListView(children: [
                      for (final entry in _profiles!.entries)
                        RadioListTile<String>(
                            title: Text(entry.value),
                            value: entry.key,
                            enabled: !_saving)
                    ]),
                  ),
      );
}

class ComicSourcePagesSettingsPage extends StatefulWidget {
  const ComicSourcePagesSettingsPage({super.key});
  @override
  State<ComicSourcePagesSettingsPage> createState() =>
      _ComicSourcePagesSettingsPageState();
}

class _ComicSourcePagesSettingsPageState
    extends State<ComicSourcePagesSettingsPage> {
  String _section = 'explore';
  bool _saving = false;
  ComicSourceSettings get _config =>
      ComicSourceSettings.fromSettings(appdata.settings);
  List<(String, String)> get _pages {
    // 40 号计划 §5.4 #6：关联页面管理只列可见源，避免从管理页重新暴露隐藏源。
    if (_section == 'favorites') {
      return [
        for (final source in ComicSource.sources.where((s) => s.isListed))
          if (source.favoriteData != null) (source.key, source.name)
      ];
    }
    final registry = ExploreBindings.instance?.registry;
    if (registry == null) return [];
    return [
      for (final source in ComicSource.sources.where((s) => s.isListed))
        for (final entry
            in registry.providerOf(source.key)?.descriptor.entries ??
                <ExploreEntry>[])
          if (entry.availableAsTab &&
              (_section == 'category'
                  ? entry.kind == ExploreSectionKind.category
                  : entry.kind != ExploreSectionKind.category))
            ('${source.key}/${entry.id}', '${source.name} · ${entry.label}')
    ];
  }

  Future<void> _save(ComicSourceSettings config) async {
    setState(() => _saving = true);
    try {
      await ComicSourcePreferences.saveConfig(config);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$error')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = _pages;
    final order = _config.pageOrder[_section] ?? [];
    pages.sort((a, b) => (!order.contains(a.$1)
            ? order.length
            : order.indexOf(a.$1))
        .compareTo(!order.contains(b.$1) ? order.length : order.indexOf(b.$1)));
    return Scaffold(
        appBar: AppBar(title: const Text('关联页面管理')),
        body: Column(children: [
          DropdownButton<String>(
              value: _section,
              items: const [
                DropdownMenuItem(value: 'explore', child: Text('探索与排行榜')),
                DropdownMenuItem(value: 'category', child: Text('分类')),
                DropdownMenuItem(value: 'favorites', child: Text('网络收藏')),
              ],
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _section = value!)),
          if (_saving) const LinearProgressIndicator(),
          Expanded(
            child: ReorderableListView.builder(
                itemCount: pages.length,
                onReorder: (oldIndex, newIndex) async {
                  if (_saving) return;
                  if (newIndex > oldIndex) newIndex--;
                  final moving = pages.removeAt(oldIndex);
                  pages.insert(newIndex, moving);
                  final config = _config;
                  config.pageOrder[_section] = pages.map((e) => e.$1).toList();
                  await _save(config);
                },
                itemBuilder: (_, index) => CheckboxListTile(
                      key: ValueKey(pages[index].$1),
                      title: Text(pages[index].$2),
                      value: _config.isPageVisible(_section, pages[index].$1),
                      onChanged: _saving
                          ? null
                          : (value) async {
                              final config = _config;
                              config.pageVisibility[
                                      '$_section/${pages[index].$1}'] =
                                  value == true;
                              await _save(config);
                            },
                    )),
          ),
          const Padding(
              padding: EdgeInsets.all(16),
              child: Text('仅列出真实注册能力；没有此能力的源不会出现空入口。')),
        ]));
  }
}

