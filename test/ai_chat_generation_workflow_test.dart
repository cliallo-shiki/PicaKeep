/// Production AI page/composer with a scripted transport. Real controller
/// delta guards, queue/steering history, widgets, Insets and persistence run;
/// no external model, account or device is contacted.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:image/image.dart' as img;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/components/scrollable_list/scrollable_positioned_list.dart';
import 'package:picakeep/foundation/ai/ai_conversation.dart';
import 'package:picakeep/foundation/ai/ai_conversation_store.dart';
import 'package:picakeep/foundation/ai/ai_settings.dart';
import 'package:picakeep/foundation/ai/ai_attachments.dart';
import 'package:picakeep/foundation/ai/llm_client.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/pages/ai/ai_chat_page.dart';
import 'package:picakeep/pages/settings/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _frames(WidgetTester tester, [int count = 20]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(tester.takeException(), isNull);
}

Future<void> _wait(WidgetTester tester, bool Function() complete) async {
  for (var i = 0; i < 120 && !complete(); i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(complete(), isTrue, reason: 'real async operation must finish');
  expect(tester.takeException(), isNull);
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  // Flush local TextEditingController/button updates before the pointer down.
  await tester.pump();
  expect(target.hitTestable(), findsOneWidget);
  await tester.runAsync(() async {
    await tester.tap(target);
    await Future<void>.delayed(const Duration(milliseconds: 30));
  });
  await _frames(tester, 5);
}

void _cleanUpControllerAfterTest(
    WidgetTester tester,
    AiConversationController ctrl,
    Completer<LlmResponse> gate,
    List<AiConversationController> controllers) {
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    final settling =
        AiConversationRegistry.instance.removeAndSettle(ctrl.conversationId!);
    var settled = false;
    Object? cleanupError;
    unawaited(settling.then((_) => settled = true, onError: (Object e) {
      cleanupError = e;
      settled = true;
    }));
    if (!gate.isCompleted) {
      gate.complete(const LlmResponse(content: 'fixture cleanup'));
    }
    // Alternate IO and fake-zone pumps; neither waits unboundedly for the other.
    for (var i = 0; i < 120 && !settled; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    controllers.remove(ctrl);
    expect(cleanupError, isNull);
    expect(settled, isTrue, reason: 'bounded controller/IO cleanup');
  });
}

String _lastQuery(List<LlmMessage> messages) {
  final content = messages.lastWhere((m) => m.role == 'user').content!;
  return (jsonDecode(content) as Map)['user_query'] as String;
}

class _NeutralPicker extends FilePicker {
  _NeutralPicker(this.file);
  final File file;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async =>
      FilePickerResult([
        PlatformFile(
            name: 'neutral.png', size: file.lengthSync(), path: file.path),
      ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  final oldAppdata = appdata;
  final controllers = <AiConversationController>[];
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('ai_generation_ui_');
    App.dataPath = directory.path;
  });
  setUp(() async {
    await directory.create(recursive: true);
    SharedPreferences.setMockInitialValues({});
    appdata = Appdata();
    appdata.settings[aiShowReasoningSettingIndex] = '1';
    appdata.settings[aiChineseReasoningSettingIndex] = '0';
    await File('${App.dataPath}/settings')
        .writeAsString(jsonEncode(appdata.settings));
  });
  tearDown(() async {
    for (final ctrl in controllers) {
      await AiConversationRegistry.instance
          .removeAndSettle(ctrl.conversationId!);
    }
    controllers.clear();
    if (await directory.exists()) await directory.delete(recursive: true);
  });
  tearDownAll(() async {
    appdata = oldAppdata;
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  for (final viewport in [
    (name: 'phone', size: const Size(360, 800), keyboard: 260.0),
    (name: 'landscape', size: const Size(640, 360), keyboard: 120.0),
    (name: 'desktop', size: const Size(1280, 900), keyboard: 300.0),
  ]) {
    for (final brightness in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
            '${viewport.name} ${brightness.name} ${scale}x '
            'real generation scroll/Insets/UI queue/UI steer', (tester) async {
          tester.view.physicalSize = viewport.size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final id = 'ui-${viewport.name}-${brightness.name}-${scale.toInt()}';
          final initial = List.generate(
              40,
              (i) => i.isEven
                  ? AiChatMessage.user(
                      '历史问题 $i ${List.filled(4, '保留历史正文').join(' ')}')
                  : AiChatMessage.assistant(
                      '历史回答 $i ${List.filled(8, '历史说明文字').join(' ')}'));
          final gate = Completer<LlmResponse>();
          final queries = <String>[];
          final captured = <List<LlmMessage>>[];
          final ctrl = AiConversationController.restoreForTesting({
            'id': id,
            'title': id,
            'version': 2,
            'displayMessages': initial.map((m) => m.toJson()).toList(),
            'persistentPromptTags': [
              for (final name in ['甲标签', '乙标签', '丙标签'])
                {'name': name, 'prompt': '保留标签语义'},
            ],
            'history': <dynamic>[],
          }, chatRequestForTesting: (messages,
              {tools, conversationHash, turn, round}) async {
            queries.add(_lastQuery(messages));
            captured.add(List.of(messages));
            if (queries.length == 1) return await gate.future;
            return const LlmResponse(content: '接续完成');
          });
          controllers.add(ctrl);
          _cleanUpControllerAfterTest(tester, ctrl, gate, controllers);
          AiConversationRegistry.instance.cacheForTesting(ctrl);
          await tester.runAsync(() => AiConversationStore.saveLastActiveId(id));
          await tester.pumpWidget(MaterialApp(
              theme: ThemeData(brightness: brightness),
              builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!),
              home: const AiChatPage()));
          await _wait(
              tester,
              () => find
                  .byKey(const ValueKey('ai-message-input'))
                  .evaluate()
                  .isNotEmpty);
          await _frames(tester);
          final input = find.byKey(const ValueKey('ai-message-input'));
          final send = find.byKey(const ValueKey('ai-message-send'));
          await tester.enterText(input, 'first instruction');
          await _tap(tester, send);
          await _wait(tester, () => queries.length == 1 && ctrl.isLoading);
          expect(tester.widget<FilledButton>(send).onPressed, isNotNull,
              reason:
                  'first UI send must release preparation while HTTP waits');
          expect(tester.widget<TextField>(input).enabled, isNot(false));
          final sink = ctrl.captureStreamSinkForTesting();
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 90)));
          sink(reasoning: '${List.filled(20, '真实思考增量').join('\n')}\n');
          await _frames(tester, 30);
          final list = find.byType(ScrollablePositionedList);
          final scroll =
              tester.widget<ScrollablePositionedList>(list).scrollController;
          expect(scroll.offset, closeTo(scroll.position.maxScrollExtent, 2));

          // The small first drag is within the old 200dp follow threshold. It
          // must cancel a previously scheduled delta timer immediately.
          await tester.timedDrag(
              list, const Offset(0, 120), const Duration(milliseconds: 500));
          await _frames(tester, 25);
          expect(
              find.byKey(const ValueKey('ai-scroll-latest')), findsOneWidget);
          final readingOffset = scroll.offset;
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 90)));
          sink(reasoning: '${List.filled(20, '继续生成仍可阅读旧消息').join('\n')}\n');
          await _frames(tester, 30);
          expect(scroll.offset, closeTo(readingOffset, 2),
              reason: 'new reasoning must not move the historical viewport');
          await tester.timedDrag(
              list, const Offset(0, -1800), const Duration(milliseconds: 700));
          await _frames(tester, 25);
          expect(find.byKey(const ValueKey('ai-scroll-latest')), findsNothing,
              reason: 'manual arrival at bottom resumes following');
          await tester.timedDrag(
              list, const Offset(0, 320), const Duration(milliseconds: 500));
          await _frames(tester, 20);
          final latest =
              tester.getRect(find.byKey(const ValueKey('ai-scroll-latest')));
          final queueFab =
              tester.getRect(find.byKey(const ValueKey('ai-download-queue')));
          expect(latest.center.dx, closeTo(queueFab.center.dx, 1));
          expect(latest.bottom, lessThanOrEqualTo(queueFab.top - 8));
          await _tap(tester, find.byKey(const ValueKey('ai-scroll-latest')));
          await _frames(tester, 20);
          expect(scroll.offset, closeTo(scroll.position.maxScrollExtent, 2));

          await tester.showKeyboard(input);
          tester.view.viewInsets = FakeViewPadding(bottom: viewport.keyboard);
          await _frames(tester);
          expect(tester.getRect(input).bottom,
              lessThanOrEqualTo(viewport.size.height - viewport.keyboard));
          expect(tester.getRect(send).overlaps(tester.getRect(input)), isFalse);
          final download = find.byKey(const ValueKey('ai-download-queue'));
          expect(
              tester.getRect(download).overlaps(tester.getRect(send)), isFalse);
          expect(tester.getRect(download).overlaps(tester.getRect(input)),
              isFalse);
          expect(send.hitTestable(), findsOneWidget);
          const queued = 'second queued & 中文 + # 尾';
          await tester.enterText(input, queued);
          await _tap(tester, send);
          await _wait(tester, () => ctrl.queuedCount == 1);
          expect(queries, ['first instruction']);
          expect(_lastQuery(captured.single), 'first instruction');
          expect(ctrl.queuedMessages.single.text, queued);
          expect(
              find.byKey(const ValueKey('ai-queued-status')), findsOneWidget);
          final tags = find.byKey(const ValueKey('ai-composer-tags'));
          final tagRect = tester.getRect(tags);
          final queueRect =
              tester.getRect(find.byKey(const ValueKey('ai-queued-status')));
          expect(queueRect.bottom, lessThanOrEqualTo(tagRect.top));
          expect(queueRect.overlaps(tagRect), isFalse);
          expect(tagRect.overlaps(tester.getRect(input)), isFalse);
          expect(find.widgetWithText(InputChip, '#甲标签').hitTestable(),
              findsOneWidget);
          expect(tester.widget<TextField>(input).controller!.text, isEmpty);
          // Queue expansion and actual chip deletion stay accessible under
          // keyboard insets without mutating an already queued snapshot.
          final queueList = find.byKey(const ValueKey('ai-queued-list'));
          final queuedText =
              find.descendant(of: queueList, matching: find.text(queued)).first;
          await _tap(tester, queuedText);
          expect(
              find.descendant(
                  of: queueList,
                  matching: find.widgetWithText(SelectableText, queued)),
              findsOneWidget);
          expect(
              tester
                  .getRect(find.byKey(const ValueKey('ai-queued-status')))
                  .overlaps(tester.getRect(tags)),
              isFalse);
          final deleteTag = find.descendant(
              of: find.widgetWithText(InputChip, '#甲标签'),
              matching: find.byIcon(Icons.close));
          await _tap(tester, deleteTag);
          expect(find.widgetWithText(InputChip, '#甲标签'), findsNothing);
          expect(ctrl.queuedMessages.single.text, queued);
          await _tap(tester, queuedText);
          FocusManager.instance.primaryFocus?.unfocus();
          tester.view.viewInsets = FakeViewPadding.zero;
          await _frames(tester);
          expect(find.byKey(const ValueKey('ai-busy-send-mode')), findsNothing);
          const imeQueued = 'IME ordinary queued';
          await tester.enterText(input, imeQueued);
          await tester.testTextInput.receiveAction(TextInputAction.send);
          await _wait(tester, () => ctrl.queuedCount == 2);
          expect(ctrl.queuedMessages.last.isSteer, isFalse);
          const steer = 'third immediate guidance';
          await tester.enterText(input, steer);
          await tester.pump();
          await tester.longPress(send);
          await _wait(tester, () => ctrl.queuedCount == 3);
          expect(queries, ['first instruction']);
          expect(ctrl.queuedMessages.first.isSteer, isTrue);
          expect(ctrl.queuedMessages.first.text, steer);
          final imeId = ctrl.queuedMessages.last.pendingId;
          final arrow = find.byKey(ValueKey('ai-queued-steer-$imeId'));
          await tester.scrollUntilVisible(arrow, 56,
              scrollable: find.descendant(
                  of: find.byKey(const ValueKey('ai-queued-list')),
                  matching: find.byType(Scrollable)),
              maxScrolls: 10);
          await _frames(tester, 6);
          await _tap(tester, arrow);
          expect(ctrl.queuedMessages[1].pendingId, imeId);
          expect(ctrl.queuedMessages[1].isSteer, isTrue);
          expect(ctrl.queuedCount, 3);
          sink(reasoning: '已取消请求的晚到片段不应显示');
          expect(
              ctrl.displayMessages
                  .any((m) => m.reasoningText?.contains('已取消请求的晚到片段') ?? false),
              isFalse);
          gate.complete(const LlmResponse(content: '旧请求迟到正文'));
          await _wait(
              tester,
              () =>
                  queries.length == 4 &&
                  !ctrl.isLoading &&
                  ctrl.queuedCount == 0);
          expect(queries, ['first instruction', steer, imeQueued, queued]);
          expect(ctrl.displayMessages.any((m) => m.text == '旧请求迟到正文'), isFalse);
          expect(
              ctrl.displayMessages.where(
                  (m) => m.type == AiChatMessageType.user && m.text == queued),
              hasLength(1));
          expect(
              ctrl.displayMessages.where(
                  (m) => m.type == AiChatMessageType.user && m.text == steer),
              hasLength(1));
          await tester.pumpWidget(const SizedBox.shrink());
          await _frames(tester, 6);
        });
      }
    }
  }

  testWidgets(
      'idle empty/image/source shows send; active empty shows pause; stop keeps queued text unsent',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    appdata.settings[aiModelSupportsVisionSettingIndex] = '1';
    const id = '073-image-tags-stop';
    final gate = Completer<LlmResponse>();
    final captured = <List<LlmMessage>>[];
    final ctrl = AiConversationController.restoreForTesting({
      'id': id,
      'title': id,
      'version': 2,
      'displayMessages': [],
      'history': [],
    }, chatRequestForTesting: (messages,
        {tools, conversationHash, turn, round}) async {
      captured.add(List.of(messages));
      return gate.future;
    });
    controllers.add(ctrl);
    _cleanUpControllerAfterTest(tester, ctrl, gate, controllers);
    AiConversationRegistry.instance.cacheForTesting(ctrl);
    await tester.runAsync(() => AiConversationStore.saveLastActiveId(id));
    final file = File('${directory.path}/neutral.png');
    await tester.runAsync(() => file.writeAsBytes(img.encodePng(
        img.Image(width: 8, height: 8)..setPixelRgba(0, 0, 20, 40, 80, 255))));
    FilePicker? previousPicker;
    try {
      previousPicker = FilePicker.platform;
    } catch (_) {}
    FilePicker.platform = _NeutralPicker(file);
    addTearDown(() {
      if (previousPicker != null) FilePicker.platform = previousPicker;
    });
    await tester.pumpWidget(const MaterialApp(home: AiChatPage()));
    final input = find.byKey(const ValueKey('ai-message-input'));
    final send = find.byKey(const ValueKey('ai-message-send'));
    await _wait(tester, () => input.evaluate().isNotEmpty);
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
    expect(
        find.descendant(of: send, matching: find.text('发送')), findsOneWidget);
    expect(
        find.descendant(of: send, matching: find.byIcon(Icons.pause_rounded)),
        findsNothing);
    await _tap(tester, find.byTooltip('提示词标签'));
    final source = find.widgetWithText(FilterChip, '#搜jm');
    await tester.ensureVisible(source);
    await _frames(tester, 6);
    await _tap(tester, source);
    await tester.tapAt(tester.getCenter(input));
    await _frames(tester, 6);
    expect(find.widgetWithText(InputChip, '#搜jm'), findsOneWidget);
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
    await _tap(tester, find.byTooltip('发送图片'));
    await _frames(tester, 8);
    expect(find.byWidgetPredicate((w) => w is Image && w.image is FileImage),
        findsOneWidget);
    await tester.enterText(input, '   \n');
    await tester.pump();
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await _frames(tester, 6);
    expect(captured, isEmpty);
    expect(find.widgetWithText(InputChip, '#搜jm'), findsOneWidget);
    expect(file.existsSync(), isTrue);
    expect(
        find.descendant(of: send, matching: find.text('发送')), findsOneWidget);
    expect(
        find.descendant(of: send, matching: find.byIcon(Icons.pause_rounded)),
        findsNothing);
    await tester.enterText(input, '请查看这张中性图片');
    await _tap(tester, send);
    await _wait(tester, () => captured.length == 1 && ctrl.isLoading);
    final user = captured.single.lastWhere((m) => m.role == 'user');
    expect(user.imagePaths, hasLength(1));
    expect(jsonDecode(user.content!)['turn_context']['online_sources'], ['jm']);
    expect(File(resolveAiAttachmentPath(user.imagePaths.single)).existsSync(),
        isTrue);
    const queued = '停止后保留的完整待发正文';
    await tester.enterText(input, queued);
    await _tap(tester, send);
    await _wait(tester, () => ctrl.queuedCount == 1);
    expect(
        find.descendant(of: send, matching: find.byIcon(Icons.pause_rounded)),
        findsOneWidget);
    await _tap(tester, send);
    expect(ctrl.queuedCount, 0);
    gate.complete(const LlmResponse(content: 'late cancelled reply'));
    await _wait(tester, () => !ctrl.isLoading);
    expect(captured, hasLength(1));
    expect(
        find.descendant(of: send, matching: find.text('发送')), findsOneWidget);
    expect(
        find.descendant(of: send, matching: find.byIcon(Icons.pause_rounded)),
        findsNothing);
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
    expect(ctrl.displayMessages.any((m) => m.text == 'late cancelled reply'),
        isFalse);
    final pending = ctrl.displayMessages.singleWhere((m) =>
        m.toolData is Map && (m.toolData as Map)['queued_text'] == queued);
    expect((pending.toolData as Map)['queued_status'], 'cancelled');
    expect(pending.text, contains(queued));
    expect(File(resolveAiAttachmentPath(user.imagePaths.single)).existsSync(),
        isTrue);
  });

  testWidgets('reading old history then UI clear resets follow and Registry id',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const oldId = 'ui-clear-history-follow';
    final gate = Completer<LlmResponse>();
    final captured = <List<LlmMessage>>[];
    final ctrl = AiConversationController.restoreForTesting({
      'id': oldId,
      'title': oldId,
      'version': 2,
      'displayMessages': List.generate(
          40,
          (i) => AiChatMessage.assistant(
                  '旧会话 $i ${List.filled(8, '历史正文保留阅读位置').join(' ')}')
              .toJson()),
      'history': [LlmMessage.user('old model context').toJson()],
    }, chatRequestForTesting: (messages,
        {tools, conversationHash, turn, round}) async {
      captured.add(List.of(messages));
      return await gate.future;
    });
    controllers.add(ctrl);
    _cleanUpControllerAfterTest(tester, ctrl, gate, controllers);
    final registry = AiConversationRegistry.instance;
    registry.cacheForTesting(ctrl);
    await tester.runAsync(() => AiConversationStore.saveLastActiveId(oldId));
    await tester.pumpWidget(const MaterialApp(home: AiChatPage()));
    final input = find.byKey(const ValueKey('ai-message-input'));
    await _wait(tester, () => input.evaluate().isNotEmpty);
    await _frames(tester);
    final list = find.byType(ScrollablePositionedList);
    await tester.timedDrag(
        list, const Offset(0, 240), const Duration(milliseconds: 500));
    await _frames(tester, 25);
    expect(find.byKey(const ValueKey('ai-scroll-latest')), findsOneWidget);
    await tester.enterText(input, '尚未发送的草稿');
    await _tap(tester, find.widgetWithIcon(IconButton, Icons.delete_outline));
    final newId = ctrl.conversationId!;
    expect(newId, isNot(oldId));
    expect(registry.containsForTesting(oldId), isFalse);
    expect(registry.containsForTesting(newId), isTrue);
    expect(registry.hasLoadingListenerForTesting(oldId), isFalse);
    expect(registry.hasLoadingListenerForTesting(newId), isTrue);
    expect(ctrl.displayMessages, isEmpty);
    expect(tester.widget<TextField>(input).controller!.text, '尚未发送的草稿');
    expect(find.byKey(const ValueKey('ai-scroll-latest')), findsNothing);
    await tester.enterText(input, 'new conversation instruction');
    await _tap(tester, find.byKey(const ValueKey('ai-message-send')));
    await _wait(tester, () => captured.length == 1 && ctrl.isLoading);
    expect(_lastQuery(captured.single), 'new conversation instruction');
    expect(
        captured.single.any((m) => m.content == 'old model context'), isFalse);
    expect(registry.loadingIds, contains(newId));
    expect(registry.loadingIds, isNot(contains(oldId)));
    final sink = ctrl.captureStreamSinkForTesting();
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 90)));
    sink(reasoning: List.filled(80, '新会话思考恢复自动跟随').join('\n'));
    await _frames(tester, 40);
    final scroll =
        tester.widget<ScrollablePositionedList>(list).scrollController;
    expect(scroll.offset, closeTo(scroll.position.maxScrollExtent, 2),
        reason: 'clearing a historical view must restore following');
    expect(find.byKey(const ValueKey('ai-scroll-latest')), findsNothing);
    gate.complete(const LlmResponse(content: '新会话完成'));
    await _wait(tester, () => !ctrl.isLoading);
  });

  testWidgets(
      'latest Drawer selection wins and deleted pending target cannot attach late',
      (tester) async {
    const initialId = 'ui-load-initial';
    const slowId = 'ui-load-slow';
    const latestId = 'ui-load-latest';
    const deletedId = 'ui-load-deleted';
    const records = {
      initialId: 'Initial conversation',
      slowId: 'Slow conversation',
      latestId: 'Latest conversation',
      deletedId: 'Deleted conversation',
    };
    await tester.runAsync(() async {
      for (final entry in records.entries) {
        await AiConversationStore.save(
            id: entry.key,
            title: entry.value,
            createdAt: DateTime(2026, 1, 1),
            displayMessages: [AiChatMessage.assistant('${entry.value} body')],
            history: const []);
      }
      await AiConversationStore.saveLastActiveId(initialId);
    });
    final registry = AiConversationRegistry.instance;
    for (final id in [initialId, latestId]) {
      final ctrl = AiConversationController.restoreForTesting({
        'id': id,
        'title': records[id],
        'version': 2,
        'displayMessages': [
          AiChatMessage.assistant('${records[id]} body').toJson()
        ],
        'history': <dynamic>[],
      });
      controllers.add(ctrl);
      registry.cacheForTesting(ctrl);
      _cleanUpControllerAfterTest(
          tester, ctrl, Completer<LlmResponse>(), controllers);
    }
    final slowGate = Completer<void>();
    final deletedGate = Completer<void>();
    final reads = <String>[];
    AiConversationStore.afterConversationReadForTesting = (id) async {
      reads.add(id);
      if (id == slowId) await slowGate.future;
      if (id == deletedId) await deletedGate.future;
    };
    addTearDown(() async {
      AiConversationStore.afterConversationReadForTesting = null;
      if (!slowGate.isCompleted) slowGate.complete();
      if (!deletedGate.isCompleted) deletedGate.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      await _frames(tester, 10);
    });
    await tester.pumpWidget(const MaterialApp(home: AiChatPage()));
    final input = find.byKey(const ValueKey('ai-message-input'));
    await _wait(tester, () => input.evaluate().isNotEmpty);
    await _frames(tester);

    Future<void> openDrawer() async {
      await _tap(tester, find.widgetWithIcon(IconButton, Icons.menu));
      await _frames(tester, 20);
      await _wait(
          tester, () => find.text(records[deletedId]!).evaluate().isNotEmpty);
    }

    await openDrawer();
    await _tap(tester, find.text(records[slowId]!));
    await _wait(tester, () => reads.contains(slowId));
    await _frames(tester, 20);
    await openDrawer();
    await _tap(tester, find.text(records[latestId]!));
    await _wait(tester,
        () => find.text('${records[latestId]} body').evaluate().isNotEmpty);
    await _frames(tester, 20);
    await tester.enterText(input, 'Latest owner draft');
    slowGate.complete();
    await _wait(tester, () => registry.containsForTesting(slowId));
    await _frames(tester, 20);
    final slowCtrl = await tester.runAsync(() => registry.getOrCreate(slowId));
    controllers.add(slowCtrl!);
    _cleanUpControllerAfterTest(
        tester, slowCtrl, Completer<LlmResponse>(), controllers);
    expect(find.text('${records[latestId]} body'), findsOneWidget);
    expect(find.text('${records[slowId]} body'), findsNothing);
    expect(
        tester.widget<TextField>(input).controller!.text, 'Latest owner draft');
    expect(
        await tester.runAsync(AiConversationStore.loadLastActiveId), latestId);

    await openDrawer();
    await _tap(tester, find.text(records[deletedId]!));
    await _wait(tester, () => reads.contains(deletedId));
    await _frames(tester, 20);
    await openDrawer();
    final row = find.ancestor(
        of: find.text(records[deletedId]!), matching: find.byType(ListTile));
    await _tap(tester,
        find.descendant(of: row, matching: find.byIcon(Icons.more_vert)));
    await _frames(tester, 20);
    await _tap(tester, find.text('删除'));
    await _frames(tester, 20);
    await _tap(tester, find.widgetWithText(TextButton, '删除'));
    deletedGate.complete();
    await _wait(
        tester,
        () => !File('${App.dataPath}/ai_conversations/$deletedId.json')
            .existsSync());
    await _frames(tester, 20);
    Navigator.of(tester.element(find.byType(Drawer))).pop();
    await _frames(tester, 20);
    expect(registry.containsForTesting(deletedId), isFalse);
    expect(find.text('${records[latestId]} body'), findsOneWidget);
    expect(
        tester.widget<TextField>(input).controller!.text, 'Latest owner draft');
    expect(
        await tester.runAsync(AiConversationStore.loadLastActiveId), latestId);
    expect(reads, [slowId, deletedId],
        reason:
            'two real JSON reads; cached selections do not use a fake page');
  });

  testWidgets(
      'real AI settings Chinese switch defaults off, persists and reloads',
      (tester) async {
    appdata.settings[aiCapabilitySearchOnlineSettingIndex] = '1';
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SettingsPage(
                initialPage: 6,
                packageInfoLoader: () async => PackageInfo(
                    appName: 'fixture',
                    packageName: 'fixture',
                    version: '1',
                    buildNumber: '1')))));
    await _frames(tester);
    final provider = find.text('Provider 配置');
    await tester.ensureVisible(provider);
    await _frames(tester);
    await _tap(tester, provider);
    final setting = find.byKey(const ValueKey('ai-chinese-reasoning-setting'));
    await tester.ensureVisible(setting);
    await _frames(tester);
    expect(tester.widget<SwitchListTile>(setting).value, isFalse);
    await _tap(tester, setting);
    await _wait(tester, () => isAiChineseReasoningEnabled);
    expect(
        (await SharedPreferences.getInstance()).getStringList('settings')![174],
        '1');
    final loaded = Appdata();
    await tester.runAsync(
        () async => loaded.readSettings(await SharedPreferences.getInstance()));
    expect(readAiChineseReasoningEnabled(loaded.settings), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await _frames(tester, 5);
  });
}
