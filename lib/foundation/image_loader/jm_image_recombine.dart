/// Full-resolution JM restoration with serialized decode and bounded encoding.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';

import '../image_pipeline/image_work_scheduler.dart';
import '../jm_download_image_encoding.dart';
import 'jm_streaming_encoder.dart';
import 'reader_image_limits.dart';
import 'stream_image_provider.dart';

const String kJmScrambleId = '220980';

/// A source-restoration refusal. Display resizing cannot repair this condition.
class JmRecombineLimit extends ReaderImageLimit {
  const JmRecombineLimit(
    super.reason, {
    required this.encodedBytes,
    this.width,
    this.height,
    this.estimatedWorkingBytes,
  });

  final int encodedBytes;
  final int? width, height;

  /// Null when the untrusted arithmetic exceeds the exact JSON integer range.
  final int? estimatedWorkingBytes;
  int get maximumWorkingBytes => JmRecombineLimits.maximumWorkingBytes;

  @override
  String get message => switch (reason) {
        'jm-recombine-animation' => '暂不支持对 JM 动态图片重组，无法保持完整动画；原文件未修改。',
        'jm-recombine-jpeg-dimensions' =>
          '此图片尺寸超出 JPEG 格式限制，请改用 PNG 无损保存；原文件未修改。',
        'jm-recombine-output-budget' => 'JM 重组图片的编码结果超出安全内存预算；原文件未修改。',
        _ => 'JM 图片重组超出安全内存预算，暂时无法处理此图片；原文件未修改。',
      };

  @override
  String toString() => '$message ${jsonEncode({
            'reason': reason,
            'encodedBytes': encodedBytes,
            if (width != null) 'width': width,
            if (height != null) 'height': height,
            if (estimatedWorkingBytes != null)
              'estimatedWorkingBytes': estimatedWorkingBytes,
            'maximumWorkingBytes': maximumWorkingBytes,
          })}';
}

/// Estimates peak *live buffers*, rather than summing every sequential phase.
/// The limits remain raw 64 MiB / work 128 MiB. No image is resized to admit it.
class JmRecombineLimits {
  static const maximumEncodedBytes = 64 << 20;
  static const maximumWorkingBytes = 128 << 20;
  static final _maximumExactJsonInteger = BigInt.from(0x1fffffffffffff);

  static int admitEncodedBytes(int encodedBytes) =>
      _admit(encodedBytes, 1, 1, JmDownloadImageEncoding.losslessPng,
          includeDimensions: false);

  static int admit({
    required int encodedBytes,
    required int width,
    required int height,
    JmDownloadImageEncoding encoding = JmDownloadImageEncoding.losslessPng,
  }) =>
      _admit(encodedBytes, width, height, encoding);

  static BigInt _ceil(BigInt value, int divisor) =>
      (value + BigInt.from(divisor - 1)) ~/ BigInt.from(divisor);

  static int _admit(
      int encodedBytes, int width, int height, JmDownloadImageEncoding encoding,
      {bool includeDimensions = true}) {
    if (encodedBytes < 0 || width <= 0 || height <= 0) {
      throw ArgumentError('JM image byte length and dimensions are invalid');
    }
    final w = BigInt.from(width), h = BigInt.from(height);
    final pixels = w * h;
    final encodedCopies = BigInt.from(encodedBytes) * BigInt.two;
    // Engine raster, a conservative native decoder workspace, straight RGBA
    // readback and its transferable copy. All native handles are disposed
    // before the encoder starts; that phase has no complete destination raster.
    final decoding =
        encodedCopies + pixels * BigInt.from(16) + BigInt.from(1 << 20);
    final filtered = pixels * BigInt.from(4) + h;
    final deflate = filtered +
        _ceil(filtered, 8) +
        _ceil(filtered, 256) +
        _ceil(filtered, 512) +
        BigInt.from(32);
    final pngCapacity =
        deflate + BigInt.from(57) + _ceil(deflate, 64 << 10) * BigInt.from(12);
    BigInt encodingPeak;
    if (encoding == JmDownloadImageEncoding.losslessPng) {
      // Transferred RGBA and possible readback pending GC, bounded output and
      // its compact copy, zlib workspace, and three row-sized buffers.
      encodingPeak = encodedCopies +
          pixels * BigInt.from(8) +
          pngCapacity * BigInt.two +
          BigInt.from(1 << 20) +
          (w * BigInt.from(4) + BigInt.one) * BigInt.from(3);
    } else {
      final mcus = _ceil(w, 8) * _ceil(h, 8);
      if (useClassicJmJpegEncoder(width, height)) {
        // Small old-compatible JPEG: full destination plus old/grown output
        // buffers (growth factor 3), compact result and encoder lookup tables.
        final scratch = pixels * BigInt.from(4) +
            (mcus * BigInt.from(8192) + BigInt.from(65536)) * BigInt.from(4) +
            BigInt.from(8 << 20);
        encodingPeak = encodedCopies + pixels * BigInt.from(8) + scratch;
      } else {
        final stripBound = w * BigInt.from(1024) + BigInt.from(65536);
        final scratch = stripBound * BigInt.from(4) +
            w * BigInt.from(32) +
            BigInt.from(8 << 20);
        final capacity = pngCapacity > BigInt.from(64 << 10)
            ? pngCapacity
            : BigInt.from(64 << 10);
        encodingPeak = encodedCopies +
            pixels * BigInt.from(8) +
            capacity * BigInt.two +
            scratch;
      }
    }
    final working = decoding > encodingPeak ? decoding : encodingPeak;
    // Header dimensions are untrusted: only narrow after the BigInt comparison.
    if (encodedBytes > maximumEncodedBytes ||
        working > BigInt.from(maximumWorkingBytes)) {
      throw JmRecombineLimit('jm-recombine-budget',
          encodedBytes: encodedBytes,
          width: includeDimensions ? width : null,
          height: includeDimensions ? height : null,
          estimatedWorkingBytes:
              working <= _maximumExactJsonInteger ? working.toInt() : null);
    }
    if (encoding == JmDownloadImageEncoding.legacyJpeg &&
        (width > 65535 || height > 65535)) {
      throw JmRecombineLimit('jm-recombine-jpeg-dimensions',
          encodedBytes: encodedBytes,
          width: width,
          height: height,
          estimatedWorkingBytes: working.toInt());
    }
    return working.toInt();
  }
}

// Original JM algorithm: remainder rows belong entirely to the last block.
int _getSegmentationNum(String epsId, String scrambleID, String pictureName) {
  final scrambleId = int.parse(scrambleID), epsID = int.parse(epsId);
  if (epsID < scrambleId) return 0;
  if (epsID < 268850) return 10;
  final hash =
      md5.convert(utf8.encode(epsID.toString() + pictureName)).toString();
  final charCode = hash.codeUnitAt(hash.length - 1);
  return epsID > 421926 ? (charCode % 8) * 2 + 2 : (charCode % 10) * 2 + 2;
}

enum JmRecombineStage { queued, decoding, encoding, completed }

class _DecodedJm {
  const _DecodedJm(this.rgba, this.width, this.height,
      this.estimatedWorkingBytes, this.outputCapacity);
  final TransferableTypedData rgba;
  final int width, height, estimatedWorkingBytes, outputCapacity;
}

// A successful reader may retain its abort signal for the lifetime of the
// provider. Its pending Future must not retain the completed ticket, raw input
// and encoded output. A bound method retains only this detachable binding.
class _JmAbortBinding {
  _JmAbortBinding(this._cancel);
  void Function()? _cancel;
  void onAborted(Object? _) => _cancel?.call();
  void release() => _cancel = null;
}

// This closure captures only scalar metadata and a transferable pixel buffer.
// Isolate.run transfers the final result using Isolate.exit, without a second
// SendPort copy of the complete PNG/JPEG output.
Future<Uint8List> _encodeInWorker(
        _DecodedJm data, int segments, JmDownloadImageEncoding encoding) =>
    Isolate.run(
        () => encodeJmReorderedRgba(data.rgba.materialize().asUint8List(),
            width: data.width,
            height: data.height,
            segments: segments,
            encoding: encoding,
            maximumOutputBytes: data.outputCapacity),
        debugName: 'JmRecombine');

class JmRecombine {
  // Reserve the entire per-job ceiling before even creating ImmutableBuffer.
  // Readers and downloads share this lane, so parallel callers cannot decode
  // several full rasters while the old encoder queue processes just one.
  static final _scheduler = ImageWorkScheduler(
      maxConcurrent: 1,
      maxExecutionPending: 32,
      memoryBudgetBytes: JmRecombineLimits.maximumWorkingBytes);
  static int _sequence = 0;

  /// Test-only phase gates do not replace the production decoder/encoder.
  static Future<void> Function(JmRecombineStage, int)? stageHookForTesting;
  static int get activeCountForTesting => _scheduler.activeCount;
  static int get reservedBytesForTesting => _scheduler.reservedBytes;
  static int get pendingCountForTesting => _scheduler.pendingCount;

  static Future<void> _stage(JmRecombineStage stage, int estimate) async {
    await stageHookForTesting?.call(stage, estimate);
  }

  static Future<({Uint8List bytes, String extension})> recombine(
    Uint8List imgData, {
    required String epsId,
    required String scrambleId,
    required String pictureName,
    String originalExtension = '.webp',
    JmDownloadImageEncoding encoding = JmDownloadImageEncoding.losslessPng,
    StreamImageAbortSignal? abortSignal,
  }) async {
    if (abortSignal?.isAborted == true) throw const ImageWorkCancelled();
    final segments = _getSegmentationNum(epsId, scrambleId, pictureName);
    if (segments <= 1) return (bytes: imgData, extension: originalExtension);
    JmRecombineLimits.admitEncodedBytes(imgData.length);
    await _stage(
        JmRecombineStage.queued, JmRecombineLimits.maximumWorkingBytes);
    if (abortSignal?.isAborted == true) throw const ImageWorkCancelled();
    final ticket = _scheduler.submit<({Uint8List bytes, String extension})>(
        key: 'jm-recombine-${_sequence++}',
        priority: ImageWorkPriority.visible,
        estimatedBytes: JmRecombineLimits.maximumWorkingBytes,
        run: (cancellation) async {
          cancellation.throwIfCancelled();
          final decoded = await _decodeToRgba(imgData, encoding, cancellation);
          cancellation.throwIfCancelled();
          await _stage(
              JmRecombineStage.encoding, decoded.estimatedWorkingBytes);
          cancellation.throwIfCancelled();
          Uint8List bytes;
          try {
            bytes = await _encodeInWorker(decoded, segments, encoding);
          } on JmStreamingEncoderLimit {
            throw JmRecombineLimit('jm-recombine-output-budget',
                encodedBytes: imgData.length,
                width: decoded.width,
                height: decoded.height,
                estimatedWorkingBytes: decoded.estimatedWorkingBytes);
          }
          cancellation.throwIfCancelled();
          await _stage(
              JmRecombineStage.completed, decoded.estimatedWorkingBytes);
          cancellation.throwIfCancelled();
          return (
            bytes: bytes,
            extension:
                encoding == JmDownloadImageEncoding.legacyJpeg ? '.jpg' : '.png'
          );
        });
    final abortBinding =
        abortSignal == null ? null : _JmAbortBinding(ticket.cancel);
    if (abortSignal != null) {
      unawaited(abortSignal.aborted.then(abortBinding!.onAborted));
    }
    try {
      return await ticket.future;
    } finally {
      abortBinding?.release();
    }
  }

  static Future<_DecodedJm> _decodeToRgba(
      Uint8List source,
      JmDownloadImageEncoding encoding,
      ImageWorkCancellation cancellation) async {
    cancellation.throwIfCancelled();
    final buffer = await ui.ImmutableBuffer.fromUint8List(source);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      cancellation.throwIfCancelled();
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      cancellation.throwIfCancelled();
      final estimated = JmRecombineLimits.admit(
          encodedBytes: source.length,
          width: descriptor.width,
          height: descriptor.height,
          encoding: encoding);
      await _stage(JmRecombineStage.decoding, estimated);
      cancellation.throwIfCancelled();
      codec = await descriptor.instantiateCodec();
      cancellation.throwIfCancelled();
      if (codec.frameCount > 1) {
        throw JmRecombineLimit('jm-recombine-animation',
            encodedBytes: source.length,
            width: descriptor.width,
            height: descriptor.height,
            estimatedWorkingBytes: estimated);
      }
      image = (await codec.getNextFrame()).image;
      cancellation.throwIfCancelled();
      // PNG and package:image consume straight RGBA; premultiplied rawRgba
      // would darken semi-transparent pixels when the saved file is displayed.
      final byteData =
          await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      cancellation.throwIfCancelled();
      if (byteData == null) throw StateError('JM pixel readback failed');
      final capacity = jmStreamingPngCapacity(image.width, image.height);
      return _DecodedJm(
          TransferableTypedData.fromList([
            byteData.buffer
                .asUint8List(byteData.offsetInBytes, byteData.lengthInBytes)
          ]),
          image.width,
          image.height,
          estimated,
          encoding == JmDownloadImageEncoding.legacyJpeg && capacity < 64 << 10
              ? 64 << 10
              : capacity);
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }
}
