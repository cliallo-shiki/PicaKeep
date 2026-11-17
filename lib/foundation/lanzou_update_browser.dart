import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:picakeep/foundation/app_update.dart';

/// A one-shot browser handoff; URLs/cookies must never be logged or persisted
/// in app preferences. Android's normal WebView owns its browser-site storage.
class LanzouBrowserRequest {
  const LanzouBrowserRequest({required this.url, required this.headers});
  final Uri url;
  final Map<String, String> headers;
}

class LanzouBrowserResult {
  const LanzouBrowserResult({required this.url, required this.headers});
  final Uri url;
  final Map<String, String> headers;
}

typedef LanzouBrowserVerifier = Future<LanzouBrowserResult> Function(
    LanzouBrowserRequest request, CancelToken cancelToken);

const _channel = MethodChannel('lingxue.picakeep/app_update_browser');
int _nextRequest = 0;

/// Runs the website in a visible Android WebView, not a JS/CAPTCHA solver.
/// The native page closes automatically when it captures a download request;
/// the caller must still validate the URL and APK prefix before enqueueing.
Future<LanzouBrowserResult> verifyLanzouUpdateInApp(
    LanzouBrowserRequest request, CancelToken cancelToken) async {
  if (cancelToken.isCancelled) {
    throw const AppUpdateException('已取消蓝奏云网页验证');
  }
  final id = '${DateTime.now().microsecondsSinceEpoch}-${_nextRequest++}';
  var finished = false;
  void cancelNative() {
    unawaited(
        _channel.invokeMethod<void>('cancel', {'id': id}).catchError((_) {}));
  }

  final cancelled = Completer<Map<Object?, Object?>?>();
  unawaited(cancelToken.whenCancel.then((_) {
    if (finished) return;
    cancelNative();
    cancelled.completeError(const AppUpdateException('已取消蓝奏云网页验证'));
  }));
  try {
    final result = await Future.any<Map<Object?, Object?>?>([
      _channel.invokeMapMethod<Object?, Object?>('verify', {
        'id': id,
        'url': request.url.toString(),
        'headers': request.headers,
      }),
      cancelled.future,
    ]).timeout(const Duration(seconds: 45), onTimeout: () {
      cancelNative();
      throw const AppUpdateException('蓝奏云网页验证超时，请重试或使用浏览器下载');
    });
    if (cancelToken.isCancelled) {
      throw const AppUpdateException('已取消蓝奏云网页验证');
    }
    final url = result?['url'];
    final rawHeaders = result?['headers'];
    if (url is! String ||
        rawHeaders is! Map ||
        rawHeaders.entries.any((e) => e.key is! String || e.value is! String)) {
      throw const AppUpdateException('无法读取网页验证结果，请重试或使用浏览器下载');
    }
    final parsed = Uri.tryParse(url);
    if (parsed == null) {
      throw const AppUpdateException('无法读取网页验证结果，请重试或使用浏览器下载');
    }
    return LanzouBrowserResult(
        url: parsed, headers: Map<String, String>.unmodifiable(rawHeaders));
  } on PlatformException catch (error) {
    if (error.code == 'verification_cancelled') {
      throw const AppUpdateException('已取消蓝奏云网页验证');
    }
    if (error.code == 'verification_timeout') {
      throw const AppUpdateException('蓝奏云网页验证超时，请重试或使用浏览器下载');
    }
    // Never forward arbitrary platform text: it could carry URLs or cookies.
    // The cause is logged natively as a fixed stage name instead.
    throw const AppUpdateException('蓝奏云网页验证未完成，请重试或使用浏览器下载');
  } on MissingPluginException {
    throw const AppUpdateException('当前版本不支持应用内验证，请重启新安装包或使用浏览器下载');
  } finally {
    finished = true;
  }
}
