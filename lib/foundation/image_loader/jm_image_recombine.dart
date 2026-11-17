/// Full-resolution JM restoration with serialized decode and bounded encoding.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';

import '../image_pipeline/image_work_scheduler.dart';
import '../jm_download_image_encoding.dart';
import '../jm_recombine_memory.dart';
import '../log.dart';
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
    this.limitStage,
    this.encoding,
    this.ceilingBytes,
  });

  final int encodedBytes;
  final int? width, height;

  /// Null when the untrusted arithmetic exceeds the exact JSON integer range.
  final int? estimatedWorkingBytes;

  /// `decode` or `encode` when the refusing phase is known. `input` means the
  /// 64 MiB compressed-input cap (raising the memory ceiling cannot help).
  final String? limitStage;
  final JmDownloadImageEncoding? encoding;

  /// The ceiling in force for this refusal. Null means the historical 128 MiB
  /// default, which keeps legacy exact JSON maps unchanged.
  final int? ceilingBytes;
  int get maximumWorkingBytes =>
      ceilingBytes ?? JmRecombineLimits.maximumWorkingBytes;

  @override
  String get message => switch (reason) {
        'jm-recombine-animation' => '暂不支持对 JM 动态图片重组，无法保持完整动画；原文件未修改。',
        'jm-recombine-jpeg-dimensions' =>
          '此图片尺寸超出 JPEG 格式限制，请改用 PNG 无损保存；原文件未修改。',
        'jm-recombine-output-budget' => 'JM 重组图片的编码结果超出安全内存预算；原文件未修改。',
        // 64 MiB 压缩输入是独立硬上限：调高"重组内存上限"没有用，不能指路。
        'jm-recombine-budget' when limitStage == 'input' =>
          '压缩输入超过 64 MiB 上限，无法重组此图片；原文件未修改。',
        'jm-recombine-budget'
            when maximumWorkingBytes >= maximumJmRecombineMemoryBytes =>
          'JM 图片重组超出安全内存预算：已到上限 ${maximumWorkingBytes >> 20} MiB，此页仍超出，暂时无法处理此图片；原文件未修改。',
        'jm-recombine-budget' =>
          'JM 图片重组超出安全内存预算：当前上限 ${maximumWorkingBytes >> 20} MiB；可在 设置 → 下载 → 禁漫 (jm) 网络 → JM 图片重组内存上限 里调高；原文件未修改。',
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
            if (limitStage != null) 'limitStage': limitStage,
            if (encoding != null) 'encoding': encoding!.value,
            if (ceilingBytes != null &&
                ceilingBytes != JmRecombineLimits.maximumWorkingBytes)
              'ceilingBytes': ceilingBytes,
          })}';
}

/// Working-buffer model paired with the encoder's real allocations.
///
/// `working = max(decode, encode)` (phases are sequential, never summed).
/// The output capacity is counted exactly once and only for in-memory output:
/// file output streams through a counting sink and keeps no whole buffer.
/// The tiny-image native floor is `max(2P, min(32 MiB, 4P))`, so a 2x3 raster
/// is not charged a 32 MiB decoder workspace.
class _JmAdmission {
  const _JmAdmission(
      this.workingBytes, this.sinkCapBytes, this.encoderCapBytes, this.stage);
  final int workingBytes;
  final int sinkCapBytes;
  final int encoderCapBytes;
  final String stage;
}

/// The limits remain raw 64 MiB / work 128 MiB by default. No image is resized
/// to admit it. The configurable work ceiling is supplied per call (056);
/// [defaultWorkingBytes] is an alias kept for callers that want the old name.
class JmRecombineLimits {
  static const maximumEncodedBytes = 64 << 20;
  static const maximumWorkingBytes = 128 << 20;
  static const defaultWorkingBytes = maximumWorkingBytes;
  static final _maximumExactJsonInteger = BigInt.from(0x1fffffffffffff);

  static int admitEncodedBytes(int encodedBytes,
          {int ceilingBytes = defaultWorkingBytes}) =>
      _admit(encodedBytes, 1, 1, JmDownloadImageEncoding.losslessPng,
              includeDimensions: false,
              fileOutput: true,
              ceilingBytes: ceilingBytes)
          .workingBytes;

  static int admit({
    required int encodedBytes,
    required int width,
    required int height,
    JmDownloadImageEncoding encoding = JmDownloadImageEncoding.losslessPng,
    bool fileOutput = false,
    int ceilingBytes = defaultWorkingBytes,
  }) =>
      _admit(encodedBytes, width, height, encoding,
              fileOutput: fileOutput, ceilingBytes: ceilingBytes)
          .workingBytes;

  static BigInt _ceil(BigInt value, int divisor) =>
      (value + BigInt.from(divisor - 1)) ~/ BigInt.from(divisor);

  static BigInt _min(BigInt a, BigInt b) => a < b ? a : b;

  static _JmAdmission _admit(
      int encodedBytes, int width, int height, JmDownloadImageEncoding encoding,
      {bool includeDimensions = true,
      bool fileOutput = false,
      int ceilingBytes = defaultWorkingBytes}) {
    if (encodedBytes < 0 || width <= 0 || height <= 0) {
      throw ArgumentError('JM image byte length and dimensions are invalid');
    }
    final w = BigInt.from(width), h = BigInt.from(height);
    final pixels = w * h;
    final encodedCopies = BigInt.from(encodedBytes) * BigInt.two;
    // Engine raster, a bounded native decoder workspace, straight RGBA readback
    // and its transferable copy. The readback survives into the encode phase.
    final native = _max(pixels * BigInt.two,
        _min(BigInt.from(32 << 20), pixels * BigInt.from(4)));
    final decoding =
        encodedCopies + pixels * BigInt.from(8) + native + BigInt.from(1 << 20);
    // Hard PNG bound, identical to jmStreamingPngCapacity: zlib's documented
    // deflateBound for the default 6/8 settings, plus PNG/IDAT framing.
    final filtered = pixels * BigInt.from(4) + h;
    final deflate = filtered +
        (filtered >> 12) +
        (filtered >> 14) +
        (filtered >> 25) +
        BigInt.from(13);
    final pngCapacity =
        deflate + BigInt.from(57) + _ceil(deflate, 64 << 10) * BigInt.from(12);
    // One JPEG expansion bound shared by admission and the encoder's hard cap
    // (4.5 * P + 1 MiB, calibrated with at least ten percent headroom). It is
    // the larger of the PNG bound and the calibration bound: PNG's ~4.0 B/px
    // bound is below the measured 4.11 B/px JPEG noise worst case.
    final jpegCapacity = _max(pngCapacity,
        (pixels * BigInt.from(9)) ~/ BigInt.two + BigInt.from(1 << 20));
    final outputCapacity = encoding == JmDownloadImageEncoding.losslessPng
        ? pngCapacity
        : jpegCapacity;
    final scratch = encoding == JmDownloadImageEncoding.losslessPng
        ? (w * BigInt.from(4) + BigInt.one) * BigInt.two +
            BigInt.from(64 << 10) +
            BigInt.from(512 << 10)
        : w * BigInt.from(32) + BigInt.from(640 << 10);
    final encodingPeak = encodedCopies +
        pixels * BigInt.from(8) +
        (fileOutput ? BigInt.zero : outputCapacity) +
        scratch;
    final decodingDominates = decoding >= encodingPeak;
    final working = decodingDominates ? decoding : encodingPeak;
    final stage = decodingDominates ? 'decode' : 'encode';
    // The compressed-input cap and the working-memory ceiling are separate
    // contracts: only the latter can be raised by the 056 setting.
    if (encodedBytes > maximumEncodedBytes) {
      throw JmRecombineLimit('jm-recombine-budget',
          encodedBytes: encodedBytes,
          width: includeDimensions ? width : null,
          height: includeDimensions ? height : null,
          estimatedWorkingBytes:
              working <= _maximumExactJsonInteger ? working.toInt() : null,
          limitStage: 'input',
          encoding: encoding,
          ceilingBytes: ceilingBytes);
    }
    // Header dimensions are untrusted: only narrow after the BigInt comparison.
    if (working > BigInt.from(ceilingBytes)) {
      throw JmRecombineLimit('jm-recombine-budget',
          encodedBytes: encodedBytes,
          width: includeDimensions ? width : null,
          height: includeDimensions ? height : null,
          estimatedWorkingBytes:
              working <= _maximumExactJsonInteger ? working.toInt() : null,
          limitStage: stage,
          encoding: encoding,
          ceilingBytes: ceilingBytes);
    }
    if (encoding == JmDownloadImageEncoding.legacyJpeg &&
        (width > 65535 || height > 65535)) {
      throw JmRecombineLimit('jm-recombine-jpeg-dimensions',
          encodedBytes: encodedBytes,
          width: width,
          height: height,
          estimatedWorkingBytes: working.toInt(),
          limitStage: 'encode',
          encoding: encoding,
          ceilingBytes: ceilingBytes);
    }
    final encoderCap = outputCapacity.toInt();
    return _JmAdmission(
        working.toInt(), fileOutput ? 0 : encoderCap, encoderCap, stage);
  }

  static BigInt _max(BigInt a, BigInt b) => a > b ? a : b;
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
  const _DecodedJm(
      this.rgba,
      this.width,
      this.height,
      this.estimatedWorkingBytes,
      this.sinkCap,
      this.encoderCap,
      this.rssAfterReadback);
  final TransferableTypedData rgba;
  final int width, height, estimatedWorkingBytes;

  /// Admission capacity for an in-memory destination; zero for file output.
  final int sinkCap;

  /// Hard encoder cap. Always positive, including file output.
  final int encoderCap;
  final int rssAfterReadback;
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

String _jmExtension(JmDownloadImageEncoding encoding) =>
    encoding == JmDownloadImageEncoding.legacyJpeg ? '.jpg' : '.png';

// JM 的 GIF 原本就不参与图块重组。按文件头识别，避免 URL 后缀或
// Content-Type 错标时进入静态编码链，丢失动画或被多帧检查拒绝。
bool _isOriginalJmGif(Uint8List bytes) =>
    bytes.length >= 6 &&
    bytes[0] == 0x47 &&
    bytes[1] == 0x49 &&
    bytes[2] == 0x46 &&
    bytes[3] == 0x38 &&
    (bytes[4] == 0x37 || bytes[4] == 0x39) &&
    bytes[5] == 0x61;

void _admitOriginalJmGif(
    Uint8List bytes, JmDownloadImageEncoding encoding, int ceilingBytes) {
  // 原样保存无需预留 raster/编码工作区，仍遵守独立的压缩输入上限。
  if (bytes.length > JmRecombineLimits.maximumEncodedBytes) {
    throw JmRecombineLimit('jm-recombine-budget',
        encodedBytes: bytes.length,
        limitStage: 'input',
        encoding: encoding,
        ceilingBytes: ceilingBytes);
  }
}

/// Counts bytes the worker actually hands to the staging file.
class _CountingFileSink implements Sink<List<int>> {
  _CountingFileSink(this._sink);
  final IOSink _sink;
  int length = 0;

  @override
  void add(List<int> data) {
    _sink.add(data);
    length += data.length;
  }

  @override
  void close() {}
}

/// Numeric-only per-page RSS sampling. Never contains a URL, account or name.
void _logJmRecombineMemory({
  required bool completed,
  required JmDownloadImageEncoding encoding,
  required int ceiling,
  int? estimate,
  int? rssAfterReadback,
  int? rssAfterEncode,
  String? reason,
  String? limitStage,
}) {
  LogManager.addLog(
      LogLevel.info,
      'JmRecombineMemory',
      jsonEncode({
        'completed': completed,
        'encoding': encoding.value,
        'ceiling': ceiling,
        if (estimate != null) 'estimate': estimate,
        if (rssAfterReadback != null) 'rssAfterReadback': rssAfterReadback,
        if (rssAfterEncode != null) 'rssAfterEncode': rssAfterEncode,
        'rssNow': ProcessInfo.currentRss,
        if (reason != null) 'reason': reason,
        if (limitStage != null) 'limitStage': limitStage,
      }));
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
            maximumOutputBytes: data.sinkCap),
        debugName: 'JmRecombine');

/// Streams the encoder straight into [stagingPath]; no whole output is retained.
Future<int> _encodeToFileInWorker(_DecodedJm data, int segments,
        JmDownloadImageEncoding encoding, String stagingPath) =>
    Isolate.run(() async {
      final staging = File(stagingPath);
      staging.parent.createSync(recursive: true);
      final fileSink = staging.openWrite();
      final counter = _CountingFileSink(fileSink);
      try {
        encodeJmReorderedRgbaToSink(data.rgba.materialize().asUint8List(),
            width: data.width,
            height: data.height,
            segments: segments,
            encoding: encoding,
            maximumOutputBytes: data.encoderCap,
            output: counter);
        await fileSink.flush();
        await fileSink.close();
        return counter.length;
      } catch (_) {
        try {
          await fileSink.close();
        } catch (_) {}
        try {
          if (staging.existsSync()) staging.deleteSync();
        } catch (_) {}
        rethrow;
      }
    }, debugName: 'JmRecombineFile');

class JmRecombine {
  // Reserve the entire per-job ceiling before even creating ImmutableBuffer.
  // Readers and downloads share this lane, so parallel callers cannot decode
  // several full rasters while the old encoder queue processes just one.
  // The budget is the maximum configurable tier (256 MiB), while admission and
  // each submit use the selected tier (056): a 192/256 job must not be rejected
  // here with ImageWorkBudgetExceeded before the real admission runs.
  static final _scheduler = ImageWorkScheduler(
      maxConcurrent: 1,
      maxExecutionPending: 8,
      memoryBudgetBytes: maximumJmRecombineMemoryBytes);
  static int _sequence = 0;

  /// Test-only phase gates do not replace the production decoder/encoder.
  static Future<void> Function(JmRecombineStage, int)? stageHookForTesting;

  /// Test-only signal fired after the file worker is launched but before its
  /// output is awaited. Production leaves this null.
  static Future<void> Function()? fileEncodeStartedForTesting;
  static int get activeCountForTesting => _scheduler.activeCount;
  static int get reservedBytesForTesting => _scheduler.reservedBytes;
  static int get pendingCountForTesting => _scheduler.pendingCount;
  static int get memoryBudgetBytesForTesting => _scheduler.memoryBudgetBytes;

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
    int maximumWorkingBytes = JmRecombineLimits.defaultWorkingBytes,
  }) async {
    if (abortSignal?.isAborted == true) throw const ImageWorkCancelled();
    if (_isOriginalJmGif(imgData)) {
      _admitOriginalJmGif(imgData, encoding, maximumWorkingBytes);
      return (bytes: imgData, extension: '.gif');
    }
    final segments = _getSegmentationNum(epsId, scrambleId, pictureName);
    if (segments <= 1) return (bytes: imgData, extension: originalExtension);
    try {
      JmRecombineLimits.admitEncodedBytes(imgData.length,
          ceilingBytes: maximumWorkingBytes);
      await _stage(JmRecombineStage.queued, maximumWorkingBytes);
      if (abortSignal?.isAborted == true) throw const ImageWorkCancelled();
      final ticket = _scheduler.submit<({Uint8List bytes, String extension})>(
          key: 'jm-recombine-${_sequence++}',
          priority: ImageWorkPriority.visible,
          estimatedBytes: maximumWorkingBytes,
          run: (cancellation) async {
            cancellation.throwIfCancelled();
            final decoded = await _decodeToRgba(
                imgData, encoding, false, cancellation,
                ceilingBytes: maximumWorkingBytes);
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
                  estimatedWorkingBytes: decoded.estimatedWorkingBytes,
                  limitStage: 'encode',
                  encoding: encoding,
                  ceilingBytes: maximumWorkingBytes);
            }
            cancellation.throwIfCancelled();
            _logJmRecombineMemory(
                completed: true,
                encoding: encoding,
                ceiling: maximumWorkingBytes,
                estimate: decoded.estimatedWorkingBytes,
                rssAfterReadback: decoded.rssAfterReadback,
                rssAfterEncode: ProcessInfo.currentRss);
            await _stage(
                JmRecombineStage.completed, decoded.estimatedWorkingBytes);
            cancellation.throwIfCancelled();
            return (bytes: bytes, extension: _jmExtension(encoding));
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
    } on JmRecombineLimit catch (error) {
      _logJmRecombineMemory(
          completed: false,
          encoding: error.encoding ?? encoding,
          ceiling: error.maximumWorkingBytes,
          estimate: error.estimatedWorkingBytes,
          reason: error.reason,
          limitStage: error.limitStage);
      rethrow;
    } catch (error) {
      // Queue exhaustion, decoder workspace failures and other non-cancel
      // failures still deserve one numeric-only per-page record.
      if (error is! ImageWorkCancelled) {
        _logJmRecombineMemory(
            completed: false,
            encoding: encoding,
            ceiling: maximumWorkingBytes,
            reason: error.runtimeType.toString());
      }
      rethrow;
    }
  }

  /// File-output variant used by downloads: the worker opens [stagingPath] and
  /// streams the encoder into it. `segments <= 1` copies the original bytes and
  /// preserves the original extension, never inventing `.png`/`.jpg`.
  /// GIF 按实际文件头识别，保留原始字节与 `.gif` 后缀，不参与重排。
  static Future<({int length, String extension})> recombineToFile(
    Uint8List imgData, {
    required String epsId,
    required String scrambleId,
    required String pictureName,
    String originalExtension = '.webp',
    JmDownloadImageEncoding encoding = JmDownloadImageEncoding.losslessPng,
    StreamImageAbortSignal? abortSignal,
    required String stagingPath,
    int maximumWorkingBytes = JmRecombineLimits.defaultWorkingBytes,
  }) async {
    if (abortSignal?.isAborted == true) throw const ImageWorkCancelled();
    final staging = File(stagingPath);
    if (_isOriginalJmGif(imgData)) {
      _admitOriginalJmGif(imgData, encoding, maximumWorkingBytes);
      try {
        await staging.parent.create(recursive: true);
        if (abortSignal?.isAborted == true) throw const ImageWorkCancelled();
        await staging.writeAsBytes(imgData, flush: true);
        if (abortSignal?.isAborted == true) throw const ImageWorkCancelled();
        return (length: imgData.length, extension: '.gif');
      } catch (_) {
        // 等原始写入收口后清理，取消不能留下可被误认成完整页的半成品。
        try {
          if (await staging.exists()) await staging.delete();
        } catch (_) {}
        rethrow;
      }
    }
    final segments = _getSegmentationNum(epsId, scrambleId, pictureName);
    if (segments <= 1) {
      await staging.parent.create(recursive: true);
      await staging.writeAsBytes(imgData, flush: true);
      return (length: imgData.length, extension: originalExtension);
    }
    // A cancelled ticket future resolves before a running worker returns.
    // Track the worker's own settlement so staging is never deleted while it
    // is still being written.
    final settled = Completer<void>();
    var started = false;
    Future<void> settleAndClean() async {
      if (!started && !settled.isCompleted) settled.complete();
      await settled.future;
      try {
        if (await staging.exists()) await staging.delete();
      } catch (_) {}
    }

    try {
      JmRecombineLimits.admitEncodedBytes(imgData.length,
          ceilingBytes: maximumWorkingBytes);
      await _stage(JmRecombineStage.queued, maximumWorkingBytes);
      if (abortSignal?.isAborted == true) throw const ImageWorkCancelled();
      final ticket = _scheduler.submit<({int length, String extension})>(
          key: 'jm-recombine-file-${_sequence++}',
          priority: ImageWorkPriority.visible,
          estimatedBytes: maximumWorkingBytes,
          run: (cancellation) async {
            started = true;
            try {
              cancellation.throwIfCancelled();
              final decoded = await _decodeToRgba(
                  imgData, encoding, true, cancellation,
                  ceilingBytes: maximumWorkingBytes);
              cancellation.throwIfCancelled();
              await _stage(
                  JmRecombineStage.encoding, decoded.estimatedWorkingBytes);
              cancellation.throwIfCancelled();
              int length;
              final encodingFuture = _encodeToFileInWorker(
                  decoded, segments, encoding, stagingPath);
              // Deterministic window for the cancellation test: the worker is
              // already running, but its staging writes are not awaited yet.
              await fileEncodeStartedForTesting?.call();
              try {
                length = await encodingFuture;
              } on JmStreamingEncoderLimit {
                throw JmRecombineLimit('jm-recombine-output-budget',
                    encodedBytes: imgData.length,
                    width: decoded.width,
                    height: decoded.height,
                    estimatedWorkingBytes: decoded.estimatedWorkingBytes,
                    limitStage: 'encode',
                    encoding: encoding,
                    ceilingBytes: maximumWorkingBytes);
              }
              cancellation.throwIfCancelled();
              _logJmRecombineMemory(
                  completed: true,
                  encoding: encoding,
                  ceiling: maximumWorkingBytes,
                  estimate: decoded.estimatedWorkingBytes,
                  rssAfterReadback: decoded.rssAfterReadback,
                  rssAfterEncode: ProcessInfo.currentRss);
              await _stage(
                  JmRecombineStage.completed, decoded.estimatedWorkingBytes);
              cancellation.throwIfCancelled();
              return (length: length, extension: _jmExtension(encoding));
            } finally {
              if (!settled.isCompleted) settled.complete();
            }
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
    } on JmRecombineLimit catch (error) {
      await settleAndClean();
      _logJmRecombineMemory(
          completed: false,
          encoding: error.encoding ?? encoding,
          ceiling: error.maximumWorkingBytes,
          estimate: error.estimatedWorkingBytes,
          reason: error.reason,
          limitStage: error.limitStage);
      rethrow;
    } catch (error) {
      await settleAndClean();
      if (error is! ImageWorkCancelled) {
        _logJmRecombineMemory(
            completed: false,
            encoding: encoding,
            ceiling: maximumWorkingBytes,
            reason: error.runtimeType.toString());
      }
      rethrow;
    }
  }

  static Future<_DecodedJm> _decodeToRgba(
      Uint8List source,
      JmDownloadImageEncoding encoding,
      bool fileOutput,
      ImageWorkCancellation cancellation,
      {int ceilingBytes = JmRecombineLimits.defaultWorkingBytes}) async {
    cancellation.throwIfCancelled();
    final buffer = await ui.ImmutableBuffer.fromUint8List(source);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      cancellation.throwIfCancelled();
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      cancellation.throwIfCancelled();
      final admission = JmRecombineLimits._admit(
          source.length, descriptor.width, descriptor.height, encoding,
          fileOutput: fileOutput, ceilingBytes: ceilingBytes);
      await _stage(JmRecombineStage.decoding, admission.workingBytes);
      cancellation.throwIfCancelled();
      codec = await descriptor.instantiateCodec();
      cancellation.throwIfCancelled();
      if (codec.frameCount > 1) {
        throw JmRecombineLimit('jm-recombine-animation',
            encodedBytes: source.length,
            width: descriptor.width,
            height: descriptor.height,
            estimatedWorkingBytes: admission.workingBytes,
            limitStage: 'decode',
            encoding: encoding,
            ceilingBytes: ceilingBytes);
      }
      image = (await codec.getNextFrame()).image;
      cancellation.throwIfCancelled();
      final width = image.width, height = image.height;
      // PNG and package:image consume straight RGBA; premultiplied rawRgba
      // would darken semi-transparent pixels when the saved file is displayed.
      final byteData =
          await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      cancellation.throwIfCancelled();
      if (byteData == null) throw StateError('JM pixel readback failed');
      // Release the engine raster before building the transferable copy so the
      // readback and the raster never overlap with the transfer buffer.
      image.dispose();
      image = null;
      final rssAfterReadback = ProcessInfo.currentRss;
      return _DecodedJm(
          TransferableTypedData.fromList([
            byteData.buffer
                .asUint8List(byteData.offsetInBytes, byteData.lengthInBytes)
          ]),
          width,
          height,
          admission.workingBytes,
          admission.sinkCapBytes,
          admission.encoderCapBytes,
          rssAfterReadback);
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }
}
