import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/components/operation_feedback.dart';

void main() {
  testWidgets(
      'accepted operations settle independently and navigation invalidates',
      (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      context = c;
      return const Scaffold(body: SizedBox());
    })));
    final tickets = List.generate(
        5,
        (i) => beginOperationFeedback(context, '等待 $i',
            kind: OperationFeedbackKind.download));
    await tester.pump();
    expect(find.text('另有 2 项操作'), findsOneWidget);
    tickets[4].finish('已在下载队列中', status: OperationFeedbackStatus.existing);
    tickets[3].finish('部分收藏夹失败', status: OperationFeedbackStatus.partial);
    await tester.pump();
    expect(find.text('部分收藏夹失败'), findsOneWidget);
    expect(tickets[0].isCurrent, isTrue);
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('新页'))));
    await tester.pump(const Duration(milliseconds: 150));
    tickets[0].finish('旧结果');
    await tester.pumpAndSettle();
    expect(find.text('旧结果'), findsNothing);
    expect(tickets[0].isCurrent, isFalse);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('identity invalidation and cancel never publish success',
      (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      context = c;
      return const Scaffold();
    })));
    var current = true;
    final ticket = beginOperationFeedback(context, '正在收藏',
        identityIsCurrent: () => current);
    current = false;
    ticket.finish('不应成功');
    await tester.pump();
    expect(find.text('不应成功'), findsNothing);
    final cancelled = beginOperationFeedback(context, '等待取消');
    cancelled.cancel();
    cancelled.finish('假成功');
    await tester.pump();
    expect(find.text('假成功'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('capsule fades and slides in over 180ms instead of popping',
      (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      context = c;
      return const Scaffold();
    })));
    showOperationFeedback(context, '已添加到本地收藏',
        kind: OperationFeedbackKind.localFavorite);

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final mid = _entranceOpacity(tester);
    expect(mid, greaterThan(0.0));
    expect(mid, lessThan(1.0));
    // The exit side must be untouched while the entrance is still running.
    expect(_exitOpacity(tester), 1.0);
    expect(_exitSizeFactor(tester), 1.0);

    await tester.pump(const Duration(milliseconds: 90));
    expect(find.text('已添加到本地收藏'), findsOneWidget);
    expect(_entranceOpacity(tester), 1.0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('retention expiry plays the exit before the entry disappears',
      (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      context = c;
      return const Scaffold();
    })));
    showOperationFeedback(context, '已加入网络收藏');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(find.text('已加入网络收藏'), findsOneWidget);

    // Retention for a plain success is 2s: the entry is still fully settled
    // one frame before it, and must not vanish on expiry alone.
    await tester.pump(const Duration(milliseconds: 1980));
    expect(find.text('已加入网络收藏'), findsOneWidget);
    expect(_exitOpacity(tester), 1.0);

    // The exit then runs for 240ms, so land partway through it: the entry must
    // still be on screen, but with its opacity and width already collapsing.
    // Asserting both pins the transition without locking in exact pixels.
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 24));
    expect(find.text('已加入网络收藏'), findsOneWidget);
    final midExit = _exitOpacity(tester);
    expect(midExit, lessThan(0.95));
    expect(midExit, greaterThan(0.05));
    expect(_exitSizeFactor(tester), lessThan(0.95));

    // ... and it is gone once the full 240ms has elapsed.
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('已加入网络收藏'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('reduced motion skips every transition', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      context = c;
      return const Scaffold();
    })));
    showOperationFeedback(context, '已添加到本地收藏',
        kind: OperationFeedbackKind.localFavorite);

    // A single frame is enough: the entrance must already be fully settled.
    await tester.pump();
    expect(_entranceOpacity(tester), 1.0);
    expect(find.text('已添加到本地收藏'), findsOneWidget);

    // ... and the exit removes the entry without waiting out 240ms.
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('已添加到本地收藏'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('disposing mid-exit releases the controllers without throwing',
      (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      context = c;
      return const Scaffold();
    })));
    showOperationFeedback(context, '已加入网络收藏');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));

    // Enter the exit window, then tear the whole tree down inside it. A
    // leaked Ticker or a controller disposed by the wrong owner surfaces here.
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('已加入网络收藏'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}

/// Opacity of the capsule's entrance fade.
///
/// `find.byType(FadeTransition)` also matches framework-internal fades, so the
/// capsule's own nodes carry keys and are looked up by key instead.
double _entranceOpacity(WidgetTester tester) => _fade(tester,
    const ValueKey('operation-feedback-entrance-opacity'));

/// Opacity of the capsule's exit fade (1.0 until the exit starts).
double _exitOpacity(WidgetTester tester) =>
    _fade(tester, const ValueKey('operation-feedback-exit-opacity'));

double _fade(WidgetTester tester, Key key) {
  final finder = find.byKey(key);
  expect(finder, findsOneWidget);
  return tester.widget<FadeTransition>(finder).opacity.value;
}

double _exitSizeFactor(WidgetTester tester) {
  final finder = find.byKey(const ValueKey('operation-feedback-exit-size'));
  expect(finder, findsOneWidget);
  return tester.widget<SizeTransition>(finder).sizeFactor.value;
}
