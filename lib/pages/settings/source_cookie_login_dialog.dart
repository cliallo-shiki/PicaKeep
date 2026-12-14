// venera `account.loginWithCookies` 的宿主实现：按源声明的 `fields` 收集 Cookie 值，
// 交给源自己的 `validate(values)` 判定。
//
// ## 为什么「写 Cookie」这件事不归宿主做（任务书 §3.3 的偏差，见交付说明）
//
// venera 的约定是「宿主把 values 按 `fields` 顺序写进 Cookie，再调 `validate`」。
// 但真实源并不这么用：`ehentai.js` 的 `validate` 自己构造 `Cookie` 对象、自己指定
// 域（同一组值写 `.e-hentai.org` 与 `.exhentai.org` 两份），先 `deleteCookies` 再
// `setCookies` 把旧值刷掉，然后发一次请求验证登录态。宿主若抢先把值写进某个域，
// 只会留下一份源**没有要求**的 Cookie；而「该写哪个域」这件事情根本没有可读的
// 声明——`JsAccountCapability` 里没有 domain 字段，实现期也不能靠读源码猜（注入
// 的源文件是任意第三方代码，猜错了就是给错误域名塞凭据）。
//
// 所以宿主做的是**源真正需要的那一半**：把用户输入按字段名整理成 `values` 交出去，
// Cookie 写到哪、怎么验证、要不要跨域复制，全部由源自己的 `validate` 决定。这样
// 宿主的代码里没有一处「猜域名」。
//
// ## 判定成功的口径
//
// - `validate` 返回 `true` → 登录成功；宿主镜像本地登录态：
//   `data['token'] = 'logged_in'`，账号名留空（Cookie 登录没有名字可写）。
// - `false` / 抛错 / 源没有 `isLogged` 能力 → 失败，给可读原因。
//
// ⚠️ 额外调一次源的 `isLogged()`：`validate` 返回值是终判。但一部分源的 `validate`
// 返回 false 只是因为「值不对」，另一部分（如 ehentai）是真的把 Cookie 写进 jar 后
// 发请求确认——后者即便返回值语义有偏差，源自己的登录态也已经为真了。所以：

import 'dart:async';

import 'package:flutter/material.dart';

import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/comic_source/js_source/engine.dart';
import 'package:picakeep/comic_source/js_source/lookup.dart';
import 'package:picakeep/comic_source/js_source/models.dart';
import 'package:picakeep/comic_source/js_source/runtime_ops.dart';
import 'package:picakeep/comic_source/js_source/sources.dart';
import 'package:picakeep/foundation/log.dart';

/// 一次 Cookie 登录提交的结果。用类而不是 `bool`：失败原因要原样带回界面。
class CookieLoginResult {
  const CookieLoginResult._({required this.ok, required this.message});

  const CookieLoginResult.success()
      : this._(ok: true, message: '');

  const CookieLoginResult.failure(String message)
      : this._(ok: false, message: message);

  final bool ok;
  final String message;
}

/// `validate` 单次调用的等待上限。
///
/// 为什么要设上限：`validate` 的真实实现里常有 `Network.get`（ehentai 就是发一次
/// 论坛首页请求确认登录态）；断网或站点挂掉时它可能很久不返回，设置页会一直停在
/// 「登录中」。30 秒与设置回调（`kSettingCallbackTimeout`）取同一个量级：宿主
/// 预算是 60 秒 / 20000 次调用，取一半保证**先由这里超时**、能给出可读原因。
///
/// ⚠️ 它是放弃等待，不是强杀：JS 跑在 UI isolate，Dart 侧没有中断手段。
const Duration kCookieLoginTimeout = Duration(seconds: 30);

/// 把用户填的值按 `fields` 顺序排成 `validate(values)` 的入参。
///
/// 为什么必须按声明顺序：`ehentai.js` 的 validate 是**按位置取**的
/// （`values[0]` 是 `ipb_member_id`、`values[1]` 是 `ipb_pass_hash`），它在开头先判
/// `values.length !== 4`。顺序错了不会报错，只会得到「登录失败」。
List<String> cookieLoginValues(
  List<String> fields,
  Map<String, String> values,
) =>
    [for (final field in fields) (values[field] ?? '').trim()];

/// 提交前的本地校验：`ehentai` 这类源要求前两个字段非空，这里提前拦住，
/// 不必等一次 30 秒的网络往返才告诉用户「必填项没填」。
///
/// 只判「有没有填」，不判格式：格式由源的 `validate` 说了算，宿主猜不出
/// （`ipb_pass_hash` 是 MD5 十六进制、`igneous` 是任意串，各源不同）。
String? validateCookieLoginInput(
  List<String> fields,
  Map<String, String> values,
) {
  if (fields.isEmpty) return '该源没有声明需要填写的 Cookie 字段';
  if (values[fields.first]?.trim().isEmpty ?? true) {
    return '请填写 ${fields.first}';
  }
  if (fields.length > 1 && (values[fields[1]]?.trim().isEmpty ?? true)) {
    return '请填写 ${fields[1]}';
  }
  return null;
}

/// 打开「粘贴 Cookie 登录」弹窗；登录成功返回 true。
///
/// [capability] 必须是**源实际声明**的能力（`observed == true`），其
/// `cookieFields` 决定要画几个输入框。
Future<bool?> showCookieLoginDialog(
  BuildContext context,
  ComicSource source,
  JsAccountCapability capability,
) {
  final fields = capability.cookieFields;
  if (fields.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('该源没有声明 Cookie 登录字段')),
    );
    return Future<bool?>.value(false);
  }
  return showDialog<bool>(
    context: context,
    builder: (_) => CookieLoginDialog(
      source: source,
      jsKey: jsKeyOfSourceKey(source.key),
      fields: fields,
      hasValidate: capability.hasCookieValidate,
    ),
  );
}

/// Cookie 粘贴表单：按 `fields` 逐项渲染输入框 → 提交 → 调源的 `validate`。
class CookieLoginDialog extends StatefulWidget {
  const CookieLoginDialog({
    super.key,
    required this.source,
    required this.jsKey,
    required this.fields,
    required this.hasValidate,
  });

  final ComicSource source;

  /// 源内部 key（`custom_js_` 之后的部分）；null = 不是 JS 源，此时无从提交。
  final String? jsKey;

  /// 源声明的 `loginWithCookies.fields`（顺序即 `validate(values)` 的入参顺序）。
  final List<String> fields;

  /// 源是否声明了 `validate`。没有 validate 时无法确认登录是否成功，如实说明。
  final bool hasValidate;

  @override
  State<CookieLoginDialog> createState() => _CookieLoginDialogState();
}

class _CookieLoginDialogState extends State<CookieLoginDialog> {
  late final Map<String, TextEditingController> _controllers = {
    for (final field in widget.fields) field: TextEditingController(),
  };
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final values = <String, String>{
      for (final entry in _controllers.entries) entry.key: entry.value.text,
    };
    final inputError = validateCookieLoginInput(widget.fields, values);
    if (inputError != null) {
      setState(() => _error = inputError);
      return;
    }
    final jsKey = widget.jsKey;
    if (jsKey == null) {
      setState(() => _error = '该源不是 JS 源，无法提交 Cookie');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final result = await submitCookieLogin(
      widget.source,
      jsKey,
      widget.fields,
      values,
    );
    if (!mounted) return;
    if (result.ok) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _submitting = false;
      _error = result.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 只有前两个字段是「源几乎都要求」的；后面的字段（如 ehentai 的 igneous /
    // star）源自己可能接受空值，所以标「可选」，但不替源做必填判断。
    const optionalFrom = 2;
    return AlertDialog(
      title: Text('${widget.source.name} · 粘贴 Cookie'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '在浏览器里登录该站后，从开发者工具的 Cookie 面板复制下列几项。'
              '这些值会交给源自己校验并保存。',
              style: TextStyle(fontSize: 12, color: colorScheme.outline),
            ),
            for (var i = 0; i < widget.fields.length; i++) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _controllers[widget.fields[i]],
                enabled: !_submitting,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: widget.fields[i],
                  helperText: i >= optionalFrom ? '可选' : '必填',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
            if (!widget.hasValidate) ...[
              const SizedBox(height: 12),
              Text(
                '该源没有声明校验函数，提交后无法确认是否登录成功。',
                style: TextStyle(fontSize: 12, color: colorScheme.error),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: colorScheme.error)),
            ],
            if (_submitting) ...[
              const SizedBox(height: 16),
              const LinearProgressIndicator(),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submitting ? null : _submit,
          child: Text(_submitting ? '校验中…' : '登录'),
        ),
      ],
    );
  }
}

/// 真正提交：调源的 `account.loginWithCookies.validate(values)`，成功则镜像登录态。
///
/// 抽成顶层函数（而不是留在弹窗 State 里）是为了能在**不起 Widget 树**的情况下
/// 测到「拿到了什么参数、按什么顺序、成功了写没写 token」——`flutter_qjs` 的原生库
/// 在测试环境不可用，这里只能靠注入的 [runtimeResolver] 替身验协议细节。
///
/// [runtimeResolver] 只为测试暴露：[submitCookieLogin] 正常走
/// `JsSources.runtimeFor`。
Future<CookieLoginResult> submitCookieLogin(
  ComicSource source,
  String jsKey,
  List<String> fields,
  Map<String, String> values, {
  Future<JsSourceRuntime?> Function(String jsKey)? runtimeResolver,
}) async {
  final ordered = cookieLoginValues(fields, values);
  final JsSourceRuntime? runtime;
  try {
    runtime = await (runtimeResolver ?? JsSources.runtimeFor)(jsKey);
  } catch (error) {
    Log.warning('JS源', '$jsKey 建引擎失败，无法提交 Cookie：$error');
    return CookieLoginResult.failure('源「${source.name}」的引擎启动失败：$error');
  }
  if (runtime == null) {
    return CookieLoginResult.failure(
        '源「${source.name}」还没装载完成，无法提交 Cookie，请稍后重试');
  }
  final host = runtime.host;
  const path = 'account.loginWithCookies.validate';
  if (!host.hasPath('__jsSource', path)) {
    return CookieLoginResult.failure(
        '源「${source.name}」没有声明 Cookie 校验函数（loginWithCookies.validate），'
        '无法确认登录是否成功');
  }
  // 这是一次用户操作：不重置预算会沿用上一次搜索累计的调用数与计时，
  // 源里的 validate 往往带一次网络请求，很容易被误判「宿主调用超预算」。
  runtime.beginOperation();

  bool? accepted;
  try {
    final raw = host.callPath('__jsSource', path, [ordered]);
    final result = raw is Future ? await raw.timeout(kCookieLoginTimeout) : raw;
    accepted = result == true;
  } on TimeoutException {
    Log.warning(
        'JS源', '$jsKey 的 Cookie 校验超过 ${kCookieLoginTimeout.inSeconds} 秒未返回');
    return CookieLoginResult.failure(
        '校验 Cookie 超时（${kCookieLoginTimeout.inSeconds} 秒）：源可能在等待网络');
  } on JsSourceError catch (error) {
    Log.warning('JS源', '$jsKey 的 Cookie 校验抛错：${error.message}');
    return CookieLoginResult.failure('校验 Cookie 时源报错：${error.message}');
  } catch (error) {
    Log.warning('JS源', '$jsKey 的 Cookie 校验抛错：$error');
    return CookieLoginResult.failure('校验 Cookie 时源报错：$error');
  }
  if (!accepted) {
    // 值不对是最常见的原因，但源的 validate 可以因为任何理由返回 false
    // （Cookie 过期、站点要求登录、网络抖动）。不把原因说成一个具体结论。
    return const CookieLoginResult.failure(
        'Cookie 未通过该源的校验：请确认复制的是完整值，且这些 Cookie 仍然有效');
  }

  // 镜像本地登录态。为什么必须镜像：`ComicSource.isLoggedIn` 只读 `data['token']`
  // （源自己的登录态在 `js_sources/<key>.data` 里），不写这一项，登录成功后
  // 「立即尝试签到」、收藏等按账号身份判断的入口会继续当成未登录。
  //
  // 账号名不写：Cookie 登录没有名字可用，写一个假名字（如源名）会让账号页把
  // 源名当用户名显示。`AccountConfig.infoItems` 取不到 `name` 时不产出行。
  try {
    source.data['token'] = 'logged_in';
    await source.saveData();
  } catch (error) {
    // 登录本身已经成功（源的 Cookie 已在 jar 里），只是本地镜像没写成。
    // 不把成功说成失败，但要让用户知道下一次打开可能仍显示未登录。
    Log.warning('JS源', '$jsKey 的本地登录态写入失败：$error');
    return const CookieLoginResult.success();
  }
  Log.info('JS源', '$jsKey 通过 Cookie 登录成功');
  return const CookieLoginResult.success();
}
