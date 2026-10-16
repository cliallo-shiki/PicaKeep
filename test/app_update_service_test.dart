import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/foundation/app_update.dart';
import 'package:picakeep/foundation/app_update_service.dart';

const _id = '8be5e7ccc7db4629bb';
const _token = 'public-session-for-test-not-a-nas-account';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond) {
    // The production service deliberately sanitizes all transport exceptions.
    // Preserve mock assertion failures so its catch cannot hide the real cause
    // (or accidentally make an expected-error test pass).
    addTearDown(() {
      final failure = _assertionFailure;
      if (failure != null) {
        Error.throwWithStackTrace(failure, _assertionStack!);
      }
    });
  }
  final ResponseBody Function(RequestOptions options) respond;
  final calls = <RequestOptions>[];
  TestFailure? _assertionFailure;
  StackTrace? _assertionStack;

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    calls.add(options);
    try {
      return respond(options);
    } on TestFailure catch (error, stack) {
      _assertionFailure ??= error;
      _assertionStack ??= stack;
      rethrow;
    }
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object data) =>
    ResponseBody.fromString(jsonEncode(data), 200, headers: {
      'content-type': ['application/json']
    });

ResponseBody _page({String name = 'picakeep_正式版或预览版'}) =>
    ResponseBody.fromString(
        '<html><script id="share-data" type="application/json">'
        '${jsonEncode({
              "msg": "",
              "code": 0,
              "data": {"token": _token, "type": 1, "name": name}
            })}'
        '</script></html>',
        200,
        headers: {
          'content-type': ['text/html']
        });

ResponseBody _files(List<Map<String, Object>> files) => _json({
      'code': 0,
      'data': {'files': files}
    });

Map<String, Object> _apk(String name) => {'isDir': 0, 'file': name};

AppUpdateService _service(_Adapter adapter, {String platform = 'android'}) {
  final dio = Dio()..httpClientAdapter = adapter;
  addTearDown(() => dio.close(force: true));
  return AppUpdateService(dio: dio, platform: platform);
}

ResponseBody _resolve() => _json({
      'code': 0,
      'data': {
        'fn': ['192.168.1.2', 's1.fnnas.net'],
        'ver': '2.1.0', // FN Connect version must NOT become the app version.
      }
    });

void main() {
  group('APK filename versions', () {
    test('recognizes the two filenames verified in the actual share', () {
      final old =
          AppUpdateService.versionFromApkName('picakeep_1.9.96_profilev2.apk')!;
      final newer = AppUpdateService.versionFromApkName(
          'picakeep_v1.9.97-profile_v8.apk')!;
      expect(old.version, '1.9.96');
      expect(newer.version, '1.9.97');
      expect(newer.compareTo(old), greaterThan(0));
      expect(newer.buildNumber, ''); // v8 is not Android's versionCode.
    });

    test('supports explicit +build and prereleases, ignores ABI/mode labels',
        () {
      final version = AppUpdateService.versionFromApkName(
          'PicaKeep_v1.9.100-rc.2+16_arm64_profile.apk')!;
      expect(version.version, '1.9.100-rc.2');
      expect(version.buildNumber, '16');
      final finalVersion =
          AppUpdateService.versionFromApkName('PicaKeep_1.9.100+17.apk')!;
      expect(finalVersion.compareTo(version), greaterThan(0));
    });

    test('rejects unrelated files, missing versions and malformed core', () {
      for (final name in [
        'other_1.9.100.apk',
        'picakeep_latest.apk',
        'picakeep_1.9.apk',
        'picakeep_01.9.100.apk',
        'picakeep_1.9.100.apk.zip',
        '../picakeep_1.9.100.apk',
        'picakeep_1.9.100/other.apk',
        'picakeep_1.9.100.1.apk',
      ]) {
        expect(AppUpdateService.versionFromApkName(name), isNull, reason: name);
      }
    });

    test('chooses numeric maximum, excludes directories and unrelated apps',
        () {
      final latest = AppUpdateService.latestApk([
        _apk('picakeep_1.9.99.apk'),
        _apk('picakeep_1.9.100_profile.apk'), // Unknown build comes first.
        _apk('picakeep_1.9.100+16.apk'),
        _apk('other_9.0.0.apk'),
        {'isDir': 1, 'file': 'picakeep_9.0.0.apk'},
        _apk('picakeep_1.9.100+17.apk'),
      ])!;
      expect(latest.version.version, '1.9.100');
      expect(latest.version.buildNumber, '17');
    });
  });

  test(
      'reads public relay, ephemeral token and wrapped directory with valid signing',
      () async {
    final adapter = _Adapter((options) {
      expect(options.followRedirects, isFalse);
      expect(options.extra['noRetry'], isTrue);
      if (options.method == 'GET') {
        expect(options.uri.toString(), 'https://s1.fnnas.net/s/$_id');
        return _page();
      }
      final central = options.uri.host == 'share.fnnas.net';
      final authx = Uri.splitQueryString(options.headers['authx'] as String);
      expect(authx['nonce'], matches(RegExp(r'^\d{6}$')));
      expect(int.parse(authx['timestamp']!), greaterThan(0));
      final key = central
          ? 'zIGtkc3dqZnJpd29qZXJqa2w7c'
          : '814&d6470861a4cfbbb4fe2fd3f\$6581f6';
      final body = options.data as String;
      final bodyHash = md5.convert(utf8.encode(body)).toString();
      final expected = md5
          .convert(utf8.encode([
            'NDzZTVxnRKP8Z0jXg1VAMonaG8akvh',
            options.uri.path,
            authx['nonce'],
            authx['timestamp'],
            bodyHash,
            key,
          ].join('_')))
          .toString();
      expect(authx['sign'], expected);
      final decoded = jsonDecode(body) as Map;
      expect(decoded['shareId'], _id);
      if (central) {
        expect(options.headers.containsKey('Auth'), isFalse);
        return _resolve();
      }
      expect(options.uri.host, 's1.fnnas.net');
      expect(options.headers['Auth'], _token);
      if (decoded['path'] == '/') {
        return _files([
          {'fileId': 23, 'path': '', 'isDir': 1, 'file': 'picakeep_正式版或预览版'}
        ]);
      }
      expect(decoded['path'], '/picakeep_正式版或预览版');
      expect(decoded['fileId'], 23);
      return _files([
        {'isDir': 1, 'file': '历史版本', 'fileId': 99, 'path': '/picakeep_正式版或预览版'},
        _apk('picakeep_1.9.96_profilev2.apk'),
        _apk('picakeep_v1.9.97-profile_v8.apk'),
      ]);
    });
    final release = await _service(adapter).fetchLatest();
    expect(release.version.version, '1.9.97');
    expect(release.sourceName, '飞牛分享');
    expect(release.notes, isEmpty);
    expect(adapter.calls.length, 4);
  });

  test(
      'relay validation rejects IPs, alternate domains, paths and cleartext URLs',
      () {
    expect(AppUpdateService.isTrustedRelay('s1.fnnas.net'), isTrue);
    for (final host in [
      '127.0.0.1',
      '192.168.1.2',
      's1.fnnas.net.evil.com',
      'evil.com',
      'https://s1.fnnas.net',
      's1.fnnas.net:5666',
      's1.fnnas.net/path'
    ]) {
      expect(AppUpdateService.isTrustedRelay(host), isFalse);
    }
  });

  test('no trusted relay is a failure, not an empty/latest result', () async {
    final adapter = _Adapter((_) => _json({
          'code': 0,
          'data': {
            'fn': ['127.0.0.1']
          }
        }));
    await expectLater(
        _service(adapter).fetchLatest(), throwsA(isA<AppUpdateException>()));
    expect(adapter.calls, hasLength(1));
  });

  test('missing APK is explicit and does not recursively scan history',
      () async {
    final adapter = _Adapter((options) {
      if (options.uri.host == 'share.fnnas.net') return _resolve();
      if (options.method == 'GET') return _page();
      return _files([
        {'isDir': 1, 'file': '历史版本', 'fileId': 2, 'path': ''},
        {'isDir': 1, 'file': '文档', 'fileId': 3, 'path': ''},
        _apk('readme.txt'),
      ]);
    });
    await expectLater(
        _service(adapter).fetchLatest(),
        throwsA(isA<AppUpdateException>()
            .having((e) => e.message, 'message', contains('未找到'))));
    expect(adapter.calls, hasLength(3));
  });

  test('a sole history directory is never treated as the current release',
      () async {
    final adapter = _Adapter((options) {
      if (options.uri.host == 'share.fnnas.net') return _resolve();
      if (options.method == 'GET') return _page();
      final body = jsonDecode(options.data as String) as Map;
      if (body['path'] == '/') {
        return _files([
          {'isDir': 1, 'file': 'picakeep_正式版或预览版', 'fileId': 23, 'path': ''},
        ]);
      }
      expect(body['path'], '/picakeep_正式版或预览版');
      return _files([
        {'isDir': 1, 'file': '历史版本', 'fileId': 99, 'path': '/picakeep_正式版或预览版'},
      ]);
    });
    await expectLater(
        _service(adapter).fetchLatest(),
        throwsA(isA<AppUpdateException>()
            .having((e) => e.message, 'message', contains('未找到'))));
    expect(adapter.calls, hasLength(4));
  });

  const directorySigningCases = {
    'releases%20notes': 'releases notes',
    'releases%FF': 'releases%FF',
    'releases100%': 'releases100%',
    '发布%20notes': '发布 notes',
    '发布%E4%B8%AD': '发布中',
    'releases%25FF': 'releases%FF',
    'releases%2520': 'releases%20',
    'releases%20%FF': 'releases%20%FF', // Invalid UTF-8 falls back as a whole.
    'releases%20%': 'releases %',
  };
  for (final entry in directorySigningCases.entries) {
    final name = entry.key;
    test('directory signing follows web client percent rules: $name', () async {
      final adapter = _Adapter((options) {
        if (options.uri.host == 'share.fnnas.net') return _resolve();
        if (options.method == 'GET') return _page(name: name);
        final body = options.data as String;
        final parsed = jsonDecode(body) as Map;
        if (parsed['path'] == '/') {
          return _files([
            {'isDir': 1, 'file': name, 'fileId': 23, 'path': ''}
          ]);
        }
        expect(parsed['path'], '/$name');
        final hashInput = body.replaceAll('/$name', '/${entry.value}');
        final hash = md5.convert(utf8.encode(hashInput)).toString();
        final authx = Uri.splitQueryString(options.headers['authx'] as String);
        final expected = md5
            .convert(utf8.encode([
              'NDzZTVxnRKP8Z0jXg1VAMonaG8akvh',
              options.uri.path,
              authx['nonce'],
              authx['timestamp'],
              hash,
              r'814&d6470861a4cfbbb4fe2fd3f$6581f6',
            ].join('_')))
            .toString();
        expect(authx['sign'], expected);
        return _files([_apk('picakeep_1.9.100.apk')]);
      });
      final release = await _service(adapter).fetchLatest();
      expect(release.version.version, '1.9.100');
    });
  }

  test('non-Android platform never compares Android APKs', () async {
    final adapter = _Adapter((_) => throw StateError('must not request'));
    await expectLater(
        _service(adapter, platform: 'windows').fetchLatest(),
        throwsA(isA<AppUpdateException>()
            .having((e) => e.message, 'message', contains('Android'))));
    expect(adapter.calls, isEmpty);
  });

  test('expired share and malformed reply are explicit safe failures',
      () async {
    for (final response in [
      _json({'code': 403, 'msg': 'private diagnostic $_token'}),
      ResponseBody.fromString('not json $_token', 200),
    ]) {
      final adapter = _Adapter((_) => response);
      await expectLater(
          _service(adapter).fetchLatest(),
          throwsA(isA<AppUpdateException>()
              .having((e) => e.message, 'message', isNot(contains(_token)))));
    }
  });

  test('transport timeout produces retry guidance without leaking response',
      () async {
    final adapter = _Adapter((options) => throw DioException(
        requestOptions: options,
        type: DioExceptionType.receiveTimeout,
        message: 'do not show $_token'));
    await expectLater(
        _service(adapter).fetchLatest(),
        throwsA(isA<AppUpdateException>()
            .having((e) => e.message, 'message', contains('超时'))));
  });

  test('live public share resolves an actual Android package version',
      () async {
    final dio = Dio(); // No app globals, cookies, logging, or NAS credentials.
    addTearDown(() => dio.close(force: true));
    final release =
        await AppUpdateService(dio: dio, platform: 'android').fetchLatest();
    expect(release.version.version, matches(RegExp(r'^\d+\.\d+\.\d+')));
    expect(release.fileName, endsWith('.apk'));
    print('Verified public Feiniu APK: ${release.fileName}');
  }, skip: !const bool.fromEnvironment('PICAKEEP_VERIFY_LIVE_UPDATE'));
}
