import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/components/progress_bar.dart';
import 'package:picakeep/foundation/download_export/download_export_core.dart';
import 'package:picakeep/foundation/download_export/download_export_models.dart';
import 'package:picakeep/foundation/download_export/download_export_page.dart';

void main() {
  testWidgets('field page defaults, all/reset and empty submit state',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final request = DownloadExportRequest(
      descriptor: DownloadExportDescriptor(title: '测试漫画'),
      source: const DownloadExportUnsupportedSource('widget test'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: DownloadExportFieldConfigPage(requests: [request]),
      ),
    );

    expect(_checkboxValue(tester, '标题'), isTrue);
    expect(_checkboxValue(tester, '作者/画师'), isTrue);
    expect(_checkboxValue(tester, 'ID'), isTrue);
    expect(_checkboxValue(tester, '链接'), isFalse);
    expect(_checkboxValue(tester, '本地路径'), isFalse);
    expect(find.text('可能暴露设备目录信息'), findsNWidgets(2));

    await tester.tap(find.text('全选字段'));
    await tester.pump();
    for (final field in DownloadExportField.values) {
      expect(_checkboxValue(tester, field.label), isTrue);
    }

    await tester.tap(find.text('恢复默认'));
    await tester.pump();
    expect(_checkboxValue(tester, '标题'), isTrue);
    expect(_checkboxValue(tester, '链接'), isFalse);

    await tester.tap(find.widgetWithText(CheckboxListTile, '标题'));
    await tester.tap(find.widgetWithText(CheckboxListTile, '作者/画师'));
    await tester.tap(find.widgetWithText(CheckboxListTile, 'ID'));
    await tester.pump();
    expect(find.text('至少选择一项'), findsOneWidget);
    final submit = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '生成并分享清单'),
    );
    expect(submit.onPressed, isNull);
    final copy = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, '复制到剪贴板'),
    );
    expect(copy.onPressed, isNull);
  });

  testWidgets('copy stays on the page and does not deliver an artifact',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final observer = _RecordingNavigatorObserver();
    final service = _RecordingExportService();
    final sink = _RecordingSink();
    final clipboardDone = Completer<void>();
    String? copiedText;
    final request = _request();

    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [observer],
        home: DownloadExportFieldConfigPage(
          requests: [request],
          service: service,
          sink: sink,
          clipboardWriter: (text) async {
            copiedText = text;
            await clipboardDone.future;
          },
        ),
      ),
    );
    final pushesBeforeCopy = observer.pushes;

    await tester.tap(find.widgetWithText(OutlinedButton, '复制到剪贴板'));
    await tester.pump();

    expect(service.buildManifestCalls, 1);
    expect(service.exportAndDeliverCalls, 0);
    expect(sink.deliverCalls, 0);
    expect(observer.pushes, pushesBeforeCopy);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, '生成并分享清单'),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, '复制到剪贴板'),
          )
          .onPressed,
      isNull,
    );

    clipboardDone.complete();
    await tester.pumpAndSettle();

    expect(copiedText, contains('=== 测试漫画 ==='));
    expect(find.text('已复制到剪贴板'), findsOneWidget);
  });

  testWidgets('copy failure is reported without calling delivery',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _RecordingExportService(
      buildError: StateError('manifest unavailable'),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: DownloadExportFieldConfigPage(
          requests: [_request()],
          service: service,
          clipboardWriter: (_) async {},
        ),
      ),
    );

    await tester.tap(find.widgetWithText(OutlinedButton, '复制到剪贴板'));
    await tester.pumpAndSettle();

    expect(find.textContaining('复制清单失败'), findsOneWidget);
    expect(service.exportAndDeliverCalls, 0);
  });

  testWidgets('sharing pushes progress page and invokes export service',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final observer = _RecordingNavigatorObserver();
    final service = _RecordingExportService();

    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [observer],
        home: DownloadExportFieldConfigPage(
          requests: [_request()],
          service: service,
        ),
      ),
    );
    final pushesBeforeShare = observer.pushes;

    await tester.tap(find.widgetWithText(FilledButton, '生成并分享清单'));
    await tester.pump();

    expect(observer.pushes, pushesBeforeShare + 1);

    for (var attempt = 0;
        attempt < 20 && service.exportAndDeliverCalls == 0;
        attempt++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(service.exportAndDeliverCalls, 1);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('导出完成'), findsOneWidget);
  });

  // 066 A3：`fraction == null`（总大小未知）走 `PkProgressBar` 的不确定态。
  //
  // ⚠️ 这是**无限动画**分支，与 `pumpAndSettle()` 天然互斥（会 10s 超时，报
  // "pumpAndSettle timed out"，看着像环境问题而不是组件 bug）。所以这里：
  // ① 用 `disableAnimations: true` 让组件走"静态 30% 半格"的零 ticker 出口；
  // ② 全程只 `pump(Duration)`，不用 `pumpAndSettle`。
  testWidgets('undefined total size renders indeterminate bar without hanging',
      (tester) async {
    final gate = Completer<DownloadExportResult>();
    final service = _IndeterminateExportService(gate);
    addTearDown(() {
      if (!gate.isCompleted) {
        gate.complete(const DownloadExportResult(
          status: DownloadExportResultStatus.cancelled,
          processed: 0,
          total: 1,
        ));
      }
    });

    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(
          size: Size(800, 1600),
          disableAnimations: true,
        ),
        child: DownloadExportProgressPage(
          requests: [_request()],
          fields: DownloadExportFieldConfiguration.defaults(),
          includeContent: false,
          service: service,
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // 服务已回调一次 totalBytes == null 的进度：fraction 必为 null。
    expect(service.reported, isTrue);
    final bar = tester.widget<PkProgressBar>(find.byType(PkProgressBar));
    expect(bar.value, isNull,
        reason: '总大小未知必须走不确定态，不能画一个假百分比');
    expect(find.text('正在处理 0/0'), findsOneWidget);
    expect(find.text('正在写入'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 再推几帧确认没有 ticker 残留（减动效 + null = 零 ticker）。
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.binding.hasScheduledFrame, isFalse);

    gate.complete(const DownloadExportResult(
      status: DownloadExportResultStatus.success,
      processed: 1,
      total: 1,
    ));
    await tester.pumpAndSettle();
    expect(find.text('导出完成'), findsOneWidget);
  });
}

bool _checkboxValue(WidgetTester tester, String label) {
  final tile = tester.widget<CheckboxListTile>(
    find.widgetWithText(CheckboxListTile, label),
  );
  return tile.value ?? false;
}

DownloadExportRequest _request() {
  return DownloadExportRequest(
    descriptor: DownloadExportDescriptor(title: '测试漫画'),
    source: const DownloadExportUnsupportedSource('widget test'),
  );
}

class _RecordingNavigatorObserver extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<void> route, Route<void>? previousRoute) {
    pushes++;
    super.didPush(route, previousRoute);
  }
}

class _RecordingSink implements DownloadExportArtifactSink {
  int deliverCalls = 0;

  @override
  Future<DownloadExportDeliveryOutcome> deliver(
    DownloadExportArtifact artifact,
  ) async {
    deliverCalls++;
    return const DownloadExportDeliveryOutcome.delivered();
  }
}

class _RecordingExportService extends DownloadExportService {
  _RecordingExportService({this.buildError});

  final Object? buildError;
  int buildManifestCalls = 0;
  int exportAndDeliverCalls = 0;

  @override
  Future<String> buildManifestText({
    required List<DownloadExportRequest> requests,
    required DownloadExportFieldConfiguration fields,
    DownloadExportCancellationToken? cancellation,
    DownloadExportProgressCallback? onProgress,
    bool omitEmptyOptionalFields = false,
  }) async {
    buildManifestCalls++;
    if (buildError != null) throw buildError!;
    return '=== 测试漫画 ===\n标题: 测试漫画\n';
  }

  @override
  Future<DownloadExportResult> exportAndDeliver({
    required List<DownloadExportRequest> requests,
    required DownloadExportFieldConfiguration fields,
    required bool includeContent,
    required DownloadExportArtifactSink sink,
    DownloadExportCancellationToken? cancellation,
    DownloadExportProgressCallback? onProgress,
    String? suggestedName,
    Directory? tempRoot,
  }) async {
    exportAndDeliverCalls++;
    return DownloadExportResult(
      status: DownloadExportResultStatus.success,
      processed: requests.length,
      total: requests.length,
    );
  }
}

/// 066 A3：先回调一次 **`totalBytes == null` 且 `total == 1`** 的进度，让
/// `DownloadExportProgress.fraction` 必然为 null（总大小未知），把页面稳定停在
/// 不确定态；随后由外部 `Completer` 决定何时结束。
class _IndeterminateExportService extends DownloadExportService {
  _IndeterminateExportService(this.gate);

  final Completer<DownloadExportResult> gate;
  bool reported = false;

  @override
  Future<DownloadExportResult> exportAndDeliver({
    required List<DownloadExportRequest> requests,
    required DownloadExportFieldConfiguration fields,
    required bool includeContent,
    required DownloadExportArtifactSink sink,
    DownloadExportCancellationToken? cancellation,
    DownloadExportProgressCallback? onProgress,
    String? suggestedName,
    Directory? tempRoot,
  }) async {
    // totalBytes 为 null 且 total > 0 → fraction 走 `current / total` 分支……
    // 为了真正拿到 null，这里给 `total: 0`（`fraction` 的唯一 null 出口）。
    onProgress?.call(const DownloadExportProgress(
      current: 0,
      total: 0,
      currentTitle: '测试漫画',
      phase: '正在写入',
      writtenBytes: 0,
    ));
    reported = true;
    return gate.future;
  }
}
