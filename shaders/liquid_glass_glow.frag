#version 460 core

// The light that gathers in the curved rim of liquid glass, for glass that
// floats over content (a dock). Under such glass the content is frosted, so
// bending it shows nothing; this adds only the brightening near the rim
// (drawn with BlendMode.plus), as shaders/liquid_glass_paint.frag adds it.

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;    // the pane, in its own pixels
uniform float uRadius; // corner radius
uniform float uBevel;  // how far in from the edge the glass curves

out vec4 fragColor;

float roundedBox(vec2 p, vec2 halfSize, float r) {
  vec2 q = abs(p) - halfSize + r;
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

void main() {
  vec2 halfSize = uSize * 0.5;
  vec2 p = FlutterFragCoord().xy - halfSize;
  float r = min(uRadius, min(halfSize.x, halfSize.y));
  float inside = -roundedBox(p, halfSize, r);
  if (inside <= 0.0 || inside >= uBevel) {
    fragColor = vec4(0.0);
    return;
  }
  float t = 1.0 - inside / uBevel;
  fragColor = vec4(vec3(0.06, 0.08, 0.07) * t * t, 0.0);
}
