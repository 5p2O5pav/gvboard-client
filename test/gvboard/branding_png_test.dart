import 'package:flutter_test/flutter_test.dart';

import '../../tool/src/png.dart';

void main() {
  test('branding PNG codec round-trips RGBA pixels', () {
    final source = RasterImage.blank(8, 4, r: 10, g: 20, b: 30, a: 200);
    source.rgba
      ..[0] = 1
      ..[1] = 2
      ..[2] = 3
      ..[3] = 4;
    final decoded = decodePng(encodePng(source));

    expect((decoded.width, decoded.height), (8, 4));
    expect(decoded.rgba.sublist(0, 4), [1, 2, 3, 4]);
    expect(decoded.rgba.sublist(4, 8), [10, 20, 30, 200]);
  });

  test('branding image resize returns a square image of the requested size', () {
    final source = RasterImage.blank(20, 10, r: 100, g: 50, b: 25);
    final resized = resizeSquare(source, 16);

    expect((resized.width, resized.height), (16, 16));
    expect(resized.rgba.sublist(0, 4), [100, 50, 25, 255]);
  });
}
