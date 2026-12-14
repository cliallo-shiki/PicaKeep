import 'package:flutter/material.dart';

import 'package:picakeep/base.dart' show appdata;
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/foundation/comic_source_preferences.dart';
import 'package:picakeep/foundation/comic_source_settings.dart';

import 'online_search_logic.dart'
    show comicSourceSearchSection, resolveSelectedSearchSourceKeys;

/// 「目标」行齿轮打开的搜索源管理页：选择**哪些源出现在在线搜索页的目标列表里**。
///
/// 对应 venera 搜索页 `manageSearchSources` 的 `_MultiPagesFilter`（勾选 + 删除 +
/// 添加）在「搜索源」分区上的那一份。
///
/// ## 为什么不复用「关联页面管理」
///
/// `ComicSourcePagesSettingsPage` 只管 explore / category / favorites 三个**关联
/// 页面**分区，它的取数依赖 `ExploreBindings` 注册表（搜索源完全不需要）；硬塞
/// 进去会让它的下拉多一项、而那一项的分支与另外三个完全不同。这里单独一页
/// 约 100 行，比给那个页面加一套分支更小也更好读。
///
/// ## 存储
///
/// 复用 `ComicSourceSettings.pageOrder['search']`（值 = 源 key，保持顺序），
/// 与「关联页面管理」的另外三个分区**同一套数据结构、同一个写入口**
/// （[ComicSourcePreferences.saveConfig]）。空列表 = 全部显示，语义见
/// [resolveSelectedSearchSourceKeys]。
class SearchSourcesSettingsPage extends StatefulWidget {
  const SearchSourcesSettingsPage({super.key});

  @override
  State<SearchSourcesSettingsPage> createState() =>
      _SearchSourcesSettingsPageState();
}

class _SearchSourcesSettingsPageState extends State<SearchSourcesSettingsPage> {
  bool _saving = false;

  ComicSourceSettings get _config =>
      ComicSourceSettings.fromSettings(appdata.settings);

  /// 本页可以勾选的源：**所有**声明了搜索能力的源，包括当前被 R18 开关隐藏的。
  ///
  /// 为什么包含隐藏源：隐藏只影响「能不能出现在 UI 列表」，用户在这里看到它并
  /// 取消勾选是一次正常操作；把它从本页去掉的话，用户可以在这里「勾选」一个
  /// 自己在列表里根本看不到的源、却没有任何提示。隐藏源在本页用副标题标明。
  List<ComicSource> get _candidates => ComicSource.sources
      .where((source) => source.searchPageData != null)
      .toList(growable: false);

  Set<String> get _selected => resolveSelectedSearchSourceKeys(
        configured: _config.pageOrder[comicSourceSearchSection] ?? const [],
        available: _candidates.map((source) => source.key),
      );

  Future<void> _save(List<String> keys) async {
    setState(() => _saving = true);
    try {
      final config = _config;
      config.pageOrder[comicSourceSearchSection] = keys;
      await ComicSourcePreferences.saveConfig(config);
      // 保存成功后 `App.notifyDisplaySettingsChanged()` 已由
      // ComicSourcePreferences 发出，搜索页监听它就会重建。
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$error')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// 勾选 / 取消一个源。
  ///
  /// 写回的顺序 = 现有顺序，新增项追加在末尾（与「关联页面管理」的重排语义
  /// 一致：顺序由拖动决定，勾选只增删不改序）。
  Future<void> _toggle(ComicSource source, bool selected) async {
    if (_saving) return;
    final current = _selected.toList();
    if (selected) {
      if (!current.contains(source.key)) current.add(source.key);
    } else {
      // 不允许把最后一个源也取消掉：搜索页会变成「暂无可搜索的在线源」，
      // 而用户在这个页面里并不能看出「全取消」和「全卸载」的区别。
      if (current.length <= 1) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('至少保留一个搜索源')));
        return;
      }
      current.remove(source.key);
    }
    await _save(current);
  }

  Future<void> _reset() async {
    if (_saving) return;
    // 清空配置 = 恢复「全部显示」。
    await _save(const []);
  }

  @override
  Widget build(BuildContext context) {
    final candidates = _candidates;
    final selected = _selected;
    // 按选中状态排：已选在前，顺序沿用配置里的顺序。
    final configured = _config.pageOrder[comicSourceSearchSection] ?? const [];
    int rank(ComicSource source) {
      if (!selected.contains(source.key)) return configured.length + 1;
      final index = configured.indexOf(source.key);
      return index < 0 ? configured.length : index;
    }

    final ordered = List<ComicSource>.of(candidates);
    final original = {for (var i = 0; i < ordered.length; i++) ordered[i].key: i};
    ordered.sort((a, b) {
      final byRank = rank(a).compareTo(rank(b));
      return byRank != 0 ? byRank : original[a.key]!.compareTo(original[b.key]!);
    });

    return Scaffold(
      appBar: AppBar(
        title: const Text('搜索源管理'),
        actions: [
          TextButton(
            onPressed: _saving ? null : _reset,
            child: const Text('全部显示'),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_saving) const LinearProgressIndicator(),
          const ListTile(
            title: Text('显示在搜索目标里的源'),
            subtitle: Text('取消勾选后该源不再出现在在线搜索页的「目标」列表里；'
                '源本身、账号与收藏都不受影响。'),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: ordered.length,
              itemBuilder: (context, index) {
                final source = ordered[index];
                final isSelected = selected.contains(source.key);
                return CheckboxListTile(
                  key: ValueKey('search-source-${source.key}'),
                  value: isSelected,
                  onChanged:
                      _saving ? null : (value) => _toggle(source, value == true),
                  title: Text(source.name),
                  subtitle: source.isListed
                      ? null
                      : const Text('当前被 R18 可见性开关隐藏'),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// 供罗列时复用的名字（测试与将来可能的汇总入口）。
///
/// 现在只用在一个地方 —— 把「本页名」暴露给导航调用点，避免调用点写死字符串。
const String searchSourcesSettingsPageTitle = '搜索源管理';
