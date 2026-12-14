import 'dart:async';

import 'package:flutter/material.dart';

import 'package:picakeep/components/select.dart' show Select;
import 'package:picakeep/foundation/log.dart';
import 'package:picakeep/foundation/source_setting_declaration.dart';
import 'package:picakeep/foundation/source_settings_host.dart';

/// 非内置源（JS / 声明式）的设置列表，按 venera 风格渲染。
///
/// ## 为什么单独抽这个组件
///
/// 内置源的设置是**本仓自定义的槽位**（`settings[132]` 那种），有专属语义和定制
/// UI（API 分流、图片品质、签到……），必须原样保留；而非内置源的设置是
/// **源自己声明的**，形态直接来自 venera 的 JS API：`select` / `switch` /
/// `input`（外加 `callback`）。用 venera 同一套朴素 `ListTile` 渲染，既省事，
/// 也最接近源作者的预期——源的标题、选项文本、默认值都是照着 venera 写的。
///
/// ## 渲染规则（对齐 venera `comic_source_page.dart:908-996`）
///
/// - `select` → `ListTile` + 右侧下拉（`components/select.dart` 的 `Select`，
///   是本仓既有的"右侧小下拉"形态）；
/// - `switch` → `ListTile` + `Switch`（**不用** `SwitchListTile`：venera 是
///   title 在左、开关在最右，`SwitchListTile` 的开关位置随平台走，桌面端会
///   贴到标题右边）；
/// - `input` → `ListTile`，副标题是当前值（单行省略），右侧编辑图标；
/// - `callback` → 不渲染：那是 JS 函数绑定（如 `jm.js` 的"刷新域名列表"），
///   本仓的 JS 源设置在安装期就把函数净化掉了，落盘里没有 callback 本体，
///   面板无法安全地触发它。跳过并记日志，避免画一个点了没反应的按钮；
/// - 未知 `type` → 跳过并记 warning（**不抛错**：一个源声明错了类型，不该让
///   整个设置页打不开）。
///
/// ⚠️ 本组件是 `StatefulWidget` 且以**自身状态**为准：`source_settings.host`
/// 的数据源（`ComicSource.data` / `JsSources` 的内存缓存）不是 `Listenable`，
/// 改了不会通知 UI。所以每次选择/切换先 `setState` 再异步落盘，落盘失败的提示
/// 由调用方通过 [onSaveError] 统一处理（与设置页的 SnackBar 风格一致）。
class SourceSettingsList extends StatefulWidget {
  const SourceSettingsList({
    super.key,
    required this.host,
    this.busy = false,
    this.emptyHint = '该源没有提供可调整的设置',
    this.onSaveError,
    this.onEditInput,
  });

  /// 设置数据源（JS 源有实现；声明式源暂为只读的空数据源）。
  final SourceSettingsHost host;

  /// 外部忙碌态（如页面正在初始化）：为 true 时所有控件禁用。
  final bool busy;

  /// 源没有任何设置项时显示的说明。
  final String emptyHint;

  /// 保存失败后的统一处理；为 null 时只记日志。
  final void Function(Object error)? onSaveError;

  /// 自定义 `input` 项的编辑对话（返回 null 表示取消）。
  ///
  /// 抽成注入点而不是写死 `AlertDialog`，因为两个消费方的风格不同：设置页用页面
  /// 级对话框，账号页/测试用最小实现。默认实现见 [_editInputDialog]。
  final Future<String?> Function(
    BuildContext context,
    SourceSettingDeclaration declaration,
    String current,
  )? onEditInput;

  @override
  State<SourceSettingsList> createState() => _SourceSettingsListState();
}

class _SourceSettingsListState extends State<SourceSettingsList> {
  /// 正在保存的设置键集合（只用于禁用该项，不阻塞整个列表）。
  final Set<String> _saving = {};

  /// 输入项的即时值：用户确认后先显示新值，落盘失败再回滚。
  final Map<String, String> _pendingInput = {};

  SourceSettingsHost get _host => widget.host;

  Future<void> _save(String key, Object? value) async {
    if (_saving.contains(key)) return;
    final previous = _host.savedSettings[key];
    setState(() => _saving.add(key));
    try {
      await _host.writeSetting(key, value);
    } catch (error) {
      Log.warning('源设置', '${_host.sourceLabel} 保存 $key 失败：$error');
      // 回滚显示：数据源没存进去，界面就不能停在新值上。
      if (mounted) {
        setState(() {
          if (previous == null) {
            _pendingInput.remove(key);
          } else {
            _pendingInput[key] = '$previous';
          }
        });
      }
      widget.onSaveError?.call(error);
    } finally {
      if (mounted) setState(() => _saving.remove(key));
    }
  }

  Future<void> _editInput(SourceSettingDeclaration declaration, String current) async {
    final editor = widget.onEditInput ?? defaultSourceSettingInputDialog;
    final value = await editor(context, declaration, current);
    if (value == null || value == current) return;
    if (!mounted) return;
    setState(() => _pendingInput[declaration.key] = value);
    await _save(declaration.key, value);
  }

  @override
  Widget build(BuildContext context) {
    final declarations = _host.declarations;
    final children = <Widget>[];
    for (final declaration in declarations) {
      final tile = _buildTile(declaration);
      // 未知类型 / callback：_buildTile 返回 null（已记日志），整行不出现。
      if (tile != null) children.add(tile);
    }
    if (children.isEmpty) {
      // 源没有声明任何设置，或声明的全部项都不支持（如只有 callback）：
      // 给一句说明，而不是让源的展开区下面空着——空白看起来像加载失败。
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
        child: Text(
          widget.emptyHint,
          textAlign: TextAlign.center,
          style: TextStyle(color: Theme.of(context).colorScheme.outline),
        ),
      );
    }
    return Column(mainAxisSize: MainAxisSize.min, children: children);
  }

  Widget? _buildTile(SourceSettingDeclaration declaration) {
    switch (declaration.type) {
      case 'select':
        return _buildSelect(declaration);
      case 'switch':
        return _buildSwitch(declaration);
      case 'input':
        return _buildInput(declaration);
      case 'callback':
        // 见类注释：callback 是 JS 函数绑定，落盘声明里没有函数本体。
        Log.info('源设置',
            '${_host.sourceLabel} 的 ${declaration.key} 是 callback 类型，本仓面板不支持执行，已跳过');
        return null;
      default:
        Log.warning('源设置',
            '${_host.sourceLabel} 的 ${declaration.key} 声明了未知 type「${declaration.type}」，已跳过');
        return null;
    }
  }

  Widget _buildSelect(SourceSettingDeclaration declaration) {
    final enabled = !widget.busy && !_saving.contains(declaration.key);
    if (declaration.options.isEmpty) {
      // 声明了 select 却没给 options：无法渲染下拉，给一行只读说明。
      return ListTile(
        title: Text(declaration.title),
        subtitle: const Text('源没有为该设置项提供选项'),
      );
    }
    final current = _host.valueOf(declaration);
    // Select 用字符串形态定位：选项值可能是数字，统一比字符串更稳。
    final values = <String>[];
    for (final option in declaration.options) {
      if (!values.contains(option.value)) values.add(option.value);
    }
    final titles = <String>[
      for (final value in values)
        declaration.options
            .firstWhere((option) => option.value == value)
            .label,
    ];
    final normalized = current == null ? '' : '$current';
    return ListTile(
      title: Text(declaration.title),
      trailing: Select(
        initialValue: values.contains(normalized) ? normalized : '',
        values: values,
        titles: titles,
        width: 132,
        enabled: enabled,
        onChanged: (value) {
          // 落盘取选项的**原始值**：源的 loadSetting 会拿它去比较
          //（`jm.js` 的 apiDomain 期望字符串，别的源可能写数字）。
          final option = declaration.options.firstWhere(
            (option) => option.value == value,
            orElse: () => declaration.options.first,
          );
          _save(declaration.key, option.rawValue);
        },
      ),
    );
  }

  Widget _buildSwitch(SourceSettingDeclaration declaration) {
    final enabled = !widget.busy && !_saving.contains(declaration.key);
    return ListTile(
      title: Text(declaration.title),
      trailing: Switch(
        value: _host.valueOf(declaration) == true,
        onChanged: enabled ? (value) => _save(declaration.key, value) : null,
      ),
    );
  }

  Widget _buildInput(SourceSettingDeclaration declaration) {
    final enabled = !widget.busy && !_saving.contains(declaration.key);
    final raw = _pendingInput[declaration.key] ?? _host.valueOf(declaration);
    final current = raw == null ? '' : '$raw';
    return ListTile(
      title: Text(declaration.title),
      subtitle: Text(
        current.isEmpty ? '未设置' : current,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: IconButton(
        icon: const Icon(Icons.edit),
        tooltip: '编辑',
        onPressed: enabled ? () => _editInput(declaration, current) : null,
      ),
    );
  }
}

/// 默认的 `input` 编辑对话：标题是设置项标题，输入框带 validator 即时校验。
///
/// 为什么不复用 `js_source/host/host_ui.dart` 的 `showInputDialog`：那条链路是
/// 源在自己的运行期弹窗（`UI.showInputDialog`），参数形态是 JS 消息映射；这里是
/// 宿主自己的面板，需要 validator（源码里带 `validator` 正则的设置项不少，
/// 如 `picacg.js` 的 API 地址、`komga.js` 的站点 URL）。
Future<String?> defaultSourceSettingInputDialog(
  BuildContext context,
  SourceSettingDeclaration declaration,
  String current,
) =>
    showDialog<String>(
      context: context,
      builder: (dialogContext) => _SourceSettingInputDialog(
        title: declaration.title,
        initialValue: current,
        validator: declaration.compiledValidator,
      ),
    );

class _SourceSettingInputDialog extends StatefulWidget {
  const _SourceSettingInputDialog({
    required this.title,
    required this.initialValue,
    this.validator,
  });

  final String title;
  final String initialValue;
  final RegExp? validator;

  @override
  State<_SourceSettingInputDialog> createState() =>
      _SourceSettingInputDialogState();
}

class _SourceSettingInputDialogState extends State<_SourceSettingInputDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialValue);
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _controller.text.trim();
    final validator = widget.validator;
    // 校验只拦"明显不合规"的输入：正则由源提供，宁可放过不可误杀——
    // 真正的约束在源侧（源会拿这个值拼 URL），这里不让用户输错后一头雾水。
    if (validator != null && value.isNotEmpty && !validator.hasMatch(value)) {
      setState(() => _error = '格式不符合该源的要求');
      return;
    }
    Navigator.of(context).pop(_controller.text);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: TextField(
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(
            hintText: '留空表示使用源默认值',
            errorText: _error,
          ),
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          onSubmitted: (_) => _submit(),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
          FilledButton(onPressed: _submit, child: const Text('确定')),
        ],
      );
}

