import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:picakeep/foundation/comic_preview.dart';
import 'package:picakeep/foundation/image_loader/stream_image_provider.dart';
import 'package:picakeep/network/online_image/online_image_manager.dart';

/// 详情页「预览」区：venera `thumbnails.dart` 同款网格，**手动左右翻页**。
///
/// ## 形态
///
/// 横向 [PageView]：一页 = 一批 [pageSize] 个单元，左右滑动翻页，底部另有
/// 「上一页 / 下一页」按钮（滑动之外的第二条路径，也方便精确操作与读屏）。
/// 网格几何仍是 venera 的：单元最大宽 [maxCrossAxisExtent]、比例
/// [childAspectRatio]（含图下页码行），圆角 8 + `colorScheme.outline` 描边，
/// 图 `BoxFit.contain`，图下页码数字。
///
/// 为什么是 box 形态（而不是 sliver）：`PageView` 有确定高度、自己管横向滚动，
/// 塞进详情页基类的 box 插槽（`base_online_comic_page.dart` 的
/// `afterDescription`）是合法的；反过来把 `RenderSliver` 塞进 box，或把 box 塞进
/// `CustomScrollView.slivers`，都会直接抛断言。所以本组件只有一种形态。
///
/// ## 分页与预取
///
/// - 数据按批追加：[loadDocumentWithAbort] 每次返回 [ComicPreviewDocument.next]
///   为 null 即到底；
/// - **停在最后一页**时自动预取下一批（对应 venera 构建到最后一个单元时
///   `loadNext()`）；预取失败显示错误 + 重试，不无限转圈；
/// - 预取请求在组件销毁时通过 [StreamImageAbortSignal] 取消。
///
/// ## 保留的防护
///
/// - **完全没有任何预览时整块不渲染**（返回 `SizedBox.shrink()`，连标题也不画）：
///   判据是同步的——条目为空、不可能再取到数据（没有 `loadDocumentWithAbort`
///   或 `next == null`）、且没有错误。所以「首批为空但 `next != null`」照常渲染
///   以便触发预取（不闪一下再出现），有错误照常渲染错误 + 重试；
/// - [scope] 与 [currentScope] 不一致（来源/账号变了）时只显示提示，不画网格；
/// - 缩略图解码尺寸上限 [maximumDecodedPixels]；
/// - 裁切证据不足（比例离谱、背景尺寸比例不一致、矩形越界）→「预览裁切不可用」，
///   绝不把共享雪碧图整张画成一页；
/// - 每张图有兜底超时与「重试预览」。
class BoundedComicPreview extends StatefulWidget {
  const BoundedComicPreview(
      {super.key,
      required this.document,
      required this.scope,
      required this.currentScope,
      required this.onRead,
      required this.headers,
      this.loadThumbnail,
      this.loadDocumentWithAbort});

  final ComicPreviewDocument document;
  final String scope;
  final String Function() currentScope;
  final Future<void> Function(int pageNumber) onRead;
  final Map<String, String> Function(Uri thumbnail) headers;
  final Future<StreamImageLoadResult> Function(Uri, StreamImageAbortSignal)?
      loadThumbnail;

  /// 取下一批预览条目。返回 [ComicPreviewDocument.next] 为 null 即到底。
  ///
  /// 回调是**空的**（无状态）：累计偏移之类「跨批不能丢」的数据必须由回调自己
  /// 带在 `next` 里，或用别的稳定持有者保存——父级每次重建都会重新构造本组件，
  /// 局部变量不会保留。
  final Future<ComicPreviewDocument> Function(
      Uri next, StreamImageAbortSignal abort)? loadDocumentWithAbort;

  /// 单元最大宽（与 venera 一致）。
  static const maxCrossAxisExtent = 200.0;

  /// 单元宽高比（含图下页码行，与 venera 一致）。
  static const childAspectRatio = 0.68;

  /// 一页（= 一批）的单元数：4 列 × 3 行，1440 宽的桌面窗口里一屏放得下。
  static const pageSize = 12;

  /// 缩略图解码后的像素上限：防共享雪碧图/异常大图 OOM。
  static const maximumDecodedPixels = 16 * 1024 * 1024;

  /// 翻页区高度：标题 + 一屏网格（3 行 × 4 列）+ 底部翻页条。
  static const viewportHeight = 520.0;

  /// 底部按钮文案（翻的是**批**，不是单页网格里的单元）。
  static const previousPageLabel = '上一页';
  static const nextPageLabel = '下一页';

  @override
  State<BoundedComicPreview> createState() => _BoundedComicPreviewState();
}

class _BoundedComicPreviewState extends State<BoundedComicPreview> {
  late final List<ComicPreviewEntry> _entries = [...widget.document.entries];
  late Uri? _next = widget.document.next;
  late String? _error = widget.document.error;

  late final PageController _controller = PageController();

  /// 当前第几页（0-based）。`_controller.page` 在回弹时可能越界，统一夹在
  /// [_pageCount] 内使用。
  int _page = 0;

  /// 分页请求在途（含失败后等待重试，避免反复重发）。
  bool _busy = false;
  StreamImageAbortSignal? _documentAbort;

  @override
  void dispose() {
    _documentAbort?.abort();
    _controller.dispose();
    super.dispose();
  }

  bool get _current => mounted && widget.scope == widget.currentScope();

  /// 总页数：至少 1 页（空文档也要有一屏放「暂无」）。
  int get _pageCount =>
      math.max(1, (_entries.length / BoundedComicPreview.pageSize).ceil());

  int _entriesOf(int page) {
    final start = page * BoundedComicPreview.pageSize;
    final end = math.min(start + BoundedComicPreview.pageSize, _entries.length);
    return math.max(0, end - start);
  }

  ComicPreviewEntry _entryAt(int index) =>
      _entries[math.min(index, _entries.length - 1)];

  /// 取下一批；失败保留 [_error]，由底部重试按钮再次调用。
  Future<void> _loadMore() async {
    final loader = widget.loadDocumentWithAbort;
    if (_busy || !_current || _next == null || loader == null) return;
    final requested = _next!;
    final abort = _documentAbort = StreamImageAbortSignal();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final loaded = await loader(requested, abort);
      if (!_current) return;
      if (loaded.error != null) throw StateError(loaded.error!);
      final known = _entries.map((entry) => entry.identity).toSet();
      final added =
          loaded.entries.where((entry) => known.add(entry.identity)).toList();
      // 既没有新条目、游标也没前进 = 分页卡死，按失败处理而不是显示空白页。
      if (added.isEmpty && loaded.next == requested) {
        throw StateError('预览分页没有推进');
      }
      setState(() {
        _entries.addAll(added);
        _next = loaded.next;
      });
    } catch (_) {
      if (_current) setState(() => _error = '预览加载失败，请重试');
    } finally {
      abort.abort();
      if (identical(_documentAbort, abort)) _documentAbort = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  void _retry() {
    setState(() => _error = null);
    _loadMore();
  }

  /// 预取触发点：**停在最后一页**（且该页已填满）时取下一批。
  ///
  /// 为什么不直接在第 [BoundedComicPreview.pageSize] 个单元里触发：一页一屏，
  /// 用户看到最后一页时就已经把整页的单元都构建了，按「最后一页」判定更直观，
  /// 也给出「翻过去就能接上」的时机。放在帧回调里而不是 build 中直接调：注入的
  /// 假 loader 可能同步返回，不能在布局阶段发起 `setState`。
  void _requestMoreIfNeeded(int page) {
    if (page != _pageCount - 1) return;
    if (_next == null || _busy || _error != null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadMore();
    });
  }

  bool get _canPrefetch =>
      _next != null && widget.loadDocumentWithAbort != null;

  /// 「完全没有任何预览」→ 整块不渲染（连标题都不画）。
  ///
  /// 三个条件同时成立才算：
  /// - 一条条目都没有（[_entries] 为空）；
  /// - 不可能再加载出数据（没有分页回调，或游标已到底）；
  /// - 没有错误（有错误必须显示错误 + 重试，不能藏起来）。
  ///
  /// 同步判定，只看当前 State，**不在 build 里做异步判断**。
  ///
  /// ⚠️ 不能简化成「entries 为空就不画」：首批为空但 [_next] 非 null 的源
  /// （只实现 `loadThumbnails`、`loadInfo` 不给 thumbnails）要靠先渲染出空页来
  /// 触发预取；先隐藏、等预取回来再出现会闪一下。预取回空且到底后 `setState`
  /// 会把 [_next] 置空，这里随之变成隐藏——不需要额外触发点。
  bool get _hasNoPreview =>
      _entries.isEmpty && !_canPrefetch && _error == null;

  void _goTo(int page) {
    final target = page.clamp(0, _pageCount - 1);
    if (!_controller.hasClients) {
      setState(() => _page = target);
      return;
    }
    _controller.animateToPage(target,
        duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
  }

  void _onPageChanged(int page) => setState(() => _page = page);

  Widget _header(ThemeData theme) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text('Preview', style: theme.textTheme.titleMedium));

  /// 底部翻页条：上一页 / 第 x / y 页 / 下一页。
  ///
  /// 首/末页按钮 `onPressed: null`（禁用态），但保留可见——翻页条宽度不会随页
  /// 变化抖动。末页且还有下一批时，页码指示改成「正在加载第 x / y 页…」。
  Widget _pager(ThemeData theme) {
    final pages = _pageCount;
    final label = pages <= 1
        ? (widget.loadDocumentWithAbort == null ? '无更多页' : '第 1 页')
        : '第 ${_page + 1} / $pages 页';
    final loadingNext = _page == pages - 1 && _canPrefetch && _error == null;
    return Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        child: Row(children: [
          TextButton.icon(
            onPressed: _page > 0 ? () => _goTo(_page - 1) : null,
            icon: const Icon(Icons.chevron_left),
            label: const Text(BoundedComicPreview.previousPageLabel),
          ),
          Expanded(
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(label,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            if (loadingNext) ...[
              const SizedBox(width: 8),
              const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 2)),
            ],
          ])),
          TextButton.icon(
            onPressed: _page < pages - 1 ? () => _goTo(_page + 1) : null,
            icon: const Icon(Icons.chevron_right),
            iconAlignment: IconAlignment.end,
            label: const Text(BoundedComicPreview.nextPageLabel),
          ),
        ]));
  }

  /// 预取失败提示：错误 + 重试，单独一行，不跟翻页条抢宽度。
  Widget _errorRow(ThemeData theme) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(children: [
        Expanded(
            child:
                Text(_error!, style: TextStyle(color: theme.colorScheme.error))),
        TextButton(onPressed: _retry, child: const Text('重试')),
      ]));

  /// 一页：venera 网格几何，懒构建（只建可见单元）。
  Widget _gridPage(int page) {
    final count = _entriesOf(page);
    if (count == 0) {
      // 空页只可能出现在两种情形（「完全没有任何预览」在 `build` 就被整块隐藏了）：
      // - 首批还在预取中（`_next != null`，`_busy`、页码指示已在转圈）；
      // - 预取有错误（错误行 + 重试已经画在翻页条上方）。
      // 两种情况都**不画**任何「暂无」文案：高度和文案都交给翻页条/错误行，
      // 空页本身不占位。
      //
      // 预取触发点仍在这里：构建到空页时没有任何单元，单元里的触发点不会跑；
      // 这是「首批为空但 next != null」以及「预取回空且到底」两条路径的共同入口。
      _requestMoreIfNeeded(page);
      return const SizedBox.shrink();
    }
    return GridView.builder(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        physics: const ClampingScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: BoundedComicPreview.maxCrossAxisExtent,
            childAspectRatio: BoundedComicPreview.childAspectRatio),
        itemCount: count,
        itemBuilder: (context, index) =>
            _tile(page * BoundedComicPreview.pageSize + index));
  }

  Widget _tile(int index) {
    final entry = _entryAt(index);
    _requestMoreIfNeeded(index ~/ BoundedComicPreview.pageSize);
    return _PreviewTile(
        key: ValueKey('${widget.scope}:${entry.identity}'),
        entry: entry,
        scope: widget.scope,
        headers: widget.headers,
        loadThumbnail: widget.loadThumbnail,
        onTap: () {
          if (_current) widget.onRead(entry.pageNumber);
        });
  }

  Widget _notice(ThemeData theme) => Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Preview', style: theme.textTheme.titleMedium),
        const SizedBox(height: 12),
        const Text('来源或账号已改变，请重新打开详情'),
      ]));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (!_current) {
      // scope 失效：不画网格、不画翻页条，也不抛异常。
      return _notice(theme);
    }
    if (_hasNoPreview) {
      // 完全没有任何预览：整块不渲染（标题、PageView、翻页条、520 高的白块
      // 全部消失），不能返回 null——组件返回类型是 `Widget`，调用点直接
      // `return BoundedComicPreview(...)`。
      return const SizedBox.shrink();
    }
    final pages = _pageCount;
    // 预取回来后页数会变：把越界的当前页拉回最后一页，翻页条才不会显示
    // 「第 4 / 3 页」这种自相矛盾的状态。
    if (_page > pages - 1) _page = pages - 1;
    return SizedBox(
        height: BoundedComicPreview.viewportHeight,
        child: Column(children: [
          _header(theme),
          Expanded(
              child: PageView.builder(
            controller: _controller,
            itemCount: pages,
            onPageChanged: _onPageChanged,
            itemBuilder: (context, page) => _gridPage(page),
          )),
          if (_error != null) _errorRow(theme),
          _pager(theme),
        ]));
  }
}

/// 网格单元：图（圆角 8 + outline 描边 + contain）+ 下方页码。
class _PreviewTile extends StatelessWidget {
  const _PreviewTile(
      {super.key,
      required this.entry,
      required this.scope,
      required this.headers,
      required this.onTap,
      this.loadThumbnail});
  final ComicPreviewEntry entry;
  final String scope;
  final Map<String, String> Function(Uri thumbnail) headers;
  final VoidCallback onTap;
  final Future<StreamImageLoadResult> Function(Uri, StreamImageAbortSignal)?
      loadThumbnail;
  @override
  Widget build(BuildContext context) {
    final thumbnail = entry.thumbnail;
    final theme = Theme.of(context);
    return Semantics(
        label: '第 ${entry.pageNumber} 页，点击阅读',
        button: true,
        child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(children: [
              Expanded(
                  child: SizedBox(
                      width: double.infinity,
                      child: InkWell(
                          onTap: onTap,
                          borderRadius: BorderRadius.circular(8),
                          // 前景描边压在图上：图按 contain 留出的空白也有边界。
                          //
                          // ⚠️ `Container` 的断言要求 `decoration != null ||
                          // clipBehavior == Clip.none`——只给 `foregroundDecoration`
                          // 是不够的。这里补一个透明的圆角 `decoration`（既满足断言，
                          // 又让主张角的裁剪真的生效）。漏了它每个单元都会在 build 期
                          // 抛 assertion，整个预览区一片空白（实测 24 个单元全挂）。
                          child: Container(
                            decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(8)),
                            foregroundDecoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(8),
                                border:
                                    Border.all(color: theme.colorScheme.outline)),
                            clipBehavior: Clip.antiAlias,
                            child: thumbnail == null
                                ? Center(
                                    child: Text(
                                    entry.sharedSheet ? '预览裁切不可用' : '预览不可用',
                                    style: theme.textTheme.bodySmall,
                                  ))
                                : _PreviewImage(
                                    entry: entry,
                                    scope: scope,
                                    headers: headers(thumbnail),
                                    loadThumbnail: loadThumbnail),
                          )))),
              const SizedBox(height: 4),
              Text('${entry.pageNumber}'),
            ])));
  }
}

class _PreviewImage extends StatefulWidget {
  const _PreviewImage(
      {required this.entry,
      required this.scope,
      required this.headers,
      this.loadThumbnail});
  final ComicPreviewEntry entry;
  final String scope;
  final Map<String, String> headers;
  final Future<StreamImageLoadResult> Function(Uri, StreamImageAbortSignal)?
      loadThumbnail;
  @override
  State<_PreviewImage> createState() => _PreviewImageState();
}

class _PreviewImageState extends State<_PreviewImage> {
  StreamImageAbortSignal? _abort;
  ImageStream? _stream;
  ImageStreamListener? _listener;
  ui.Image? _image;
  ImageInfo? _imageInfo;
  bool _failed = false;
  bool _started = false;

  /// 兜底超时：上游永不结算（连接挂住、空流传、completer 永不完成）时也
  /// 要落到可重试态，而不是永远转圈。
  Timer? _watchdog;
  static const watchdogTimeout = Duration(seconds: 20);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  void _load() {
    _releaseStream();
    final abort = _abort = StreamImageAbortSignal();
    // EH 缩略图 URL 常写成 s.exhentai.org（图片 CDN）：换成 ehgt.org 后走同一
    // 套 OnlineImageManager 下载/缓存；其他来源的 host 不受影响。
    final url = widget.entry.thumbnail!
        .toString()
        .replaceFirst('s.exhentai.org', 'ehgt.org');
    final identity = 'detail-preview:${widget.scope}:$url';
    final loadThumbnail = widget.loadThumbnail;
    final provider = _ThumbnailProvider(
        () => loadThumbnail != null
            ? loadThumbnail(Uri.parse(url), abort)
            : OnlineImageManager.instance.getImage(url,
                headers: widget.headers,
                abortSignal: abort,
                cacheIdentity: identity,
                maximumBytes: 8 * 1024 * 1024),
        identity,
        abortSignal: abort);
    final stream =
        _stream = provider.resolve(createLocalImageConfiguration(context));
    scheduleWatchdog(abort);
    _listener = ImageStreamListener((info, _) {
      _watchdog?.cancel();
      if (mounted) {
        setState(() {
          _imageInfo?.dispose();
          _imageInfo = info;
          _image = info.image;
          _failed = false;
        });
      } else {
        info.dispose();
      }
    }, onError: (Object error, StackTrace? __) {
      _watchdog?.cancel();
      if (mounted) setState(() => _failed = true);
    });
    stream.addListener(_listener!);
  }

  void scheduleWatchdog(StreamImageAbortSignal abort) {
    _watchdog?.cancel();
    _watchdog = Timer(watchdogTimeout, () {
      if (!mounted || _image != null || _failed) return;
      // 中止底层传输，让「重试预览」能重新发请求。
      abort.abort();
      setState(() => _failed = true);
    });
  }

  void _releaseStream() {
    _watchdog?.cancel();
    _watchdog = null;
    final listener = _listener;
    if (listener != null) {
      _stream?.removeListener(listener);
      _listener = null;
    }
    _stream = null;
    _abort?.abort();
    _abort = null;
  }

  @override
  void dispose() {
    _releaseStream();
    _imageInfo?.dispose();
    super.dispose();
  }

  void _retry() {
    setState(() {
      _failed = false;
      _image = null;
      _imageInfo?.dispose();
      _imageInfo = null;
    });
    _load();
  }

  /// 裁切校验：证据不足一律「预览裁切不可用」，绝不把共享雪碧图整张画成一页。
  ui.Image? _drawableImage(ui.Image image) {
    final entry = widget.entry;
    final crop = entry.crop;
    if (crop == null) {
      if (entry.sharedSheet && image.width > image.height * 4) return null;
      return image;
    }
    if (crop.width <= 0 || crop.height <= 0) return null;
    final aspect = crop.width / crop.height;
    if (aspect < .2 || aspect > 5) return null;
    final bgW = crop.backgroundWidth;
    final bgH = crop.backgroundHeight;
    if ((bgW != null && bgW <= 0) || (bgH != null && bgH <= 0)) return null;
    final sx = bgW == null ? null : image.width / bgW;
    final sy = bgH == null ? null : image.height / bgH;
    if (sx != null && sy != null && (sx / sy - 1).abs() > .02) return null;
    final scale = sx ?? sy ?? 1.0;
    final rect = Rect.fromLTWH(crop.x * scale, crop.y * scale,
        crop.width * scale, crop.height * scale);
    if (rect.left < 0 ||
        rect.top < 0 ||
        rect.right > image.width ||
        rect.bottom > image.height) {
      return null;
    }
    return image;
  }

  Rect _cropOf(ui.Image image) {
    final crop = widget.entry.crop;
    if (crop == null) {
      return Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
    }
    final sx = crop.backgroundWidth == null
        ? null
        : image.width / crop.backgroundWidth!;
    final sy = crop.backgroundHeight == null
        ? null
        : image.height / crop.backgroundHeight!;
    final scale = sx ?? sy ?? 1.0;
    return Rect.fromLTWH(
        crop.x * scale, crop.y * scale, crop.width * scale, crop.height * scale);
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Center(
          child: TextButton(
              onPressed: _retry, child: const Text('重试预览')));
    }
    final image = _image;
    if (image == null) {
      return const Center(
          child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2)));
    }
    final drawable = _drawableImage(image);
    if (drawable == null) {
      return const Center(child: Text('预览裁切不可用'));
    }
    return CustomPaint(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        painter: _PreviewPainter(image, _cropOf(image)));
  }
}

/// 缩略图 provider：先挡解码尺寸（防 OOM），再解码。
///
/// 共享雪碧图保留原生坐标——缩小整张雪碧图会让裁切错位，超限只拒绝、不缩放。
class _ThumbnailProvider extends StreamImageProvider {
  _ThumbnailProvider(super.loadWithProgress, super.imageKey,
      {super.abortSignal})
      : super.withProgress();
  @override
  bool get cacheRawBytes => false;
  @override
  ImageStreamCompleter loadImage(
      StreamImageProvider key, ImageDecoderCallback decode) {
    return super.loadImage(key, (buffer, {getTargetSize}) async {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        if (descriptor.width * descriptor.height >
            BoundedComicPreview.maximumDecodedPixels) {
          throw StateError('预览解码尺寸超过限制');
        }
      } finally {
        descriptor.dispose();
      }
      return decode(buffer, getTargetSize: getTargetSize);
    });
  }
}

class _PreviewPainter extends CustomPainter {
  const _PreviewPainter(this.image, this.crop);
  final ui.Image image;
  final Rect crop;
  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    // 整页图与裁切块都 contain 进同一块单元格区域。
    final fitted = applyBoxFit(BoxFit.contain, crop.size, size);
    final destination =
        Alignment.center.inscribe(fitted.destination, Offset.zero & size);
    canvas.drawImageRect(image, crop, destination,
        Paint()..filterQuality = FilterQuality.medium);
  }

  @override
  bool shouldRepaint(_PreviewPainter old) =>
      old.image != image || old.crop != crop;
}
