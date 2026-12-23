#ifndef SceneRain_h
#define SceneRain_h
#include <metal_stdlib>
using namespace metal;

inline float rainHash21(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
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

    float compareDepth = ndc.z - 0.004;
    return rainDepth.sample_compare(comparison, uv, compareDepth);
}

inline float2 rainRippleLayerInv(float2 uv, float time, float cyclesPer1024, float seedBias,
                                 float invWidthSq, float slopeScale = 0.0036, float secondaryWeight = 1.0) {
    float2 cell = floor(uv);
    half2 local = half2(fract(uv));
    float offset = rainHash21(cell * 2.11 + float2(3.7, 29.9) + seedBias);
    float phase = time * (cyclesPer1024 / 1024.0) + offset;
    float cycle = floor(phase);
    if (cycle >= cyclesPer1024) cycle = 0.0;
    half age = half(fract(phase));

    // Move the center only between rings, keeping the full wave inside its cell.
    float2 origin = cell + float2(seedBias, seedBias * 1.73) + cycle * float2(0.73, 1.37);
    half h1 = half(rainHash21(origin));
    half h2 = half(rainHash21(origin + float2(19.1, 7.3)));
    half2 center = half2(0.28h + 0.44h * h1, 0.28h + 0.44h * h2);

    half2 delta = local - center;
    half dist = length(delta);
    if (dist < 0.0005h || dist > 0.24h) return float2(0.0);

    half invW = half(invWidthSq);
    half d1 = dist - age * 0.23h;
    half e1 = exp2(-d1 * d1 * invW * 1.442695h);
    half slope = (-2.0h * d1 * invW) * e1;

    if (secondaryWeight > 0.0) {
        half active2 = step(0.18h, age);
        half d2 = dist - max(0.0h, age - 0.18h) * 0.21h;
        half e2 = 0.45h * exp2(-d2 * d2 * invW * 1.442695h) * active2 * half(secondaryWeight);
        slope += (-2.0h * d2 * invW) * e2;
    }

    half fade = (1.0h - smoothstep(0.55h, 1.0h, age)) * smoothstep(0.0h, 0.06h, age);
    half2 result = (delta / dist) * clamp(slope * half(slopeScale), -0.45h, 0.45h) * fade;
    return float2(result);
}

inline float2 rainRippleLayer(float2 uv, float time, float cyclesPer1024, float seedBias,
                              float waveWidth = 0.021, float slopeScale = 0.0036, float secondaryWeight = 1.0) {
    float invWidthSq = 1.0 / (waveWidth * waveWidth);
    return rainRippleLayerInv(uv, time, cyclesPer1024, seedBias, invWidthSq, slopeScale, secondaryWeight);
}

inline float3 rainRipplesNormal(float3 n, float2 worldXZ, float sceneTime, float distanceFade,
                                float strength, float waveWidth, float slopeScale) {
    if (strength <= 0.001) return n;

    // Only distance controls detail. Exposure and wetness scale the final slope.
    float fine = smoothstep(0.85, 1.0, distanceFade);
    float medium = smoothstep(0.35, 0.65, distanceFade);
    float invWidthSq = 1.0 / (waveWidth * waveWidth);
    float2 grad = rainRippleLayerInv(worldXZ * 2.2, sceneTime, 1536.0, 1.0, invWidthSq, slopeScale, fine);
    if (medium > 0.0) {
        float2 uv2 = float2(worldXZ.x * 0.8 - worldXZ.y * 0.6, worldXZ.x * 0.6 + worldXZ.y * 0.8) * 3.3 + float2(4.7, 9.2);
        grad += rainRippleLayerInv(uv2, sceneTime, 2048.0, 7.0, invWidthSq, slopeScale, fine) * (0.85 * medium);
    }
    float3 rippled = float3(n.x + grad.x * strength, n.y, n.z + grad.y * strength);
    return normalize(rippled);
}

inline float3 rainDripProjection(float2 uv, float sceneTime, float seedBias) {
    // Returns (normalShiftX, normalShiftY, trailWetness) for gravity-aligned rain streaks.
    float2 gridUV = float2(uv.x * 11.5, uv.y * 3.6);
    float2 cell = floor(gridUV);
    half2 local = half2(fract(gridUV));

    half h1 = half(rainHash21(float2(cell.x, seedBias)));
    half h2 = half(rainHash21(cell + float2(seedBias * 2.1, 5.7)));
    float cycles = floor(mix(480.0, 960.0, float(h1)));
    half dropY = 1.0h - half(fract(sceneTime * (cycles / 1024.0) + float(h2) + cell.y * 0.37));
    half sway = sin(half(gridUV.y) * 5.2h + h1 * 12.0h) * 0.07h;
    half cx = 0.5h + sway + (h2 - 0.5h) * 0.24h;

    half2 d = half2((local.x - cx) * 0.65h, local.y - dropY);
    half r = length(d);
    half dropMask = smoothstep(0.14h, 0.03h, r);
    half trail = smoothstep(0.075h, 0.0h, abs(local.x - cx))
        * smoothstep(0.75h, 0.0h, local.y - dropY)
        * step(dropY, local.y);
    half2 bulge = r > 0.0001h ? (d / r) * dropMask * 0.38h : half2(0.0h);
    return float3(bulge.x, bulge.y, saturate(trail * 0.85h + dropMask));
}
#endif
