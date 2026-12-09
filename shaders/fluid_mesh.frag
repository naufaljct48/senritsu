#version 460 core
#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uTime;
uniform float uVignetteStrength;
uniform vec3 uColor1;
uniform vec3 uColor2;
uniform vec3 uColor3;
uniform vec3 uColor4;

out vec4 fragColor;

void main() {
    vec2 uv = FlutterFragCoord().xy / uSize;

    // Slow, calm Ghibli-watercolor drifting blobs
    vec2 p1 = vec2(0.24 + 0.18 * sin(uTime * 0.22), 0.22 + 0.16 * cos(uTime * 0.19));
    vec2 p2 = vec2(0.78 + 0.16 * cos(uTime * 0.21), 0.28 + 0.18 * sin(uTime * 0.25));
    vec2 p3 = vec2(0.28 + 0.19 * sin(uTime * 0.17 + 2.1), 0.78 + 0.15 * cos(uTime * 0.23));
    vec2 p4 = vec2(0.74 + 0.15 * cos(uTime * 0.18 + 1.1), 0.74 + 0.17 * sin(uTime * 0.20));

    float w1 = exp(-2.6 * dot(uv - p1, uv - p1));
    float w2 = exp(-2.6 * dot(uv - p2, uv - p2));
    float w3 = exp(-2.6 * dot(uv - p3, uv - p3));
    float w4 = exp(-2.6 * dot(uv - p4, uv - p4));

    float total = w1 + w2 + w3 + w4 + 0.0001;
    vec3 color = (uColor1 * w1 + uColor2 * w2 + uColor3 * w3 + uColor4 * w4) / total;

    // Gentle vignette (stronger in dark mode, whisper-soft in Komorebi light mode)
    float dist = length(uv - vec2(0.5));
    float vig = mix(1.0, 1.0 - uVignetteStrength, smoothstep(0.20, 0.98, dist));
    color *= vig;

    fragColor = vec4(color, 1.0);
}
