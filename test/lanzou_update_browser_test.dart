import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/foundation/app_update.dart';
import 'package:picakeep/foundation/lanzou_update_browser.dart';
import 'package:picakeep/foundation/lanzou_update_source.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('lingxue.picakeep/app_update_browser');
  final request = LanzouBrowserRequest(
      url: Uri.parse('https://slsstm2.dmpdmp.com/file/?fake-token'),
      headers: {
        'User-Agent': LanzouUpdateSource.userAgent,
        'Referer': 'https://lingyusheng.lanzoul.com/public-file',
      });
  final response = <String, Object?>{
    'url': 'https://h1051.lanosso.com/test.apk',
    'headers': {
      'User-Agent': LanzouUpdateSource.userAgent,
      'Referer': 'https://slsstm2.dmpdmp.com/file/?fake-token',
      'Cookie': 'acw_sc__v2=fake-verified',
    }
  };
  setUp(() =>
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
  tearDown(() =>
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

  test('browser channel sends only the trusted handoff and returns capture',
      () async {
    final calls = <MethodCall>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      calls.add(call);
      return response;
    });
    final cancel = CancelToken();
    final result = await verifyLanzouUpdateInApp(request, cancel);
    expect(calls.single.method, 'verify');
    final arguments = calls.single.arguments as Map;
    expect(arguments['id'], isA<String>());
    expect(arguments['url'], request.url.toString());
    expect(arguments['headers'], request.headers);
    expect(result.url.host, 'h1051.lanosso.com');
    expect(result.headers['Cookie'], 'acw_sc__v2=fake-verified');
    cancel.cancel();
    await Future<void>.delayed(Duration.zero);
    expect(calls, hasLength(1)); // No stale cancel against a later browser.
  });

  test('already cancelled request never opens a native page', () async {
    var calls = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) async {
      calls++;
      return response;
    });
    final cancel = CancelToken()..cancel();
    await expectLater(
        verifyLanzouUpdateInApp(request, cancel),
        throwsA(isA<AppUpdateException>()
            .having((error) => error.message, 'message', contains('取消'))));
    expect(calls, 0);
  });

  test('cancelling pending verification closes only its matching native id',
      () async {
    final pending = Completer<Object?>();
    final opened = Completer<void>();
    final calls = <MethodCall>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      calls.add(call);
      if (call.method == 'verify') {
        opened.complete();
        return pending.future;
      }
      return null;
    });
    final cancel = CancelToken();
    final result = verifyLanzouUpdateInApp(request, cancel);
    final assertion = expectLater(
        result,
        throwsA(isA<AppUpdateException>()
            .having((error) => error.message, 'message', contains('取消'))));
    await opened.future;
    cancel.cancel();
    await assertion;
    await Future<void>.delayed(Duration.zero);
    expect(calls.map((call) => call.method), ['verify', 'cancel']);
    expect((calls.last.arguments as Map)['id'],
        (calls.first.arguments as Map)['id']);
    pending.complete(response);
    await Future<void>.delayed(Duration.zero);
  });

  test('malformed native response is rejected without exposing its values',
      () async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (_) async => {
              'url': 'https://h1051.lanosso.com/test.apk',
              'headers': {'Cookie': 123},
            });
    await expectLater(verifyLanzouUpdateInApp(request, CancelToken()),
        throwsA(isA<AppUpdateException>()));
  });

  for (final (code, message) in [
    ('verification_cancelled', '取消'),
    ('verification_timeout', '超时'),
    ('app_update_browser_failed', '未完成'),
  ]) {
    test('native $code produces safe, actionable feedback', () async {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
          (_) async {
        throw PlatformException(
            code: code, message: 'private-cookie-token-url');
      });
      await expectLater(
          verifyLanzouUpdateInApp(request, CancelToken()),
          throwsA(isA<AppUpdateException>()
              .having((error) => error.message, 'message', contains(message))
              .having((error) => error.message, 'safe',
                  isNot(contains('private-cookie-token-url')))));
    });
  }

  test('old native builds retain a browser fallback instead of crashing',
      () async {
    await expectLater(
        verifyLanzouUpdateInApp(request, CancelToken()),
        throwsA(isA<AppUpdateException>().having(
            (error) => error.message, 'message', contains('不支持应用内验证'))));
  });
}
