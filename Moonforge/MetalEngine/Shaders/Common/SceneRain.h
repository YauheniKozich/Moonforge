#ifndef SceneRain_h
#define SceneRain_h
#include <metal_stdlib>
using namespace metal;

inline float rainHash21(float2 p) {
    return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453123);
}

inline float rainDepthMin2x2(depth2d<float> rainDepth, float2 uv) {
    if (rainDepth.get_width() == 0) return 1.0;
    float2 texSize = float2(rainDepth.get_width(), rainDepth.get_height());
    float2 coord = clamp(uv * texSize - 0.5, float2(0.0), texSize - 1.0);
    uint2 p0 = uint2(coord);
    uint2 p1 = min(p0 + uint2(1u, 1u), uint2(texSize) - 1u);
    float d00 = rainDepth.read(uint2(p0.x, p0.y));
    float d10 = rainDepth.read(uint2(p1.x, p0.y));
    float d01 = rainDepth.read(uint2(p0.x, p1.y));
    float d11 = rainDepth.read(uint2(p1.x, p1.y));
    return min(min(d00, d10), min(d01, d11));
}

inline float rainSkyVisibility(float3 world, float3 normal, constant float4x4& rainMatrix,
                               depth2d<float> rainDepth, sampler comparison) {
    if (rainDepth.get_width() == 0) return 1.0;
    float3 biased = world + normal * 0.015;
    float4 projected = rainMatrix * float4(biased, 1.0);
    float3 ndc = projected.xyz / projected.w;
    float2 uv = ndc.xy * float2(0.5, -0.5) + 0.5;
    if (any(uv < 0.0) || any(uv > 1.0) || ndc.z < 0.0 || ndc.z > 1.0) return 1.0;

    float radius = 1.5 / float(rainDepth.get_width());
    float compareDepth = ndc.z - 0.004;
    float visibility = 0.0;
    visibility += rainDepth.sample_compare(comparison, uv + float2(-radius, -radius), compareDepth);
    visibility += rainDepth.sample_compare(comparison, uv + float2( radius, -radius), compareDepth);
    visibility += rainDepth.sample_compare(comparison, uv + float2(-radius,  radius), compareDepth);
    visibility += rainDepth.sample_compare(comparison, uv + float2( radius,  radius), compareDepth);
    return visibility * 0.25;
}

inline float2 rainRippleLayer(float2 uv, float time, float cyclesPer1024, float seedBias,
                              float waveWidth = 0.021, float slopeScale = 0.0036, bool secondaryWave = true) {
    float2 cell = floor(uv);
    float2 local = fract(uv);
    float h1 = rainHash21(cell + float2(seedBias, seedBias * 1.73));
    float h2 = rainHash21(cell * 1.37 + float2(19.1, 7.3) + seedBias);
    float h3 = rainHash21(cell * 2.11 + float2(3.7, 29.9) + seedBias);

    // Center stays within [0.28, 0.72] and max radius <= 0.24 so rings stay inside one cell.
    float2 center = float2(0.28 + 0.44 * h1, 0.28 + 0.44 * h2);
    float age = fract(time * (cyclesPer1024 / 1024.0) + h3);

    float2 delta = local - center;
    float dist = length(delta);
    if (dist < 0.0005 || dist > 0.24) return float2(0.0);

    float invWidthSq = 1.0 / (waveWidth * waveWidth);
    float d1 = dist - age * 0.23;
    float e1 = exp(-d1 * d1 * invWidthSq);
    float slope = (-2.0 * d1 * invWidthSq) * e1;

    if (secondaryWave) {
        float active2 = step(0.18, age);
        float d2 = dist - max(0.0, age - 0.18) * 0.21;
        float e2 = 0.45 * exp(-d2 * d2 * invWidthSq) * active2;
        slope += (-2.0 * d2 * invWidthSq) * e2;
    }

    float fade = (1.0 - smoothstep(0.55, 1.0, age)) * smoothstep(0.0, 0.06, age);
    return (delta / dist) * clamp(slope * slopeScale, -0.45, 0.45) * fade;
}

inline float3 rainRipplesNormal(float3 n, float2 worldXZ, float sceneTime, float distanceFade,
                                float waveWidth = 0.021, float slopeScale = 0.0036) {
    if (distanceFade <= 0.001) return n;
    float2 uv1 = worldXZ * 2.2;
    float2 uv2 = float2(worldXZ.x * 0.8 - worldXZ.y * 0.6, worldXZ.x * 0.6 + worldXZ.y * 0.8) * 3.3 + float2(4.7, 9.2);
    float2 uv3 = float2(worldXZ.x * 0.6 + worldXZ.y * 0.8, -worldXZ.x * 0.8 + worldXZ.y * 0.6) * 4.5 + float2(11.3, 2.9);

    float2 grad = rainRippleLayer(uv1, sceneTime, 1536.0, 1.0, waveWidth, slopeScale, true)
                + rainRippleLayer(uv2, sceneTime, 2048.0, 7.0, waveWidth, slopeScale, true) * 0.85
                + rainRippleLayer(uv3, sceneTime, 2560.0, 13.0, waveWidth, slopeScale, true) * 0.70;
    float3 rippled = float3(n.x + grad.x * distanceFade, n.y, n.z + grad.y * distanceFade);
    return normalize(rippled);
}

inline float3 rainDripProjection(float2 uv, float sceneTime, float seedBias) {
    // Returns (normalShiftX, normalShiftY, trailWetness) for gravity-aligned rain streaks.
    float2 gridUV = float2(uv.x * 11.5, uv.y * 3.6);
    float2 cell = floor(gridUV);
    float2 local = fract(gridUV);

    float h1 = rainHash21(float2(cell.x, seedBias));
    float h2 = rainHash21(cell + float2(seedBias * 2.1, 5.7));
    float cycles = floor(mix(480.0, 960.0, h1));
    float dropY = 1.0 - fract(sceneTime * (cycles / 1024.0) + h2 + cell.y * 0.37);
    float sway = sin(gridUV.y * 5.2 + h1 * 12.0) * 0.07;
    float cx = 0.5 + sway + (h2 - 0.5) * 0.24;

    float2 d = float2((local.x - cx) * 0.65, local.y - dropY);
    float r = length(d);
    float dropMask = smoothstep(0.14, 0.03, r);
    float trail = smoothstep(0.075, 0.0, abs(local.x - cx))
        * smoothstep(0.75, 0.0, local.y - dropY)
        * step(dropY, local.y);
    float2 bulge = r > 0.0001 ? (d / r) * dropMask * 0.38 : float2(0.0);
    return float3(bulge.x, bulge.y, saturate(trail * 0.85 + dropMask));
}
#endif
