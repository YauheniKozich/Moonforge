#ifndef SceneEnvironment_h
#define SceneEnvironment_h
#include <metal_stdlib>
#include "ShaderTypes.h"
#include "SceneFog.h"
using namespace metal;

// A level cylindrical panorama: each source vertical lies in a plane through the viewer.
// Projecting that plane keeps building verticals straight for every camera orientation.
inline float2 gothicPanoramaUV(float3 direction, constant MoonParameters& moon) {
    float horizontal = max(length(direction.xz), 0.0001);
    return float2(moon.panoramaMapping.x + atan2(direction.x, -direction.z) / (2.0 * M_PI_F),
                  moon.panoramaMapping.y - direction.y / horizontal * moon.panoramaMapping.z);
}

// Blend only a narrow longitude strip to reconcile residual edge differences in the artwork.
// Beyond the cylinder's captured vertical range, fade into planar cloud/ground caps.
inline half3 sampleCylindricalPanorama(texture2d<half> sky, float3 direction, float2 uv, float mip, float capMip) {
    constexpr sampler sampling(coord::normalized, s_address::repeat,
                                t_address::clamp_to_edge, filter::linear, mip_filter::linear);
    float u = fract(uv.x);
    constexpr float seamWidth = 0.025;
    half3 color;
    if (u < seamWidth || u > 1.0 - seamWidth) {
        float offset = u < seamWidth ? u : u - 1.0;
        float progress = (offset + seamWidth) * 0.5;
        half3 left = sky.sample(sampling, float2(1.0 - seamWidth + progress, uv.y), level(mip)).rgb;
        half3 right = sky.sample(sampling, float2(progress, uv.y), level(mip)).rgb;
        color = mix(left, right, half(smoothstep(-seamWidth, seamWidth, offset)));
    } else {
        color = sky.sample(sampling, uv, level(mip)).rgb;
    }
    half capWeight = half(1.0 - smoothstep(-0.10, 0.22, uv.y));
    capWeight = max(capWeight, half(smoothstep(0.92, 1.08, uv.y)));
    if (capWeight > 0.0h) {
        bool upper = uv.y < 0.5;
        // Planar coordinates have no longitude singularity at the zenith/nadir.
        float2 capUV = float2(0.5, upper ? 0.13 : 0.85)
            + direction.xz / max(abs(direction.y), 0.001) * float2(0.06, 0.18);
        capUV.y = upper ? clamp(capUV.y, 0.02, 0.24) : clamp(capUV.y, 0.75, 0.98);
        half3 cap = sky.sample(sampling, capUV, level(capMip)).rgb;
        color = mix(color, cap, capWeight);
    }
    return color;
}

// One world-space angular disk, independent of the panoramic texture and its UV seam.
inline half3 composeSceneMoon(half3 background, texture2d<half> atlas, float3 direction,
                              float blur, constant MoonParameters& moon) {
    if (atlas.get_width() == 0) return background;
    float3 lightDirection = moon.direction.xyz;
    float facing = dot(direction, lightDirection);
    if (facing <= 0.0) return background;
    float tanRadius = moon.rightAndTanRadius.w;
    // Reject rays outside the moon disk + feather cone before tan(), basis dots, and length().
    // Bound uses tan(x) <= 1.15 * x for x in [0, 0.6] (moon.direction.w <= 0.3, blur in [0, 1]).
    float sinSq = max(0.0, 1.0 - facing * facing);
    float feather = 0.02 + blur * 0.8;
    float maxTan = blur == 0.0
        ? tanRadius * 1.03
        : (moon.direction.w + blur * blur * 0.3) * (1.15 * (1.03 + blur * 0.8));
    if (sinSq > (facing * maxTan) * (facing * maxTan)) return background;
    float tanExpanded = blur == 0.0 ? tanRadius : tan(moon.direction.w + blur * blur * 0.3);
    float2 disk = float2(dot(direction, moon.rightAndTanRadius.xyz), dot(direction, moon.up.xyz))
                / (facing * tanExpanded);
    float radial = length(disk);
    half coverage = half(1.0 - smoothstep(1.0 - feather, 1.0 + feather, radial));
    if (coverage <= 0.0h) return background;
    constexpr sampler moonSampler(coord::normalized, address::clamp_to_edge,
                                   filter::linear, mip_filter::linear);
    float2 uv = moon.textureRegion.xy + clamp(disk, -1.0, 1.0) * float2(1,-1) * moon.textureRegion.zw;
    half3 color = atlas.sample(moonSampler, uv, level(blur * 3.0)).rgb * half(moon.panoramaMapping.w);
    // Mip-based IBL broadens the disk approximately while retaining its total contribution.
    float tanRatio = tanRadius / tanExpanded;
    half energy = half(tanRatio * tanRatio);
    return mix(background, color, coverage * energy);
}

// Pre-baked environment cubemap lookup (replaces per-pixel panorama UV, moon disk, and sky fog math).
inline half3 sampleSceneEnvironmentCube(texturecube<half> envCube, float3 direction, float mip) {
    if (envCube.get_width() == 0) return half3(0.12h, 0.16h, 0.22h);
    constexpr sampler cubeSampler(coord::normalized, filter::linear, mip_filter::linear);
    return envCube.sample(cubeSampler, direction, level(mip)).rgb;
}

// Ordinary image mips approximate rough reflections; these are not GGX-prefiltered probes.
inline half3 sampleSceneEnvironment(texture2d<half> sky, texture2d<half> moonAtlas,
                                     float3 direction, float mip, float maxMip, float3 world,
                                     constant FogParameters& fog, constant MoonParameters& moon,
                                     constant SceneLightingParameters& lighting) {
    if (sky.get_width() == 0) return half3(0.12h, 0.16h, 0.22h);
    half3 color = sampleCylindricalPanorama(sky, direction, gothicPanoramaUV(direction, moon), mip, mip);
    color = composeSceneMoon(color, moonAtlas, direction, saturate(mip / max(maxMip, 1.0)), moon);
    return fogSkyColor(color, world, direction, fog, moon.direction.xyz, lighting);
}
#endif
