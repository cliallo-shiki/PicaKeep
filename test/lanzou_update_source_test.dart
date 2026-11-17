import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/foundation/app_update.dart';
import 'package:picakeep/foundation/app_update_version.dart';
import 'package:picakeep/foundation/lanzou_update_source.dart';
import 'package:picakeep/foundation/lanzou_update_browser.dart';

const _folder = '''<script>var ts = '1792154000';
var key = '0123456789abcdef0123456789abcdef';
var payload = {'fid':14077247,'uid':'908866','puid':'public-puid'};</script>''';
const _filePage = '<iframe src="/fn?public-frame"></iframe>';
const _frame = '''<script>var wp_sign = 'public-sign';
var ajaxdata = 'gGPc';
var domain1 = 'https://apifile.woozooo.com/ajaxfile.php?file=323567691';</script>''';
const _cdn =
    'https://h1051.lanosso.com/public/path/file.apk?fn=picakeep_v1.9.97-profile_v8.apk';
const _intermediate = '''<html><a id="ding" href="$_cdn">立即下载</a>
<script>setTimeout('window.location.href="$_cdn";',1000);</script></html>''';

ResponseBody _text(String value,
        {String type = 'text/html',
        int status = 200,
        Map<String, List<String>> headers = const {}}) =>
    ResponseBody.fromString(value, status, headers: {
      'content-type': [type],
      ...headers
    });
ResponseBody _json(Object value,
        {Map<String, List<String>> headers = const {}}) =>
    _text(jsonEncode(value), type: 'application/json', headers: headers);
Map<String, Object> _entry(String name,
        {String id = 'ivFgk4bm5eeb', int type = 0}) =>
    {'name_all': name, 'id': id, 't': type};

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond) {
    addTearDown(() {
      if (assertions.isNotEmpty) {
        Error.throwWithStackTrace(assertions.first.$1, assertions.first.$2);
      }
    });
  }
  final FutureOr<ResponseBody> Function(RequestOptions) respond;
  final calls = <RequestOptions>[];
  final assertions = <(Object, StackTrace)>[];
  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    calls.add(options);
    try {
      return await respond(options);
    } on TestFailure catch (error, stack) {
      assertions.add((error, stack));
      rethrow;
    }
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _normal(RequestOptions options,
    {List<Map<String, Object>>? files, String intermediate = _intermediate}) {
  switch (options.uri.path) {
    case '/b0341pxhmh':
      return _text(_folder, headers: {
        'set-cookie': ['folder_session=public; Path=/; Domain=lanzoul.com']
      });
    case '/filemoreajax.php':
      return _json({
        'zt': 1,
        'text': files ??
            [
              _entry('picakeep_1.9.96_profilev2.apk', id: 'i04sS4bhqhqh'),
              _entry('picakeep_v1.9.97-profile_v8.apk'),
              _entry('picakeep_99.0.0.apk', type: 1),
            ]
      });
    case '/ivFgk4bm5eeb':
      return _text(options.headers['User-Agent'].toString().contains('Mobile')
          ? '<html>Mobile layout: no desktop download iframe</html>'
          : _filePage);
    case '/fn':
      return _text(_frame);
    case '/ajaxfile.php':
      return _json({
        'zt': 1,
        'dom': 'https://slsstm2.dmpdmp.com',
        'url': '?public-token',
        'inf': 0
      }, headers: {
        'set-cookie': ['api_session=private-api; Path=/']
      });
    case '/file/':
      return _text(intermediate);
    case '/public/path/file.apk':
      return ResponseBody.fromBytes([0x50, 0x4b, 3, 4, 1, 2, 3, 4], 206,
          headers: {
            'content-type': ['application/octet-stream'],
            'content-range': ['bytes 0-8191/62627697'],
            'set-cookie': ['cdn_session=public-cdn; Path=/']
          });
    default:
      throw StateError('Unexpected request ${options.uri.path}');
  }
}

LanzouUpdateSource _source(_Adapter adapter,
    {LanzouBrowserVerifier? browserVerifier}) {
  final dio = Dio()..httpClientAdapter = adapter;
  addTearDown(() => dio.close(force: true));
  return LanzouUpdateSource(dio: dio, browserVerifier: browserVerifier);
}

LanzouBrowserResult _verifiedBrowser(
        {Uri? url, Map<String, String>? headers}) =>
    LanzouBrowserResult(
        url: url ?? Uri.parse(_cdn),
        headers: headers ??
            {
              'User-Agent': LanzouUpdateSource.userAgent,
              'Referer': 'https://slsstm2.dmpdmp.com/file/?public-token',
              'Cookie': 'acw_sc__v2=verified',
            });

ResponseBody _challenge(RequestOptions options) => _normal(options,
    intermediate: '<script>/* acw_sc__v2 challenge */</script>');

void main() {
  test('real protocol fields resolve static loading HTML to verified ZIP URL',
      () async {
    final adapter = _Adapter((options) {
      expect(options.extra['noRetry'], isTrue);
      expect(options.followRedirects, isFalse);
      expect(options.headers['User-Agent'], LanzouUpdateSource.userAgent);
      expect(options.headers['User-Agent'], contains('Windows NT'));
      expect(options.headers['User-Agent'], isNot(contains('Mobile')));
      expect(options.headers['User-Agent'], isNot(contains('Android')));
      if (options.uri.path == '/file/') {
        expect(options.headers['Range'], 'bytes=0-8191');
      }
      if (options.uri.path == '/public/path/file.apk') {
        expect(options.headers['Range'],
            'bytes=0-${8192 - utf8.encode(_intermediate).length - 1}');
      }
      if (options.uri.path == '/filemoreajax.php') {
        expect(options.method, 'POST');
        expect(options.data, containsPair('pwd', '1145'));
        expect(options.data, containsPair('puid', 'public-puid'));
        expect(options.data, containsPair('t', '1792154000'));
        expect(options.headers['Referer'], appUpdateLanzouShareUrl);
        expect(options.headers['X-Requested-With'], 'XMLHttpRequest');
      }
      if (options.uri.path == '/ajaxfile.php') {
        expect(options.data, {
          'action': 'downprocess',
          'websignkey': 'gGPc',
          'signs': 'gGPc',
          'sign': 'public-sign',
          'websign': '',
          'kd': '1',
          'ves': '1'
        });
        expect(options.headers['Referer'],
            'https://lingyusheng.lanzoul.com/fn?public-frame');
        expect(options.headers['Origin'], 'https://lingyusheng.lanzoul.com');
      }
      return _normal(options);
    });
    final resolved = await _source(adapter).resolve();
    expect(resolved.fileName, 'picakeep_v1.9.97-profile_v8.apk');
    expect(resolved.version.version, '1.9.97');
    expect(resolved.url.toString(), _cdn);
    expect(resolved.headers['User-Agent'], LanzouUpdateSource.userAgent);
    expect(resolved.headers.containsKey('Range'), isFalse);
    expect(resolved.headers['Referer'],
        'https://lingyusheng.lanzoul.com/ivFgk4bm5eeb');
    expect(resolved.headers['Cookie'], contains('cdn_session=public-cdn'));
    expect(resolved.headers['Cookie'], isNot(contains('folder_session')));
    expect(resolved.headers['Cookie'], isNot(contains('api_session')));
    expect(adapter.calls, hasLength(7));
  });

  for (final redirect in ['HTML', 'HTTP']) {
    test(
        'mobile-gated CDN uses desktop UA through $redirect and system handoff',
        () async {
      final adapter = _Adapter((options) {
        final isDownload = options.uri.path == '/file/' ||
            options.uri.path == '/public/path/file.apk';
        final ua = options.headers['User-Agent'].toString();
        if (isDownload && (ua.contains('Mobile') || ua.contains('Android'))) {
          return _text('<html>手机端下载需要开通会员</html>');
        }
        if (redirect == 'HTTP' && options.uri.path == '/file/') {
          return _text('', status: 302, headers: {
            'location': [_cdn]
          });
        }
        return _normal(options);
      });
      final download = await _source(adapter).resolve();
      final ua = download.headers['User-Agent'];
      expect(ua, contains('Windows NT'));
      expect(ua, isNot(contains('Mobile')));
      expect(ua, isNot(contains('Android')));
      expect(adapter.calls.map((call) => call.headers['User-Agent']).toSet(),
          {ua}); // Metadata, every probe hop and native download agree.
      expect(download.url.toString(), _cdn);
      expect(download.headers.containsKey('Range'), isFalse);
    });
  }

  test('literal location redirect is parsed without executing JS', () async {
    final adapter = _Adapter((o) => _normal(o,
        intermediate: '<script>window.location.href="$_cdn";</script>'));
    expect((await _source(adapter).resolve()).url.toString(), _cdn);
  });

  test('a normal HTTP redirect is followed only after validating its CDN host',
      () async {
    final adapter = _Adapter((o) => o.uri.path == '/file/'
        ? _text('', status: 302, headers: {
            'location': [_cdn]
          })
        : _normal(o));
    expect((await _source(adapter).resolve()).url.toString(), _cdn);
  });

  test('incorrect folder extraction code is explicit, never returns a file',
      () async {
    final adapter = _Adapter((o) => o.uri.path == '/filemoreajax.php'
        ? _json({'zt': 3, 'info': 'password wrong'})
        : _normal(o));
    await expectLater(
        _source(adapter).resolve(),
        throwsA(isA<AppUpdateException>()
            .having((e) => e.message, 'message', contains('提取码'))));
    expect(adapter.calls, hasLength(2));
  });

  for (final (name, fileName, installed, build, message) in [
    ('older manual download', 'picakeep_1.9.97.apk', '1.9.98', '15', '低于当前'),
    (
      'same version and build',
      'picakeep_1.9.97+15.apk',
      '1.9.97',
      '15',
      '无需重复下载'
    ),
    (
      'same version missing remote build',
      'picakeep_1.9.97.apk',
      '1.9.97',
      '15',
      '构建号'
    ),
    (
      'same version missing installed build',
      'picakeep_1.9.97+16.apk',
      '1.9.97',
      '',
      '构建号'
    ),
    (
      'older version despite larger build',
      'picakeep_1.9.97+9999.apk',
      '1.9.98',
      '15',
      '低于当前'
    ),
    (
      'same version older build',
      'picakeep_1.9.97+14.apk',
      '1.9.97',
      '15',
      '低于当前'
    ),
  ]) {
    test('$name stops before resolving any APK download link', () async {
      final adapter = _Adapter((o) => _normal(o, files: [_entry(fileName)]));
      await expectLater(
        _source(adapter).resolve(
          installedVersion:
              AppUpdateVersion.parse(installed, buildNumber: build),
        ),
        throwsA(isA<AppUpdateException>().having(
          (error) => error.message,
          'message',
          contains(message),
        )),
      );
      expect(adapter.calls,
          hasLength(2)); // Folder and listing only: no APK request.
    });
  }

  for (final (fileName, installed) in [
    ('picakeep_1.9.98+16.apk', '1.9.97'),
    ('picakeep_1.9.97+16.apk', '1.9.97'),
  ]) {
    test('newer package $fileName may proceed to verified download', () async {
      final adapter = _Adapter((o) => _normal(o, files: [_entry(fileName)]));
      final resolved = await _source(adapter).resolve(
        installedVersion: AppUpdateVersion.parse(installed, buildNumber: '15'),
      );
      expect(resolved.fileName, fileName);
      expect(resolved.url.toString(), _cdn);
    });
  }

  test('new-version download refuses a mirror which has not synchronized',
      () async {
    final adapter = _Adapter(_normal);
    await expectLater(
        _source(adapter)
            .resolve(minimumVersion: AppUpdateVersion.parse('1.9.98')),
        throwsA(isA<AppUpdateException>()
            .having((e) => e.message, 'message', contains('尚未同步'))));
    expect(adapter.calls, hasLength(2));
  });

  test('minimum build cannot be satisfied by an unknown same-version build',
      () async {
    final adapter = _Adapter(_normal);
    await expectLater(
        _source(adapter).resolve(
            minimumVersion:
                AppUpdateVersion.parse('1.9.97', buildNumber: '16')),
        throwsA(isA<AppUpdateException>()
            .having((e) => e.message, 'message', contains('构建号'))));
  });

  test('advertisements are excluded and explicit highest build wins a tie',
      () async {
    final adapter = _Adapter((o) => _normal(o, files: [
          _entry('picakeep_1.9.97.apk'),
          _entry('picakeep_1.9.97+16.apk'),
          _entry('picakeep_1.9.97+17.apk'),
          _entry('picakeep_99.0.0.apk', type: 1),
        ]));
    final resolved = await _source(adapter).resolve();
    expect(resolved.version.buildNumber, '17');
    expect(resolved.fileName, 'picakeep_1.9.97+17.apk');
  });

  test('actual cookie computation challenge is not solved or followed',
      () async {
    final adapter = _Adapter((o) => _normal(o,
        intermediate:
            '<script>document.cookie=calculateChallenge();</script><a id="ding" href="$_cdn">download</a>'));
    await expectLater(
        _source(adapter).resolve(),
        throwsA(isA<AppUpdateException>()
            .having((e) => e.message, 'message', contains('浏览器验证'))));
    expect(adapter.calls.where((r) => r.uri.host.endsWith('lanosso.com')),
        isEmpty);
  });

  test('browser verification automatically resumes a verified system download',
      () async {
    var verifications = 0;
    final adapter = _Adapter((options) {
      if (options.uri.path == '/public/path/file.apk') {
        expect(options.headers['Cookie'], contains('acw_sc__v2=verified'));
        expect(options.headers['Cookie'], isNot(contains('private-api')));
        expect(options.headers['Referer'],
            'https://slsstm2.dmpdmp.com/file/?public-token');
        expect(options.headers['Range'], 'bytes=0-3');
      }
      return _challenge(options);
    });
    final download =
        await _source(adapter, browserVerifier: (request, cancel) async {
      verifications++;
      expect(request.url.host, 'slsstm2.dmpdmp.com');
      expect(request.headers['User-Agent'], LanzouUpdateSource.userAgent);
      expect(request.headers.containsKey('Range'), isFalse);
      return _verifiedBrowser();
    }).resolve();
    expect(verifications, 1);
    expect(download.url.toString(), _cdn);
    expect(download.headers['Cookie'], contains('acw_sc__v2=verified'));
    expect(download.headers.containsKey('Range'), isFalse);
  });

  test('ordinary downloads do not open the browser verification window',
      () async {
    var verifications = 0;
    await _source(_Adapter(_normal), browserVerifier: (_, __) async {
      verifications++;
      return _verifiedBrowser();
    }).resolve();
    expect(verifications, 0);
  });

  test('installed version gate still runs before browser verification',
      () async {
    var verifications = 0;
    final adapter = _Adapter(_challenge);
    await expectLater(
        _source(adapter, browserVerifier: (_, __) async {
          verifications++;
          return _verifiedBrowser();
        }).resolve(installedVersion: AppUpdateVersion.parse('1.9.98')),
        throwsA(isA<AppUpdateException>()));
    expect(verifications, 0);
    expect(adapter.calls, hasLength(2));
  });

  for (final url in [
    'http://h1051.lanosso.com/file.apk',
    'https://evil.example/file.apk',
    'https://user:password@h1051.lanosso.com/file.apk',
  ]) {
    test('untrusted browser download URL is rejected: $url', () async {
      final adapter = _Adapter(_challenge);
      await expectLater(
          _source(adapter,
              browserVerifier: (_, __) async =>
                  _verifiedBrowser(url: Uri.parse(url))).resolve(),
          throwsA(isA<AppUpdateException>()));
      expect(adapter.calls, hasLength(6));
    });
  }

  for (final changed in [
    {'User-Agent': 'Android Mobile'},
    {'Referer': 'https://evil.example/'},
    {'Cookie': 'bad=one\r\nInjected: bad'},
    {'Authorization': 'private-should-never-be-forwarded'},
  ]) {
    test('unsafe browser download headers are rejected: ${changed.keys}',
        () async {
      final adapter = _Adapter(_challenge);
      final headers = {..._verifiedBrowser().headers, ...changed};
      await expectLater(
          _source(adapter,
              browserVerifier: (_, __) async =>
                  _verifiedBrowser(headers: headers)).resolve(),
          throwsA(isA<AppUpdateException>()));
      expect(adapter.calls, hasLength(6));
    });
  }

  test('late browser result after cancellation never probes or starts an APK',
      () async {
    final adapter = _Adapter(_challenge);
    await expectLater(
        _source(adapter, browserVerifier: (_, cancel) async {
          cancel.cancel();
          return _verifiedBrowser();
        }).resolve(),
        throwsA(isA<AppUpdateException>()
            .having((error) => error.message, 'message', contains('取消'))));
    expect(adapter.calls, hasLength(6));
  });

  test('browser capture is rechecked and never accepted as an HTML APK',
      () async {
    var verifications = 0;
    final adapter = _Adapter((options) =>
        options.uri.path == '/public/path/file.apk'
            ? _text('<html>still not a package</html>')
            : _challenge(options));
    await expectLater(
        _source(adapter, browserVerifier: (_, __) async {
          verifications++;
          return _verifiedBrowser();
        }).resolve(),
        throwsA(isA<AppUpdateException>()));
    expect(verifications, 1);
  });

  test('challenge response stream closes before the WebView is opened',
      () async {
    var closed = false;
    final controller = StreamController<Uint8List>(onCancel: () {
      closed = true;
    });
    addTearDown(controller.close);
    final adapter = _Adapter((options) {
      if (options.uri.path == '/file/') {
        scheduleMicrotask(() => controller.add(
            Uint8List.fromList(utf8.encode('acw_sc__v2${' ' * (8192 - 10)}'))));
        return ResponseBody(controller.stream, 200, headers: {
          'content-type': ['text/html']
        });
      }
      return _normal(options);
    });
    await _source(adapter, browserVerifier: (_, __) async {
      expect(closed, isTrue);
      return _verifiedBrowser();
    }).resolve();
  });

  test('HTML without a normal download target is not accepted as an APK',
      () async {
    final adapter = _Adapter((o) =>
        _normal(o, intermediate: '<html>no package, no redirect</html>'));
    await expectLater(
        _source(adapter).resolve(), throwsA(isA<AppUpdateException>()));
  });

  for (final target in [
    'http://h1051.lanosso.com/file.apk',
    'https://evil.example/file.apk',
    'https://user:password@h1051.lanosso.com/file.apk',
  ]) {
    test('unsafe static target is rejected: $target', () async {
      final adapter = _Adapter((o) =>
          _normal(o, intermediate: '<a id="ding" href="$target">download</a>'));
      await expectLater(
          _source(adapter).resolve(), throwsA(isA<AppUpdateException>()));
      expect(adapter.calls, hasLength(6));
    });
  }

  test('untrusted iframe API host is never requested', () async {
    final adapter = _Adapter((o) => o.uri.path == '/fn'
        ? _text(_frame.replaceAll('apifile.woozooo.com', 'evil.example'))
        : _normal(o));
    await expectLater(
        _source(adapter).resolve(), throwsA(isA<AppUpdateException>()));
    expect(adapter.calls.any((r) => r.uri.host == 'evil.example'), isFalse);
  });

  test('already cancelled resolution does not start HTTP work', () async {
    final cancel = CancelToken()..cancel();
    final adapter = _Adapter(_normal);
    await expectLater(
        _source(adapter).resolve(cancelToken: cancel),
        throwsA(isA<AppUpdateException>()
            .having((e) => e.message, 'message', contains('取消'))));
    expect(adapter.calls, isEmpty);
  });

  test('cancel while receiving a small verification stream promptly closes it',
      () async {
    final cancel = CancelToken();
    final receiving = Completer<void>();
    var streamClosed = false;
    final stream = StreamController<Uint8List>(onCancel: () {
      streamClosed = true;
    });
    addTearDown(stream.close);
    final adapter = _Adapter((o) {
      if (o.uri.path == '/file/') {
        receiving.complete();
        return ResponseBody(stream.stream, 200, headers: {
          'content-type': ['text/html']
        });
      }
      return _normal(o);
    });
    final result = _source(adapter).resolve(cancelToken: cancel);
    final assertion = expectLater(
        result,
        throwsA(isA<AppUpdateException>()
            .having((e) => e.message, 'message', contains('取消'))));
    await receiving.future;
    cancel.cancel();
    await assertion.timeout(const Duration(seconds: 2));
    expect(streamClosed, isTrue);
  });

  test('verification cancels the binary stream after its ZIP prefix', () async {
    var closed = false;
    final stream = StreamController<Uint8List>(
        onListen: () {},
        onCancel: () {
          closed = true;
        });
    addTearDown(stream.close);
    final adapter = _Adapter((o) {
      if (o.uri.path == '/public/path/file.apk') {
        scheduleMicrotask(() => stream.add(
            Uint8List.fromList([0x50, 0x4b, 3, 4, ...List.filled(4092, 0)])));
        return ResponseBody(stream.stream, 206, headers: {
          'content-type': ['application/octet-stream']
        });
      }
      return _normal(o);
    });
    await _source(adapter).resolve();
    expect(closed, isTrue);
  });

  test('verification does not spend more than its total 8KB body budget',
      () async {
    final adapter = _Adapter((o) => _normal(o,
        intermediate: '<a id="ding" href="$_cdn">download</a>${'x' * 9000}'));
    await expectLater(
        _source(adapter).resolve(), throwsA(isA<AppUpdateException>()));
    expect(adapter.calls, hasLength(6)); // No next body request after 8KB.
  });

  test('trusted CDN handed off on a non-443 port is accepted', () async {
    const portUrl = 'https://h1051.lanosso.com:446/public/path/file.apk';
    final adapter = _Adapter((o) =>
        _normal(o, intermediate: '<a id="ding" href="$portUrl">download</a>'));
    final download = await _source(adapter).resolve();
    expect(download.url.port, 446);
    expect(download.url.host, 'h1051.lanosso.com');
  });

  test('normal redirects stop after two hops', () async {
    final adapter = _Adapter((o) => o.uri.path == '/file/'
        ? _text('', status: 302, headers: {
            'location': ['https://slsstm2.dmpdmp.com/file/?public-loop']
          })
        : _normal(o));
    await expectLater(
        _source(adapter).resolve(), throwsA(isA<AppUpdateException>()));
    expect(adapter.calls.where((r) => r.uri.path == '/file/'), hasLength(3));
  });

  test('live public Lanzou share resolves a verified APK URL', () async {
    final dio = Dio(); // Plain transport: no app globals, logging or storage.
    addTearDown(() => dio.close(force: true));
    final download = await LanzouUpdateSource(dio: dio).resolve();
    expect(download.url.scheme, 'https');
    expect(download.url.host, endsWith('.lanosso.com'));
    expect(download.fileName, endsWith('.apk'));
    expect(download.headers['User-Agent'], contains('Windows NT'));
    expect(download.headers.containsKey('Range'), isFalse);
    // Match DownloadManager's full GET headers, but stop after the ZIP prefix.
    // A successful Range probe alone does not prove the real download is an APK.
    final cancel = CancelToken();
    final timer = Timer(const Duration(seconds: 15), () => cancel.cancel());
    StreamIterator<Uint8List>? iterator;
    try {
      final response = await dio.get<ResponseBody>(download.url.toString(),
          options: Options(
              responseType: ResponseType.stream,
              followRedirects: false,
              receiveTimeout: const Duration(seconds: 8),
              headers: download.headers,
              validateStatus: (status) => status == 200 || status == 206),
          cancelToken: cancel);
      iterator = StreamIterator<Uint8List>(response.data!.stream);
      final prefix = <int>[];
      while (prefix.length < 4 && await iterator.moveNext()) {
        prefix.addAll(iterator.current.take(4 - prefix.length));
      }
      expect(prefix, [0x50, 0x4b, 3, 4]);
    } on DioException {
      // Keep signed download URLs/cookies out of test failure logs as well.
      throw const AppUpdateException('蓝奏云电脑UA无Range下载验证失败');
    } finally {
      timer.cancel();
      cancel.cancel();
      await cancel.whenCancel;
      await iterator?.cancel();
    }
    print(
        'Verified Lanzou APK: ${download.fileName}; host=${download.url.host}; '
        'version=${download.version.version}; desktop non-Range GET prefix OK');
  }, skip: !const bool.fromEnvironment('PICAKEEP_VERIFY_LIVE_LANZOU'));

  test('raw server/token details are not exposed by error messages', () async {
    final adapter = _Adapter((o) => throw DioException(
        requestOptions: o, message: 'private-token-should-not-appear'));
    await expectLater(
        _source(adapter).resolve(),
        throwsA(isA<AppUpdateException>().having(
            (e) => e.message, 'message', isNot(contains('private-token')))));
  });
}
