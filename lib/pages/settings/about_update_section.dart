import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:picakeep/foundation/lanzou_update_source.dart';
import 'package:picakeep/foundation/lanzou_update_browser.dart';
import 'package:picakeep/pages/settings/app_update_download_dialog.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:picakeep/foundation/app_update.dart';
import 'package:picakeep/foundation/app_update_version.dart';
import 'package:url_launcher/url_launcher.dart';

/// Kept separate from SettingsPage so leaving About also discards pending UI.
class AboutUpdateSection extends StatefulWidget {
  const AboutUpdateSection({
    required this.packageInfo,
    required this.loadLatest,
    this.urlLauncher,
    super.key,
  });

  final Future<PackageInfo> packageInfo;
  final AppUpdateLoader loadLatest;
  final Future<bool> Function(Uri uri, LaunchMode mode)? urlLauncher;

  @override
  State<AboutUpdateSection> createState() => _AboutUpdateSectionState();
}

class _AboutUpdateSectionState extends State<AboutUpdateSection> {
  bool _checking = false;
  String _status = '从飞牛分享获取最新版本';

  Future<void> _check() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _status = '正在检查，请稍候…';
    });
    try {
      final installed = await _installedVersion();
      if (!mounted) return;
      final release = await widget.loadLatest().timeout(
            const Duration(seconds: 30),
            onTimeout: () =>
                throw const AppUpdateException('检查更新超时，请检查网络后重试，也可手动打开下载渠道'),
          );
      if (!mounted) return;
      final comparison = release.version.compareTo(installed);
      setState(() {
        // The network operation is finished before opening a modal. Keeping an
        // indeterminate spinner underneath it wastes frames and hides completion.
        _checking = false;
        _status = comparison > 0
            ? '发现新版本 ${_displayVersion(release.version)}'
            : comparison == 0
                ? release.version.buildNumber.isEmpty
                    ? '当前版本号与分享一致（未提供构建号）'
                    : '当前已是最新版本'
                : '当前版本高于分享中的发布版本';
      });
      if (comparison > 0 && ModalRoute.of(context)?.isCurrent != false) {
        await _showDownloads(release: release);
      }
    } on AppUpdateException catch (error) {
      if (mounted) setState(() => _status = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => _status = '检查更新失败，请检查网络后重试，也可手动打开下载渠道');
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<AppUpdateVersion> _installedVersion() async {
    try {
      final info =
          await widget.packageInfo.timeout(const Duration(seconds: 10));
      return AppUpdateVersion.parse(info.version,
          buildNumber: info.buildNumber);
    } catch (_) {
      throw const AppUpdateException('无法读取当前版本，请重新打开关于页面后重试');
    }
  }

  String _displayVersion(AppUpdateVersion version) {
    final raw = version.version;
    return raw.startsWith('v') || raw.startsWith('V')
        ? 'V${raw.substring(1)}'
        : 'V$raw';
  }

  static const _buttonStyle = ButtonStyle(
    minimumSize: WidgetStatePropertyAll(Size(48, 48)),
  );

  Future<void> _openUrl(String url, String channel) async {
    var opened = false;
    try {
      final uri = Uri.parse(url);
      opened = await (widget.urlLauncher?.call(
            uri,
            LaunchMode.externalApplication,
          ) ??
          launchUrl(uri, mode: LaunchMode.externalApplication));
    } catch (_) {
      // Do not include a raw platform or HTTP exception in the UI.
    }
    if (!mounted || opened) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('无法打开$channel，请稍后重试')),
    );
  }

  Future<void> _copyPassword() async {
    try {
      await Clipboard.setData(
          const ClipboardData(text: appUpdateLanzouPassword));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已复制蓝奏云提取码')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('复制失败，提取码为 $appUpdateLanzouPassword')),
      );
    }
  }

  Future<void> _showDownloads({AppUpdateRelease? release}) async {
    final downloadInApp = await showDialog<bool>(
      context: context,
      animationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(release == null ? '更新下载渠道' : '发现新版本'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (release != null) ...[
                Text(
                  '${_displayVersion(release.version)}'
                  '${release.version.buildNumber.isEmpty ? '' : ' (${release.version.buildNumber})'}',
                  style: Theme.of(dialogContext).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                Text('版本来源：${release.sourceName}'),
                if (release.fileName != null) Text(release.fileName!),
                const SizedBox(height: 16),
                Text(release.notes.isEmpty ? '该版本暂未提供更新说明。' : release.notes),
                const SizedBox(height: 24),
              ],
              Text(Platform.isAndroid
                  ? '蓝奏云将自动下载最新安装包，并显示页面与通知栏进度；飞牛分享使用浏览器下载。'
                  : '将在浏览器中打开分享页面，请选择适合当前设备的安装包。'),
              const SizedBox(height: 16),
              FilledButton.icon(
                style: _buttonStyle,
                onPressed: () => _openUrl(appUpdateFeiniuShareUrl, '飞牛分享'),
                icon: const Icon(Icons.open_in_new),
                label: const Text('飞牛分享下载'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                style: _buttonStyle,
                onPressed: () => Platform.isAndroid
                    ? Navigator.of(dialogContext).pop(true)
                    : _openUrl(appUpdateLanzouShareUrl, '蓝奏云'),
                icon: Icon(
                    Platform.isAndroid ? Icons.download : Icons.open_in_new),
                label: const Text('蓝奏云备用下载'),
              ),
              const SizedBox(height: 8),
              const Text('蓝奏云提取码：$appUpdateLanzouPassword'),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  style: _buttonStyle,
                  onPressed: _copyPassword,
                  icon: const Icon(Icons.copy_outlined),
                  label: const Text('复制提取码'),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            style: _buttonStyle,
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    if (downloadInApp != true || !mounted) return;
    final cancel = CancelToken();
    try {
      await showDialog<void>(
        context: context,
        builder: (_) => AppUpdateDownloadDialog(
          resolve: () async {
            final installed = await _installedVersion();
            final download = await LanzouUpdateSource(
                    browserVerifier: verifyLanzouUpdateInApp)
                .resolve(
              minimumVersion: release?.version,
              installedVersion: installed,
              cancelToken: cancel,
            );
            return {
              'url': download.url.toString(),
              'fileName': download.fileName,
              'headers': download.headers,
            };
          },
          openBrowser: () => _openUrl(appUpdateLanzouShareUrl, '蓝奏云'),
        ),
      );
    } finally {
      cancel
          .cancel(); // Stops resolution only; system downloads are independent.
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        ListTile(
          minTileHeight: 48,
          key: const ValueKey('about-check-update'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 24),
          leading: const Icon(Icons.system_update_outlined),
          title: Text(_checking ? '正在检查更新' : '检查更新'),
          subtitle: Semantics(liveRegion: true, child: Text(_status)),
          enabled: !_checking,
          trailing: _checking
              ? SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    value: MediaQuery.disableAnimationsOf(context) ? 0.5 : null,
                    semanticsLabel: '正在检查更新',
                  ),
                )
              : const Icon(Icons.chevron_right),
          onTap: _checking ? null : _check,
        ),
        ListTile(
          minTileHeight: 48,
          contentPadding: const EdgeInsets.symmetric(horizontal: 24),
          leading: const Icon(Icons.download_outlined),
          title: const Text('更新下载渠道'),
          subtitle: const Text('飞牛分享 · 蓝奏云备用'),
          trailing: const Icon(Icons.open_in_new),
          onTap: () => _showDownloads(),
        ),
      ],
    );
  }
}
