import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/tools/translations.dart';

import 'account_operation_scope.dart';

/// 通用账密登录页（Picacg / JM）。
///
/// 只服务走 [AccountConfig.login] 的源；EH/NH 走各自的 [AccountConfig.onLogin] 网页流程。
class LoginPage extends StatefulWidget {
  const LoginPage({
    super.key,
    required this.source,
    this.operations,
    this.loginCapability,
  });

  final ComicSource source;

  /// 账号容器提供的单源操作协调器。
  ///
  /// 非 null 时，真实登录提交会登记到它上面：同源在途操作期间禁止再次提交，
  /// 且子页返回不会释放在途操作。为 null（非账号入口）时页内自行控制。
  final AccountOperationController? operations;

  /// 本次「该显示哪种登录入口」的解析结果（账号页 `_openLogin` 已解析并把网页登录
  /// 那一路先走掉，正常不会进到本页）。
  ///
  /// 为什么要显式传进来：JS 源的能力是**异步探测**出来的，本页只拿到
  /// [AccountConfig]，无从得知这份结果；拿静态字段判断就会把「只声明网页登录的
  /// 源」误判成「有账密表单」。为 null（其它入口直接把本页推起来）时退回
  /// [AccountConfig.resolveLoginCapability] 现解析，语义一致。
  final AccountLoginCapability? loginCapability;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _accountController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _loading = false;
  String? _error;
  final _ownOperations = AccountOperationController();

  /// 本页实际用来决定「渲染哪张表单」的能力。
  ///
  /// 优先用上层传进来的 [LoginPage.loginCapability]；没传时自己解析一次
  /// （其它入口直接把本页推起来的场景）。非 null 后不再重复解析。
  AccountLoginCapability? _capability;

  /// 自行解析是否还在进行（只有没传 capability 时才可能为 true）。
  bool _resolvingCapability = false;

  @override
  void initState() {
    super.initState();
    _capability = widget.loginCapability ??
        widget.source.account?.resolveLoginCapabilitySync();
    if (_capability == null) _resolveCapability();
  }

  /// 解析登录方式；失败也不能卡在加载态——[AccountConfig.resolveLoginCapability]
  /// 内部已把探测失败转成保守估计，本身不会抛错。
  Future<void> _resolveCapability() async {
    final account = widget.source.account;
    if (account == null) return;
    setState(() => _resolvingCapability = true);
    final capability = await account.resolveLoginCapability();
    if (!mounted) return;
    setState(() {
      _capability = capability;
      _resolvingCapability = false;
    });
  }

  /// 换源时必须重算：Flutter 会复用同类型 State（本页在测试与真实路由里都可能被
  /// 原地换 source），沿用上一份 capability 会把 A 源的注册入口 / 表单形态显示到
  /// B 源上。
  @override
  void didUpdateWidget(covariant LoginPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.source, widget.source) &&
        identical(oldWidget.loginCapability, widget.loginCapability)) {
      return;
    }
    _capability = widget.loginCapability ??
        widget.source.account?.resolveLoginCapabilitySync();
    _resolvingCapability = false;
    _error = null;
    if (_capability == null) _resolveCapability();
  }

  AccountOperationController get _operations =>
      widget.operations ?? _ownOperations;

  @override
  void dispose() {
    _accountController.dispose();
    _passwordController.dispose();
    _ownOperations.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    if (_loading || _operations.isBusy(widget.source.key)) return;
    final route = ModalRoute.of(context);
    final account = _accountController.text.trim();
    // 密码原样提交，不做 trim。
    final password = _passwordController.text;
    if (account.isEmpty || password.isEmpty) {
      setState(() {
        _error = '请输入用户名和密码'.tl;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      // 门禁跟随真实提交和写盘，子页返回不会提前释放它。
      await _operations.execute<void>(widget.source.key, () async {
        final result = await widget.source.account!.login(account, password);
        if (result.error) throw StateError(result.errorMessageWithoutNull);
        if (result.dataOrNull != true) {
          throw StateError('登录未完成，请重试'.tl);
        }
      }, operation: 'login');
      if (mounted && route?.isCurrent == true) {
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error is StateError ? error.message : error.toString();
      });
    }
  }

  Future<void> _openRegister() async {
    // 注册入口优先取本次解析出的能力（JS 源的 `registerWebsite` 只在运行期才知道），
    // 解析不出来（或内置源没传 capability）时退回 `AccountConfig` 的静态值。
    final url = _capability?.registerWebsite ??
        widget.source.account?.registerWebsite;
    if (url == null) return;
    var opened = false;
    try {
      opened = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      opened = false;
    }
    if (!mounted || opened) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('无法打开注册页面：@url'.tlParams({'url': url}))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final capability = _capability;
    // 只在「还没解析出结果」时显示加载态（只有自行解析那条路会走到，通常一两帧）。
    if (capability == null || _resolvingCapability) {
      return Scaffold(
        appBar: AppBar(
            title:
                Text('登录 @source'.tlParams({'source': widget.source.name}))),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    // 源只声明了网页登录（venera 的 `loginWithWebview`，如 nhentai / ehentai.js）时，
    // 账号页会走网页登录直接开网页、不会进到这里；但详情页错误视图等入口仍可能
    // 推到本页。此时**不能渲染账密表单**——填完必然报「不支持账密登录」，那会把
    // 「入口错了」误报成「登录失败」。JS 源的真实能力是异步探测出来的，所以判断
    // 依据是 capability 而不是静态字段。
    final supportsPassword = capability.supportsPasswordLogin;
    final registerWebsite = capability.registerWebsite;
    return ListenableBuilder(
      listenable: _operations,
      builder: (context, child) {
        final busy = _loading || _operations.isBusy(widget.source.key);
        return Scaffold(
          appBar: AppBar(
              title:
                  Text('登录 @source'.tlParams({'source': widget.source.name}))),
          body: supportsPassword
              ? _buildPasswordForm(context, busy, colorScheme, registerWebsite)
              : _buildWebviewOnlyNotice(capability, registerWebsite),
        );
      },
    );
  }

  /// 账密表单（内置源与有 `account.login` 的 JS 源）。
  Widget _buildPasswordForm(
    BuildContext context,
    bool busy,
    ColorScheme colorScheme,
    String? registerWebsite,
  ) =>
      ListView(
        padding: const EdgeInsets.all(20),
        children: [
          TextField(
            controller: _accountController,
            enabled: !busy,
            // 通用文本输入：JM 是用户名，Picacg 允许邮箱，不强制按邮箱键盘限制。
            keyboardType: TextInputType.text,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: '用户名'.tl,
              prefixIcon: const Icon(Icons.alternate_email),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _passwordController,
            enabled: !busy,
            obscureText: true,
            onSubmitted: (_) => busy ? null : _login(),
            decoration: InputDecoration(
              labelText: '密码'.tl,
              prefixIcon: const Icon(Icons.lock_outline),
              border: const OutlineInputBorder(),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: TextStyle(color: colorScheme.error),
            ),
          ],
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: busy ? null : _login,
            icon: busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.login),
            label: Text('继续'.tl),
          ),
          if (registerWebsite != null) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: busy ? null : _openRegister,
              icon: const Icon(Icons.app_registration, size: 18),
              label: Text('注册'.tl),
            ),
          ],
        ],
      );

  /// 只支持网页登录（或无登录方式）时的说明页。
  ///
  /// 不提供按钮去开网页：网页登录必须在账号页那条链路上打开（`AccountConfig.onLogin`
  /// 或 `openWebviewLogin`，它们持有源的引擎与登录后收尾）。这里只把话说清楚 +
  /// 给出注册入口。
  Widget _buildWebviewOnlyNotice(
    AccountLoginCapability capability,
    String? registerWebsite,
  ) {
    final hasWebview = capability.hasWebview;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(
          hasWebview
              ? '该源需要用网页登录：回到账号管理点「登录」，在打开的网页里完成登录即可。'
              : '该源不支持账号密码登录，也没有声明网页登录入口。',
          style: const TextStyle(fontSize: 15),
        ),
        if (registerWebsite != null) ...[
          const SizedBox(height: 16),
          TextButton.icon(
            onPressed: _openRegister,
            icon: const Icon(Icons.app_registration, size: 18),
            label: Text('去注册'.tl),
          ),
        ],
      ],
    );
  }
}
