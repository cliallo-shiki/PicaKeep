import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:picakeep/foundation/download_enqueue_receipt.dart';
import 'package:picakeep/network/res.dart';

@immutable
class BatchDownloadEntry {
  const BatchDownloadEntry({
    required this.key,
    required this.title,
    required this.enqueue,
  });

  final String key;
  final String title;
  final Future<Res<bool>> Function() enqueue;
}

typedef BatchDownloadPlanPreparation = Future<BatchDownloadPlan?> Function(
  bool Function() isCurrent,
);

typedef BatchDownloadPlanSelection = Future<BatchDownloadEntry?> Function(
  BuildContext context,
  bool Function() isCurrent,
);

@immutable
class BatchDownloadPlan {
  const BatchDownloadPlan({
    required this.key,
    required this.title,
    required this.selectForEnqueue,
  });

  final String key;
  final String title;

  /// Runs only after the user presses Download. Multi-chapter plans may open
  /// their chapter picker here; a null result means that picker was canceled.
  final BatchDownloadPlanSelection selectForEnqueue;
}

enum BatchDownloadPreparationState { preparing, ready, failed }

@immutable
class BatchDownloadSelection {
  const BatchDownloadSelection({
    required this.key,
    required this.title,
    required this.state,
    this.error,
  });

  final String key;
  final String title;
  final BatchDownloadPreparationState state;
  final String? error;
}

@immutable
class BatchDownloadResult {
  const BatchDownloadResult({required this.entry, required this.result});

  final BatchDownloadEntry entry;
  final Res<bool> result;

  bool get succeeded => !result.error && result.dataOrNull == true;

  DownloadEnqueueReceipt? get enqueueReceipt =>
      result.subData is DownloadEnqueueReceipt
          ? result.subData as DownloadEnqueueReceipt
          : null;

  /// A successful existing receipt is a no-op, not newly queued work.
  bool get alreadyPresent =>
      succeeded && enqueueReceipt?.status == DownloadEnqueueStatus.existing;

  /// Legacy successful callbacks without a receipt remain countable as enqueued.
  bool get wasEnqueued => succeeded && !alreadyPresent;
}

class _BatchDownloadItem {
  _BatchDownloadItem.entry(BatchDownloadEntry value, this.sessionGeneration)
      : key = value.key,
        title = value.title,
        entry = value,
        prepare = null,
        state = BatchDownloadPreparationState.ready;

  _BatchDownloadItem.plan({
    required this.key,
    required this.title,
    required this.prepare,
    required this.sessionGeneration,
  }) : state = BatchDownloadPreparationState.preparing;

  final String key;
  String title;
  BatchDownloadEntry? entry;
  BatchDownloadPlan? plan;
  final BatchDownloadPlanPreparation? prepare;
  final int sessionGeneration;
  BatchDownloadPreparationState state;
  String? error;
  int generation = 0;
  Completer<void>? preparationCompletion;
}

/// Page-scoped pending download intents. Items contain stable identity and
/// callbacks, never a card or a BuildContext.
class BatchDownloadSession extends ChangeNotifier {
  static const int preparationConcurrency = 2;

  final Map<String, _BatchDownloadItem> _items = {};
  final List<_BatchDownloadItem> _preparationQueue = [];
  bool _active = false;
  bool _submitting = false;
  bool _disposed = false;
  int _pendingSelections = 0;
  int _activePreparations = 0;
  int _generation = 0;

  bool get isActive => _active;
  bool get isSubmitting => _submitting;
  bool get isPreparing => _items.values
      .any((item) => item.state == BatchDownloadPreparationState.preparing);

  /// Retained for older callers that still open a picker during selection.
  bool get isResolvingSelection => _pendingSelections > 0;

  int get selectedCount => _items.length;
  List<BatchDownloadEntry> get entries => List<BatchDownloadEntry>.unmodifiable(
        _items.values.map((item) => item.entry).whereType<BatchDownloadEntry>(),
      );

  List<BatchDownloadSelection> get selections =>
      List<BatchDownloadSelection>.unmodifiable(_items.values.map(
        (item) => BatchDownloadSelection(
          key: item.key,
          title: item.title,
          state: item.state,
          error: item.error,
        ),
      ));

  bool contains(String key) => _items.containsKey(key);

  BatchDownloadPreparationState? preparationState(String key) =>
      _items[key]?.state;

  String? preparationError(String key) => _items[key]?.error;

  void begin() {
    if (_disposed || _active) return;
    _active = true;
    _generation++;
    notifyListeners();
  }

  /// Selects immediately, then prepares this work independently in the
  /// bounded background queue. Repeated keys are not prepared twice.
  bool select({
    required String key,
    required String title,
    required BatchDownloadPlanPreparation prepare,
  }) {
    if (_disposed || key.isEmpty || _items.containsKey(key)) return false;
    if (!_active) begin();
    final item = _BatchDownloadItem.plan(
      key: key,
      title: title,
      prepare: prepare,
      sessionGeneration: _generation,
    );
    _items[key] = item;
    _queuePreparation(item);
    notifyListeners();
    _pumpPreparations();
    return true;
  }

  /// Repeats only failed background preparation; it never opens a chapter
  /// picker or submits a download.
  bool retryPreparation(String key) {
    final item = _items[key];
    if (_disposed ||
        item == null ||
        item.prepare == null ||
        item.state != BatchDownloadPreparationState.failed ||
        _submitting) {
      return false;
    }
    item.state = BatchDownloadPreparationState.preparing;
    item.error = null;
    item.plan = null;
    item.generation++;
    _queuePreparation(item);
    notifyListeners();
    _pumpPreparations();
    return true;
  }

  bool stage(BatchDownloadEntry entry) {
    if (_disposed || entry.key.isEmpty) return false;
    if (!_active) begin();
    final previous = _items[entry.key];
    if (previous != null) _invalidate(previous);
    _items[entry.key] = _BatchDownloadItem.entry(entry, _generation);
    notifyListeners();
    return true;
  }

  bool remove(String key) {
    if (_disposed) return false;
    final item = _items.remove(key);
    if (item == null) return false;
    _invalidate(item);
    _prunePreparationQueue();
    if (_items.isEmpty && _pendingSelections == 0) {
      _active = false;
      _generation++;
    }
    notifyListeners();
    return true;
  }

  /// Compatibility path for existing single-work callers.
  Future<bool> stageAfterSelection({
    required String key,
    required Future<BatchDownloadEntry?> Function() select,
  }) async {
    if (_disposed || !_active || _submitting || _pendingSelections > 0) {
      return false;
    }
    final generation = _generation;
    _pendingSelections++;
    notifyListeners();
    try {
      final entry = await select();
      if (_disposed || !_active || _submitting || generation != _generation) {
        return false;
      }
      if (entry == null) {
        if (_items.remove(key) != null) notifyListeners();
        return false;
      }
      if (entry.key != key) return false;
      return stage(entry);
    } finally {
      if (!_disposed && generation == _generation) {
        _pendingSelections--;
        notifyListeners();
      }
    }
  }

  bool cancel() {
    if (_disposed) return false;
    for (final item in _items.values) {
      _invalidate(item);
    }
    _items.clear();
    _preparationQueue.clear();
    _active = false;
    _pendingSelections = 0;
    _generation++;
    notifyListeners();
    return true;
  }

  /// Waits for background preparation and processes the snapshot in selection
  /// order. A canceled chapter picker keeps its prepared plan for a later retry
  /// and does not prevent later selected works from continuing.
  Future<List<BatchDownloadResult>> enqueueAll({BuildContext? context}) async {
    if (_disposed || _submitting || _pendingSelections > 0 || _items.isEmpty) {
      return const [];
    }
    final pending = List<_BatchDownloadItem>.of(_items.values);
    _submitting = true;
    notifyListeners();
    final results = <BatchDownloadResult>[];
    try {
      for (final item in pending) {
        if (!_isItemCurrent(item)) continue;
        if (item.state == BatchDownloadPreparationState.preparing) {
          await item.preparationCompletion?.future;
        }
        if (!_isItemCurrent(item)) continue;
        if (item.state == BatchDownloadPreparationState.failed) {
          results.add(_failureResult(item, item.error ?? '作品信息准备失败'));
          continue;
        }

        var entry = item.entry;
        final plan = item.plan;
        if (plan != null) {
          if (context == null || !context.mounted) {
            results.add(_failureResult(item, '无法打开章节选择器'));
            continue;
          }
          try {
            entry = await plan.selectForEnqueue(
              context,
              () => _isItemCurrent(item),
            );
          } catch (error) {
            if (_isItemCurrent(item)) {
              item.error = '章节选择失败：$error';
              notifyListeners();
              results.add(_failureResult(item, item.error!));
            }
            continue;
          }
          if (!_isItemCurrent(item)) continue;
          if (entry == null) continue;
          if (entry.key != item.key) {
            item.error = '作品标识已变化，请重新选择';
            results.add(_failureResult(item, item.error!));
            notifyListeners();
            continue;
          }
        }

        if (entry == null) continue;
        Res<bool> result;
        try {
          result = await entry.enqueue();
        } catch (error) {
          result = Res<bool>.error('加入下载队列失败：$error');
        }
        results.add(BatchDownloadResult(entry: entry, result: result));
        if (!_isItemCurrent(item)) continue;
        if (!result.error && result.dataOrNull == true) {
          _items.remove(item.key);
          notifyListeners();
        } else {
          item.error = result.errorMessageWithoutNull;
          notifyListeners();
        }
      }
    } finally {
      _submitting = false;
      if (_items.isEmpty && _pendingSelections == 0) {
        _active = false;
        _generation++;
      }
      if (!_disposed) notifyListeners();
    }
    return List<BatchDownloadResult>.unmodifiable(results);
  }

  void _queuePreparation(_BatchDownloadItem item) {
    item.preparationCompletion = Completer<void>();
    _preparationQueue.add(item);
  }

  void _pumpPreparations() {
    while (!_disposed &&
        _activePreparations < preparationConcurrency &&
        _preparationQueue.isNotEmpty) {
      final item = _preparationQueue.removeAt(0);
      if (!_isItemCurrent(item) ||
          item.state != BatchDownloadPreparationState.preparing) {
        _completePreparation(item);
        continue;
      }
      _activePreparations++;
      unawaited(_runPreparation(item));
    }
  }

  Future<void> _runPreparation(_BatchDownloadItem item) async {
    final generation = item.generation;
    final completion = item.preparationCompletion;
    bool isCurrent() => _isItemCurrent(item) && item.generation == generation;
    try {
      final plan = await item.prepare!(isCurrent);
      if (!isCurrent()) return;
      if (plan == null) throw StateError('无法准备该作品');
      if (plan.key != item.key) throw StateError('作品标识已变化');
      item.plan = plan;
      item.title = plan.title;
      item.state = BatchDownloadPreparationState.ready;
      item.error = null;
    } catch (error) {
      if (isCurrent()) {
        item.state = BatchDownloadPreparationState.failed;
        item.error = '读取作品信息失败：$error';
      }
    } finally {
      _completePreparation(item, completion);
      _activePreparations--;
      if (!_disposed) notifyListeners();
      _prunePreparationQueue();
      _pumpPreparations();
    }
  }

  void _prunePreparationQueue() {
    final queued = _preparationQueue.toList();
    _preparationQueue.clear();
    for (final item in queued) {
      if (_isItemCurrent(item) &&
          item.state == BatchDownloadPreparationState.preparing) {
        _preparationQueue.add(item);
      } else {
        _completePreparation(item);
      }
    }
  }

  void _invalidate(_BatchDownloadItem item) {
    item.generation++;
    _completePreparation(item);
  }

  void _completePreparation(_BatchDownloadItem item,
      [Completer<void>? completion]) {
    final target = completion ?? item.preparationCompletion;
    if (target != null && !target.isCompleted) target.complete();
  }

  bool _isItemCurrent(_BatchDownloadItem item) =>
      !_disposed &&
      _active &&
      item.sessionGeneration == _generation &&
      identical(_items[item.key], item);

  BatchDownloadResult _failureResult(_BatchDownloadItem item, String error) {
    final entry = item.entry ??
        BatchDownloadEntry(
          key: item.key,
          title: item.title,
          enqueue: () async => Res<bool>.error(error),
        );
    return BatchDownloadResult(
      entry: entry,
      result: Res<bool>.error(error),
    );
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final item in _items.values) {
      _invalidate(item);
    }
    _generation++;
    _active = false;
    _pendingSelections = 0;
    _items.clear();
    _preparationQueue.clear();
    super.dispose();
  }
}
