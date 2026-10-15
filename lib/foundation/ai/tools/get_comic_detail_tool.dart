import 'dart:async';
import 'package:picakeep/base.dart';

import 'package:picakeep/network/eh_network/eh_main_network.dart';
import 'package:picakeep/network/eh_network/eh_models.dart';
import 'package:picakeep/network/eh_network/get_gallery_id.dart';
import 'package:picakeep/network/jm_network/jm_network.dart';
import 'package:picakeep/network/komiic_network/komiic_network.dart';
import 'package:picakeep/network/nhentai_network/nhentai_main_network.dart';
import 'package:picakeep/network/picacg_network/picacg_network.dart';
import 'package:picakeep/network/pixiv_network/pixiv_network.dart';

import '../ai_sources.dart';
import '../ai_tool.dart';
import '../ai_settings.dart';
import '../../ai_cover_loader.dart';
import '../../download_author_resolver.dart';
import '../../untranslated_tags/untranslated_tag_coordinator.dart';

/// 四源通用的只读漫画详情查询工具。
///
/// 与 [download_comic_tool] 共用"按源+ID 查详情"的四源 switch，但本工具只读，
/// 不调用任何 `OnlineDownloadManager.instance.enqueueXxx`，不入队、不触发下载。
class GetComicDetailTool extends AiTool {
  const GetComicDetailTool();

  @override
  String get name => 'get_comic_detail';

  @override
  String get description =>
      '按源和漫画ID获取完整详情，仅查看不下载。默认仅返回文字和封面URL；找相似、核对系列或明确查看封面时可 include_cover=true，视觉开启才发送实际图片附件。';

  @override
  Map<String, Object?> get parametersSchema => const {
        'type': 'object',
        'properties': {
          'source': {
            'type': 'string',
            'enum': [
              aiSourcePicacg,
              aiSourceJm,
              aiSourceEhentai,
              aiSourceNhentai,
              aiSourcePixiv,
              aiSourceKomiic
            ],
          },
          'id': {'type': 'string', 'description': '漫画/画廊ID或ehentai完整链接'},
          'include_cover': {
            'type': 'boolean',
            'default': false,
            'description':
                '仅找相似、核对系列需要视觉比较或用户明确看封面时开启；普通搜索、详情、下载保持false。图片失败不影响详情文本，每用户轮含用户图最多4张。',
          },
        },
        'required': ['source', 'id'],
      };

  @override
  Future<AiToolResult> execute(Map<String, dynamic> args) async {
    return executeWithContext(
      args,
      AiToolExecutionContext(
          operationId: 'ai-direct-${DateTime.now().microsecondsSinceEpoch}'),
    );
  }

  @override
  Future<AiToolResult> executeWithContext(
    Map<String, dynamic> args,
    AiToolExecutionContext context,
  ) async {
    final source = normalizeAiSource(args['source']);
    final id = args['id']?.toString().trim() ?? '';
    if (source == null) return const AiToolResult.failure('unsupported source');
    if (id.isEmpty) return const AiToolResult.failure('id is required');
    if (source != aiSourceEhentai &&
        !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id)) {
      return const AiToolResult.failure('漫画ID不可包含URL或本地路径');
    }
    if (!isAiCapabilityEnabled(name)) {
      return const AiToolResult.failure('查看漫画详情能力已关闭');
    }
    final includeCover = args['include_cover'] == true;
    final AiCoverScope scope;
    try {
      // Text-only gallery links retain their existing pagination/warning
      // parameters. Identity uses the same gallery's canonical link; image
      // requests continue to require the strict, parameter-free form.
      final identityLink = source == aiSourceEhentai && !includeCover
          ? id.split(RegExp(r'[?#]')).first
          : id;
      scope = AiCoverScope.capture(source,
          galleryLink: source == aiSourceEhentai ? identityLink : null);
    } catch (error) {
      return AiToolResult.failure('无法查看此来源详情：$error');
    }

    switch (source) {
      case aiSourcePicacg:
        final res = await PicacgNetwork().getComicInfo(id);
        if (res.error) return AiToolResult.failure(res.errorMessageWithoutNull);
        return _finish(
            _picacgJson(res.data), res.data, context, scope, includeCover);
      case aiSourceJm:
        final normalizedId =
            id.replaceFirst(RegExp(r'^jm', caseSensitive: false), '');
        final res = await JmNetwork().getComicInfo(normalizedId);
        if (res.error) return AiToolResult.failure(res.errorMessageWithoutNull);
        return _finish(
            _jmJson(res.data), res.data, context, scope, includeCover);
      case aiSourceEhentai:
        final res = await EhNetwork().getGalleryInfo(id);
        if (res.error) return AiToolResult.failure(res.errorMessageWithoutNull);
        unawaited(_observeTags(
          source: aiSourceEhentai,
          comicId: getGalleryId(res.data.link),
          flatTags: flattenEhTags(res.data.tags),
          categorizedTags: res.data.tags,
          operationId: context.operationId,
        ));
        return _finish(
            _ehJson(res.data), res.data, context, scope, includeCover);
      case aiSourceNhentai:
        final normalizedId = id
            .replaceFirst(RegExp(r'^nhentai', caseSensitive: false), '')
            .replaceFirst(RegExp(r'^nh', caseSensitive: false), '');
        final res = await NhentaiNetwork().getComicInfo(normalizedId);
        if (res.error) return AiToolResult.failure(res.errorMessageWithoutNull);
        unawaited(_observeTags(
          source: aiSourceNhentai,
          comicId: res.data.id,
          flatTags: flattenEhTags(res.data.tags),
          categorizedTags: res.data.tags,
          operationId: context.operationId,
        ));
        return _finish(
            _nhentaiJson(res.data), res.data, context, scope, includeCover);
      case aiSourcePixiv:
        final normalizedId = id.replaceFirst(
          RegExp(r'^pixiv', caseSensitive: false),
          '',
        );
        final res = await PixivNetwork().getComicInfo(normalizedId);
        if (res.error) return AiToolResult.failure(res.errorMessageWithoutNull);
        return _finish(
            _pixivJson(res.data), res.data, context, scope, includeCover);
      case aiSourceKomiic:
        final res = await KomiicNetwork().getComicInfo(id);
        if (res.error) return AiToolResult.failure(res.errorMessageWithoutNull);
        return _finish(
            _komiicJson(res.data), res.data, context, scope, includeCover);
    }
    return const AiToolResult.failure('unsupported source');
  }

  Future<AiToolResult> _finish(
      Map<String, Object?> data,
      Object detail,
      AiToolExecutionContext context,
      AiCoverScope scope,
      bool includeCover) async {
    bool current() =>
        scope.isCurrent &&
        isAiCapabilityEnabled(name) &&
        (context.isCurrent?.call() ?? true) &&
        context.imageAbortSignal?.isAborted != true;
    if (!current()) return const AiToolResult.failure('来源、账号已改变或请求已停止，未使用晚到详情');
    AiToolResult text(String status, String message) => AiToolResult.success({
          ...data,
          'cover_status': status,
          'cover_message': message,
        });
    if (!includeCover) return text('not_requested', '仅获取详情文本和封面地址，尚未查看实际图片');
    if (!context.visionEnabled ||
        appdata.settings[aiModelSupportsVisionSettingIndex] != '1') {
      return text('vision_disabled', '当前模型未声明支持视觉；未发送封面图片，不能据URL判断画面');
    }
    try {
      final request = AiCoverRequest.fromDetail(detail);
      final identity = '${request.sourceKey}:${request.comicId}';
      data['cover_image_id'] = identity;
      if (context.hasImage?.call(identity) == true) {
        return text('attached', '本轮封面已在图片组中，复用已发送图片');
      }
      if (context.remainingImageSlots <= 0) {
        return text('limit', '本轮最多4张图片，已达上限，未获取封面');
      }
      final image =
          await loadAiCover(request, abortSignal: context.imageAbortSignal);
      bool imageCurrent() =>
          scope.isCurrent &&
          isAiCapabilityEnabled(name) &&
          request.isCurrent &&
          appdata.settings[aiModelSupportsVisionSettingIndex] == '1';
      if (!imageCurrent()) return text('unavailable', '来源、账号或视觉设置已改变，未发送图片');
      return AiToolResult(ok: true, data: {
        ...data,
        'cover_status': 'ready',
        'cover_message': '封面已读取，等待会话附件保存和发送',
      }, images: [
        AiToolImage(
            bytes: image.bytes,
            identity: identity,
            caption:
                '${request.sourceKey} / ${request.comicId} / ${data['title'] ?? ''}',
            isCurrent: imageCurrent)
      ]);
    } catch (_) {
      return text('failed', '封面读取失败、过大或请求已取消；详情文本仍可使用，未发送实际图片');
    }
  }

  Future<void> _observeTags({
    required String source,
    required String comicId,
    required Iterable<String> flatTags,
    required Map<String, List<String>> categorizedTags,
    required String operationId,
  }) async {
    if (operationId.trim().isEmpty || comicId.trim().isEmpty) return;
    try {
      await UntranslatedTagCoordinator.instance.observe(
        UntranslatedTagObservation(
          source: source,
          comicId: comicId,
          flat: flatTags,
          categorized: categorizedTags,
          operationId: operationId,
          context: 'ai-tool-detail',
        ),
      );
    } catch (_) {
      // Tag collection is side data and must never change tool results.
    }
  }

  Map<String, Object?> _picacgJson(PicacgComicItem comic) => {
        'source': aiSourcePicacg,
        'id': comic.id,
        'title': comic.title,
        'author': comic.author,
        'coverUrl': comic.path,
        'tags': comic.tags,
        'description': comic.detailDescription,
        'pageCount': comic.pagesCount,
        'chapterCount': comic.epsCount,
        'updateTime': comic.updatedAt,
        'likeCount': comic.likes,
      };

  Map<String, Object?> _jmJson(JmComicInfo comic) => {
        'source': aiSourceJm,
        'id': comic.id,
        'title': comic.title,
        'author': comic.author,
        'coverUrl': comic.coverUrl,
        'tags': comic.tags,
        'description': comic.description,
        'chapterCount': comic.series.length,
        'likeCount': comic.likes,
        'views': comic.views,
        'comments': comic.comments,
      };

  Map<String, Object?> _ehJson(Gallery gallery) => {
        'source': aiSourceEhentai,
        'id': getGalleryId(gallery.link),
        'title': gallery.title,
        'author': resolveEhAuthorsFromFlatTags(flattenEhTags(gallery.tags)),
        'uploader': gallery.uploader,
        'coverUrl': gallery.coverPath,
        'tags': flattenEhTags(gallery.tags),
        'pageCount': int.tryParse(gallery.maxPage),
        'updateTime': gallery.time,
        'stars': gallery.stars,
      };

  Map<String, Object?> _nhentaiJson(NhentaiComic comic) => {
        'source': aiSourceNhentai,
        'id': comic.id,
        'title': comic.title,
        'coverUrl': comic.cover,
        'author': resolveNhentaiAuthors(comic.tags),
        'tags': flattenEhTags(comic.tags),
        'pageCount': comic.thumbnails.length,
      };

  /// Pixiv 详情。`illustType == 2` 表示 Ugoira 动图（首版仅静态帧）。
  Map<String, Object?> _pixivJson(PixivComicInfo comic) => {
        'source': aiSourcePixiv,
        'id': comic.id,
        'title': comic.title,
        'author': comic.author,
        'authorId': comic.authorId,
        'coverUrl': comic.coverUrl,
        'tags': comic.tags,
        'description': comic.description,
        'pageCount': comic.pageCount,
        'illustType': comic.illustType,
        'isUgoira': comic.illustType == pixivIllustTypeUgoira,
        'likeCount': comic.likeCount,
        'viewCount': comic.viewCount,
        'width': comic.width,
        'height': comic.height,
        'updateTime': comic.uploadDate,
      };

  /// Komiic 详情。注意本源是**章节制**，没有总页数，改报章节数。
  Map<String, Object?> _komiicJson(KomiicComicInfo comic) => {
        'source': aiSourceKomiic,
        'id': comic.id,
        'title': comic.title,
        'author': comic.authors.join(', '),
        'coverUrl': comic.coverUrl,
        'tags': comic.tags,
        'description': comic.description,
        'status': comic.status,
        'year': comic.year,
        'chapterCount': comic.chapters.length,
        'chapters': comic.chapters
            .map((chapter) => {
                  'id': chapter.id,
                  'name': chapter.displayName,
                  'isBook': chapter.isBook,
                })
            .toList(),
        'views': comic.views,
        'favoriteCount': comic.favoriteCount,
        'updateTime': comic.updateTime,
      };
}

/// 把 namespace 分桶的 tags 拍平成 `namespace:tag` 列表。
///
/// 与 `Gallery._generateTags()`（`eh_models.dart`）保持同一约定，
/// nhentai 的 `Map<String, List<String>>` tags 结构与 eh 相同，复用此函数。
List<String> flattenEhTags(Map<String, List<String>> tags) {
  final res = <String>[];
  tags.forEach((namespace, values) {
    for (final value in values) {
      res.add('$namespace:$value');
    }
  });
  return res;
}
