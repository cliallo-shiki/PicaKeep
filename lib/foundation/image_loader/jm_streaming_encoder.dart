/// Full-resolution JM restoration without an extra complete reordered raster.
///
/// The caller owns decode admission and serializes decode/encode jobs. PNG uses
/// one zlib stream and bounded IDAT chunks. Large JPEG pages retain the original
/// quality-100 / 4:4:4 encoder, with an 8-row restart interval between strips.
library;

import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:image/image.dart' as img;

import '../jm_download_image_encoding.dart';

const _idatBytes = 64 << 10;
const _legacyExactPixels = 65536;
final _maximumExactInteger = BigInt.from(0x1fffffffffffff);

/// Numeric diagnostics only; no source URL, book identity or image contents.
class JmStreamingEncoderLimit implements Exception {
  const JmStreamingEncoderLimit(this.reason,
      {required this.width,
      required this.height,
      this.maximumOutputBytes,
      this.attemptedBytes});

  final String reason;
  final int width, height;
  final int? maximumOutputBytes, attemptedBytes;

  @override
  String toString() => 'JM streaming encoder limit: ${jsonEncode({
            'reason': reason,
            'width': width,
            'height': height,
            if (maximumOutputBytes != null)
              'maximumOutputBytes': maximumOutputBytes,
            if (attemptedBytes != null) 'attemptedBytes': attemptedBytes,
          })}';
}

/// A conservative capacity for static 8-bit RGBA PNG, including IDAT framing.
///
/// F = 4WH + H includes one filter byte per row. The zlib fixed-block expansion
/// bound is deliberately wider than the tighter default-parameter bound. The
/// encoder uses no dictionary and never flushes/restarts zlib between rows.
/// The caller must count both this capacity and the compact returned copy.
int jmStreamingPngCapacity(int width, int height) {
  _validateDimensions(width, height);
  final w = BigInt.from(width), h = BigInt.from(height);
  final filtered = w * h * BigInt.from(4) + h;
  BigInt ceilDiv(BigInt value, int divisor) =>
      (value + BigInt.from(divisor - 1)) ~/ BigInt.from(divisor);
  final deflate = filtered +
      ceilDiv(filtered, 8) +
      ceilDiv(filtered, 256) +
      ceilDiv(filtered, 512) +
      BigInt.from(32);
  final capacity = deflate +
      BigInt.from(57) +
      ceilDiv(deflate, _idatBytes) * BigInt.from(12);
  if (capacity > _maximumExactInteger) {
    throw JmStreamingEncoderLimit('capacity-arithmetic',
        width: width, height: height);
  }
  return capacity.toInt();
}

/// Small images with bounded complete MCU counts keep the exact old JPEG scan.
bool useClassicJmJpegEncoder(int width, int height) {
  if (width <= 0 || height <= 0 || width > 65535 || height > 65535) {
    return false;
  }
  final w = BigInt.from(width), h = BigInt.from(height);
  final mcus = ((w + BigInt.from(7)) ~/ BigInt.from(8)) *
      ((h + BigInt.from(7)) ~/ BigInt.from(8));
  return w * h <= BigInt.from(_legacyExactPixels) && mcus <= BigInt.from(2048);
}

/// Additional workspace for the large-page, 8-row JPEG strip path.
///
/// The old encoder grows its OutputBuffer by a factor of three; old and new
/// storage can coexist while growing. 8 MiB also reserves its 65,535-entry
/// category/bit-code tables and their small List objects. The <=65,536-pixel
/// exact legacy path must be admitted separately using its complete MCU count.
int jmJpegScratchBytes(int width) {
  if (width <= 0 || width > 65535) {
    throw ArgumentError.value(width, 'width', 'Invalid JPEG width');
  }
  final maxStripBound = BigInt.from(128) * BigInt.from(width) * BigInt.from(8) +
      BigInt.from(65536);
  return (maxStripBound * BigInt.from(4) +
          BigInt.from(width) * BigInt.from(32) +
          BigInt.from(8 << 20))
      .toInt();
}

/// Encode exactly the original block reversal, retaining every source pixel.
///
/// No URL, file or decoder is accepted here. [rgba] must be straight RGBA from
/// the already admitted Flutter decoder. A rejected output is never returned.
Uint8List encodeJmReorderedRgba(Uint8List rgba,
    {required int width,
    required int height,
    required int segments,
    required JmDownloadImageEncoding encoding,
    required int maximumOutputBytes}) {
  _validateDimensions(width, height);
  if (segments <= 0 || segments > 20) {
    throw ArgumentError.value(segments, 'segments', 'Invalid JM segment count');
  }
  if (maximumOutputBytes <= 0) {
    throw ArgumentError.value(
        maximumOutputBytes, 'maximumOutputBytes', 'Must be positive');
  }
  final expected = BigInt.from(width) * BigInt.from(height) * BigInt.from(4);
  if (expected > BigInt.from(rgba.length)) {
    throw ArgumentError('JM source RGBA does not contain the complete raster');
  }
  if (encoding == JmDownloadImageEncoding.legacyJpeg &&
      (width > 65535 || height > 65535)) {
    throw JmStreamingEncoderLimit('jpeg-dimensions',
        width: width, height: height);
  }
  final rows = _ReorderedRows(rgba, width, height, segments);
  if (encoding == JmDownloadImageEncoding.legacyJpeg &&
      useClassicJmJpegEncoder(width, height)) {
    // Preserve the exact old JPEG byte stream for existing small fixtures.
    final raster = img.Image(width: width, height: height, numChannels: 4);
    final pixels = raster.toUint8List();
    for (var y = 0; y < height; ++y) {
      rows.copyRow(y, pixels, y * rows.rowBytes);
    }
    final encoded = img.JpegEncoder(quality: 100)
        .encode(raster, chroma: img.JpegChroma.yuv444);
    if (encoded.length > maximumOutputBytes) {
      throw JmStreamingEncoderLimit('output-capacity',
          width: width,
          height: height,
          maximumOutputBytes: maximumOutputBytes,
          attemptedBytes: encoded.length);
    }
    // The classic admission counts OutputBuffer's old+grown storage and this
    // compact copy. It deliberately does not allocate a second PNG-cap buffer.
    return Uint8List.fromList(encoded);
  }
  final output = _BoundedOutput(width, height, maximumOutputBytes);
  if (encoding == JmDownloadImageEncoding.losslessPng) {
    _encodePng(rows, output);
  } else {
    _encodeJpegStrips(rows, output);
  }
  return output.finish();
}

void _validateDimensions(int width, int height) {
  if (width <= 0 || height <= 0 || width > 0x7fffffff || height > 0x7fffffff) {
    throw ArgumentError('Invalid JM raster dimensions');
  }
}

/// Last source block includes all remainder rows, exactly as in the old code.
class _ReorderedRows {
  _ReorderedRows(this.bytes, this.width, this.height, this.segments)
      : rowBytes = width * 4,
        blockRows = height ~/ segments,
        lastRows = height ~/ segments + height % segments;

  final Uint8List bytes;
  final int width, height, segments, rowBytes, blockRows, lastRows;

  int sourceOffset(int outputRow) {
    if (outputRow < lastRows) {
      return ((segments - 1) * blockRows + outputRow) * rowBytes;
    }
    final remaining = outputRow - lastRows;
    final block = segments - 2 - remaining ~/ blockRows;
    return (block * blockRows + remaining % blockRows) * rowBytes;
  }

  void copyRow(int outputRow, Uint8List destination, int destinationOffset) {
    destination.setRange(destinationOffset, destinationOffset + rowBytes, bytes,
        sourceOffset(outputRow));
  }
}

class _BoundedOutput {
  _BoundedOutput(this.width, this.height, int capacity)
      : _bytes = Uint8List(capacity);

  final int width, height;
  final Uint8List _bytes;
  int length = 0;

  void admit(int count) {
    if (count < 0 || count > _bytes.length - length) {
      throw JmStreamingEncoderLimit('output-capacity',
          width: width,
          height: height,
          maximumOutputBytes: _bytes.length,
          attemptedBytes: length + count);
    }
  }

  void byte(int value) {
    admit(1);
    _bytes[length++] = value;
  }

  void uint16(int value) {
    admit(2);
    _bytes[length++] = (value >> 8) & 255;
    _bytes[length++] = value & 255;
  }

  void uint32(int value) {
    admit(4);
    _bytes[length++] = (value >> 24) & 255;
    _bytes[length++] = (value >> 16) & 255;
    _bytes[length++] = (value >> 8) & 255;
    _bytes[length++] = value & 255;
  }

  void add(List<int> bytes, [int start = 0, int? end]) {
    end ??= bytes.length;
    final count = end - start;
    admit(count);
    _bytes.setRange(length, length + count, bytes, start);
    length += count;
  }

  Uint8List finish() =>
      Uint8List.fromList(Uint8List.sublistView(_bytes, 0, length));
}

const _pngSignature = <int>[137, 80, 78, 71, 13, 10, 26, 10];
const _ihdr = <int>[73, 72, 68, 82];
const _idat = <int>[73, 68, 65, 84];
const _iend = <int>[73, 69, 78, 68];

void _pngChunk(_BoundedOutput output, List<int> type, Uint8List bytes) {
  output.admit(12 + bytes.length);
  output.uint32(bytes.length);
  output.add(type);
  output.add(bytes);
  output.uint32(getCrc32(bytes, getCrc32(type)));
}

void _encodePng(_ReorderedRows rows, _BoundedOutput output) {
  output.add(_pngSignature);
  final header = ByteData(13)
    ..setUint32(0, rows.width)
    ..setUint32(4, rows.height)
    ..setUint8(8, 8) // Eight bits per channel.
    ..setUint8(9, 6); // Straight RGBA; no interlace.
  _pngChunk(output, _ihdr, header.buffer.asUint8List());
  final idat = _IdatSink(output);
  final zlib = io.ZLibEncoder(
          level: 6, windowBits: 15, memLevel: 8, strategy: 0, raw: false)
      .startChunkedConversion(idat);
  final filtered = Uint8List(rows.rowBytes + 1)..[0] = 4; // Paeth.
  var previous = -1;
  try {
    for (var y = 0; y < rows.height; ++y) {
      final current = rows.sourceOffset(y);
      for (var x = 0; x < rows.rowBytes; ++x) {
        final a = x < 4 ? 0 : rows.bytes[current + x - 4];
        final b = previous < 0 ? 0 : rows.bytes[previous + x];
        final c = previous < 0 || x < 4 ? 0 : rows.bytes[previous + x - 4];
        final p = a + b - c;
        final pa = (p - a).abs(), pb = (p - b).abs(), pc = (p - c).abs();
        final predictor = pa <= pb && pa <= pc ? a : (pb <= pc ? b : c);
        filtered[x + 1] = (rows.bytes[current + x] - predictor) & 255;
      }
      zlib.add(filtered);
      previous = current;
    }
    zlib.close();
  } catch (_) {
    // Closing a failed stream can also hit the same output cap. Preserve the
    // original error and never expose the partially filled local output.
    try {
      zlib.close();
    } catch (_) {}
    rethrow;
  }
  _pngChunk(output, _iend, Uint8List(0));
}

class _IdatSink implements Sink<List<int>> {
  _IdatSink(this.output);
  final _BoundedOutput output;
  final _pending = Uint8List(_idatBytes);
  int _length = 0;

  @override
  void add(List<int> data) {
    var offset = 0;
    while (offset < data.length) {
      final available = _pending.length - _length;
      final count =
          data.length - offset < available ? data.length - offset : available;
      _pending.setRange(_length, _length + count, data, offset);
      _length += count;
      offset += count;
      if (_length == _pending.length) _flush();
    }
  }

  void _flush() {
    if (_length == 0) return;
    _pngChunk(output, _idat, Uint8List.sublistView(_pending, 0, _length));
    _length = 0;
  }

  @override
  void close() => _flush();
}

void _encodeJpegStrips(_ReorderedRows rows, _BoundedOutput output) {
  final encoder = img.JpegEncoder(quality: 100);
  final raster = img.Image(width: rows.width, height: 8, numChannels: 4);
  final pixels = raster.toUint8List();
  _JpegEntropyTables? entropy;
  var restart = 0;
  for (var top = 0; top < rows.height; top += 8) {
    final count = rows.height - top < 8 ? rows.height - top : 8;
    // Its storage remains eight rows; only the active height changes for the
    // final strip. The original encoder therefore clamps bottom padding to the
    // same last pixel, including its existing transparency/background behavior.
    raster.data!.height = count;
    for (var y = 0; y < count; ++y) {
      rows.copyRow(top + y, pixels, y * rows.rowBytes);
    }
    final encoded = encoder.encode(raster, chroma: img.JpegChroma.yuv444);
    final markers = _jpegMarkers(encoded);
    entropy ??= _JpegEntropyTables(encoded, markers.sos);
    final scanEnd =
        entropy.scanEnd(encoded, markers.scan, (rows.width + 7) ~/ 8);
    if (top == 0) {
      // The tables and 4:4:4 SOF are the original package encoder's output.
      // Only the whole-image height and a restart interval are changed.
      encoded[markers.sof + 5] = (rows.height >> 8) & 255;
      encoded[markers.sof + 6] = rows.height & 255;
      output.add(encoded, 0, markers.sos);
      output.add(const [255, 221]); // DRI.
      output.uint16(4);
      output.uint16((rows.width + 7) ~/ 8);
      output.add(encoded, markers.sos, markers.scan);
    } else {
      // Each independently encoded strip resets the three DC predictors and
      // ends its scan with JPEG's all-one fill bits, as restart markers require.
      output.add([255, 208 + restart]);
      restart = (restart + 1) & 7;
    }
    output.add(encoded, markers.scan, scanEnd);
  }
  output.add(const [255, 217]); // EOI.
}

({int sof, int sos, int scan}) _jpegMarkers(Uint8List bytes) {
  if (bytes.length < 4 ||
      bytes[0] != 255 ||
      bytes[1] != 216 ||
      bytes[bytes.length - 2] != 255 ||
      bytes[bytes.length - 1] != 217) {
    throw StateError('JM strip encoder did not produce a complete JPEG');
  }
  var cursor = 2, sof = -1;
  while (cursor + 3 < bytes.length) {
    if (bytes[cursor] != 255) {
      throw StateError('JM strip encoder produced an invalid JPEG header');
    }
    final marker = bytes[cursor + 1];
    final length = (bytes[cursor + 2] << 8) | bytes[cursor + 3];
    final end = cursor + 2 + length;
    if (length < 2 || end > bytes.length - 2) {
      throw StateError('JM strip encoder produced an invalid JPEG segment');
    }
    if (marker == 192) {
      if (length != 17 || bytes[cursor + 9] != 3) {
        throw StateError('JM strip encoder changed its baseline JPEG contract');
      }
      // All three component sampling factors must remain 1x1 (4:4:4).
      for (final offset in const [11, 14, 17]) {
        if (bytes[cursor + offset] != 17) {
          throw StateError('JM strip encoder changed JPEG chroma sampling');
        }
      }
      sof = cursor;
    }
    if (marker == 218) {
      if (sof < 0) throw StateError('JM strip JPEG has no baseline frame');
      return (sof: sof, sos: cursor, scan: end);
    }
    cursor = end;
  }
  throw StateError('JM strip JPEG has no entropy scan');
}

/// Consume entropy symbols, not pixels or coefficient rasters. image 4.9.1
/// appends a complete FF00 fill byte when its scan is already byte-aligned.
/// That standalone-JPEG tolerance must not leak into a restart boundary: some
/// decoders stop at the extra fill byte instead of reaching the RST marker.
/// A real final FF00 entropy byte must remain intact, so suffix matching alone
/// is insufficient. The first strip's standard Huffman tables are reused.
class _JpegEntropyTables {
  _JpegEntropyTables(Uint8List bytes, int sos) {
    final tables = <int, _JpegHuffman>{};
    var cursor = 2;
    while (cursor < sos) {
      final marker = bytes[cursor + 1];
      final end = cursor + 2 + ((bytes[cursor + 2] << 8) | bytes[cursor + 3]);
      if (marker == 196) {
        var table = cursor + 4;
        while (table < end) {
          final id = bytes[table++];
          if (id >> 4 > 1 || (id & 15) > 3 || table + 16 > end) {
            throw StateError('JM strip JPEG has invalid Huffman tables');
          }
          final counts = Uint8List.sublistView(bytes, table, table + 16);
          table += 16;
          var count = 0;
          for (final value in counts) {
            count += value;
          }
          if (count == 0 || count > 256 || table + count > end) {
            throw StateError('JM strip JPEG has invalid Huffman symbols');
          }
          tables[id] = _JpegHuffman(
              counts, Uint8List.sublistView(bytes, table, table + count));
          table += count;
        }
      }
      cursor = end;
    }
    if (bytes[sos + 4] != 3) {
      throw StateError('JM strip JPEG changed its entropy component count');
    }
    for (var component = 0; component < 3; ++component) {
      final selector = bytes[sos + 6 + component * 2];
      final dc = tables[selector >> 4], ac = tables[16 + (selector & 15)];
      if (dc == null || ac == null) {
        throw StateError('JM strip JPEG has no selected Huffman table');
      }
      _components.add((dc: dc, ac: ac));
    }
  }

  final _components = <({_JpegHuffman dc, _JpegHuffman ac})>[];

  int scanEnd(Uint8List bytes, int scan, int mcus) {
    final bits = _JpegBits(bytes, scan);
    for (var mcu = 0; mcu < mcus; ++mcu) {
      for (final component in _components) {
        bits.skip(component.dc.read(bits));
        var coefficient = 1;
        while (coefficient < 64) {
          final symbol = component.ac.read(bits);
          final size = symbol & 15, zeros = symbol >> 4;
          if (size == 0) {
            if (zeros == 0) break; // EOB.
            if (zeros != 15) {
              throw StateError('JM strip JPEG has an invalid zero run');
            }
            coefficient += 16;
          } else {
            coefficient += zeros;
            if (coefficient >= 64) {
              throw StateError('JM strip JPEG has too many coefficients');
            }
            bits.skip(size);
            coefficient++;
          }
        }
        if (coefficient > 64) {
          throw StateError('JM strip JPEG has an overflowing zero run');
        }
      }
    }
    bits.verifyFill();
    final end = bytes.length - 2;
    if (bits.offset == end) return end;
    if (bits.remaining == 0 &&
        bits.offset + 2 == end &&
        bytes[bits.offset] == 255 &&
        bytes[bits.offset + 1] == 0) {
      return bits.offset; // Only a proven extra complete fill byte is removed.
    }
    throw StateError('JM strip JPEG has unexpected entropy tail bytes');
  }
}

class _JpegHuffman {
  _JpegHuffman(Uint8List counts, Uint8List symbols)
      : _nodes = Uint16List((symbols.length * 16 + 1) * 3) {
    var next = 1, code = 0, symbol = 0;
    for (var length = 1; length <= 16; ++length) {
      for (var i = 0; i < counts[length - 1]; ++i) {
        if (code >= 1 << length) {
          throw StateError('JM strip JPEG has oversubscribed Huffman codes');
        }
        var node = 0;
        for (var bit = length - 1; bit >= 0; --bit) {
          if (_nodes[node * 3 + 2] != 0) {
            throw StateError('JM strip JPEG has overlapping Huffman codes');
          }
          final branch = node * 3 + ((code >> bit) & 1);
          if (_nodes[branch] == 0) _nodes[branch] = next++;
          node = _nodes[branch];
        }
        if (_nodes[node * 3] != 0 ||
            _nodes[node * 3 + 1] != 0 ||
            _nodes[node * 3 + 2] != 0) {
          throw StateError('JM strip JPEG has duplicate Huffman codes');
        }
        _nodes[node * 3 + 2] = symbols[symbol++] + 1;
        code++;
      }
      code <<= 1;
    }
  }

  final Uint16List _nodes;

  int read(_JpegBits bits) {
    var node = 0;
    for (var depth = 0; depth < 16; ++depth) {
      node = _nodes[node * 3 + bits.read()];
      if (node == 0) {
        throw StateError('JM strip JPEG contains an invalid Huffman code');
      }
      final symbol = _nodes[node * 3 + 2];
      if (symbol != 0) return symbol - 1;
    }
    throw StateError('JM strip JPEG has an overlong Huffman code');
  }
}

class _JpegBits {
  _JpegBits(this.bytes, this.offset);
  final Uint8List bytes;
  int offset, remaining = 0, _value = 0;

  void _load() {
    if (offset >= bytes.length - 2) {
      throw StateError('JM strip JPEG has incomplete entropy');
    }
    _value = bytes[offset++];
    if (_value == 255 && (offset >= bytes.length - 2 || bytes[offset++] != 0)) {
      throw StateError('JM strip JPEG has an unexpected entropy marker');
    }
    remaining = 8;
  }

  int read() {
    if (remaining == 0) _load();
    return (_value >> --remaining) & 1;
  }

  void skip(int count) {
    while (count > 0) {
      if (remaining == 0) _load();
      final take = count < remaining ? count : remaining;
      remaining -= take;
      count -= take;
    }
  }

  void verifyFill() {
    final mask = (1 << remaining) - 1;
    if ((_value & mask) != mask) {
      throw StateError('JM strip JPEG does not end with valid fill bits');
    }
  }
}
