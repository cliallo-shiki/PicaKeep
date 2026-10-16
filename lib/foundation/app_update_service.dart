import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html;
import 'package:picakeep/foundation/app_update.dart';
import 'package:picakeep/foundation/app_update_version.dart';
import 'package:picakeep/network/app_dio.dart';

Future<AppUpdateRelease> loadLatestAppUpdate() =>
    AppUpdateService().fetchLatest();

/// Reads only the public Feiniu share. No NAS account or password is needed.
///
/// The signing constants below are shipped in Feiniu's public web client; they
/// are NOT a private NAS API key. Share session tokens stay in memory, and this
/// client deliberately has no request/response logging interceptor.
class AppUpdateService {
  AppUpdateService({Dio? dio, String? platform})
      : _dio = dio ?? (Dio()..httpClientAdapter = RetryHttpClientAdapter()),
        _ownsDio = dio == null,
        _platform = platform ?? Platform.operatingSystem;

  final Dio _dio;
  final bool _ownsDio;
  final String _platform;
  static const _shareId = '8be5e7ccc7db4629bb';
  static const _signPrefix = 'NDzZTVxnRKP8Z0jXg1VAMonaG8akvh';
  static const _resolveKey = 'zIGtkc3dqZnJpd29qZXJqa2w7c';
  static final _listKey = String.fromCharCodes(const [
    207,
    198,
    195,
    209,
    147,
    193,
    195,
    192,
    199,
    207,
    193,
    198,
    150,
    195,
    148,
    145,
    149,
    149,
    149,
    195,
    145,
    146,
    197,
    145,
    147,
    196,
    145,
    211,
    193,
    194,
    207,
    198,
    145,
    193,
  ].map((value) => value ^ 247));

  Future<AppUpdateRelease> fetchLatest() async {
    final cancel = CancelToken();
    final timer = Timer(const Duration(seconds: 25), () => cancel.cancel());
    try {
      // Never compare an Android APK with a different platform's installation.
      if (_platform != 'android') {
        throw const AppUpdateException(
            '飞牛分享当前仅支持自动检查 Android 安装包，其他平台请手动查看下载渠道');
      }
      return await _fetchLatest(cancel);
    } on AppUpdateException {
      rethrow;
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel ||
          error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout) {
        throw const AppUpdateException('检查更新超时，请检查网络后重试');
      }
      throw const AppUpdateException('无法连接飞牛分享，请检查网络后重试或手动打开下载渠道');
    } on FormatException {
      throw const AppUpdateException('飞牛分享返回格式已变化，暂时无法检查，请手动打开下载渠道');
    } catch (_) {
      throw const AppUpdateException('读取飞牛分享失败，请重试或手动打开下载渠道');
    } finally {
      timer.cancel();
      if (_ownsDio) _dio.close(force: true);
    }
  }

  Future<AppUpdateRelease> _fetchLatest(CancelToken cancel) async {
    final resolved = await _post(
      Uri.https('share.fnnas.net', '/api/v1/fn/share'),
      {'shareId': _shareId},
      _resolveKey,
      cancel,
    );
    final resolution = resolved['data'];
    final hosts = resolution is Map ? resolution['fn'] : null;
    if (hosts is! List) throw const FormatException('Missing public relay');
    final host = hosts.whereType<String>().where(isTrustedRelay).firstOrNull;
    if (host == null) throw const FormatException('Missing HTTPS relay');

    final page = await _dio.get<String>(
      Uri.https(host, '/s/$_shareId').toString(),
      options: _options(ResponseType.plain),
      cancelToken: cancel,
    );
    if (page.statusCode != 200 || page.data == null) {
      throw const FormatException('Missing share page');
    }
    final shareData = html.parse(page.data!).querySelector('script#share-data');
    if (shareData == null) throw const FormatException('Missing share data');
    final decoded = jsonDecode(shareData.text);
    final data = decoded is Map ? decoded['data'] : null;
    final token = data is Map ? data['token'] : null;
    if (token is! String || token.isEmpty) {
      throw const AppUpdateException('飞牛分享已失效或需要访问权限，请手动打开下载渠道确认');
    }

    var entries = await _list(host, token, '/', null, cancel);
    // Enter only the wrapper that matches the share page's root name. Never
    // recurse into a sole remaining history directory if current APKs vanish.
    final rootLatest = latestApk(entries);
    if (rootLatest != null) return rootLatest;
    final shareName = data is Map ? data['name'] : null;
    if (entries.length == 1) {
      final directory = entries.single;
      final name = directory['file'];
      final id = directory['fileId'];
      if (directory['isDir'] == 1 &&
          directory['path'] == '' &&
          name is String &&
          name == shareName &&
          id is int &&
          name.isNotEmpty &&
          !name.contains('/') &&
          !name.contains('\\') &&
          name != '.' &&
          name != '..') {
        entries = await _list(host, token, '/$name', id, cancel);
        final latest = latestApk(entries);
        if (latest != null) return latest;
      }
    }
    throw const AppUpdateException('飞牛分享中未找到可识别版本号的 PicaKeep APK，请手动查看下载渠道');
  }

  Future<List<Map<String, dynamic>>> _list(String host, String token,
      String path, int? fileId, CancelToken cancel) async {
    final response = await _post(
      Uri.https(host, '/s/$_shareId/api/v1/share/list'),
      {
        'shareId': _shareId,
        'path': path,
        if (fileId != null) 'fileId': fileId,
      },
      _listKey,
      cancel,
      token: token,
    );
    final data = response['data'];
    final files = data is Map ? data['files'] : null;
    if (files is! List) throw const FormatException('Invalid file list');
    if (files.length > 1000) throw const FormatException('File list too large');
    return files
        .whereType<Map>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList();
  }

  Options _options(ResponseType type, {Map<String, String>? headers}) =>
      Options(
        responseType: type,
        followRedirects: false,
        sendTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 10),
        extra: const {'noRetry': true},
        headers: headers,
      );

  Future<Map<String, dynamic>> _post(
      Uri uri, Map<String, Object> body, String key, CancelToken cancel,
      {String? token}) async {
    final encoded = jsonEncode(body);
    final nonce = (100000 + Random.secure().nextInt(900000)).toString();
    final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
    // Mirror the web client's one-pass percent decoding while preserving raw
    // Unicode. Dart Uri.decodeComponent requires ASCII input, unlike JS.
    // Isolated '%' stays unchanged (the web client escapes it before decoding).
    var hashInput = encoded;
    try {
      hashInput = encoded.replaceAllMapped(
        RegExp(r'(?:%[0-9a-fA-F]{2})+'),
        (match) {
          final run = match.group(0)!;
          return utf8.decode([
            for (var index = 0; index < run.length; index += 3)
              int.parse(run.substring(index + 1, index + 3), radix: 16),
          ]);
        },
      );
    } on FormatException {
      // Public web client falls back to the original JSON for literal %FF etc.
    }
    final hash = md5.convert(utf8.encode(hashInput)).toString();
    final sign = md5
        .convert(utf8.encode(
            '${_signPrefix}_${uri.path}_${nonce}_${timestamp}_${hash}_$key'))
        .toString();
    final options = _options(ResponseType.plain, headers: {
      'Content-Type': 'application/json;charset=utf-8',
      'authx': 'nonce=$nonce&timestamp=$timestamp&sign=$sign',
      if (token != null) 'Auth': token,
    });
    // Set the connect budget explicitly: this client does not install the app's
    // logging interceptor (which could otherwise capture public share tokens).
    _dio.options.connectTimeout = const Duration(seconds: 10);
    final response = await _dio.post<String>(uri.toString(),
        data: encoded, options: options, cancelToken: cancel);
    if (response.statusCode != 200 || response.data == null) {
      throw const FormatException('Invalid response');
    }
    final decoded = jsonDecode(response.data!);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid object');
    }
    if (decoded['code'] != 0) {
      throw const AppUpdateException('飞牛分享暂时不可用或已失效，请稍后重试或手动查看');
    }
    return decoded;
  }

  /// Public FN Connect hostnames only, never a returned LAN address or port.
  static bool isTrustedRelay(String host) =>
      RegExp(r'^[a-z0-9-]+\.fnnas\.net$').hasMatch(host);

  static AppUpdateRelease? latestApk(List<Map<String, dynamic>> entries) {
    AppUpdateRelease? latest;
    for (final entry in entries) {
      if (entry['isDir'] != 0) continue;
      final file = entry['file'];
      if (file is! String) continue;
      final version = versionFromApkName(file);
      if (version == null) continue;
      if (latest == null ||
          version.compareTo(latest.version) > 0 ||
          (version.compareTo(latest.version) == 0 &&
              version.buildNumber.isNotEmpty &&
              latest.version.buildNumber.isEmpty)) {
        latest = AppUpdateRelease(version: version, fileName: file);
      }
    }
    return latest;
  }

  /// Examples: picakeep_1.9.96_profilev2.apk,
  /// picakeep_v1.9.97-profile_v8.apk, picakeep_1.9.99+16.apk.
  /// Packaging labels such as profile/v8 are not Android versionCodes.
  static AppUpdateVersion? versionFromApkName(String name) {
    final match = RegExp(
      r'^picakeep[_\-\s]*v?(\d+\.\d+\.\d+)([^/\\]*)\.apk$',
      caseSensitive: false,
    ).firstMatch(name);
    if (match == null) return null;
    final suffix = match.group(2)!;
    if (suffix.isNotEmpty && !RegExp(r'^[_\s+\-]').hasMatch(suffix)) {
      return null;
    }
    final prerelease = RegExp(
          r'^-(?:alpha|beta|rc|dev|preview)(?:[.-][0-9a-z.-]+)?',
          caseSensitive: false,
        ).firstMatch(suffix)?.group(0) ??
        '';
    final build =
        RegExp(r'\+([0-9]+)(?=$|[_\s-])').firstMatch(suffix)?.group(1) ?? '';
    try {
      return AppUpdateVersion.parse('${match.group(1)}$prerelease',
          buildNumber: build);
    } on FormatException {
      return null;
    }
  }
}
