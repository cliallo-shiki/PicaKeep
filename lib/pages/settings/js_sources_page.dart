// JS 自定义源管理页：列出已安装的源，支持本地 .js 文件安装与删除；仓库导入留到 P1。
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/comic_source/js_source/sources.dart';
import 'package:picakeep/comic_source/js_source/store.dart';
import 'package:picakeep/foundation/log.dart';

class JsSourcesPage extends StatefulWidget {
  const JsSourcesPage({super.key});

  @override
  State<JsSourcesPage> createState() => _JsSourcesPageState();
}

class _JsSourcesPageState extends State<JsSourcesPage> {
  /// 能力名 → 界面文字；未登记的能力原样显示。
  static const _capabilityLabels = {'search': '搜索', 'explore': '探索', 'comic': '详情', 'account': '账号', 'favorites': '收藏', 'category': '分类'};

  @override
  Widget build(BuildContext context) {
    final records = JsSources.index.values.toList()..sort((a, b) => a.name.compareTo(b.name));
    return Scaffold(
      appBar: AppBar(title: const Text('JS 自定义源')),
      body: ListView(
        children: [
          if (records.isEmpty)
            const Padding(padding: EdgeInsets.symmetric(vertical: 32, horizontal: 16), child: Text('还没有安装任何 JS 源', textAlign: TextAlign.center))
          else
            ...records.map(_buildTile),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.file_open_outlined),
            title: const Text('从文件导入'),
            subtitle: const Text('选择本地的 .js 源文件'),
            onTap: _importFromFile,
          ),
          ListTile(
            leading: const Icon(Icons.cloud_download_outlined),
            title: const Text('从仓库导入'),
            subtitle: const Text('通过 index.json 地址导入（P1 支持）'),
            onTap: _importFromRepository,
          ),
        ],
      ),
    );
  }

  Widget _buildTile(JsSourceRecord record) {
    final caps = record.declaredCapabilities.map((cap) => _capabilityLabels[cap] ?? cap).join('/');
    return ListTile(
      title: Text(record.name),
      subtitle: Text('v${record.version} · ${record.key}${caps.isEmpty ? '' : ' · $caps'}'),
      trailing: IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => _confirmRemove(record)),
    );
  }

  Future<void> _confirmRemove(JsSourceRecord record) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除 JS 源'),
        content: Text('确定删除「${record.name}」吗？该源保存的数据也会一并移除。'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('删除')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await JsSources.remove(record.key);
    } catch (error) {
      Log.error('JS源', '删除 ${record.key} 失败：$error');
      _showMessage('删除失败，见日志');
      return;
    }
    ComicSource.refreshJsSourceRegistrations(); // 热注册，免重启。
    if (mounted) setState(() {});
  }

  Future<void> _importFromFile() async {
    if (JsSources.rootDir == null) { _showMessage('存储未初始化，请重启应用后再试'); return; }
    final String? path;
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['js']);
      path = result?.files.single.path;
    } catch (error) {
      Log.error('JS源', '打开文件选择器失败：$error');
      _showMessage('打开文件选择器失败，见日志');
      return;
    }
    if (path == null || !mounted) return;
    final fileName = path.split(Platform.pathSeparator).last;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('安装 JS 源'),
        content: Text('文件：$fileName\n\nJS 源是第三方代码，可访问网络并读写本源的存储。只安装你信任的源。'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('安装')),
        ],
      ),
    );
    if (confirmed != true) return;
    final String text;
    try {
      text = await File(path).readAsString();
    } catch (error) {
      Log.error('JS源', '读取 $fileName 失败：$error');
      _showMessage('读取文件失败，见日志');
      return;
    }
    final key = await JsSources.install(text);
    if (key == null) { _showMessage('安装失败，见日志'); return; }
    ComicSource.refreshJsSourceRegistrations(); // 热注册，免重启。
    if (!mounted) return;
    setState(() {});
    _showMessage('已安装：$key');
  }

  Future<void> _importFromRepository() async {
    final urlController = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('从仓库导入'),
        content: TextField(
          controller: urlController,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'index.json 地址（P0 暂未开放，P1 支持）'),
        ),
        actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('知道了'))],
      ),
    );
    urlController.dispose();
  }

  void _showMessage(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }
}
