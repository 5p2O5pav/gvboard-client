import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

class PngException implements Exception {
  const PngException(this.message);

  final String message;

  @override
  String toString() => 'PngException: $message';
}

/// Minimal RGBA raster used by the branding generator.
class RasterImage {
  RasterImage(this.width, this.height, this.rgba)
    : assert(rgba.length == width * height * 4);

  factory RasterImage.blank(
    int width,
    int height, {
    int r = 255,
    int g = 255,
    int b = 255,
    int a = 255,
  }) {
    final data = Uint8List(width * height * 4);
    for (var i = 0; i < data.length; i += 4) {
      data[i] = r;
      data[i + 1] = g;
      data[i + 2] = b;
      data[i + 3] = a;
    }
    return RasterImage(width, height, data);
  }

  final int width;
  final int height;
  final Uint8List rgba;
}

RasterImage decodePng(Uint8List bytes) {
  if (bytes.length < 8 ||
      bytes[0] != 0x89 ||
      bytes[1] != 0x50 ||
      bytes[2] != 0x4e ||
      bytes[3] != 0x47) {
    throw const PngException('不是有效的 PNG 文件');
  }
  var offset = 8;
  int? width;
  int? height;
  int? bitDepth;
  int? colorType;
  List<int>? palette;
  final idat = BytesBuilder();
  while (offset + 8 <= bytes.length) {
    final length = _readUint32(bytes, offset);
    final type = String.fromCharCodes(bytes.sublist(offset + 4, offset + 8));
    final start = offset + 8;
    final end = start + length;
    if (end + 4 > bytes.length) {
      throw const PngException('PNG 数据块不完整');
    }
    final data = bytes.sublist(start, end);
    offset = end + 4;
    switch (type) {
      case 'IHDR':
        if (data.length < 13) throw const PngException('PNG IHDR 无效');
        width = _readUint32(data, 0);
        height = _readUint32(data, 4);
        bitDepth = data[8];
        colorType = data[9];
        if (data[10] != 0 || data[11] != 0) {
          throw const PngException('不支持压缩或过滤方式不同的 PNG');
        }
        if (data[12] != 0) {
          throw const PngException('不支持隔行扫描 PNG，请导出普通 PNG');
        }
      case 'PLTE':
        palette = data;
      case 'IDAT':
        idat.add(data);
      case 'IEND':
        offset = bytes.length;
    }
  }
  if (width == null ||
      height == null ||
      bitDepth == null ||
      colorType == null) {
    throw const PngException('PNG 缺少 IHDR');
  }
  if (bitDepth != 8 && bitDepth != 16) {
    throw PngException('仅支持 8 位或 16 位深度的 PNG（当前 $bitDepth 位）');
  }
  final channels = switch (colorType) {
    0 => 1,
    2 => 3,
    3 => 1,
    4 => 2,
    6 => 4,
    _ => throw PngException('不支持的 PNG 颜色类型：$colorType'),
  };
  if (colorType == 3 && (palette == null || bitDepth != 8)) {
    throw const PngException('索引色 PNG 需要 8 位调色板');
  }
  final sampleBytes = bitDepth ~/ 8;
  final bytesPerPixel = channels * sampleBytes;
  final inflated = Uint8List.fromList(zlib.decode(idat.takeBytes()));
  final stride = width * bytesPerPixel;
  final expected = (stride + 1) * height;
  if (inflated.length < expected) {
    throw const PngException('PNG 像素数据不完整');
  }
  final pixels = Uint8List(stride * height);
  var src = 0;
  for (var y = 0; y < height; y++) {
    final filter = inflated[src++];
    final rowStart = y * stride;
    final prevStart = (y - 1) * stride;
    for (var x = 0; x < stride; x++) {
      final raw = inflated[src++];
      final left = x >= bytesPerPixel
          ? pixels[rowStart + x - bytesPerPixel]
          : 0;
      final up = y > 0 ? pixels[prevStart + x] : 0;
      final upLeft = y > 0 && x >= bytesPerPixel
          ? pixels[prevStart + x - bytesPerPixel]
          : 0;
      final value = switch (filter) {
        0 => raw,
        1 => raw + left,
        2 => raw + up,
        3 => raw + ((left + up) >> 1),
        4 => raw + _paeth(left, up, upLeft),
        _ => throw PngException('未知的 PNG 过滤类型：$filter'),
      };
      pixels[rowStart + x] = value & 0xff;
    }
  }
  int sample(int offset) => sampleBytes == 1
      ? pixels[offset]
      : ((pixels[offset] << 8) | pixels[offset + 1]) >> 8;
  final rgba = Uint8List(width * height * 4);
  var out = 0;
  for (var p = 0; p < pixels.length; p += bytesPerPixel) {
    switch (colorType) {
      case 0:
        final gray = sample(p);
        rgba
          ..[out++] = gray
          ..[out++] = gray
          ..[out++] = gray
          ..[out++] = 255;
      case 2:
        rgba
          ..[out++] = sample(p)
          ..[out++] = sample(p + sampleBytes)
          ..[out++] = sample(p + sampleBytes * 2)
          ..[out++] = 255;
      case 3:
        final index = pixels[p] * 3;
        if (index + 2 >= palette!.length) {
          throw const PngException('PNG 调色板索引越界');
        }
        rgba
          ..[out++] = palette[index]
          ..[out++] = palette[index + 1]
          ..[out++] = palette[index + 2]
          ..[out++] = 255;
      case 4:
        final gray = sample(p);
        rgba
          ..[out++] = gray
          ..[out++] = gray
          ..[out++] = gray
          ..[out++] = sample(p + sampleBytes);
      case 6:
        rgba
          ..[out++] = sample(p)
          ..[out++] = sample(p + sampleBytes)
          ..[out++] = sample(p + sampleBytes * 2)
          ..[out++] = sample(p + sampleBytes * 3);
    }
  }
  return RasterImage(width, height, rgba);
}

Uint8List encodePng(RasterImage image) {
  final raw = Uint8List((image.width * 4 + 1) * image.height);
  var offset = 0;
  for (var y = 0; y < image.height; y++) {
    raw[offset++] = 0;
    final rowStart = y * image.width * 4;
    raw.setRange(offset, offset + image.width * 4, image.rgba, rowStart);
    offset += image.width * 4;
  }
  final compressed = Uint8List.fromList(zlib.encode(raw));
  final out = BytesBuilder()
    ..add(const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  final ihdr = ByteData(13)
    ..setUint32(0, image.width)
    ..setUint32(4, image.height)
    ..setUint8(8, 8)
    ..setUint8(9, 6)
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  _writeChunk(out, 'IHDR', ihdr.buffer.asUint8List());
  _writeChunk(out, 'IDAT', compressed);
  _writeChunk(out, 'IEND', Uint8List(0));
  return out.takeBytes();
}

/// Center-crops [src] to a square and resizes it to [size] x [size].
RasterImage resizeSquare(RasterImage src, int size) {
  final side = math.min(src.width, src.height);
  final offsetX = (src.width - side) ~/ 2;
  final offsetY = (src.height - side) ~/ 2;
  return _resample(src, size, size, offsetX, offsetY, side, side);
}

RasterImage resizeExact(RasterImage src, int width, int height) =>
    _resample(src, width, height, 0, 0, src.width, src.height);

/// Composites [foreground] over this image at the given top-left position.
void compositeOver(
  RasterImage background,
  RasterImage foreground,
  int x,
  int y,
) {
  for (var fy = 0; fy < foreground.height; fy++) {
    final dy = y + fy;
    if (dy < 0 || dy >= background.height) continue;
    for (var fx = 0; fx < foreground.width; fx++) {
      final dx = x + fx;
      if (dx < 0 || dx >= background.width) continue;
      final si = (fy * foreground.width + fx) * 4;
      final di = (dy * background.width + dx) * 4;
      final alpha = foreground.rgba[si + 3];
      if (alpha == 0) continue;
      final inv = 255 - alpha;
      for (var c = 0; c < 3; c++) {
        background.rgba[di + c] =
            ((foreground.rgba[si + c] * alpha +
                        background.rgba[di + c] * inv +
                        127) ~/
                    255)
                .clamp(0, 255);
      }
      background.rgba[di + 3] = 255;
    }
  }
}

RasterImage _resample(
  RasterImage src,
  int dstWidth,
  int dstHeight,
  int srcX,
  int srcY,
  int srcWidth,
  int srcHeight,
) {
  final dst = Uint8List(dstWidth * dstHeight * 4);
  var out = 0;
  for (var y = 0; y < dstHeight; y++) {
    final sy = srcY + (y + 0.5) * srcHeight / dstHeight - 0.5;
    final y0 = sy.floor().clamp(0, src.height - 1);
    final y1 = (y0 + 1).clamp(0, src.height - 1);
    final fy = (sy - y0).clamp(0.0, 1.0);
    for (var x = 0; x < dstWidth; x++) {
      final sx = srcX + (x + 0.5) * srcWidth / dstWidth - 0.5;
      final x0 = sx.floor().clamp(0, src.width - 1);
      final x1 = (x0 + 1).clamp(0, src.width - 1);
      final fx = (sx - x0).clamp(0.0, 1.0);
      final i00 = (y0 * src.width + x0) * 4;
      final i10 = (y0 * src.width + x1) * 4;
      final i01 = (y1 * src.width + x0) * 4;
      final i11 = (y1 * src.width + x1) * 4;
      for (var c = 0; c < 4; c++) {
        final top = src.rgba[i00 + c] * (1 - fx) + src.rgba[i10 + c] * fx;
        final bottom = src.rgba[i01 + c] * (1 - fx) + src.rgba[i11 + c] * fx;
        dst[out++] = (top * (1 - fy) + bottom * fy).round().clamp(0, 255);
      }
    }
  }
  return RasterImage(dstWidth, dstHeight, dst);
}

int _paeth(int a, int b, int c) {
  final p = a + b - c;
  final pa = (p - a).abs();
  final pb = (p - b).abs();
  final pc = (p - c).abs();
  if (pa <= pb && pa <= pc) return a;
  if (pb <= pc) return b;
  return c;
}

int _readUint32(Uint8List data, int offset) =>
    (data[offset] << 24) |
    (data[offset + 1] << 16) |
    (data[offset + 2] << 8) |
    data[offset + 3];

final Uint32List _crcTable = () {
  final table = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1;
    }
    table[n] = c;
  }
  return table;
}();

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc = _crcTable[(crc ^ byte) & 0xff] ^ (crc >> 8);
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

void _writeChunk(BytesBuilder out, String type, Uint8List data) {
  final header = ByteData(4)..setUint32(0, data.length);
  out.add(header.buffer.asUint8List());
  final typeBytes = type.codeUnits;
  out.add(typeBytes);
  out.add(data);
  final crcData = Uint8List(4 + data.length)
    ..setRange(0, 4, typeBytes)
    ..setRange(4, 4 + data.length, data);
  final crc = ByteData(4)..setUint32(0, _crc32(crcData));
  out.add(crc.buffer.asUint8List());
}
