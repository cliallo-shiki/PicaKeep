import 'package:html/dom.dart';
import 'package:html/parser.dart';

/// Runtime thumbnails only. Never serialized into downloads or original images.
class ComicPreviewEntry {
  const ComicPreviewEntry(
      {required this.pageNumber,
      required this.target,
      this.thumbnail,
      this.crop});
  final int pageNumber;
  final Uri target;
  final Uri? thumbnail;
  final PreviewCrop? crop;
  String get identity => '$pageNumber:$target';
}

class PreviewCrop {
  const PreviewCrop(this.x, this.y, this.width, this.height,
      {this.backgroundWidth, this.backgroundHeight});
  final double x, y, width, height;
  final double? backgroundWidth, backgroundHeight;
}

class ComicPreviewDocument {
  const ComicPreviewDocument(this.entries, {this.next, this.error});
  final List<ComicPreviewEntry> entries;

  /// A thumbnail document URL, never a comic reading page number.
  final Uri? next;
  final String? error;
}

Uri? _uri(String? raw, Uri base) {
  if (raw == null || raw.trim().isEmpty) return null;
  final resolved = base.resolve(raw.trim());
  return ['http', 'https'].contains(resolved.scheme) ? resolved : null;
}

double? _px(String style, String property) => double.tryParse(
    RegExp('(?:^|;)\\s*$property\\s*:\\s*([\\d.]+)px', caseSensitive: false)
            .firstMatch(style)
            ?.group(1) ??
        '');

String? _image(Element anchor) {
  final img = anchor.querySelector('img');
  for (final key in ['data-src', 'data-lazy-src', 'src']) {
    final value = img?.attributes[key];
    if (value != null && value.isNotEmpty && !value.startsWith('data:')) {
      return value;
    }
  }
  return null;
}

ComicPreviewDocument parseNhentaiPreviews(String html, Uri base) {
  final entries = <ComicPreviewEntry>[];
  for (final anchor in parse(html).querySelectorAll('a.gallerythumb')) {
    final target = _uri(anchor.attributes['href'], base);
    final number = int.tryParse(
        RegExp(r'/g/[^/]+/(\d+)/?$').firstMatch(target?.path ?? '')?.group(1) ??
            '');
    // Missing images retain their real page position; an unknown target is not guessed.
    if (target == null || number == null || number < 1) continue;
    entries.add(ComicPreviewEntry(
        pageNumber: number,
        target: target,
        thumbnail: _uri(_image(anchor), base)));
  }
  return ComicPreviewDocument(entries,
      error:
          entries.isEmpty && parse(html).querySelector('a.gallerythumb') != null
              ? '预览结构无法识别'
              : null);
}

ComicPreviewDocument parseEhPreviews(String html, Uri base) {
  final document = parse(html);
  final entries = <ComicPreviewEntry>[];
  for (final anchor in document.querySelectorAll('#gdt a')) {
    final target = _uri(anchor.attributes['href'], base);
    final number = int.tryParse(RegExp(r'/s/[^/]+/\d+-(\d+)/?$')
            .firstMatch(target?.path ?? '')
            ?.group(1) ??
        '');
    if (target == null || number == null || number < 1) continue;
    var thumbnail = _uri(_image(anchor), base);
    PreviewCrop? crop;
    if (thumbnail == null) {
      for (final node in anchor.querySelectorAll('[style]')) {
        final style = node.attributes['style'] ?? '';
        final url =
            RegExp(r'''url\(\s*["']?([^\s)"']+)["']?\s*\)''').firstMatch(style);
        if (url == null) continue;
        thumbnail = _uri(url.group(1), base);
        final position = RegExp(
                r'(?:background-position\s*:\s*|\)\s*)(-?[\d.]+)px\s+(-?[\d.]+)px')
            .firstMatch(style);
        final parentStyle = node.parent?.attributes['style'] ?? '';
        final width = _px(style, 'width') ?? _px(parentStyle, 'width');
        final height = _px(style, 'height') ?? _px(parentStyle, 'height');
        final size = RegExp(r'background-size\s*:\s*([\d.]+)px\s+([\d.]+)px')
            .firstMatch(style);
        if (position != null) {
          if (width == null || height == null || width <= 0 || height <= 0) {
            thumbnail =
                null; // Unproven geometry cannot draw a neighbouring page.
          } else {
            crop = PreviewCrop(-double.parse(position.group(1)!),
                -double.parse(position.group(2)!), width, height,
                backgroundWidth: double.tryParse(size?.group(1) ?? ''),
                backgroundHeight: double.tryParse(size?.group(2) ?? ''));
          }
        }
        break;
      }
    }
    entries.add(ComicPreviewEntry(
        pageNumber: number, target: target, thumbnail: thumbnail, crop: crop));
  }
  final current = int.tryParse(base.queryParameters['p'] ?? '') ?? 0;
  Uri? next;
  for (final anchor in document.querySelectorAll('table.ptt a')) {
    final candidate = _uri(anchor.attributes['href'], base);
    final page = int.tryParse(candidate?.queryParameters['p'] ?? '');
    if (candidate != null &&
        page != null &&
        page > current &&
        (next == null || page < int.parse(next.queryParameters['p']!))) {
      // Keep actual site and all existing gallery query parameters.
      next = base.replace(queryParameters: {
        ...base.queryParameters,
        ...candidate.queryParameters,
        'p': '$page',
      });
    }
  }
  return ComicPreviewDocument(entries,
      next: next,
      error: entries.isEmpty &&
              (document.querySelector('#gdt') == null ||
                  document.querySelector('#gdt a') != null)
          ? '预览结构无法识别'
          : null);
}
