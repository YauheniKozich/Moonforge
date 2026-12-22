#ifndef SceneFog_h
#define SceneFog_h
#include <metal_stdlib>
#include "ShaderTypes.h"
using namespace metal;

// Average of exp(-x*t), t in [0,1]. Series avoids cancellation for horizontal rays.
inline float fogExponentialMean(float x) {
    if (x < 0.001) return 1.0 - x * 0.5 + x * x / 6.0;
    return (1.0 - exp2(-x * 1.442695f)) / x;
}

inline float fogTransmittanceWithDist(float originY, float destinationY, float distance, constant FogParameters& fog) {
    float density = max(fog.colorDensity.w, 0.0);
    float falloff = max(fog.height.y, 0.0);
    float low = min(originY, destinationY) - fog.height.x;
    float high = max(originY, destinationY) - fog.height.x;
    float meanDensity;
    if (high <= 0.0) {
        meanDensity = 1.0;
    } else if (low >= 0.0) {
        meanDensity = exp2(-falloff * low * 1.442695f) * fogExponentialMean(falloff * (high - low));
    } else {
        // Split at the base plane: density below it is capped, rather than growing unbounded.
        float aboveFraction = high / (high - low);
        meanDensity = (1.0 - aboveFraction) + aboveFraction * fogExponentialMean(falloff * high);
    }
    return exp2(-min(density * distance * meanDensity, 80.0) * 1.442695f);
}

inline float fogTransmittance(float3 origin, float3 destination, constant FogParameters& fog) {
    return fogTransmittanceWithDist(origin.y, destination.y, length(destination - origin), fog);
}

inline half fastPowHalf(half x, half p) {
    // Schlick power approximation in FP16: avoids 2x FP32 pow() per pixel in fog halo.
    return x / max(p - (p - 1.0h) * x, 0.001h);
}

inline half3 fogInscatterColor(half3 viewDirection, half3 moonDirection,
                                constant FogParameters& fog, constant SceneLightingParameters& lighting) {
    half cosTheta = max(dot(viewDirection, moonDirection), 0.0h);
    half widePower = max(half(lighting.fogHaloParams.x), 1.0h);
    half tightPower = max(half(lighting.fogHaloParams.y), 1.0h);
    half wideHalo = fastPowHalf(cosTheta, widePower) * half(lighting.fogHaloColorAndWideIntensity.w);
    half tightHalo = fastPowHalf(cosTheta, tightPower) * half(lighting.fogHaloParams.z);
    return half3(fog.colorDensity.rgb) + half3(lighting.fogHaloColorAndWideIntensity.rgb) * (wideHalo + tightHalo);
}

inline half3 applySceneFog(half3 color, float3 world, constant FogParameters& fog) {
    half transmission = half(fogTransmittance(fog.cameraPosition.xyz, world, fog));
    return mix(half3(fog.colorDensity.rgb), color, transmission);
}

inline half3 applySceneFogWithView(half3 color, float worldY, float3 viewDirToCamera, float viewDist,
                                   constant FogParameters& fog, float3 moonDirection,
                                   constant SceneLightingParameters& lighting) {
    half transmission = half(fogTransmittanceWithDist(fog.cameraPosition.y, worldY, viewDist, fog));
    half3 fogColor = fogInscatterColor(half3(-viewDirToCamera), half3(moonDirection), fog, lighting);
    return mix(fogColor, color, transmission);
}

inline half3 applySceneFog(half3 color, float3 world, constant FogParameters& fog,
                           float3 moonDirection, constant SceneLightingParameters& lighting) {
    float3 delta = world - fog.cameraPosition.xyz;
    float deltaLength = length(delta);
    half3 viewDirection = deltaLength > 0.0001 ? half3(delta / deltaLength) : half3(0.0h, 0.0h, -1.0h);
    half transmission = half(fogTransmittanceWithDist(fog.cameraPosition.y, world.y, deltaLength, fog));
    half3 fogColor = fogInscatterColor(viewDirection, half3(moonDirection), fog, lighting);
    return mix(fogColor, color, transmission);
}

inline half3 fogSkyColor(half3 color, float3 origin, float3 direction, constant FogParameters& fog) {
    half transmission = half(fogTransmittance(origin, origin + direction * max(fog.height.z, 0.0), fog));
    return mix(half3(fog.colorDensity.rgb), color, transmission);
}

// `direction` must be unit-length (all call sites pass normalized directions).
inline half3 fogSkyColor(half3 color, float3 origin, float3 direction, constant FogParameters& fog,
                         float3 moonDirection, constant SceneLightingParameters& lighting) {
    half transmission = half(fogTransmittance(origin, origin + direction * max(fog.height.z, 0.0), fog));
    half3 fogColor = fogInscatterColor(half3(direction), half3(moonDirection), fog, lighting);
    return mix(fogColor, color, transmission);
}
#endif
