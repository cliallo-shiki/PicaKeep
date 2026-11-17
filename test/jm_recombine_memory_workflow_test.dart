import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:picakeep/foundation/image_loader/jm_image_recombine.dart';
import 'package:picakeep/foundation/image_loader/stream_image_provider.dart';
import 'package:picakeep/foundation/image_pipeline/image_work_scheduler.dart';
import 'package:picakeep/foundation/jm_download_image_encoding.dart';
import 'package:picakeep/foundation/log.dart';

const _width = 2083, _height = 3052, _encodedLength = 585520;

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc >> 1) ^ ((crc & 1) == 0 ? 0 : 0xedb88320);
    }
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

/// A valid ancillary PNG text chunk recreates the precise reported encoded
/// length without depending on a user's page, site, account or image contents.
Uint8List _padPng(Uint8List png, int targetLength) {
  expect(png.sublist(png.length - 8, png.length - 4), [73, 69, 78, 68]);
  final payloadLength = targetLength - png.length - 12;
  expect(payloadLength, greaterThan(8));
  final chunk = Uint8List(payloadLength + 12);
  final words = ByteData.sublistView(chunk);
  words.setUint32(0, payloadLength);
  chunk.setRange(4, 8, [116, 69, 88, 116]); // tEXt
  chunk.fillRange(8, 8 + payloadLength, 120);
  chunk.setRange(8, 16, [102, 105, 120, 116, 117, 114, 101, 0]);
  words.setUint32(chunk.length - 4,
      _crc32(Uint8List.sublistView(chunk, 4, chunk.length - 4)));
  return (BytesBuilder(copy: false)
        ..add(Uint8List.sublistView(png, 0, png.length - 12))
        ..add(chunk)
        ..add(Uint8List.sublistView(png, png.length - 12)))
      .takeBytes();
}

Future<Uint8List> _neutralPng(int width, int height, int targetLength) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final paint = ui.Paint();
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x += 128) {
      paint.color = ui.Color.fromARGB(255, y & 255, y >> 8, (x ~/ 128) * 15);
      canvas.drawRect(
          ui.Rect.fromLTWH(x.toDouble(), y.toDouble(),
              math.min(128, width - x).toDouble(), 1),
          paint);
    }
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final encoded = await image.toByteData(format: ui.ImageByteFormat.png);
    return _padPng(
        encoded!.buffer
            .asUint8List(encoded.offsetInBytes, encoded.lengthInBytes),
        targetLength);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

class _Raster {
  _Raster(this.bytes, this.width, this.height);
  final Uint8List bytes;
  final int width, height;
}

Future<_Raster> _pixels(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    codec = await descriptor.instantiateCodec();
    image = (await codec.getNextFrame()).image;
    final data =
        await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    return _Raster(
        data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        image.width,
        image.height);
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

List<int> _expectedRows(int height, int segments) {
  final size = height ~/ segments, remainder = height % segments;
  return [
    for (var y = (segments - 1) * size; y < height; y++) y,
    for (var segment = segments - 2; segment >= 0; segment--)
      for (var y = segment * size; y < (segment + 1) * size; y++) y,
  ]..alsoCheckRemainder(height, size, remainder);
}

extension on List<int> {
  void alsoCheckRemainder(int height, int size, int remainder) {
    expect(length, height);
    expect(sublist(0, size + remainder).last, height - 1);
  }
}

Future<void> _allPixels(Uint8List original, Uint8List result,
    {required int width, required int height, required int segments}) async {
  final source = await _pixels(original), restored = await _pixels(result);
  expect((source.width, source.height), (width, height));
  expect((restored.width, restored.height), (width, height));
  final rows = _expectedRows(height, segments), stride = width * 4;
  // Every pixel is checked; no second full expected raster is allocated.
  for (var y = 0; y < height; y++) {
    final from = rows[y] * stride, to = y * stride;
    expect(Uint8List.sublistView(restored.bytes, to, to + stride),
        Uint8List.sublistView(source.bytes, from, from + stride),
        reason:
            'all RGBA pixels of restored row $y must match source ${rows[y]}');
  }
}

Future<Uint8List> _referenceJpeg(Uint8List original, int segments) async {
  final source = await _pixels(original);
  final rows = _expectedRows(source.height, segments),
      stride = source.width * 4;
  final reordered = Uint8List(source.bytes.length);
  for (var y = 0; y < source.height; y++) {
    reordered.setRange(
        y * stride, (y + 1) * stride, source.bytes, rows[y] * stride);
  }
  final image = img.Image.fromBytes(
      width: source.width,
      height: source.height,
      bytes: reordered.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba);
  return img.encodeJpg(image, quality: 100, chroma: img.JpegChroma.yuv444);
}

Future<void> _sameDecodedPixels(Uint8List actual, Uint8List expected) async {
  final got = await _pixels(actual), reference = await _pixels(expected);
  expect((got.width, got.height), (reference.width, reference.height));
  final stride = got.width * 4;
  for (var y = 0; y < got.height; y++) {
    expect(Uint8List.sublistView(got.bytes, y * stride, (y + 1) * stride),
        Uint8List.sublistView(reference.bytes, y * stride, (y + 1) * stride),
        reason: 'restart markers must preserve every decoded pixel in row $y');
  }
}

Future<void> _until(bool Function() ready, {int attempts = 500}) async {
  for (var i = 0; i < attempts && !ready(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(ready(), isTrue, reason: 'bounded checkpoint wait');
}

Uint8List _oversizedHeader(Uint8List original) {
  final bytes = Uint8List.fromList(original);
  final words = ByteData.sublistView(bytes);
  words.setUint32(16, 5000);
  words.setUint32(20, 5000);
  words.setUint32(29, _crc32(Uint8List.sublistView(bytes, 12, 29)));
  return bytes;
}

Uint8List _animation() {
  img.Image frame(int red) {
    final image = img.Image(width: 2, height: 22, withPalette: true);
    image.palette!.setRgb(1, red, 0, 255 - red);
    for (var y = 0; y < image.height; y++) {
      for (var x = 0; x < image.width; x++) {
        image.setPixelIndex(x, y, 1);
      }
    }
    return image;
  }

  return (img.GifEncoder(repeat: 2)
        ..addFrame(frame(255), duration: 60)
        ..addFrame(frame(0), duration: 130))
      .finish()!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Uint8List png, jpeg, small;
  var requestSequence = 0;
  final gatesToRelease = <Completer<void>>[];
  Completer<void> gate() {
    final value = Completer<void>();
    gatesToRelease.add(value);
    return value;
  }

  final recording = LogManager.recordingEnabled;
  setUpAll(() async {
    LogManager.recordingEnabled = false;
    root = Directory.systemTemp.createTempSync('jm_recombine_memory_');
    png = await _neutralPng(_width, _height, _encodedLength);
    final raster = await _pixels(png);
    jpeg = img.encodeJpg(
        img.Image.fromBytes(
            width: _width,
            height: _height,
            bytes: raster.bytes.buffer,
            numChannels: 4,
            order: img.ChannelOrder.rgba),
        quality: 92,
        chroma: img.JpegChroma.yuv444);
    final tiny = img.Image(width: 64, height: 65, numChannels: 4);
    for (var y = 0; y < tiny.height; y++) {
      for (var x = 0; x < tiny.width; x++) {
        tiny.setPixelRgba(
            x, y, (x * 7) & 255, (y * 11) & 255, ((x + y) * 3) & 255, 255);
      }
    }
    small = img.encodePng(tiny);
  });
  tearDown(() async {
    JmRecombine.stageHookForTesting = null;
    JmRecombine.fileEncodeStartedForTesting = null;
    for (final pending in gatesToRelease) {
      if (!pending.isCompleted) pending.complete();
    }
    gatesToRelease.clear();
    await _until(() => JmRecombine.activeCountForTesting == 0, attempts: 4000);
    expect(JmRecombine.reservedBytesForTesting, 0);
    expect(JmRecombine.pendingCountForTesting, 0);
  });
  tearDownAll(() async {
    LogManager.recordingEnabled = recording;
    await root.delete(recursive: true);
  });

  Future<void> unchanged(File file, Uint8List bytes, String digest) async {
    expect(sha256.convert(bytes).toString(), digest);
    expect(sha256.convert(await file.readAsBytes()).toString(), digest);
  }

  for (final input in ['png', 'jpeg']) {
    for (final encoding in JmDownloadImageEncoding.values) {
      test(
          '2083x3052 $input to ${encoding.value} preserves all row geometry and original file',
          () async {
        final bytes = input == 'png' ? png : jpeg;
        final digest = sha256.convert(bytes).toString();
        final file = File('${root.path}/$input-${encoding.value}.source');
        await file.writeAsBytes(bytes, flush: true);
        if (input == 'png') {
          expect(bytes.length, _encodedLength);
          expect(2 * bytes.length + _width * _height * 24, 153746624);
        }
        expect(
            JmRecombineLimits.admit(
                encodedBytes: bytes.length, width: _width, height: _height),
            lessThanOrEqualTo(128 << 20));
        // The post-421926 hash rule maps "500000memory-003" to 16 segments;
        // the older interval chooses ten. Both leave nonzero remainder rows.
        final segments = input == 'png' ? 10 : 16;
        final result = await JmRecombine.recombine(bytes,
            epsId: input == 'png' ? '220981' : '500000',
            scrambleId: kJmScrambleId,
            pictureName: input == 'png' ? 'memory-001' : 'memory-003',
            originalExtension: '.$input',
            encoding: encoding);
        if (encoding == JmDownloadImageEncoding.losslessPng) {
          expect(result.extension, '.png');
          await _allPixels(bytes, result.bytes,
              width: _width, height: _height, segments: segments);
        } else {
          expect(result.extension, '.jpg');
          expect(result.bytes.take(3), [255, 216, 255]);
          final restored = await _pixels(result.bytes);
          expect((restored.width, restored.height), (_width, _height));
          final reference = await _referenceJpeg(bytes, segments);
          // Large pages have restart markers per eight-row strip. Their
          // entropy streams differ, while their full decoded raster must
          // equal the old full-frame quality-100/444 reference exactly.
          await _sameDecodedPixels(result.bytes, reference);
        }
        await unchanged(file, bytes, digest);
      }, timeout: const Timeout(Duration(minutes: 2)));
    }
  }

  test(
      'actual oversized PNG metadata is still refused before full raster decode',
      () async {
    final bytes = _oversizedHeader(png);
    final digest = sha256.convert(bytes).toString();
    await expectLater(
        JmRecombine.recombine(bytes,
            epsId: '220981',
            scrambleId: kJmScrambleId,
            pictureName: 'oversize',
            originalExtension: '.png'),
        throwsA(isA<JmRecombineLimit>()
            .having((e) => e.reason, 'reason', 'jm-recombine-budget')
            .having((e) => e.width, 'width', 5000)
            .having((e) => e.height, 'height', 5000)));
    expect(sha256.convert(bytes).toString(), digest);
  });

  test('GIF 原样通过且不占重组执行槽，原始帧字节保持不变', () async {
    final bytes = _animation();
    final digest = sha256.convert(bytes).toString();
    final stages = <JmRecombineStage>[];
    JmRecombine.stageHookForTesting = (stage, _) async => stages.add(stage);
    final result = await JmRecombine.recombine(bytes,
        epsId: '220981',
        scrambleId: kJmScrambleId,
        pictureName: 'animation',
        originalExtension: '.jpg');
    expect(result.extension, '.gif');
    expect(sha256.convert(result.bytes).toString(), digest);
    expect(img.decodeGif(result.bytes)!.numFrames, 2);
    expect(stages, isEmpty);
    expect(JmRecombine.reservedBytesForTesting, 0);
    expect(sha256.convert(bytes).toString(), digest);
  });

  test(
      'small JPEG path remains byte-identical to the original quality100 444 encoder',
      () async {
    final result = await JmRecombine.recombine(small,
        epsId: '220981',
        scrambleId: kJmScrambleId,
        pictureName: 'small-encoder',
        originalExtension: '.png',
        encoding: JmDownloadImageEncoding.legacyJpeg);
    expect(result.extension, '.jpg');
    expect(result.bytes, await _referenceJpeg(small, 10));
  });

  Future<({Uint8List bytes, String extension})> reorder(
          {StreamImageAbortSignal? abort}) =>
      JmRecombine.recombine(png,
          epsId: '220981',
          scrambleId: kJmScrambleId,
          pictureName: 'memory-checkpoint-${requestSequence++}',
          originalExtension: '.png',
          abortSignal: abort);

  test(
      'two real large-page calls serialize decode and keep one work reservation within 128MiB',
      () async {
    final gates = [gate(), gate()];
    var decoding = 0, maximumActive = 0, maximumReserved = 0;
    JmRecombine.stageHookForTesting = (stage, estimated) async {
      maximumActive =
          math.max(maximumActive, JmRecombine.activeCountForTesting);
      maximumReserved =
          math.max(maximumReserved, JmRecombine.reservedBytesForTesting);
      expect(estimated, lessThanOrEqualTo(128 << 20));
      if (stage == JmRecombineStage.decoding) {
        final ordinal = decoding++;
        await gates[ordinal].future;
      }
    };
    final first = reorder(), second = reorder();
    await _until(
        () => decoding == 1 && JmRecombine.pendingCountForTesting >= 2);
    expect(JmRecombine.activeCountForTesting, 1);
    expect(JmRecombine.reservedBytesForTesting, greaterThan(0));
    gates[0].complete();
    await first;
    await _until(() => decoding == 2);
    expect(JmRecombine.activeCountForTesting, 1);
    gates[1].complete();
    await second;
    expect(maximumActive, 1);
    expect(maximumReserved, greaterThan(0));
    expect(maximumReserved, lessThanOrEqualTo(128 << 20));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
      'queued cancellation rejects immediately and never starts the queued decoder',
      () async {
    final held = gate();
    var decoding = 0;
    JmRecombine.stageHookForTesting = (stage, estimated) async {
      if (stage == JmRecombineStage.decoding && decoding++ == 0) {
        await held.future;
      }
    };
    final first = reorder();
    await _until(() => decoding == 1);
    final signal = StreamImageAbortSignal();
    final cancelled = reorder(abort: signal);
    final refusal = expectLater(cancelled, throwsA(isA<ImageWorkCancelled>()));
    await _until(() => JmRecombine.pendingCountForTesting >= 2);
    signal.abort();
    await refusal.timeout(const Duration(seconds: 3));
    expect(decoding, 1);
    expect(JmRecombine.activeCountForTesting, 1);
    held.complete();
    await first;
    await reorder();
    expect(decoding, 2);
  }, timeout: const Timeout(Duration(minutes: 2)));

  for (final stage in [JmRecombineStage.decoding, JmRecombineStage.encoding]) {
    test(
        '${stage.name} cancellation keeps the reservation until cleanup before next decode',
        () async {
      final held = gate();
      var entered = false, decoding = 0, completed = 0;
      JmRecombine.stageHookForTesting = (current, estimated) async {
        if (current == JmRecombineStage.decoding) decoding++;
        if (current == JmRecombineStage.completed) completed++;
        if (current == stage && !entered) {
          entered = true;
          await held.future;
        }
      };
      final signal = StreamImageAbortSignal();
      final digest = sha256.convert(png).toString();
      final running = reorder(abort: signal);
      final refusal = expectLater(running, throwsA(isA<ImageWorkCancelled>()));
      await _until(() => entered);
      signal.abort();
      await refusal.timeout(const Duration(seconds: 3));
      expect(JmRecombine.activeCountForTesting, 1);
      expect(JmRecombine.reservedBytesForTesting, greaterThan(0));
      final next = reorder();
      await _until(() => JmRecombine.pendingCountForTesting >= 2);
      expect(decoding, 1);
      held.complete();
      await next;
      expect(decoding, 2);
      expect(completed, 1);
      expect(sha256.convert(png).toString(), digest);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test(
        '${stage.name} failure releases the lease and a subsequent real image completes',
        () async {
      var failed = false;
      JmRecombine.stageHookForTesting = (current, estimated) async {
        if (current == stage && !failed) {
          failed = true;
          throw StateError('neutral checkpoint failure');
        }
      };
      final digest = sha256.convert(png).toString();
      await expectLater(reorder(), throwsA(isA<StateError>()));
      await _until(() => JmRecombine.activeCountForTesting == 0);
      expect(JmRecombine.reservedBytesForTesting, 0);
      expect(JmRecombine.pendingCountForTesting, 0);
      final next = await reorder();
      expect(next.extension, '.png');
      expect(sha256.convert(png).toString(), digest);
      expect(failed, isTrue);
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  test('3000x3600 reported page recombines PNG in memory with one reservation',
      () async {
    const width = 3000, height = 3600, encoded = 1939432;
    final page = await _neutralPng(width, height, encoded);
    expect(page.length, encoded);
    final digest = sha256.convert(page).toString();
    var decoding = 0;
    JmRecombine.stageHookForTesting = (stage, estimate) async {
      if (stage == JmRecombineStage.decoding) {
        decoding++;
        expect(JmRecombine.activeCountForTesting, 1);
        expect(estimate, lessThanOrEqualTo(128 << 20));
      }
    };
    final result = await JmRecombine.recombine(page,
        epsId: '220981',
        scrambleId: kJmScrambleId,
        pictureName: 'memory-3000x3600',
        originalExtension: '.png');
    expect(decoding, 1);
    expect(result.extension, '.png');
    await _allPixels(page, result.bytes,
        width: width, height: height, segments: 10);
    expect(JmRecombine.activeCountForTesting, 0);
    expect(JmRecombine.reservedBytesForTesting, 0);
    expect(JmRecombine.pendingCountForTesting, 0);
    expect(sha256.convert(page).toString(), digest);

    // The same page through the file-output entry must be byte-identical.
    final staging = File('${root.path}/reported-3000x3600.png.part');
    final fileResult = await JmRecombine.recombineToFile(page,
        epsId: '220981',
        scrambleId: kJmScrambleId,
        pictureName: 'memory-3000x3600-file',
        originalExtension: '.png',
        stagingPath: staging.path);
    expect(fileResult.extension, '.png');
    expect(fileResult.length, result.bytes.length);
    expect(await staging.readAsBytes(), result.bytes);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('3000x3600 cancellation waits for the file worker and leaves no staging',
      () async {
    const width = 3000, height = 3600, encoded = 1939432;
    final page = await _neutralPng(width, height, encoded);
    final staging = File('${root.path}/cancel-3000.part');
    final abort = StreamImageAbortSignal();
    // Deterministic window: the hook fires after the worker is launched but
    // before its staging writes are awaited. The old code deleted `.part`
    // immediately on cancellation, then let the worker recreate it.
    JmRecombine.fileEncodeStartedForTesting = () async {
      abort.abort();
    };
    final running = JmRecombine.recombineToFile(page,
        epsId: '220981',
        scrambleId: kJmScrambleId,
        pictureName: 'cancel-3000',
        originalExtension: '.png',
        abortSignal: abort,
        stagingPath: staging.path);
    await expectLater(running, throwsA(isA<ImageWorkCancelled>()));
    expect(await staging.exists(), isFalse,
        reason: 'staging must be deleted only after the worker settles');
    expect(await File('${root.path}/cancel-3000.png').exists(), isFalse);

    final retried = await JmRecombine.recombineToFile(page,
        epsId: '220981',
        scrambleId: kJmScrambleId,
        pictureName: 'cancel-3000',
        originalExtension: '.png',
        stagingPath: staging.path);
    expect(retried.extension, '.png');
    expect(retried.length, await staging.length());
    expect(img.decodePng(await staging.readAsBytes()), isNotNull);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('3000x3600 reported page writes JPEG to staging with reference pixels',
      () async {
    const width = 3000, height = 3600;
    final page = await _neutralPng(width, height, 1939432);
    final raster = await _pixels(page);
    final jpeg = img.encodeJpg(
        img.Image.fromBytes(
            width: width,
            height: height,
            bytes: raster.bytes.buffer,
            numChannels: 4,
            order: img.ChannelOrder.rgba),
        quality: 92,
        chroma: img.JpegChroma.yuv444);
    // The decode lower bound for this page allows E <= 6,607,360.
    expect(jpeg.length, lessThanOrEqualTo(6607360));
    final digest = sha256.convert(jpeg).toString();
    final staging = File('${root.path}/reported-3000x3600.part');
    final result = await JmRecombine.recombineToFile(jpeg,
        epsId: '220981',
        scrambleId: kJmScrambleId,
        pictureName: 'memory-3000x3600-jpeg',
        originalExtension: '.jpg',
        encoding: JmDownloadImageEncoding.legacyJpeg,
        stagingPath: staging.path);
    expect(result.extension, '.jpg');
    expect(result.length, await staging.length());
    final bytes = await staging.readAsBytes();
    final reference = await _referenceJpeg(jpeg, 10);
    await _sameDecodedPixels(bytes, reference);
    expect(sha256.convert(jpeg).toString(), digest);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('queue saturation rejects the ninth pending recombine before decoding',
      () async {
    final held = gate();
    var decoding = 0;
    JmRecombine.stageHookForTesting = (stage, estimate) async {
      if (stage == JmRecombineStage.decoding && decoding++ == 0) {
        await held.future;
      }
    };
    final pending = <Future<({Uint8List bytes, String extension})>>[];
    // JM page downloads are clamped to min(settings[79], 7) so a 16-page burst
    // leaves one slot for the shared reader lane. The recombination scheduler
    // is a separate serial lane whose pending cap counts the running job plus
    // queued jobs (8 total).
    pending.add(reorder());
    await _until(() => decoding == 1);
    for (var queued = 2; queued <= 8; queued++) {
      pending.add(reorder());
      await _until(() => JmRecombine.pendingCountForTesting >= queued);
    }
    expect(JmRecombine.pendingCountForTesting, 8);
    await expectLater(reorder(), throwsA(isA<ImageWorkQueueExceeded>()));
    expect(decoding, 1, reason: 'the rejected call must never start decoding');
    held.complete();
    await Future.wait(pending);
    expect(decoding, 8);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
