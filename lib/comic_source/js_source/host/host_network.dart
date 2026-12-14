// 依据 venera 公开 JS API 文档（doc/js_api.md）自行实现；未复制其源码（GPL-3.0）。
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'host_cookie.dart';

/// 响应体上限 20MB：超过即失败，避免超大页面把整页文本读进内存打爆宿主。
const int _maxBodyBytes = 20 * 1024 * 1024;

/// 连接 / 接收超时。引擎的 timeout 只覆盖 JS 同步执行，管不到宿主异步调用，
/// 所以网络层必须自带超时，否则请求挂住时 JS 侧会永久等待。
const Duration _connectTimeout = Duration(seconds: 20);
const Duration _receiveTimeout = Duration(seconds: 30);

/// 每个 sourceKey 一个独立 Dio，各自挂独立的 CookieJar（见 host_cookie.dart）。
final Map<String, Dio> _clients = {};

Dio _clientFor(String sourceKey) => _clients.putIfAbsent(sourceKey, () {
      final dio = Dio(
        BaseOptions(
          connectTimeout: _connectTimeout,
          receiveTimeout: _receiveTimeout,
          followRedirects: true,
          // 4xx/5xx 不抛异常：状态码交给 JS 源自行判断（fetch 需要读 status）。
          validateStatus: (_) => true,
        ),
      );
      attachCookieJar(dio, sourceKey);
      return dio;
    });

/// 取某个源的 Dio 实例，供 Cookie 与配置使用。
Dio clientFor(String sourceKey) => _clientFor(sourceKey);

/// 释放某个源的 Dio、连接池与 CookieJar；未创建过的 key 静默忽略（卸载可能重复调用）。
void disposeClient(String sourceKey) {
  _clients.remove(sourceKey)?.close(force: true);
  disposeCookieJar(sourceKey);
}

/// 处理 JS 漫画源通过 sendMessage 发来的 HTTP 请求，返回回传给 JS 的结果。
///
/// [sourceKey] 隔离每个源的连接与 Cookie。未知
/// action 抛 [UnsupportedError]，参数非法抛 [ArgumentError]，网络失败统一
/// 转成 [StateError]；任何情况都不静默返回 null。
Future<Object?> hostHttp(
  Map<dynamic, dynamic> message, {
  required String sourceKey,
}) async {
  final action = message['action'];
  if (action is! String) {
    throw ArgumentError.value(action, 'action', 'HTTP 动作名必须是字符串');
  }
  final method = switch (action) {
    'sendRequest' || 'fetch' => _method(message['httpMethod']),
    'fetchBytes' => 'GET',
    _ => action.toUpperCase(),
  };
  return switch (action) {
    'fetchBytes' => _bytesResult(await _send(sourceKey, message, method)),
    'fetch' ||
    'get' ||
    'post' ||
    'put' ||
    'delete' ||
    'patch' ||
    'sendRequest' =>
      _fetchResult(await _send(sourceKey, message, method)),
    _ => throw UnsupportedError('未实现的 HTTP 动作：$action'),
  };
}

/// 组装并发送一次请求；Dio 异常统一转成 [StateError]，不让实现细节泄漏给 JS。
///
/// 默认用 [ResponseType.bytes]：文本由调用方自行 UTF-8 解码，绕开 Dio 对
/// content-type 的解析（真实站点有 `application/json; charset=utf-8;` 这类
/// 多一个分号的非法头，plain 模式会被 Dio 以 Invalid media type 拒绝）。
Future<Response<dynamic>> _send(
  String sourceKey,
  Map<dynamic, dynamic> message,
  String method, {
  ResponseType type = ResponseType.bytes,
}) async {
  final form = message['form'];
  final data = message['data'] ?? (form == null ? null : _strMap(form));
  final contentType = form != null && message['data'] == null
      ? Headers.formUrlEncodedContentType
      : null;
  try {
    return await _clientFor(sourceKey).request<dynamic>(
      _url(message['url']),
      data: data,
      queryParameters: _strMap(message['query']),
      options: Options(
        method: method,
        headers: _strMap(message['headers']),
        contentType: contentType,
        responseType: type,
      ),
    );
  } on DioException catch (error) {
    throw StateError('网络请求失败：$error');
  }
}

/// 把响应体当字节取出（bytes 模式下 data 是 List<int>）；超过上限抛 [StateError]。
Uint8List _rawBytes(Response<dynamic> response) {
  final data = response.data;
  if (data is Uint8List) {
    _checkSize(data.length);
    return data;
  }
  if (data is List<int>) {
    _checkSize(data.length);
    return Uint8List.fromList(data);
  }
  // 极少数情况下 Dio 仍返回字符串（如 mock）：按 UTF-8 编回去。
  final text = '${data ?? ''}';
  final bytes = Uint8List.fromList(utf8.encode(text));
  _checkSize(bytes.length);
  return bytes;
}

/// 响应体文本：自行 UTF-8 解码，绕开 Dio 的 media-type 解析（内置源同样用 bytes）。
///
/// allowMalformed: true —— 少数站点编码不干净，不能因为一个坏字节就整页失败。
String _text(Response<dynamic> response) =>
    utf8.decode(_rawBytes(response), allowMalformed: true);

/// 取二进制响应体；超过上限抛 [StateError]。
Uint8List _bytes(Response<dynamic> response) => _rawBytes(response);

/// fetch 的结果结构：状态码 + 响应头 + 响应体文本。
Map<String, Object> _fetchResult(Response<dynamic> response) => {
      'status': response.statusCode ?? 0,
      'headers': <String, String>{
        for (final entry in response.headers.map.entries)
          entry.key: entry.value.join(', '),
      },
      'body': _text(response),
    };

/// fetchBytes 的结果结构：状态码 + 响应头 + 响应体二进制。
Map<String, Object> _bytesResult(Response<dynamic> response) => {
      'status': response.statusCode ?? 0,
      'headers': <String, String>{
        for (final entry in response.headers.map.entries)
          entry.key: entry.value.join(', '),
      },
      'body': _bytes(response),
    };

/// 解析显式 method 参数：缺省按 GET，非法值抛 [ArgumentError]。
String _method(Object? value) {
  if (value == null) return 'GET';
  if (value is String && value.trim().isNotEmpty) {
    return value.trim().toUpperCase();
  }
  throw ArgumentError.value(value, 'method', 'HTTP 方法名必须是非空字符串');
}

/// 读取必填 URL；缺失或空串抛 [ArgumentError]，避免 dio 报难读的内部错误。
String _url(Object? value) {
  if (value is String && value.trim().isNotEmpty) return value.trim();
  throw ArgumentError.value(value, 'url', 'HTTP 请求缺少 url');
}

/// 把 JS 传来的键值对统一转成字符串映射；null 视为空表，非 Map 抛错。
///
/// JS 侧不区分类型（数字、布尔都可能），统一在这里转换，避免 dio 因为类型
/// 不符抛出难读的内部错误。
Map<String, String> _strMap(Object? v) {
  if (v == null) return <String, String>{};
  if (v is! Map) {
    throw ArgumentError.value(v, 'v', '需要键值对，实际是 ${v.runtimeType}');
  }
  return v.map((key, value) => MapEntry('$key', '${value ?? ''}'));
}

/// 统一的大小校验：超过 [_maxBodyBytes] 即失败。
void _checkSize(int length) {
  if (length > _maxBodyBytes) {
    throw StateError('响应体过大：$length 字节，上限 $_maxBodyBytes 字节');
  }
}
