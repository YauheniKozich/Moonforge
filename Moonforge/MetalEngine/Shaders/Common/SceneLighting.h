#ifndef SceneLighting_h
#define SceneLighting_h
#include <metal_stdlib>
#include "ShaderTypes.h"
using namespace metal;

inline float lanternFlicker(float time, float position, constant SceneLightingParameters& lighting) {
    return lighting.lanternPositionAndAttenuation.w
        + sin(time * lighting.lanternFlicker.x + position) * lighting.lanternFlicker.y
        + sin(time * lighting.lanternFlicker.z + position * 2.0) * lighting.lanternFlicker.w;
}

inline float shadowGradientNoise(float2 pixel) {
    float3 magic = float3(0.06711056, 0.00583715, 52.9829189);
    return fract(magic.z * fract(dot(pixel, magic.xy)));
}

inline float moonShadow(float3 world, float3 surfaceNormal, float3 moonDirection, float2 screenPosition,
                        constant float4x4& lightMatrix, depth2d<float> map, sampler comparison,
                        constant SceneLightingParameters& lighting) {
    if (map.get_width() == 0) return 1.0;

    float normalLength = length(surfaceNormal);
    float3 normalDir = normalLength > 0.0001 ? surfaceNormal / normalLength : float3(0.0, 1.0, 0.0);
    float3 lightDir = normalize(moonDirection);
    float noL = saturate(dot(normalDir, lightDir));

    float3 biasedWorld = world + normalDir * (lighting.shadowFilterAndBias.y + lighting.shadowFilterAndBias.z * (1.0 - noL));
    float4 projected = lightMatrix * float4(biasedWorld, 1.0);
    float3 ndc = projected.xyz / projected.w;
    float2 uv = ndc.xy * float2(0.5, -0.5) + 0.5;
    if (any(uv < 0.0) || any(uv > 1.0) || ndc.z < 0.0 || ndc.z > 1.0) return 1.0;

    const float2 poissonDisk[16] = {
        float2(-0.94201624, -0.39906216), float2( 0.94558609, -0.76890725),
        float2(-0.09418410, -0.92938870), float2( 0.34495938,  0.29387760),
        float2(-0.91588581,  0.45771432), float2(-0.81544232, -0.87912464),
        float2(-0.38277543,  0.27676845), float2( 0.97484398,  0.75648379),
        float2( 0.44323325, -0.97511554), float2( 0.53742981, -0.47373420),
        float2(-0.26496911, -0.41893023), float2( 0.79197514,  0.19090188),
        float2(-0.24188840,  0.99706507), float2(-0.81409955,  0.91437590),
        float2( 0.19984126,  0.78641367), float2( 0.14383161, -0.14100790)
    };

    float angle = shadowGradientNoise(screenPosition) * (2.0 * M_PI_F);
    float s = sin(angle);
    float c = cos(angle);
    float filterRadius = lighting.shadowFilterAndBias.x / float(map.get_width());
    float compareDepth = ndc.z - mix(lighting.shadowFilterAndBias.w, lighting.shadowExtra.x, 1.0 - noL);

    float visibility = 0.0;
    for (int i = 0; i < 16; ++i) {
        float2 offset = float2(
            poissonDisk[i].x * c - poissonDisk[i].y * s,
            poissonDisk[i].x * s + poissonDisk[i].y * c
        ) * filterRadius;
        visibility += map.sample_compare(comparison, uv + offset, compareDepth);
    }
    return visibility / 16.0;
}
#endif
