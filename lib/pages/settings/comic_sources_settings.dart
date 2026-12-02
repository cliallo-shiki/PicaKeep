import 'dart:io';
import 'package:flutter/material.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/foundation/comic_source_settings.dart';
import 'package:picakeep/foundation/comic_source_preferences.dart';
import 'package:picakeep/foundation/eh_site_filter_preference.dart';
import 'package:picakeep/foundation/explore/explore_bindings.dart';
import 'package:picakeep/foundation/explore/explore_models.dart';
import 'package:picakeep/network/eh_network/eh_main_network.dart';
import 'package:picakeep/network/jm_network/jm_network.dart';
import 'package:picakeep/network/nhentai_network/nhentai_main_network.dart';
import 'package:picakeep/network/cookie_jar.dart';
import 'package:picakeep/pages/accounts/accounts_page.dart';
import 'package:picakeep/pages/settings/declarative_sources_page.dart';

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

  void _message(String message) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(message)));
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

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_busy) const LinearProgressIndicator(),
        const ListTile(
            title: Text('漫画源'),
            subtitle: Text('停用源会暂停未完成联网下载，保留账号、设置与离线资料。重新启用后手动继续下载。')),
        _select('默认搜索源', _config.defaultSearchSource, {
          // 40 号计划 §5.4 #5：只列可见源；隐藏源不应作为默认搜索源选项出现。
          for (final source in ComicSource.sources.where(
              (s) => s.searchPageData != null && s.isListed))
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
        // R18 关闭时隐藏源的整块（含启用、账号管理、签到、JM 域名等）都不渲染；
        // 声明式自定义源走下方独立入口，不受影响（计划 §5.4 #5）。
        for (final source in ComicSource.builtIn.where((s) => s.isListed))
          ExpansionTile(
            title: Text(source.name),
            subtitle: Text(source.isEnabled ? '已启用' : '已停用'),
            children: [
              SwitchListTile(
                  title: const Text('启用此源'),
                  value: source.isEnabled,
                  onChanged: _busy
                      ? null
                      : (enabled) => _perform(() async {
                            if (!enabled &&
                                !await _confirm('停用 ${source.name}',
                                    '暂停该源未完成的联网任务，保留账号与本地资料。')) {
                              return;
                            }
                            await ComicSourcePreferences.setEnabled(
                                source, enabled);
                          })),
              ListTile(
                  title: const Text('账号管理'),
                  subtitle: Text(source.isLoggedIn ? '已登录' : '未登录'),
                  trailing: const Icon(Icons.manage_accounts_outlined),
                  onTap: () async {
                    await Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const AccountsPage()));
                    await ComicSourceCheckIn.instance
                        .synchronize(sourceKey: source.key);
                    if (mounted) setState(() {});
                  }),
              ..._preferences(source),
            ],
          ),
        ListTile(
            title: const Text('声明式自定义源'),
            subtitle: const Text('导入声明式定义，旧JS源不执行'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => const DeclarativeSourcesPage()))),
      ]);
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
