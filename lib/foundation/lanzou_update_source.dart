import 'dart:async';
import 'dart:convert';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:html/parser.dart' as html;
import 'package:picakeep/foundation/app_update.dart';
import 'package:picakeep/foundation/app_update_service.dart';
import 'package:picakeep/foundation/app_update_version.dart';
import 'package:picakeep/foundation/lanzou_update_browser.dart';
import 'package:picakeep/network/app_dio.dart';

class LanzouUpdateDownload {
  const LanzouUpdateDownload(
      {required this.fileName,
      required this.url,
      required this.headers,
      required this.version});
  final String fileName;
  final Uri url;
  final Map<String, String> headers;
  final AppUpdateVersion version;
}

/// Public share parser. Optional Android browser handoff runs the website itself;
/// this parser never evaluates JS, solves CAPTCHAs or logs private URLs/cookies.
class LanzouUpdateSource {
  LanzouUpdateSource({Dio? dio, LanzouBrowserVerifier? browserVerifier})
      : _dio = dio ?? (Dio()..httpClientAdapter = RetryHttpClientAdapter()),
        _ownsDio = dio == null,
        _browserVerifier = browserVerifier;
  final Dio _dio;
  final bool _ownsDio;
  final LanzouBrowserVerifier? _browserVerifier;
  // Keep desktop identity through metadata, CDN probes and system download:
  // mobile pages may omit the iframe or replace the APK with membership HTML.
  static const userAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
      'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';
  static const _fallback = '蓝奏云下载解析失败，请使用浏览器打开下载渠道';

  /// App download entries supply [installedVersion] to reject non-updates.
  /// [minimumVersion] separately checks synchronization with the release shown.
  Future<LanzouUpdateDownload> resolve({
    CancelToken? cancelToken,
    AppUpdateVersion? minimumVersion,
    AppUpdateVersion? installedVersion,
  }) async {
    final cancel = CancelToken();
    if (cancelToken != null) {
      if (cancelToken.isCancelled) cancel.cancel();
      unawaited(cancelToken.whenCancel.then((_) => cancel.cancel()));
    }
    var timedOut = false;
    final timer =
        Timer(Duration(seconds: _browserVerifier == null ? 25 : 75), () {
      timedOut = true;
      cancel.cancel();
    });
    final jar = CookieJar(); // Memory only; never persist public access tokens.
    final cookies = CookieManager(jar);
    _dio.interceptors.add(cookies);
    _dio.options.connectTimeout = const Duration(seconds: 8);
    try {
      final folder = Uri.parse(appUpdateLanzouShareUrl);
      final page = await _text(folder, cancel);
      String match(String pattern) => _match(page, pattern);
      final fid = match(r"'fid'\s*:\s*([0-9]+)");
      final listing = jsonDecode(await _text(
          folder.resolve('/filemoreajax.php?file=$fid'), cancel,
          referer: folder,
          form: {
            'lx': '2',
            'fid': fid,
            'uid': match(r"'uid'\s*:\s*'([^']+)'"),
            'puid': match(r"'puid'\s*:\s*'([^']+)'"),
            'pg': '1',
            'rep': '0',
            't': match(r"var\s+\w+\s*=\s*'([0-9]{10})'"),
            'k': match(r"var\s+\w+\s*=\s*'([0-9a-f]{32})'"),
            'up': '1',
            'ls': '1',
            'pwd': appUpdateLanzouPassword
          }));
      if (listing is! Map || listing['zt'].toString() != '1') {
        throw AppUpdateException(
            listing is Map && listing['zt'].toString() == '3'
                ? '蓝奏云提取码验证失败，请使用浏览器确认提取码'
                : _fallback);
      }
      final files = listing['text'];
      if (files is! List || files.length >= 50) {
        throw const AppUpdateException(_fallback);
      }
      Map? selected;
      AppUpdateVersion? latest;
      for (final file in files.whereType<Map>()) {
        if (file['t'].toString() == '1' || file['name_all'] is! String) {
          continue;
        }
        final version = AppUpdateService.versionFromApkName(file['name_all']);
        if (version != null &&
            (latest == null ||
                version.compareTo(latest) > 0 ||
                (version.compareTo(latest) == 0 &&
                    latest.buildNumber.isEmpty &&
                    version.buildNumber.isNotEmpty))) {
          selected = file;
          latest = version;
        }
      }
      if (selected == null || latest == null) {
        throw const AppUpdateException('蓝奏云尚未提供可识别版本的 PicaKeep APK');
      }
      if (minimumVersion != null &&
          (latest.compareTo(minimumVersion) < 0 ||
              (AppUpdateVersion.parse(latest.version).compareTo(
                          AppUpdateVersion.parse(minimumVersion.version)) ==
                      0 &&
                  minimumVersion.buildNumber.isNotEmpty &&
                  latest.buildNumber.isEmpty))) {
        throw const AppUpdateException('蓝奏云尚未同步该版本或构建号，请改用飞牛分享或稍后重试');
      }
      if (installedVersion != null) {
        final comparison = latest.compareTo(installedVersion);
        if (comparison < 0) {
          throw AppUpdateException(
              '蓝奏云版本 ${latest.version} 低于当前 ${installedVersion.version}，未开始下载');
        }
        if (comparison == 0) {
          final numericBuild = RegExp(r'^[0-9]+$');
          if (!numericBuild.hasMatch(latest.buildNumber) ||
              !numericBuild.hasMatch(installedVersion.buildNumber)) {
            throw const AppUpdateException('蓝奏云版本号与当前相同，但缺少完整构建号，无法确认更新，未开始下载');
          }
          throw const AppUpdateException('蓝奏云版本与当前相同，无需重复下载');
        }
      }
      final id = selected['id'];
      if (id is! String || !RegExp(r'^[a-zA-Z0-9]+$').hasMatch(id)) {
        throw const AppUpdateException(_fallback);
      }
      final filePage = folder.resolve('/$id');
      final fileHtml = await _text(filePage, cancel, referer: folder);
      final frameSrc =
          html.parse(fileHtml).querySelector('iframe[src]')?.attributes['src'];
      if (frameSrc == null) throw const AppUpdateException(_fallback);
      final frame = filePage.resolve(frameSrc);
      if (frame.host != folder.host) throw const AppUpdateException(_fallback);
      final frameHtml = await _text(frame, cancel, referer: filePage);
      String field(String name) =>
          _match(frameHtml, "var\\s+$name\\s*=\\s*'([^']*)'");
      final api = Uri.parse(field('domain1'));
      if (api.host != 'apifile.woozooo.com' || api.path != '/ajaxfile.php') {
        throw const AppUpdateException(_fallback);
      }
      final data = field('ajaxdata');
      final result = jsonDecode(await _text(api, cancel, referer: frame, form: {
        'action': 'downprocess',
        'websignkey': data,
        'signs': data,
        'sign': field('wp_sign'),
        'websign': '',
        'kd': '1',
        'ves': '1'
      }));
      if (result is! Map ||
          result['zt'].toString() != '1' ||
          result['dom'] is! String ||
          result['url'] is! String) {
        throw const AppUpdateException(_fallback);
      }
      var url = Uri.parse('${result['dom']}/file/${result['url']}');
      var downloadReferer = filePage;
      var usedBrowser = false;
      var remaining = 8192;
      for (var hop = 0; hop <= 2; hop++) {
        if (remaining <= 0) throw const AppUpdateException(_fallback);
        _checkUrl(url, download: true);
        final probe = CancelToken();
        if (cancel.isCancelled) probe.cancel();
        unawaited(cancel.whenCancel.then((_) => probe.cancel()));
        try {
          final response = await _dio.get<ResponseBody>(url.toString(),
              options: _options(ResponseType.stream,
                  referer: downloadReferer,
                  headers: {'Range': 'bytes=0-${remaining - 1}'}),
              cancelToken: probe);
          final body = response.data;
          if (body == null) throw const AppUpdateException(_fallback);
          if ((response.statusCode ?? 0) >= 300 &&
              (response.statusCode ?? 0) < 400) {
            await body.stream.listen(null).cancel();
            final location = response.headers.value('location');
            if (location == null) throw const AppUpdateException(_fallback);
            url = url.resolve(location);
            continue;
          }
          if (response.statusCode != 200 && response.statusCode != 206) {
            await body.stream.listen(null).cancel();
            throw const AppUpdateException(_fallback);
          }
          final type = response.headers.value('content-type') ?? '';
          final limit = type.contains('text/')
              ? remaining
              : (remaining < 4 ? remaining : 4);
          final bytes = await _prefix(body, limit, cancel);
          remaining -= bytes.length;
          if (bytes.length >= 4 &&
              bytes[0] == 0x50 &&
              bytes[1] == 0x4b &&
              bytes[2] == 3 &&
              bytes[3] == 4) {
            final headers = await _downloadHeaders(jar, url, downloadReferer);
            if (cancel.isCancelled) throw cancel.cancelError!;
            return LanzouUpdateDownload(
                fileName: selected['name_all'],
                url: url,
                version: latest,
                headers: headers);
          }
          final text = utf8.decode(bytes, allowMalformed: true);
          if (RegExp(r'document\s*\.\s*cookie|acw_sc__v2|captcha|验证码|eval\s*\(',
                  caseSensitive: false)
              .hasMatch(text)) {
            final verifier = _browserVerifier;
            if (verifier == null || usedBrowser) {
              throw const AppUpdateException('蓝奏云需要浏览器验证，请手动打开下载渠道');
            }
            usedBrowser = true;
            final headers = await _downloadHeaders(jar, url, downloadReferer);
            // Close the held HTTP body BEFORE opening another network client.
            probe.cancel();
            await probe.whenCancel;
            if (cancel.isCancelled) throw cancel.cancelError!;
            final verified = await verifier(
                LanzouBrowserRequest(url: url, headers: headers), cancel);
            if (cancel.isCancelled) throw cancel.cancelError!;
            downloadReferer = await _acceptBrowserResult(verified, jar);
            url = verified.url;
            // The browser captured a download, not an HTML intermediate.
            // Recheck exactly its four ZIP bytes before using DownloadManager.
            remaining = 4;
            hop = -1;
            continue;
          }
          final document = html.parse(text);
          final next = document
                  .querySelector('a#ding[href]')
                  ?.attributes['href'] ??
              RegExp(r'''(?:window\s*\.\s*)?location(?:\s*\.\s*href)?\s*=\s*["']([^"']+)["']''')
                  .firstMatch(text)
                  ?.group(1);
          if (next == null) throw const AppUpdateException(_fallback);
          url = url.resolve(next);
        } finally {
          // Dio 5.4 does not propagate subscription.cancel to its raw stream.
          probe.cancel();
          await probe.whenCancel;
        }
      }
      throw const AppUpdateException(_fallback);
    } on AppUpdateException {
      if (timedOut) throw const AppUpdateException('蓝奏云下载解析超时，请稍后重试');
      rethrow;
    } on DioException catch (error) {
      if (timedOut) throw const AppUpdateException('蓝奏云下载解析超时，请稍后重试');
      if (error.type == DioExceptionType.cancel) {
        throw const AppUpdateException('已取消下载解析');
      }
      throw const AppUpdateException(_fallback);
    } catch (_) {
      throw const AppUpdateException(_fallback);
    } finally {
      timer.cancel();
      _dio.interceptors.remove(cookies);
      if (_ownsDio) _dio.close(force: true);
    }
  }

  Future<Map<String, String>> _downloadHeaders(
      CookieJar jar, Uri url, Uri referer) async {
    final scoped = await jar.loadForRequest(url);
    return Map<String, String>.unmodifiable({
      'User-Agent': userAgent,
      'Referer': referer.toString(),
      if (scoped.isNotEmpty)
        'Cookie': scoped.map((c) => '${c.name}=${c.value}').join('; '),
    });
  }

  Future<Uri> _acceptBrowserResult(
      LanzouBrowserResult result, CookieJar jar) async {
    _checkUrl(result.url, download: true);
    const allowed = {'User-Agent', 'Referer', 'Cookie'};
    if (result.headers['User-Agent'] != userAgent ||
        result.headers.keys.any((key) => !allowed.contains(key)) ||
        result.headers.values.any((value) =>
            value.length > 16384 ||
            RegExp(r'[\x00-\x1f\x7f]').hasMatch(value))) {
      throw const AppUpdateException(_fallback);
    }
    final referer = Uri.tryParse(result.headers['Referer'] ?? '');
    if (referer == null) throw const AppUpdateException(_fallback);
    _checkUrl(referer,
        download: referer.host != Uri.parse(appUpdateLanzouShareUrl).host);
    final rawCookie = result.headers['Cookie'];
    if (rawCookie != null && rawCookie.isNotEmpty) {
      // Import only for the FINAL validated host, never a supplied Domain attr.
      final scoped = rawCookie.split(';').map((entry) {
        final cookie = Cookie.fromSetCookieValue(entry.trim());
        cookie.domain = result.url.host;
        cookie.path = '/';
        cookie.secure = true;
        return cookie;
      }).toList();
      await jar.saveFromResponse(result.url, scoped);
    }
    return referer;
  }

  Future<String> _text(Uri url, CancelToken cancel,
      {Uri? referer, Map<String, String>? form}) async {
    _checkUrl(url);
    final response = await _dio.request<String>(url.toString(),
        data: form,
        options:
            _options(ResponseType.plain, referer: referer, form: form != null),
        cancelToken: cancel);
    if (response.statusCode != 200 ||
        response.data == null ||
        response.data!.length > 262144) {
      throw const AppUpdateException(_fallback);
    }
    return response.data!;
  }

  Options _options(ResponseType type,
          {Uri? referer,
          bool form = false,
          Map<String, String> headers = const {}}) =>
      Options(
          method: form ? 'POST' : 'GET',
          responseType: type,
          followRedirects: false,
          validateStatus: (status) =>
              status != null && status >= 200 && status < 400,
          receiveTimeout: const Duration(seconds: 8),
          sendTimeout: const Duration(seconds: 8),
          contentType: form ? Headers.formUrlEncodedContentType : null,
          extra: const {
            'noRetry': true
          },
          headers: {
            'User-Agent': userAgent,
            if (referer != null) 'Referer': referer.toString(),
            if (form) 'Origin': Uri.parse(appUpdateLanzouShareUrl).origin,
            if (form && urlIsFolderReferer(referer))
              'X-Requested-With': 'XMLHttpRequest',
            ...headers
          });

  static bool urlIsFolderReferer(Uri? uri) => uri?.path == '/b0341pxhmh';
  static String _match(String text, String pattern) {
    final value = RegExp(pattern).firstMatch(text)?.group(1);
    if (value == null) throw const AppUpdateException(_fallback);
    return value;
  }

  static void _checkUrl(Uri uri, {bool download = false}) {
    final allowed = download
        ? ['dmpdmp.com', 'lanosso.com']
            .any((host) => uri.host == host || uri.host.endsWith('.$host'))
        : uri.host == Uri.parse(appUpdateLanzouShareUrl).host ||
            uri.host == 'apifile.woozooo.com';
    // Lanoss dmpdmp CDNs serve downloads from non-443 ports (observed 446);
    // scheme + trusted host carry the trust, the port adds nothing either way.
    if (uri.scheme != 'https' || uri.userInfo.isNotEmpty || !allowed) {
      throw const AppUpdateException(_fallback);
    }
  }

  Future<List<int>> _prefix(
      ResponseBody body, int limit, CancelToken cancel) async {
    final iterator = StreamIterator<List<int>>(body.stream);
    final bytes = <int>[];
    try {
      while (bytes.length < limit &&
          await Future.any<bool>([
            iterator.moveNext(),
            cancel.whenCancel.then<bool>((error) => throw error),
          ])) {
        bytes.addAll(iterator.current.take(limit - bytes.length));
      }
      return bytes;
    } finally {
      await iterator.cancel();
    }
  }
}
