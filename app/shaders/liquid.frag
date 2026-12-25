#version 460 core
#include <flutter/runtime_effect.glsl>
// Líquido: drops of translucent purple glass over a lit board. Each drop is a
// disc of a smooth union; its height gives the bending of what lies behind.
precision highp float;

uniform vec2 uSize;
uniform float uTime;
uniform float uBass;
uniform float uMid;
uniform float uHigh;
uniform float uBeat;
uniform float uDark;

out vec4 color;

const int kDrops = 7;

vec3 board(vec2 p) {
  float t = uTime * .12;
  vec3 a = mix(vec3(1., .995, 1.), vec3(.075, .055, .115), uDark);
  vec3 b = mix(vec3(.90, .84, .985), vec3(.22, .10, .40), uDark);
  float wave = .5 + .5 * sin(p.x * 1.7 + sin(p.y * 2.1 + t) * 1.4 + t * 2.);
  vec3 c = mix(a, b, wave * (.45 + .4 * uMid));
  // Fine lines, so that the bending can be seen.
  vec2 g = abs(fract(p * 5.) - .5);
  float line = smoothstep(.485, .5, max(g.x, g.y));
  return mix(c, mix(vec3(.62, .43, .90), vec3(.62, .45, .98), uDark), line * .30);
}

float smin(float a, float b, float k) {
  float h = clamp(.5 + .5 * (b - a) / k, 0., 1.);
  return mix(b, a, h) - k * h * (1. - h);
}

float drops(vec2 p) {
  float d = length(p - .06 * vec2(sin(uTime * .5), cos(uTime * .4))) - (.27 + .15 * uBass + .05 * uBeat);
  for (int i = 0; i < kDrops; i++) {
    float f = float(i);
    float a = f * .8976 + uTime * (.16 + .035 * f);
    float reach = .50 + .15 * sin(uTime * .31 + f * 1.7) + .16 * uMid + .10 * uBeat;
    vec2 c = vec2(cos(a) * reach * 1.32, sin(a * 1.13) * reach * .86);
    float r = .085 + .045 * sin(f * 2.4 + 1.) + .055 * uMid + .03 * uBass;
    d = smin(d, length(p - c) - r, .20);
  }
  return d;
}

void main() {
  vec2 px = FlutterFragCoord().xy;
  vec2 p = (px * 2. - uSize) / min(uSize.x, uSize.y);
  p.y = -p.y;
  float d = drops(p);
  vec2 e = vec2(.004, 0.);
  vec2 n = vec2(drops(p + e.xy) - d, drops(p + e.yx) - d) / e.x;

  vec3 c = board(p);
  // Shadow and gathered light below the drops.
  float under = drops(p + vec2(-.03, .09));
  c *= 1. - mix(.20, .45, uDark) * smoothstep(.14, -.10, under) * smoothstep(-.005, .01, d);

  float inside = smoothstep(.004, -.004, d);
  float depth = clamp(-d / .20, 0., 1.);
  float edge = 1. - depth;
  float height = sqrt(1. - edge * edge);
  vec3 normal = normalize(vec3(n * edge, height + .12));

  vec3 behind = board(p - normal.xy * (.10 + .16 * edge));
  vec3 plastic = mix(vec3(.56, .27, .93), vec3(.50, .22, .92), uDark);
  // Thicker plastic takes more of the light.
  vec3 glass = behind * mix(vec3(1.), plastic, .38 + .42 * height);
  glass += plastic * (.10 + .30 * uBass) * height;
  vec3 light = normalize(vec3(-.45, .75, .55));
  float spec = pow(max(dot(reflect(-light, normal), vec3(0., 0., 1.)), 0.), 42.);
  float soft = pow(max(dot(normal, light), 0.), 3.);
  float rim = pow(1. - normal.z, 2.2);
  glass += vec3(1.) * (spec * .95 + soft * .16);
  glass += mix(vec3(.84, .70, 1.), vec3(.76, .55, 1.), uDark) * rim * (.55 + .7 * uHigh);
  // Light from below comes through.
  glass += vec3(.72, .42, 1.) * pow(max(-normal.y, 0.), 2.) * .28;

  c = mix(c, glass, inside);
  color = vec4(clamp(c, 0., 1.), 1.);
}
