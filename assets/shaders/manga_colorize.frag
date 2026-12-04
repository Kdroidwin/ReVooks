#version 460 core
#include <flutter/runtime_effect.glsl>

uniform sampler2D uImage;
uniform vec2 uOutputSize;
uniform vec4 uDestinationRect;
uniform vec4 uSourceRect;
uniform vec2 uImageSize;
uniform float uPixelRatio;
uniform float uLanczos3;
uniform float uColorizeMonochrome;
uniform float uContrast;
uniform float uGamma;

out vec4 fragColor;

float sinc(float x) {
  if (abs(x) < 0.0001) return 1.0;
  float angle = 3.141592653589793 * x;
  return sin(angle) / angle;
}

float lanczos3(float x) {
  x = abs(x);
  if (x >= 3.0) return 0.0;
  return sinc(x) * sinc(x / 3.0);
}

vec4 sampleLanczos3(vec2 uv) {
  // The image provider retains 2x the screen width while this setting is
  // enabled. Filter according to that source-to-output ratio, with a bounded
  // footprint so unusually large source images cannot create huge loops.
  float scaleX = clamp(
    uImageSize.x * uSourceRect.z / max(1.0, uDestinationRect.z * uPixelRatio),
    1.0,
    4.0
  );
  float scaleY = clamp(
    uImageSize.y * uSourceRect.w / max(1.0, uDestinationRect.w * uPixelRatio),
    1.0,
    4.0
  );
  vec2 uvMin = uSourceRect.xy + vec2(0.5) / uImageSize;
  vec2 uvMax = uSourceRect.xy + uSourceRect.zw - vec2(0.5) / uImageSize;
  vec4 sum = vec4(0.0);
  float weightSum = 0.0;

  for (int y = 0; y < 6; y++) {
    float offsetY = (float(y) - 2.5) * scaleY;
    float weightY = lanczos3(offsetY / scaleY);
    for (int x = 0; x < 6; x++) {
      float offsetX = (float(x) - 2.5) * scaleX;
      float weight = weightY * lanczos3(offsetX / scaleX);
      vec2 sampleUv = clamp(
        uv + vec2(offsetX, offsetY) / uImageSize,
        uvMin,
        uvMax
      );
      sum += texture(uImage, sampleUv) * weight;
      weightSum += weight;
    }
  }
  return weightSum == 0.0 ? texture(uImage, uv) : sum / weightSum;
}

void main() {
  vec2 point = FlutterFragCoord().xy;
  if (point.x >= uOutputSize.x || point.y >= uOutputSize.y) {
    fragColor = vec4(0.0);
    return;
  }
  vec2 local = (point - uDestinationRect.xy) / uDestinationRect.zw;
  if (local.x < 0.0 || local.x > 1.0 || local.y < 0.0 || local.y > 1.0) {
    fragColor = vec4(0.0);
    return;
  }

  vec2 uv = uSourceRect.xy + local * uSourceRect.zw;
  vec4 original = uLanczos3 > 0.5 ? sampleLanczos3(uv) : texture(uImage, uv);
  vec4 result = original;
  if (uColorizeMonochrome <= 0.5) {
    result = original;
  } else {
    float high = max(max(original.r, original.g), original.b);
    float low = min(min(original.r, original.g), original.b);
    float luma = dot(original.rgb, vec3(0.2126, 0.7152, 0.0722));
    if (high - low <= 0.085) {
      // Four soft ink-to-paper tones, inspired by comic colorization palettes.
      vec3 ink = vec3(0.12, 0.18, 0.27);
      vec3 shadow = vec3(0.35, 0.48, 0.57);
      vec3 light = vec3(0.78, 0.68, 0.55);
      vec3 paper = vec3(0.98, 0.94, 0.84);
      vec3 tone;
      if (luma < 0.25) {
        tone = ink;
      } else if (luma < 0.5) {
        tone = shadow;
      } else if (luma < 0.76) {
        tone = light;
      } else {
        tone = paper;
      }
      result = vec4(tone * original.a, original.a);
    }
  }

  if (result.a <= 0.0) {
    fragColor = result;
    return;
  }
  // Image samplers return premultiplied color. Unpremultiply while applying
  // the two non-identity adjustments, then restore alpha before painting.
  vec3 rgb = result.rgb / result.a;
  rgb = clamp((rgb - vec3(0.5)) * uContrast + vec3(0.5), 0.0, 1.0);
  rgb = pow(max(rgb, vec3(0.0)), vec3(1.0 / max(uGamma, 0.001)));
  fragColor = vec4(rgb * result.a, result.a);
}
