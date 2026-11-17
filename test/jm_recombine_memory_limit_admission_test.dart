/// 056 · JM 图片重组内存上限：准入算术、调度器预算与拒绝文案（纯逻辑）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:picakeep/foundation/image_loader/jm_image_recombine.dart';
import 'package:picakeep/foundation/jm_download_image_encoding.dart';
import 'package:picakeep/foundation/jm_recombine_memory.dart';
import 'package:picakeep/foundation/log.dart';

Uint8List _smallPng() {
  final image = img.Image(width: 8, height: 20, numChannels: 4);
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      image.setPixelRgba(x, y, y * 10, x * 20, 50, 255);
    }
  }
  return img.encodePng(image);
}

void main() {
  const encoded = 1939432;

  test('128 档与 053 完全一致：3000x3600 下载 124,881,872 / 阅读 134,117,464', () {
    expect(
        JmRecombineLimits.admit(
            encodedBytes: encoded,
            width: 3000,
            height: 3600,
            encoding: JmDownloadImageEncoding.losslessPng,
            fileOutput: true),
        124881872);
    expect(
        JmRecombineLimits.admit(
            encodedBytes: encoded,
            width: 3000,
            height: 3600,
            encoding: JmDownloadImageEncoding.legacyJpeg,
            fileOutput: true),
        124881872);
    expect(
        JmRecombineLimits.admit(
            encodedBytes: encoded,
            width: 3000,
            height: 3600,
            encoding: JmDownloadImageEncoding.losslessPng,
            fileOutput: false),
        134117464);
    // 不传 ceilingBytes 的默认路径与 053 的精确断言逐字节一致。
    expect(JmRecombineLimits.defaultWorkingBytes, 128 << 20);
    expect(JmRecombineLimits.maximumWorkingBytes, 128 << 20);
  });

  test('192 档：4000x4000 下载与阅读都通过，估算按 053 的 deflateBound/scratch 校准', () {
    const ceiling = 192 << 20;
    expect(
        JmRecombineLimits.admit(
            encodedBytes: encoded,
            width: 4000,
            height: 4000,
            encoding: JmDownloadImageEncoding.losslessPng,
            fileOutput: true,
            ceilingBytes: ceiling),
        166481872);
    // 196,536,016 = 2E + 8P + PNG deflateBound 容量 64,035,326
    // + scratch 621,826。计划草案的 192,642,500 + 2E 比 053 最终代码少
    // 14,652：053 按 zlib deflateBound（含 >>12/>>14/>>25 与 12B/64KiB
    // IDAT 开销）以及 2*(4W+1)+64KiB+512KiB scratch 精算，不是"表内常数"。
    // 3000×3600 的 134,117,464 与计划 134,107,575 相差 9,889 同理。
    expect(
        JmRecombineLimits.admit(
            encodedBytes: encoded,
            width: 4000,
            height: 4000,
            encoding: JmDownloadImageEncoding.losslessPng,
            fileOutput: false,
            ceilingBytes: ceiling),
        196536016);
    expect(
        () => JmRecombineLimits.admit(
            encodedBytes: encoded,
            width: 5000,
            height: 5000,
            fileOutput: true,
            ceilingBytes: ceiling),
        throwsA(isA<JmRecombineLimit>()
            .having((e) => e.reason, 'reason', 'jm-recombine-budget')
            .having((e) => e.maximumWorkingBytes, 'ceiling', ceiling)));
  });

  test('256 档：5000x5000 下载通过而阅读仍拒；6000x6000 全拒', () {
    const ceiling = 256 << 20;
    expect(
        JmRecombineLimits.admit(
            encodedBytes: encoded,
            width: 5000,
            height: 5000,
            encoding: JmDownloadImageEncoding.losslessPng,
            fileOutput: true,
            ceilingBytes: ceiling),
        254927440);
    // 阅读 PNG 走 12 B/px 口径：300,660,845 + 2E 仍超 256 MiB，
    // 这是设计内结果，不是 bug；下载成功不代表阅读也能拼。
    expect(
        () => JmRecombineLimits.admit(
            encodedBytes: encoded,
            width: 5000,
            height: 5000,
            encoding: JmDownloadImageEncoding.losslessPng,
            fileOutput: false,
            ceilingBytes: ceiling),
        throwsA(isA<JmRecombineLimit>()
            .having((e) => e.reason, 'reason', 'jm-recombine-budget')
            .having((e) => e.limitStage, 'limitStage', 'encode')));
    expect(
        () => JmRecombineLimits.admit(
            encodedBytes: encoded,
            width: 6000,
            height: 6000,
            fileOutput: true,
            ceilingBytes: ceiling),
        throwsA(isA<JmRecombineLimit>()
            .having((e) => e.limitStage, 'limitStage', 'decode')));
  });

  test('64 MiB 压缩输入上限与工作内存上限分开：input 阶段不可用调高内存解决', () {
    expect(
        () => JmRecombineLimits.admitEncodedBytes((64 << 20) + 1,
            ceilingBytes: 256 << 20),
        throwsA(isA<JmRecombineLimit>()
            .having((e) => e.reason, 'reason', 'jm-recombine-budget')
            .having((e) => e.limitStage, 'limitStage', 'input')));
    // 输入刚好 64 MiB 时是工作内存超限（decode），不是 input 阶段。
    expect(
        () => JmRecombineLimits.admitEncodedBytes(64 << 20),
        throwsA(isA<JmRecombineLimit>()
            .having((e) => e.limitStage, 'limitStage', 'decode')
            .having((e) => e.maximumWorkingBytes, 'ceiling', 128 << 20)));
  });

  test('JmRecombineLimit 的 maximumWorkingBytes 返回本次实际上限', () {
    const defaultLimit = JmRecombineLimit('jm-recombine-budget',
        encodedBytes: 12, estimatedWorkingBytes: 14424);
    expect(defaultLimit.maximumWorkingBytes, 128 << 20);
    for (final limit in JmRecombineMemoryLimit.values) {
      final refusal = JmRecombineLimit('jm-recombine-budget',
          encodedBytes: 12,
          estimatedWorkingBytes: 14424,
          ceilingBytes: limit.bytes);
      expect(refusal.maximumWorkingBytes, limit.bytes);
    }
  });

  test('文案：128/192 指路设置，256 提示已到上限，input/其他 reason 不指路', () {
    const path = '设置 → 下载 → 禁漫 (jm) 网络 → JM 图片重组内存上限';
    const at128 = JmRecombineLimit('jm-recombine-budget',
        encodedBytes: 12, limitStage: 'decode');
    expect(at128.message, contains('当前上限 128 MiB'));
    expect(at128.message, contains(path));

    const at192 = JmRecombineLimit('jm-recombine-budget',
        encodedBytes: 12, limitStage: 'decode', ceilingBytes: 192 << 20);
    expect(at192.message, contains('当前上限 192 MiB'));
    expect(at192.message, contains(path));

    const at256 = JmRecombineLimit('jm-recombine-budget',
        encodedBytes: 12, limitStage: 'decode', ceilingBytes: 256 << 20);
    expect(at256.message, contains('已到上限 256 MiB'));
    expect(at256.message, isNot(contains('调高')));

    const input = JmRecombineLimit('jm-recombine-budget',
        encodedBytes: 64 << 20, limitStage: 'input', ceilingBytes: 192 << 20);
    expect(input.message, contains('压缩输入超过 64 MiB 上限'));
    expect(input.message, isNot(contains('调高')));
    expect(input.message, isNot(contains(path)));
    expect(input.message, contains('原文件未修改'));

    for (final reason in [
      'jm-recombine-output-budget',
      'jm-recombine-animation',
      'jm-recombine-jpeg-dimensions',
    ]) {
      final limit = JmRecombineLimit(reason,
          encodedBytes: 12, limitStage: 'encode', ceilingBytes: 192 << 20);
      expect(limit.message, isNot(contains(path)), reason: reason);
      expect(limit.message, isNot(contains('调高')), reason: reason);
    }
    // 既有文案关键字不能丢。
    expect(at128.message, contains('重组超出安全内存预算'));
    expect(at128.message, contains('原文件未修改'));
    expect(at128.message, isNot(contains('切换')));
  });

  test('JSON：默认 128 路径不新增键；非默认额外输出 ceilingBytes', () {
    const defaultLimit = JmRecombineLimit('jm-recombine-budget',
        encodedBytes: 12,
        width: 20,
        height: 30,
        estimatedWorkingBytes: 14424,
        limitStage: 'decode');
    final defaultJson = defaultLimit.toString();
    expect(defaultJson, contains('"maximumWorkingBytes":134217728'));
    expect(defaultJson, isNot(contains('ceilingBytes')));

    const at192 = JmRecombineLimit('jm-recombine-budget',
        encodedBytes: 12,
        estimatedWorkingBytes: 14424,
        limitStage: 'decode',
        ceilingBytes: 192 << 20);
    expect(at192.toString(), contains('"maximumWorkingBytes":201326592'));
    expect(at192.toString(), contains('"ceilingBytes":201326592'));
  });

  test('调度器预算固定 256 MiB，三档提交都不被 ImageWorkBudgetExceeded 拒绝', () async {
    expect(JmRecombine.memoryBudgetBytesForTesting, 256 << 20);
    final png = _smallPng();
    for (final limit in JmRecombineMemoryLimit.values) {
      final stages = <(JmRecombineStage, int)>[];
      JmRecombine.stageHookForTesting = (stage, estimate) async {
        stages.add((stage, estimate));
      };
      try {
        final result = await JmRecombine.recombine(png,
            epsId: '220981',
            scrambleId: kJmScrambleId,
            pictureName: 'tier-${limit.mib}',
            originalExtension: '.png',
            maximumWorkingBytes: limit.bytes);
        expect(result.bytes, isNotEmpty);
      } finally {
        JmRecombine.stageHookForTesting = null;
      }
      expect(stages.map((e) => e.$1), [
        JmRecombineStage.queued,
        JmRecombineStage.decoding,
        JmRecombineStage.encoding,
        JmRecombineStage.completed,
      ]);
      expect(stages.first.$2, limit.bytes, reason: 'queued 阶段必须暴露所选档位');
      for (final entry in stages.skip(1)) {
        expect(entry.$2, greaterThan(0));
        expect(entry.$2, lessThanOrEqualTo(limit.bytes));
      }
    }
  });

  test('128 档同一时刻只允许 1 个活跃任务，第二页排队等待', () async {
    final png = _smallPng();
    final entered = Completer<void>();
    final release = Completer<void>();
    var held = false;
    JmRecombine.stageHookForTesting = (stage, estimate) async {
      if (stage == JmRecombineStage.decoding && !held) {
        held = true;
        entered.complete();
        await release.future;
      }
    };
    try {
      final first = JmRecombine.recombine(png,
          epsId: '220981',
          scrambleId: kJmScrambleId,
          pictureName: 'serial-first',
          originalExtension: '.png');
      await entered.future;
      expect(JmRecombine.activeCountForTesting, 1);
      final second = JmRecombine.recombine(png,
          epsId: '220981',
          scrambleId: kJmScrambleId,
          pictureName: 'serial-second',
          originalExtension: '.png');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(JmRecombine.activeCountForTesting, 1,
          reason: 'maxConcurrent=1；第二页只能排队');
      release.complete();
      await first;
      await second;
      expect(JmRecombine.activeCountForTesting, 0);
    } finally {
      JmRecombine.stageHookForTesting = null;
    }
  });

  test('recombineToFile 接收所选上限，JmRecombineMemory 日志记录同一 ceiling', () async {
    final directory =
        await Directory.systemTemp.createTemp('jm_file_ceiling_056_');
    addTearDown(() => directory.delete(recursive: true));
    final stages = <(JmRecombineStage, int)>[];
    JmRecombine.stageHookForTesting = (stage, estimate) async {
      stages.add((stage, estimate));
    };
    final savedLogging = LogManager.recordingEnabled;
    LogManager.recordingEnabled = true;
    LogManager.clear();
    try {
      final result = await JmRecombine.recombineToFile(
        _smallPng(),
        epsId: '220981',
        scrambleId: kJmScrambleId,
        pictureName: 'file-ceiling',
        originalExtension: '.png',
        stagingPath: '${directory.path}/page.part',
        maximumWorkingBytes: 192 << 20,
      );
      expect(result.length, greaterThan(0));
      expect(await File('${directory.path}/page.part').length(), result.length);
      expect(stages.first, (JmRecombineStage.queued, 192 << 20));
      final memoryLogs = LogManager.logs
          .where((log) => log.title == 'JmRecombineMemory')
          .toList();
      expect(memoryLogs, hasLength(1));
      final payload = jsonDecode(memoryLogs.single.content) as Map;
      expect(payload['completed'], isTrue);
      expect(payload['ceiling'], 192 << 20);
      expect(payload['estimate'], greaterThan(0));
    } finally {
      JmRecombine.stageHookForTesting = null;
      LogManager.recordingEnabled = savedLogging;
      LogManager.clear();
    }
  });
}
