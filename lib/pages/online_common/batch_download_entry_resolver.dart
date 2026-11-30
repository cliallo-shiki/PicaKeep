import 'package:flutter/material.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/comic_source/declarative/bindings.dart';
import 'package:picakeep/components/operation_feedback.dart';
import 'package:picakeep/foundation/batch_download_session.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/download_enqueue_receipt.dart';
import 'package:picakeep/foundation/online_download_manager.dart';
import 'package:picakeep/network/base_comic.dart' show BaseComic, CustomComic;
import 'package:picakeep/network/res.dart';
import 'package:picakeep/network/eh_network/eh_main_network.dart'
    show EhNetwork;
import 'package:picakeep/network/eh_network/eh_models.dart' show Gallery;
import 'package:picakeep/network/jm_network/jm_network.dart' show JmNetwork;
import 'package:picakeep/network/komiic_network/komiic_network.dart'
    show KomiicNetwork;
import 'package:picakeep/network/nhentai_network/models.dart' show NhentaiComic;
import 'package:picakeep/network/nhentai_network/nhentai_main_network.dart'
    show NhentaiNetwork;
import 'package:picakeep/network/picacg_network/picacg_network.dart'
    show PicacgNetwork;
import 'package:picakeep/network/pixiv_network/pixiv_network.dart'
    show PixivNetwork;
import 'package:picakeep/pages/online_comic/chapter_download_selection.dart'
    show showOnlineChapterDownloadSelectionDeferred;
import 'package:picakeep/pages/online_comic/download_feedback.dart'
    show showDownloadEnqueueFeedback;

/// Optional page seam for tests that do not issue source requests.
typedef OnlineBatchDownloadPlanBuilder = Future<BatchDownloadPlan?> Function(
  ComicSource source,
  BaseComic comic,
  String key,
  bool Function() isCurrent,
);

/// Compatibility seam for callers that still resolve and choose immediately.
typedef OnlineBatchDownloadEntryBuilder = Future<BatchDownloadEntry?> Function(
  BuildContext context,
  ComicSource source,
  BaseComic comic,
  String key,
);

/// Loads only the selected work's details. Chapter status scans and the chapter
/// picker are deferred until the user's explicit Download action.
Future<BatchDownloadPlan?> prepareOnlineBatchDownloadPlan({
  required ComicSource source,
  required BaseComic comic,
  required String key,
  required bool Function() isCurrent,
}) async {
  final sourceGeneration = source.onlineGeneration;
  final account = source.data['token'];
  bool sourceIsCurrent() =>
      identical(ComicSource.find(source.key), source) &&
      source.onlineGeneration == sourceGeneration &&
      source.isEnabled &&
      (!source.requiresLogin || source.isLoggedIn) &&
      source.data['token'] == account;

  void checkCurrent() {
    if (!isCurrent()) return;
    if (!sourceIsCurrent()) {
      throw StateError('账号或来源已改变，请重新选择');
    }
  }

  switch (source.key.toLowerCase()) {
    case 'picacg':
      final result = await PicacgNetwork().getComicInfo(comic.id);
      checkCurrent();
      if (!isCurrent()) return null;
      if (result.error) throw StateError(result.errorMessageWithoutNull);
      final detail = result.data;
      return _chapterPlan(
        key: key,
        title: detail.title,
        sourceKey: source.key,
        chapterNames: detail.eps,
        candidateIds: <String>[detail.id, 'picacg${detail.id}'],
        sourceIsCurrent: sourceIsCurrent,
        enqueue: (indexes) => OnlineDownloadManager.instance
            .enqueuePicacg(detail, chapterIndexes: indexes),
      );
    case 'jm':
      final result = await JmNetwork().getComicInfo(comic.id);
      checkCurrent();
      if (!isCurrent()) return null;
      if (result.error) throw StateError(result.errorMessageWithoutNull);
      final detail = result.data;
      final chapters = List<String>.generate(
        detail.series.length,
        (index) => index < detail.epNames.length
            ? detail.epNames[index]
            : '第${index + 1}章',
      );
      return _chapterPlan(
        key: key,
        title: detail.title,
        sourceKey: source.key,
        chapterNames: chapters,
        candidateIds: <String>['jm${detail.id}'],
        sourceIsCurrent: sourceIsCurrent,
        enqueue: (indexes) => OnlineDownloadManager.instance
            .enqueueJm(detail, chapterIndexes: indexes),
      );
    case 'komiic':
      final result = await KomiicNetwork().getComicInfo(comic.id);
      checkCurrent();
      if (!isCurrent()) return null;
      if (result.error) throw StateError(result.errorMessageWithoutNull);
      final detail = result.data;
      return _chapterPlan(
        key: key,
        title: detail.title,
        sourceKey: source.key,
        chapterNames: detail.chapters
            .map((chapter) => chapter.displayName)
            .toList(growable: false),
        candidateIds: <String>['komiic${detail.id}'],
        sourceIsCurrent: sourceIsCurrent,
        enqueue: (indexes) => OnlineDownloadManager.instance
            .enqueueKomiic(detail, chapterIndexes: indexes),
      );
    case 'ehentai':
      final result = await EhNetwork().getGalleryInfo(comic.id);
      checkCurrent();
      if (!isCurrent()) return null;
      if (result.error) throw StateError(result.errorMessageWithoutNull);
      final Gallery detail = result.data;
      return _singleWorkPlan(
        key: key,
        title: detail.title,
        sourceIsCurrent: sourceIsCurrent,
        enqueue: () =>
            OnlineDownloadManager.instance.enqueueEhentaiForBatch(detail),
      );
    case 'nhentai':
      final result = await NhentaiNetwork().getComicInfo(comic.id);
      checkCurrent();
      if (!isCurrent()) return null;
      if (result.error) throw StateError(result.errorMessageWithoutNull);
      final NhentaiComic detail = result.data;
      return _singleWorkPlan(
        key: key,
        title: detail.title,
        sourceIsCurrent: sourceIsCurrent,
        enqueue: () =>
            OnlineDownloadManager.instance.enqueueNhentaiForBatch(detail),
      );
    case 'pixiv':
      final result = await PixivNetwork().getComicInfo(comic.id);
      checkCurrent();
      if (!isCurrent()) return null;
      if (result.error) throw StateError(result.errorMessageWithoutNull);
      final detail = result.data;
      return _singleWorkPlan(
        key: key,
        title: detail.title,
        sourceIsCurrent: sourceIsCurrent,
        enqueue: () =>
            OnlineDownloadManager.instance.enqueuePixivForBatch(detail),
      );
    default:
      final runtime = DeclarativeSources.runtimes[source.key];
      if (runtime == null || comic is! CustomComic) {
        throw UnsupportedError('该来源暂不支持批量下载');
      }
      final detail = await runtime.detail(comic.id);
      checkCurrent();
      if (!isCurrent()) return null;
      return _chapterPlan(
        key: key,
        title: detail.title,
        sourceKey: source.key,
        chapterNames: detail.chapters.values.toList(growable: false),
        candidateIds: <String>[runtime.downloadId(detail.id)],
        sourceIsCurrent: sourceIsCurrent,
        enqueue: (indexes) => OnlineDownloadManager.instance
            .enqueueDeclarative(runtime, detail, chapterIndexes: indexes),
      );
  }
}

/// Adapts a pre-resolved entry used by page tests to the deferred session API.
BatchDownloadPlan readyBatchDownloadPlan(BatchDownloadEntry entry) =>
    BatchDownloadPlan(
      key: entry.key,
      title: entry.title,
      selectForEnqueue: (context, isCurrent) async =>
          context.mounted && isCurrent() ? entry : null,
    );

/// Existing detail-page behavior remains available for legacy callers.
Future<BatchDownloadEntry?> resolveOnlineBatchDownloadEntry({
  required BuildContext context,
  required ComicSource source,
  required BaseComic comic,
  required String key,
  required bool Function() isCurrent,
}) async {
  final plan = await prepareOnlineBatchDownloadPlan(
    source: source,
    comic: comic,
    key: key,
    isCurrent: isCurrent,
  );
  if (plan == null || !context.mounted || !isCurrent()) return null;
  return plan.selectForEnqueue(context, isCurrent);
}

BatchDownloadPlan _singleWorkPlan({
  required String key,
  required String title,
  required bool Function() sourceIsCurrent,
  required Future<Res<bool>> Function() enqueue,
}) =>
    BatchDownloadPlan(
      key: key,
      title: title,
      selectForEnqueue: (context, isCurrent) async {
        if (!context.mounted || !isCurrent() || !sourceIsCurrent()) return null;
        return BatchDownloadEntry(key: key, title: title, enqueue: enqueue);
      },
    );

BatchDownloadPlan _chapterPlan({
  required String key,
  required String title,
  required String sourceKey,
  required List<String> chapterNames,
  required List<String> candidateIds,
  required bool Function() sourceIsCurrent,
  required Future<Res<bool>> Function(List<int> indexes) enqueue,
}) {
  if (chapterNames.isEmpty) {
    throw StateError('该作品没有可下载的章节');
  }
  final chapters = List<String>.unmodifiable(chapterNames);
  final candidates = List<String>.unmodifiable(candidateIds);
  return BatchDownloadPlan(
    key: key,
    title: title,
    selectForEnqueue: (context, isCurrent) async {
      if (!context.mounted || !isCurrent() || !sourceIsCurrent()) return null;
      final manager = OnlineDownloadManager.instance;
      var managerVersion = manager.version.value;
      var localDataVersion = App.localDataVersion.value;
      var statuses = await manager.chapterStatuses(
        sourceKey: sourceKey,
        candidateIds: candidates,
        chapterCount: chapters.length,
      );
      if (!context.mounted || !isCurrent() || !sourceIsCurrent()) return null;
      if (manager.version.value != managerVersion ||
          App.localDataVersion.value != localDataVersion) {
        managerVersion = manager.version.value;
        localDataVersion = App.localDataVersion.value;
        statuses = await manager.chapterStatuses(
          sourceKey: sourceKey,
          candidateIds: candidates,
          chapterCount: chapters.length,
        );
        if (!context.mounted || !isCurrent() || !sourceIsCurrent()) return null;
      }
      bool initialStatusesAreCurrent() =>
          manager.version.value == managerVersion &&
          App.localDataVersion.value == localDataVersion;

      final available = List<int>.generate(chapters.length, (i) => i)
          .where((index) =>
              (statuses[index] ?? ChapterDownloadStatus.available) ==
              ChapterDownloadStatus.available)
          .toList(growable: false);
      if (available.isEmpty) {
        if (statuses.values.contains(ChapterDownloadStatus.failed)) {
          showOperationFeedback(
            context,
            '当前没有可加入队列的章节',
            kind: OperationFeedbackKind.download,
            status: OperationFeedbackStatus.existing,
          );
        } else {
          showDownloadEnqueueFeedback(
            context,
            const Res<bool>(
              true,
              subData: DownloadEnqueueReceipt(DownloadEnqueueStatus.existing),
            ),
          );
        }
        return null;
      }

      final indexes = chapters.length > 1
          ? await showOnlineChapterDownloadSelectionDeferred(
              context,
              title: title,
              chapterNames: chapters,
              sourceKey: sourceKey,
              candidateIds: candidates,
              initialStatuses: statuses,
              initialStatusesAreCurrent: initialStatusesAreCurrent,
              refreshStatusesOnQueueChange: false,
            )
          : const <int>[0];
      if (!context.mounted ||
          !isCurrent() ||
          !sourceIsCurrent() ||
          indexes == null ||
          indexes.isEmpty) {
        return null;
      }
      return BatchDownloadEntry(
        key: key,
        title: title,
        enqueue: () => enqueue(indexes),
      );
    },
  );
}
