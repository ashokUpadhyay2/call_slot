#version 460 core

// Clear "liquid glass": the backdrop shows through unblurred, and near the
// rim it bends like the edge of a thick convex lens: content is pulled in
// from further inside (magnified), with a little colour dispersion where the
// bend is strongest. Highlights are painted separately, on top.

#include <flutter/runtime_effect.glsl>

// For a backdrop filter the input texture is the whole screen and
// FlutterFragCoord is in screen pixels (measured on Impeller/Metal).
uniform vec2 uSize;        // set by the engine: size of the input texture
uniform vec4 uRect;        // the glass on screen, in pixels: x, y, w, h
uniform float uRadius;     // corner radius
uniform float uBevel;      // how far in from the edge the glass curves
uniform float uStrength;   // how far light bends at the very edge
uniform float uDispersion; // extra bend for red, less for blue (0..1)

uniform sampler2D uTexture;

out vec4 fragColor;

float roundedBox(vec2 p, vec2 halfSize, float r) {
  vec2 q = abs(p) - halfSize + r;
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

vec4 sampleAt(vec2 p) {
  vec2 uv = p / uSize;
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return texture(uTexture, clamp(uv, vec2(0.0), vec2(1.0)));
}

void main() {
  vec2 frag = FlutterFragCoord().xy;

  vec2 halfSize = uRect.zw * 0.5;
  vec2 p = frag - (uRect.xy + halfSize);
  float r = min(uRadius, min(halfSize.x, halfSize.y));
  float d = roundedBox(p, halfSize, r);
  float inside = -d; // distance in from the edge

  if (inside <= 0.0 || inside >= uBevel) {
    fragColor = sampleAt(frag);
    return;
  }

  // Outward surface normal from the shape's gradient.
  vec2 e = vec2(1.0, 0.0);
  vec2 n = normalize(vec2(
      roundedBox(p + e.xy, halfSize, r) - roundedBox(p - e.xy, halfSize, r),
      roundedBox(p + e.yx, halfSize, r) - roundedBox(p - e.yx, halfSize, r)) + 1e-6);

  // A rounded bevel: flat inside, steepest at the rim.
  float t = 1.0 - inside / uBevel;
  float bend = uStrength * t * t * (3.0 - 2.0 * t) * t;
  vec2 offset = -n * bend;

  float rr = sampleAt(frag + offset * (1.0 + uDispersion)).r;
  vec4 gg = sampleAt(frag + offset);
  float bb = sampleAt(frag + offset * (1.0 - uDispersion)).b;
  vec3 color = vec3(rr, gg.g, bb);

  // Light gathers in the bend.
  color += vec3(0.06, 0.08, 0.07) * t * t;
  fragColor = vec4(color, gg.a);
}
