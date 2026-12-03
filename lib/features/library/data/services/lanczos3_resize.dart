import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Resizes an image with a Lanczos3 reconstruction filter.
///
/// Very large sources are first reduced with an area filter to at most twice
/// the requested dimensions. That keeps the final six-lobe sampling fast and
/// bounds the temporary buffer used for library cover thumbnails.
img.Image resizeLanczos3(
  img.Image source, {
  required int width,
  required int height,
}) {
  if (width < 1 || height < 1) {
    throw ArgumentError('Lanczos3 output dimensions must be positive.');
  }

  var input = source.frames.first;
  if (input.hasPalette) input = input.convert(numChannels: 4);

  final reducedWidth = math.min(input.width, width * 2).toInt();
  final reducedHeight = math.min(input.height, height * 2).toInt();
  if (reducedWidth != input.width || reducedHeight != input.height) {
    input = img.copyResize(
      input,
      width: reducedWidth,
      height: reducedHeight,
      interpolation: img.Interpolation.average,
    );
  }

  if (input.width == width && input.height == height) return input.clone();

  final horizontal = Float32List(width * input.height * 4);
  final channelScale = input.maxChannelValue == 0
      ? 1.0
      : 255 / input.maxChannelValue;
  final horizontalScale = input.width / width;
  final horizontalFilterScale = math.max(1.0, horizontalScale).toDouble();
  final horizontalRadius = 3 * horizontalFilterScale;
  final pixel = input.getPixel(0, 0);

  for (var y = 0; y < input.height; y++) {
    for (var x = 0; x < width; x++) {
      final center = (x + 0.5) * horizontalScale - 0.5;
      final first = math.max(0, (center - horizontalRadius).floor()).toInt();
      final last = math
          .min(input.width - 1, (center + horizontalRadius).ceil())
          .toInt();
      var red = 0.0;
      var green = 0.0;
      var blue = 0.0;
      var alpha = 0.0;
      var totalWeight = 0.0;
      for (var sampleX = first; sampleX <= last; sampleX++) {
        final weight = _lanczos3((center - sampleX) / horizontalFilterScale);
        if (weight == 0) continue;
        input.getPixel(sampleX, y, pixel);
        red += pixel.r.toDouble() * channelScale * weight;
        green += pixel.g.toDouble() * channelScale * weight;
        blue += pixel.b.toDouble() * channelScale * weight;
        alpha += pixel.a.toDouble() * channelScale * weight;
        totalWeight += weight;
      }
      if (totalWeight != 0) {
        red /= totalWeight;
        green /= totalWeight;
        blue /= totalWeight;
        alpha /= totalWeight;
      }
      final offset = (y * width + x) * 4;
      horizontal[offset] = red;
      horizontal[offset + 1] = green;
      horizontal[offset + 2] = blue;
      horizontal[offset + 3] = alpha;
    }
  }

  final output = img.Image(width: width, height: height, numChannels: 4);
  final verticalScale = input.height / height;
  final verticalFilterScale = math.max(1.0, verticalScale).toDouble();
  final verticalRadius = 3 * verticalFilterScale;

  for (var y = 0; y < height; y++) {
    final center = (y + 0.5) * verticalScale - 0.5;
    final first = math.max(0, (center - verticalRadius).floor()).toInt();
    final last = math
        .min(input.height - 1, (center + verticalRadius).ceil())
        .toInt();
    for (var x = 0; x < width; x++) {
      var red = 0.0;
      var green = 0.0;
      var blue = 0.0;
      var alpha = 0.0;
      var totalWeight = 0.0;
      for (var sampleY = first; sampleY <= last; sampleY++) {
        final weight = _lanczos3((center - sampleY) / verticalFilterScale);
        if (weight == 0) continue;
        final offset = (sampleY * width + x) * 4;
        red += horizontal[offset] * weight;
        green += horizontal[offset + 1] * weight;
        blue += horizontal[offset + 2] * weight;
        alpha += horizontal[offset + 3] * weight;
        totalWeight += weight;
      }
      if (totalWeight != 0) {
        red /= totalWeight;
        green /= totalWeight;
        blue /= totalWeight;
        alpha /= totalWeight;
      }
      output.setPixelRgba(
        x,
        y,
        red.clamp(0, 255),
        green.clamp(0, 255),
        blue.clamp(0, 255),
        alpha.clamp(0, 255),
      );
    }
  }
  return output;
}

double _lanczos3(double value) {
  final x = value.abs();
  if (x == 0) return 1;
  if (x >= 3) return 0;
  final pix = math.pi * x;
  return (math.sin(pix) / pix) * (math.sin(pix / 3) / (pix / 3));
}
