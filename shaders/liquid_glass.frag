#version 460 core
#include <flutter/runtime_effect.glsl>
// Liquid-glass lens (Kyant0 AndroidLiquidGlass technique, Apache-2.0):
// SDF rounded-rect, exact SDF gradient, quarter-circle lens profile,
// INWARD sampling, vibrancy saturation 1.5, angle-faded rim highlight.
//
// COORDINATE SPACE (the bug behind v33-v39 "plain frosted glass"):
// For ImageFilter.shader the engine sets the FIRST vec2 uniform to the
// backdrop texture size and FlutterFragCoord() is in DEVICE pixels from
// the screen origin; the backdrop snapshot is the whole render target,
// not this widget. So the glass body must be passed explicitly as a
// global rect in device pixels (uRect), and radius/refraction likewise
// multiplied by devicePixelRatio on the Dart side. uSize is engine-set:
// never write floats 0-1 from Dart.
uniform vec2 uSize;      // engine-set: backdrop size, device px
uniform vec4 uRect;      // glass body x, y, w, h, device px, screen origin
uniform float uRadius;   // device px
uniform float uRefraction; // lens amount, device px
uniform float uDark;
uniform float uBand;       // lens band, device px (tuning panel)
uniform float uSaturation; // vibrancy (tuning panel)
uniform float uSpecular;   // rim highlight strength (tuning panel)
uniform sampler2D uTexture;
out vec4 fragColor;

float sdRoundRect(vec2 p, vec2 halfSize, float r) {
  vec2 q = abs(p) - (halfSize - r);
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

vec2 gradSdRoundRect(vec2 p, vec2 halfSize, float r) {
  vec2 s = sign(p);
  vec2 q = abs(p) - (halfSize - r);
  if (q.x > 0.0 && q.y > 0.0) return s * normalize(q);
  return q.x > q.y ? vec2(s.x, 0.0) : vec2(0.0, s.y);
}

// Lens profile: displacement fraction vs depth/band. The Kyant
// quarter-circle (circleMap) has infinite slope at the rim, so with
// amount > band the sample mapping folds over (slope < -1) and a
// caustic horizontal strip appears across the top of the dock (v40
// user video). pow(1-t, 1.25) has max slope 1.25*amount/band at the
// rim; with band = 1.28*amount that is 0.98 < 1, so the mapping is
// monotonic (no fold, no strip) and C1-smooth at the inner edge.
float lensProfile(float t) { return pow(max(0.0, 1.0 - t), 1.25); }

void main() {
  vec2 p = FlutterFragCoord().xy; // device px, screen origin
  vec2 center = uRect.xy + uRect.zw * 0.5;
  vec2 halfSize = uRect.zw * 0.5;
  vec2 rel = p - center;
  float sd = sdRoundRect(rel, halfSize, uRadius);
  if (sd > 0.0) { fragColor = vec4(0.0); return; }
  float depth = -sd;
  // Lens band wider than the amount so the profile slope stays < 1
  // (see lensProfile): amount 25dp over a 32dp band (dock half-height,
  // so displacement reaches 0 exactly at the centreline, no seam).
  float band = max(uBand, 1.0);
  vec2 samplePos = p;
  vec2 grad = vec2(0.0, -1.0);
  if (depth < band) {
    grad = gradSdRoundRect(rel, halfSize, uRadius);
    float d = lensProfile(depth / band) * uRefraction;
    samplePos = p - d * grad; // inward: compress interior into the rim
  }
  vec2 uv = clamp(samplePos / uSize, 0.001, 0.999);
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  vec4 col = texture(uTexture, uv);
  float lum = dot(col.rgb, vec3(0.213, 0.715, 0.072));
  col.rgb = mix(vec3(lum), col.rgb, uSaturation); // vibrancy
  // Rim highlight: thin, angle-faded, additive. No sheen, no darkening.
  float rimWidth = max(2.0, uRadius * 0.06);
  if (depth < rimWidth) {
    if (depth >= band) grad = gradSdRoundRect(rel, halfSize, uRadius);
    vec2 light = normalize(vec2(-0.7071, -0.7071));
    float facing = abs(dot(grad, light));
    float rim = smoothstep(rimWidth, 0.0, depth);
    col.rgb += rim * facing * uSpecular;
  }
  fragColor = vec4(col.rgb, 1.0);
}
