#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Both lenses share one surface. Blending squared distances keeps the
// gradient continuous across the neck even as the centers coincide.
[[ stitchable ]] half4 levelGlass(float2 position, SwiftUI::Layer layer,
                                  float2 size, float2 offset, float radius) {
    half4 base = layer.sample(position);
    float2 p = (position - size * 0.5f) / radius;
    float2 o = offset / radius;
    float2 a = p - o, b = p + o;
    float da = dot(a, a), db = dot(b, b);
    float separation = length(o);
    float k = max(0.0001f, 1.2f * smoothstep(0.0f, 0.78f, separation));
    float t = saturate(0.5f + 0.5f * (db - da) / k);
    float d = mix(db, da, t) - k * t * (1.0f - t);
    float edge = (1.0f - d) * radius * 0.5f;
    if (edge < -0.5f) return base;

    float2 n = mix(b, a, t);
    float r2 = saturate(d);
    float rim = r2 * r2 * r2;
    float joined = 1.0f - smoothstep(0.85f, 1.16f, separation);
    // Bend the background and numerals together, tapering dispersion
    // toward the center so the angle stays readable when level.
    float bend = 0.075f * smoothstep(0.0f, 0.55f, separation)
               + 0.48f * rim * rim;
    float2 shift = radius * n * bend;
    float2 uv = position - shift;
    float2 fringe = n * (0.32f * rim + 1.5f * rim * rim + 1.1f * joined * r2);
    float2 hi = size - 0.5f;
    float2 lo = float2(0.5f);
    float3 lens = float3(layer.sample(clamp(uv - fringe, lo, hi)).r,
                         layer.sample(clamp(uv, lo, hi)).g,
                         layer.sample(clamp(uv + fringe, lo, hi)).b);
    // A folded reflection of the live grid follows the moving glass.
    float2 reflected = position + n * radius * (0.72f - 1.55f * rim);
    float3 reflection = float3(layer.sample(clamp(reflected, lo, hi)).rgb);
    float light = dot(n, float2(0.7071f, 0.7071f));
    float spec = pow(saturate(abs(light)), 6.0f);
    float fresnel = 0.03f * rim + spec * (0.14f * rim + 0.19f * pow(r2, 16.0f));
    float3 glass = lens * 0.94f + min(reflection, float3(0.12f)) * 0.48f * smoothstep(0.2f, 0.75f, r2);
    glass += float3(0.95f, 0.98f, 1.0f) * (0.022f + 0.045f * joined + fresnel);
    float coverage = smoothstep(-0.32f, 0.32f, edge);
    return mix(base, half4(half3(saturate(glass)), 1.0h), half(coverage));
}
