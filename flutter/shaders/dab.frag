#version 460 core
#include <flutter/runtime_effect.glsl>

// Tier B live-preview dab (HANDOVER Remaining #10 / DESIGN §11 2026-18).
// One soft circle per quad. Falloff approximates the CPU SoftRamp:
//   alpha = clamp((radius - dist) / rim, 0..1)
// PREVIEW ONLY — these pixels never re-enter tiles/undo/hashes; the CPU
// stamp_dab path is authoritative and finalizes once at pen-up.
// Uniform declaration order fixes the offsets used from Dart:
//   uColor floats 0..3, uCenter 4..5, uRadius 6, uRim 7.
uniform vec4 uColor;  // straight RGBA in 0..1
uniform vec2 uCenter; // page-space center (canvas is pre-transformed)
uniform float uRadius;
uniform float uRim;   // soft-edge width; guarded against 0 below

out vec4 fragColor;

void main() {
  vec2 p = FlutterFragCoord().xy;
  float d = distance(p, uCenter);
  float a = clamp((uRadius - d) / max(uRim, 1e-4), 0.0, 1.0);
  float aa = uColor.a * a;
  // Premultiplied output per dart:ui FragmentShader docs.
  fragColor = vec4(uColor.rgb * aa, aa);
}
