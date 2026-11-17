import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:picakeep/foundation/comic_preview.dart';
import 'package:picakeep/foundation/image_loader/stream_image_provider.dart';
import 'package:picakeep/network/online_image/online_image_manager.dart';

/// Twelve real thumbnails at a time: a Column does not provide sliver laziness.
class BoundedComicPreview extends StatefulWidget {
  const BoundedComicPreview(
      {super.key,
      required this.document,
      required this.scope,
      required this.currentScope,
      required this.onRead,
      required this.headers,
      this.loadThumbnail,
      this.loadDocumentWithAbort,
      this.loadDocument});
  final ComicPreviewDocument document;
  final String scope;
  final String Function() currentScope;
  final Future<void> Function(int pageNumber) onRead;
  final Map<String, String> Function(Uri thumbnail) headers;
  final Future<StreamImageLoadResult> Function(Uri, StreamImageAbortSignal)?
      loadThumbnail;
  final Future<ComicPreviewDocument> Function(Uri next)? loadDocument;
  final Future<ComicPreviewDocument> Function(
      Uri next, StreamImageAbortSignal abort)? loadDocumentWithAbort;
  @override
  State<BoundedComicPreview> createState() => _BoundedComicPreviewState();
}

class _BoundedComicPreviewState extends State<BoundedComicPreview> {
  static const batchSize = 12;
  late final List<ComicPreviewEntry> _entries = [...widget.document.entries];
  late Uri? _next = widget.document.next;
  final _batchStarts = <int>[0];
  int _batchIndex = 0;
  int get _start => _batchStarts[_batchIndex];
  bool _busy = false;
  bool _invalid = false;
  String? _error;
  StreamImageAbortSignal? _documentAbort;

  @override
  void dispose() {
    _documentAbort?.abort();
    super.dispose();
  }

  bool get _current =>
      mounted && !_invalid && widget.scope == widget.currentScope();

  Future<void> _advance() async {
    if (_busy || !_current) return;
    if (_batchIndex + 1 < _batchStarts.length) {
      setState(() => _batchIndex++);
      return;
    }
    if (_start + batchSize < _entries.length) {
      setState(() {
        _batchStarts.add(_start + batchSize);
        _batchIndex++;
      });
      return;
    }
    if (_next == null ||
        (widget.loadDocument == null && widget.loadDocumentWithAbort == null)) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final requested = _next!;
      final abort = _documentAbort = StreamImageAbortSignal();
      final loaded = widget.loadDocumentWithAbort != null
          ? await widget.loadDocumentWithAbort!(requested, abort)
          : await widget.loadDocument!(requested);
      if (loaded.error != null) throw StateError(loaded.error!);
      if (!_current) {
        if (mounted) setState(() => _invalid = true);
        return;
      }
      final known = _entries.map((e) => e.identity).toSet();
      final added = loaded.entries.where((e) => known.add(e.identity)).toList();
      if (added.isEmpty && loaded.next == requested) {
        throw StateError('预览分页没有推进');
      }
      setState(() {
        if (added.isNotEmpty) {
          _batchStarts.add(_entries.length);
          _batchIndex++;
        }
        _entries.addAll(added);
        _next = loaded.next;
      });
    } catch (_) {
      if (_current) setState(() => _error = '预览加载失败，请重试');
    } finally {
      _documentAbort?.abort();
      _documentAbort = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = _current;
    final end = _batchIndex + 1 < _batchStarts.length
        ? _batchStarts[_batchIndex + 1]
        : _start + batchSize;
    final batch = current
        ? _entries.skip(_start).take(math.min(batchSize, end - _start)).toList()
        : <ComicPreviewEntry>[];
    return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('页面预览', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            if (!current)
              const Text('来源或账号已改变，请重新打开详情')
            else if (batch.isEmpty)
              Text(widget.document.error ?? '暂无逐页预览')
            else
              LayoutBuilder(builder: (context, constraints) {
                final columns =
                    math.max(2, (constraints.maxWidth / 112).floor());
                final width =
                    (constraints.maxWidth - (columns - 1) * 8) / columns;
                return Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final entry in batch)
                    SizedBox(
                        width: width,
                        child: Semantics(
                          label: '第 ${entry.pageNumber} 页，点击阅读',
                          button: true,
                          child: InkWell(
                              onTap: () {
                                if (_current) widget.onRead(entry.pageNumber);
                              },
                              child: Column(children: [
                                AspectRatio(
                                    aspectRatio: entry.crop == null
                                        ? .7
                                        : entry.crop!.width /
                                            entry.crop!.height,
                                    child: entry.thumbnail == null
                                        ? const Center(child: Text('预览不可用'))
                                        : _PreviewImage(
                                            key: ValueKey(
                                                '${widget.scope}:${entry.identity}'),
                                            entry: entry,
                                            loadThumbnail: widget.loadThumbnail,
                                            scope: widget.scope,
                                            headers: widget
                                                .headers(entry.thumbnail!))),
                                SizedBox(
                                    height: 48,
                                    child: Center(
                                        child:
                                            Text('第 ${entry.pageNumber} 页'))),
                              ])),
                        )),
                ]);
              }),
            if (_error != null)
              Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            Row(children: [
              TextButton(
                  onPressed: !current || _busy || _start == 0
                      ? null
                      : () => setState(() => _batchIndex--),
                  child: const Text('上一批')),
              const Spacer(),
              if (_busy)
                const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2)),
              TextButton(
                  onPressed: !current ||
                          _busy ||
                          (_start + batchSize >= _entries.length &&
                              _next == null)
                      ? null
                      : _advance,
                  child: Text(_error != null ? '重试' : '下一批')),
            ]),
            if (current &&
                _next == null &&
                _start + batchSize >= _entries.length &&
                batch.isNotEmpty)
              const Text('已到最后一批'),
          ],
        ));
  }
}

class _PreviewImage extends StatefulWidget {
  const _PreviewImage(
      {super.key,
      required this.entry,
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
  final _abort = StreamImageAbortSignal();
  ImageStream? _stream;
  ImageStreamListener? _listener;
  ui.Image? _image;
  ImageInfo? _imageInfo;
  bool _failed = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_stream == null) _load();
  }

  void _load() {
    final url = widget.entry.thumbnail!
        .toString()
        .replaceFirst('s.exhentai.org', 'ehgt.org');
    final identity = 'detail-preview:${widget.scope}:$url';
    final provider = _ThumbnailProvider(
        () =>
            widget.loadThumbnail?.call(Uri.parse(url), _abort) ??
            OnlineImageManager.instance.getImage(url,
                headers: widget.headers,
                abortSignal: _abort,
                cacheIdentity: identity,
                maximumBytes: 8 * 1024 * 1024),
        identity,
        abortSignal: _abort);
    _stream = provider.resolve(createLocalImageConfiguration(context));
    _listener = ImageStreamListener((info, _) {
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
      if (mounted) setState(() => _failed = true);
    });
    _stream!.addListener(_listener!);
  }

  @override
  void dispose() {
    _abort.abort();
    if (_listener != null) _stream?.removeListener(_listener!);
    _imageInfo?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return TextButton(
          onPressed: () {
            _stream?.removeListener(_listener!);
            setState(() {
              _failed = false;
              _stream = null;
            });
            _load();
          },
          child: const Text('重试预览'));
    }
    final image = _image;
    if (image == null) {
      return const Center(
          child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2)));
    }
    final entry = widget.entry;
    final crop = entry.crop;
    if (crop == null) {
      if (entry.sharedSheet && image.width > image.height * 4) {
        return const Center(child: Text('预览裁切不可用'));
      }
      return CustomPaint(
          painter: _PreviewPainter(
              image,
              Rect.fromLTWH(
                  0, 0, image.width.toDouble(), image.height.toDouble())));
    }
    if (crop.width <= 0 || crop.height <= 0) {
      return const Center(child: Text('预览裁切不可用'));
    }
    final aspect = crop.width / crop.height;
    if (aspect < .2 || aspect > 5) {
      return const Center(child: Text('预览裁切不可用'));
    }
    final bgW = crop.backgroundWidth;
    final bgH = crop.backgroundHeight;
    if ((bgW != null && bgW <= 0) || (bgH != null && bgH <= 0)) {
      return const Center(child: Text('预览裁切不可用'));
    }
    final sx = bgW == null ? null : image.width / bgW;
    final sy = bgH == null ? null : image.height / bgH;
    if (sx != null && sy != null && (sx / sy - 1).abs() > .02) {
      return const Center(child: Text('预览裁切不可用'));
    }
    final scale = sx ?? sy ?? 1.0;
    final rect = Rect.fromLTWH(crop.x * scale, crop.y * scale,
        crop.width * scale, crop.height * scale);
    if (rect.left < 0 ||
        rect.top < 0 ||
        rect.right > image.width ||
        rect.bottom > image.height) {
      return const Center(child: Text('预览裁切不可用'));
    }
    return CustomPaint(painter: _PreviewPainter(image, rect));
  }
}

/// Reject unbounded decoded geometry before decoding. A shared sprite retains
/// its intrinsic coordinates; shrinking the whole sprite would corrupt crops.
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
        if (descriptor.width * descriptor.height > 16 * 1024 * 1024) {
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
