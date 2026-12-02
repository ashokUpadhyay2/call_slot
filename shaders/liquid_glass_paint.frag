#version 460 core

// Clear "liquid glass" for panes resting on the page, drawn as ordinary
// paint. What's behind such a pane is the app background, and the app keeps
// a current image of it, so this bends that image instead of reading the
// screen back (a backdrop filter, which phones are slow at). It's drawn over
// the bevel ring only; the middle of the pane is left clear.
//
// Near the rim what's behind is pulled in from further inside, like the edge
// of a thick convex lens, with a little colour dispersion and light gathering
// where it bends most. The rising droplets are drawn over the page, not in
// the image, so they're added here too: one passing behind the rim bends
// with everything else instead of vanishing.

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;        // the pane, in its own pixels
uniform float uRadius;     // corner radius
uniform float uBevel;      // how far in from the edge the glass curves
uniform float uStrength;   // how far light bends at the very edge
uniform float uDispersion; // extra bend for red, less for blue (0..1)
uniform vec4 uToScreen;    // pane -> screen: scale x, scale y, left, top
uniform vec2 uScreen;      // size of the screen the background image covers
uniform vec2 uImageSize;   // the background image, in texels
uniform float uPx;         // one device pixel, in screen units
uniform vec4 uDrops[16];   // droplets on screen: centre x, y, radius, strength
uniform vec4 uGlint;       // droplet body colour (rgb)
uniform vec4 uDropRim;     // droplet rim colour (rgb)
uniform vec2 uDropAlpha;   // body alpha at its highlight and its far side

uniform sampler2D uBackground;

out vec4 fragColor;

float roundedBox(vec2 p, vec2 halfSize, float r) {
  vec2 q = abs(p) - halfSize + r;
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

// The image is half the screen's resolution: blend the four nearest
// texels (as the page background does when it scales it up) rather than rely
// on the sampler's filtering, which differs between backends.
vec3 backgroundAt(vec2 screen) {
  vec2 uv = clamp(screen / uScreen, vec2(0.0), vec2(1.0));
  vec2 px = uv * uImageSize - 0.5;
  vec2 f = fract(px);
  vec2 texel = 1.0 / uImageSize;
  vec2 base = (floor(px) + 0.5) * texel;
  vec4 a = texture(uBackground, base);
  vec4 b = texture(uBackground, base + vec2(texel.x, 0.0));
  vec4 c = texture(uBackground, base + vec2(0.0, texel.y));
  vec4 d = texture(uBackground, base + texel);
  return mix(mix(a, b, f.x), mix(c, d, f.x), f.y).rgb;
}

// What's behind the glass at a point: the background with any droplet there,
// each drawn as the page draws it (a lit body and a thin rim).
vec3 behind(vec2 local) {
  vec2 q = uToScreen.zw + local * uToScreen.xy;
  vec3 col = backgroundAt(q);
  for (int i = 0; i < 16; i++) {
    vec4 dr = uDrops[i];
    vec2 dv = q - dr.xy;
    float reach = dr.z + 1.0;
    if (dr.w <= 0.0 || dot(dv, dv) > reach * reach) continue;
    float d = length(dv);
    float body = clamp((dr.z - d) / uPx + 0.5, 0.0, 1.0);
    float t = clamp(distance(q, dr.xy - vec2(0.45 * dr.z)) / dr.z, 0.0, 1.0);
    col = mix(col, uGlint.rgb, mix(uDropAlpha.x, uDropAlpha.y, t) * dr.w * body);
    float ring = clamp((0.35 - abs(d - dr.z)) / uPx + 0.5, 0.0, 1.0);
    col = mix(col, uDropRim.rgb, 0.22 * dr.w * ring);
  }
  return col;
}

void main() {
  vec2 local = FlutterFragCoord().xy;

  vec2 halfSize = uSize * 0.5;
  vec2 p = local - halfSize;
  float r = min(uRadius, min(halfSize.x, halfSize.y));
  float inside = -roundedBox(p, halfSize, r); // distance in from the edge

  if (inside <= 0.0 || inside >= uBevel) {
    fragColor = vec4(0.0);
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

  float rr = behind(local + offset * (1.0 + uDispersion)).r;
  float gg = behind(local + offset).g;
  float bb = behind(local + offset * (1.0 - uDispersion)).b;
  vec3 color = vec3(rr, gg, bb);

  // Light gathers in the bend.
  color += vec3(0.06, 0.08, 0.07) * t * t;
  fragColor = vec4(color, 1.0);
}
