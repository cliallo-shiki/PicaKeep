/// venera 导入管理页。
///
/// 只读展示 [loadVeneraMarks] 读到的覆盖 / 未覆盖条目；匹配队列入口先占位，
/// 后续接入队列实现时只替换按钮回调。
library;

import 'package:flutter/material.dart';

import 'package:picakeep/components/animated_segmented_control.dart';
import 'package:picakeep/foundation/venera_import_marker.dart';
import 'package:picakeep/tools/translations.dart';

/// 管理页的筛选挡位。
enum VeneraManagementFilter { covered, uncovered }

/// venera 导入管理页。
class VeneraImportManagementPage extends StatefulWidget {
  const VeneraImportManagementPage({super.key});

  @override
  State<VeneraImportManagementPage> createState() =>
      _VeneraImportManagementPageState();
}

class _VeneraImportManagementPageState
    extends State<VeneraImportManagementPage> {
  VeneraManagementFilter _filter = VeneraManagementFilter.covered;

  /// null = 读取中。[loadVeneraMarks] 返回空 Map 表示没有任何标记。
  Map<String, VeneraMark>? _marks;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final marks = await loadVeneraMarks();
    if (!mounted) return;
    setState(() => _marks = marks);
  }

  /// 挡位当前应展示的条目。
  List<MapEntry<String, VeneraMark>> _entriesFor(
    Map<String, VeneraMark> marks,
  ) {
    final covered = _filter == VeneraManagementFilter.covered;
    return marks.entries
        .where((entry) => entry.value.covered == covered)
        .toList(growable: false);
  }

  void _showMatchQueueHint() {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('匹配队列功能开发中'.tl)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final marks = _marks;
    final coveredCount =
        marks == null ? 0 : marks.values.where((mark) => mark.covered).length;
    final uncoveredCount = marks == null ? 0 : marks.length - coveredCount;
    return Scaffold(
      appBar: AppBar(
        title: Text('venera 导入管理'.tl),
        actions: [
          TextButton(
            onPressed: _showMatchQueueHint,
            child: Text('匹配队列'.tl),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: AnimatedSegmentedControl<VeneraManagementFilter>(
              segments: [
                AnimatedSegment(
                  value: VeneraManagementFilter.covered,
                  label: '覆盖'.tl,
                ),
                AnimatedSegment(
                  value: VeneraManagementFilter.uncovered,
                  label: '未覆盖'.tl,
                ),
              ],
              selected: _filter,
              // 读取完成前禁用切换，避免在空数据上做无意义的挡位操作。
              onChanged: marks == null
                  ? null
                  : (value) => setState(() => _filter = value),
              height: 34,
              fontSize: 12,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '覆盖 @covered 条 / 未覆盖 @uncovered 条'.tlParams(<String, String>{
                  'covered': '$coveredCount',
                  'uncovered': '$uncoveredCount',
                }),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          Expanded(child: _buildContent(marks)),
        ],
      ),
    );
  }

  Widget _buildContent(Map<String, VeneraMark>? marks) {
    if (marks == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final entries = _entriesFor(marks);
    if (entries.isEmpty) {
      final theme = Theme.of(context);
      return Center(
        child: Text(
          _filter == VeneraManagementFilter.covered
              ? '还没有已匹配的条目'.tl
              : '没有待匹配的条目'.tl,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: entries.length,
      separatorBuilder: (context, index) => const Divider(height: 1),
      itemBuilder: (context, index) => _buildEntryTile(entries[index]),
    );
  }

  Widget _buildEntryTile(MapEntry<String, VeneraMark> entry) {
    final mark = entry.value;
    final sourceKey = mark.sourceKey?.trim() ?? '';
    final subtitle = mark.covered
        ? '来源：@source · 缺标签'.tlParams(<String, String>{
            'source': sourceKey.isEmpty ? '未知' : sourceKey,
          })
        : '未匹配到任何源'.tl;
    return ListTile(
      title: Text(
        mark.title ?? entry.key,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(subtitle),
    );
  }
}
