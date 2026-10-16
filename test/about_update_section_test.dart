import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:picakeep/foundation/app_update.dart';
import 'package:picakeep/foundation/app_update_version.dart';
import 'package:picakeep/pages/settings/about_update_section.dart';
import 'package:url_launcher/url_launcher.dart';

Future<PackageInfo> _installed() async => PackageInfo(
      appName: 'PicaKeep',
      packageName: 'io.github.tanadiejiang.picakeep',
      version: '1.9.98',
      buildNumber: '15',
    );

AppUpdateRelease _release(String version, {String build = '16'}) =>
    AppUpdateRelease(
      version: AppUpdateVersion.parse(version, buildNumber: build),
      notes: '修复阅读问题\n优化本地收藏',
    );

Widget _page({
  required AppUpdateLoader loader,
  Future<PackageInfo>? packageInfo,
  Future<bool> Function(Uri, LaunchMode)? launcher,
  double textScale = 1,
  Brightness brightness = Brightness.light,
  bool disableAnimations = true,
}) =>
    MaterialApp(
      theme: ThemeData(colorSchemeSeed: Colors.blue, brightness: brightness),
      // Wrap the Navigator as well: a home-only MediaQuery would not apply
      // large text or reduced motion to dialogs pushed onto the root overlay.
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: disableAnimations,
        ),
        child: child!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: AboutUpdateSection(
            packageInfo: packageInfo ?? _installed(),
            loadLatest: loader,
            urlLauncher: launcher,
          ),
        ),
      ),
    );

void main() {
  testWidgets('manual check is deduplicated and shows new version and notes',
      (tester) async {
    final pending = Completer<AppUpdateRelease>();
    var count = 0;
    await tester.pumpWidget(_page(loader: () {
      count++;
      return pending.future;
    }));
    await tester.pump();
    expect(count, 0); // Never contact a remote server just by opening About.
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    expect(find.text('正在检查更新'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.text('正在检查更新'));
    await tester.pump();
    expect(count, 1);
    pending.complete(_release('1.9.100'));
    await tester.pumpAndSettle();
    expect(find.text('发现新版本'), findsOneWidget);
    expect(find.text('V1.9.100 (16)'), findsOneWidget);
    expect(find.text('修复阅读问题\n优化本地收藏'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('检查更新'), findsOneWidget);
  });

  testWidgets('animated check stops its spinner before the new version dialog',
      (tester) async {
    final pending = Completer<AppUpdateRelease>();
    await tester.pumpWidget(_page(
      loader: () => pending.future,
      disableAnimations: false,
    ));
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    final progress = tester.widget<CircularProgressIndicator>(
      find.byType(CircularProgressIndicator),
    );
    expect(
        progress.value, isNull); // Exercise the real indeterminate animation.
    pending.complete(_release('1.9.100'));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
    expect(find.text('发现新版本'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.byType(CircularProgressIndicator, skipOffstage: false),
        findsNothing);
    expect(find.text('发现新版本 V1.9.100'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('manual download dialog is not stacked when a check completes',
      (tester) async {
    final pending = Completer<AppUpdateRelease>();
    await tester.pumpWidget(_page(
      loader: () => pending.future,
      disableAnimations: false,
    ));
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.text('更新下载渠道'));
    // Do not settle yet: checking is intentionally still animating underneath.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
    pending.complete(_release('1.9.100'));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
    expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('更新下载渠道'),
      ),
      findsOneWidget,
    );
    expect(find.text('发现新版本'), findsNothing);
    expect(find.text('发现新版本 V1.9.100', skipOffstage: false), findsOneWidget);
    expect(find.byType(CircularProgressIndicator, skipOffstage: false),
        findsNothing);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog, skipOffstage: false), findsNothing);
    expect(find.text('发现新版本 V1.9.100'), findsOneWidget);
    expect(find.text('检查更新'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('same and older releases do not prompt an upgrade',
      (tester) async {
    var latest = _release('1.9.98', build: '15');
    await tester.pumpWidget(_page(loader: () async => latest));
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('当前已是最新版本'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    latest = _release('1.9.97', build: '100');
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('当前版本高于分享中的发布版本'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });

  for (final prefix in ['v', 'V']) {
    testWidgets('version display includes only one prefix for $prefix',
        (tester) async {
      await tester
          .pumpWidget(_page(loader: () async => _release('${prefix}1.9.100')));
      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 V1.9.100'), findsOneWidget);
      expect(find.text('V1.9.100 (16)'), findsOneWidget);
      expect(find.textContaining('Vv'), findsNothing);
      expect(find.textContaining('VV'), findsNothing);
    });
  }

  testWidgets('same SemVer with a newer build prompts an upgrade',
      (tester) async {
    await tester
        .pumpWidget(_page(loader: () async => _release('1.9.98', build: '16')));
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('发现新版本'), findsOneWidget);
    expect(find.text('V1.9.98 (16)'), findsOneWidget);
  });

  testWidgets('matching SemVer without a remote build does not claim latest',
      (tester) async {
    await tester.pumpWidget(_page(
      loader: () async => _release('v1.9.98+999', build: ''),
    ));
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('当前版本号与分享一致（未提供构建号）'), findsOneWidget);
    expect(find.text('当前已是最新版本'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets(
      'raw network failures are hidden and manual download stays available',
      (tester) async {
    await tester.pumpWidget(_page(loader: () async {
      throw StateError('private token=secret and raw HTTP response');
    }));
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('检查更新失败，请检查网络后重试，也可手动打开下载渠道'), findsOneWidget);
    expect(find.textContaining('secret'), findsNothing);
    expect(find.textContaining('StateError'), findsNothing);
    expect(find.text('当前已是最新版本'), findsNothing);
    await tester.tap(find.text('更新下载渠道'));
    await tester.pumpAndSettle();
    expect(find.text('飞牛分享下载'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('network timeout enables retry and ignores its late response',
      (tester) async {
    final pending = Completer<AppUpdateRelease>();
    var count = 0;
    await tester.pumpWidget(_page(loader: () {
      count++;
      return count == 1 ? pending.future : Future.value(_release('1.9.100'));
    }));
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    final progress = tester.widget<CircularProgressIndicator>(
      find.byType(CircularProgressIndicator),
    );
    expect(progress.value, isNotNull); // Reduced motion uses static progress.
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(find.text('检查更新超时，请检查网络后重试，也可手动打开下载渠道'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('检查更新'), findsOneWidget);
    pending.complete(_release('1.9.100'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(count, 2);
    expect(find.text('发现新版本'), findsOneWidget);
  });

  testWidgets(
      'package info timeout stops loading without contacting the source',
      (tester) async {
    final pending = Completer<PackageInfo>();
    var count = 0;
    await tester.pumpWidget(_page(
      packageInfo: pending.future,
      loader: () async {
        count++;
        return _release('1.9.100');
      },
    ));
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
    expect(find.text('无法读取当前版本，请重新打开关于页面后重试'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('检查更新'), findsOneWidget);
    expect(count, 0);
    pending.complete(await _installed());
    await tester.pumpAndSettle();
    expect(count, 0);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('failure is not reported as latest and allows retry',
      (tester) async {
    var count = 0;
    await tester.pumpWidget(_page(loader: () async {
      if (++count == 1) {
        throw const AppUpdateException('分享暂时不可用，请重试');
      }
      return _release('1.9.100');
    }));
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('分享暂时不可用，请重试'), findsOneWidget);
    expect(find.text('当前已是最新版本'), findsNothing);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(count, 2);
    expect(find.text('发现新版本'), findsOneWidget);
  });

  testWidgets('unknown installed version does not contact the source',
      (tester) async {
    var count = 0;
    final packageInfo = Completer<PackageInfo>();
    await tester.pumpWidget(_page(
      packageInfo: packageInfo.future,
      loader: () async {
        count++;
        return _release('1.9.100');
      },
    ));
    await tester.tap(find.text('检查更新'));
    packageInfo.completeError(StateError('private platform failure'));
    await tester.pumpAndSettle();
    expect(count, 0);
    expect(find.text('无法读取当前版本，请重新打开关于页面后重试'), findsOneWidget);
    expect(find.textContaining('private platform failure'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late response after disposal does not open a dialog',
      (tester) async {
    final pending = Completer<AppUpdateRelease>();
    await tester.pumpWidget(_page(loader: () => pending.future));
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    pending.complete(_release('1.9.100'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'download channels use external browser and password copy is explicit',
      (tester) async {
    final opened = <Uri>[];
    final modes = <LaunchMode>[];
    final clipboardWrites = <Object?>[];
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboardWrites.add(call.arguments);
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(_page(
      loader: () async => _release('1.9.100'),
      launcher: (uri, mode) async {
        opened.add(uri);
        modes.add(mode);
        return true;
      },
    ));
    await tester.tap(find.text('更新下载渠道'));
    await tester.pumpAndSettle();
    expect(clipboardWrites, isEmpty);
    await tester.tap(find.text('飞牛分享下载'));
    await tester.tap(find.text('蓝奏云备用下载'));
    await tester.tap(find.text('复制提取码'));
    await tester.pumpAndSettle();
    expect(opened.map((uri) => uri.toString()),
        [appUpdateFeiniuShareUrl, appUpdateLanzouShareUrl]);
    expect(modes, everyElement(LaunchMode.externalApplication));
    expect(find.text('蓝奏云提取码：1145'), findsOneWidget);
    expect(clipboardWrites, [containsPair('text', '1145')]);
  });

  testWidgets('failed browser launch is reported', (tester) async {
    await tester.pumpWidget(_page(
      loader: () async => _release('1.9.100'),
      launcher: (_, __) async => false,
    ));
    await tester.tap(find.text('更新下载渠道'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('飞牛分享下载'));
    await tester.pumpAndSettle();
    expect(find.text('无法打开飞牛分享，请稍后重试'), findsOneWidget);
  });

  for (final brightness in Brightness.values) {
    for (final size in [const Size(375, 812), const Size(812, 375)]) {
      testWidgets('download dialog scrolls at 2x text in $brightness at $size',
          (tester) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(_page(
          loader: () async => _release('1.9.100'),
          textScale: 2,
          brightness: brightness,
        ));
        for (final element in find.byType(ListTile).evaluate()) {
          expect(tester.getSize(find.byWidget(element.widget)).height,
              greaterThanOrEqualTo(48));
        }
        await tester.tap(find.text('检查更新'));
        await tester.pumpAndSettle();
        final dialogContext = tester.element(find.byType(AlertDialog));
        expect(MediaQuery.textScalerOf(dialogContext).scale(10), 20);
        expect(MediaQuery.disableAnimationsOf(dialogContext), isTrue);
        expect(Theme.of(dialogContext).brightness, brightness);
        final buttons =
            find.byWidgetPredicate((widget) => widget is ButtonStyleButton);
        expect(buttons, findsNWidgets(4));
        for (final element in buttons.evaluate()) {
          final buttonSize = tester.getSize(find.byWidget(element.widget));
          expect(buttonSize.height, greaterThanOrEqualTo(48));
          expect(buttonSize.width, greaterThanOrEqualTo(48));
        }
        await tester.ensureVisible(find.text('复制提取码'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
