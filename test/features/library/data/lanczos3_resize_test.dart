import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mekuru/features/library/data/services/lanczos3_resize.dart';

void main() {
  test('resizes images to the requested dimensions and preserves color', () {
    final source = img.Image(width: 32, height: 24, numChannels: 4);
    source.clear(img.ColorRgb8(220, 40, 80));

    final resized = resizeLanczos3(source, width: 8, height: 6);

    expect(resized.width, 8);
    expect(resized.height, 6);
    final center = resized.getPixel(4, 3);
    expect(center.r, closeTo(220, 1));
    expect(center.g, closeTo(40, 1));
    expect(center.b, closeTo(80, 1));
  });

  test('rejects empty output sizes', () {
    final source = img.Image(width: 1, height: 1);

    expect(
      () => resizeLanczos3(source, width: 0, height: 1),
      throwsArgumentError,
    );
  });
}
