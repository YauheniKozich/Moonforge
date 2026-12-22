#ifndef SceneMaterials_h
#define SceneMaterials_h
#include <metal_stdlib>
#include "SceneEnvironment.h"
#include "SceneLighting.h"
using namespace metal;

struct SurfaceMaterial {
    half3 baseColor;
    half roughness; // Authored perceptual roughness; squared once for the GGX alpha.
    half metallic;
    half dielectricF0;
};

inline half3 surfaceF0(SurfaceMaterial material) {
    return mix(half3(material.dielectricF0), material.baseColor, material.metallic);
}

inline half3 surfaceFresnel(half3 f0, half cosine) {
    half oneMinus = half(1.0h) - saturate(cosine);
    half sq = oneMinus * oneMinus;
    half grazing = sq * sq * oneMinus;
    return f0 + (half(1.0h) - f0) * grazing;
}

// Keep GGX distribution/visibility peak in float so smooth clearcoats
// (alpha^2 ~ 1.3e-5, peak > 65504) never overflow FP16 to +Inf and corrupt Bloom into squares.
struct DirectSurfaceLayer {
    float alphaSquared;
    half noV;
    half oneMinusAlphaSq;
    half ggxViewTerm;
    half3 f0;
};

inline DirectSurfaceLayer makeDirectSurfaceLayer(half noV, float roughness, half3 f0) {
    float alpha = roughness * roughness;
    float alphaSquared = alpha * alpha;
    half oneMinusAlphaSq = half(1.0 - alphaSquared);
    half ggxViewTerm = half(sqrt(float(noV) * float(noV) * float(oneMinusAlphaSq) + alphaSquared));
    return {alphaSquared, noV, oneMinusAlphaSq, ggxViewTerm, f0};
}

inline float directSurfaceSpecNoL(half noL, float noH, float nxhSq, DirectSurfaceLayer layer) {
    float denominator = nxhSq + noH * noH * layer.alphaSquared;
    float distribution = layer.alphaSquared / max(M_PI_F * denominator * denominator, 1e-12);
    float noLf = float(noL);
    float ggxV = noLf * float(layer.ggxViewTerm);
    float ggxL = float(layer.noV) * sqrt(noLf * noLf * float(layer.oneMinusAlphaSq) + layer.alphaSquared);
    float visibility = 0.5 / max(ggxV + ggxL, 1e-6);
    return min(distribution * visibility * noLf, 256.0);
}

inline void accumulateLayeredLight(SurfaceMaterial material, DirectSurfaceLayer base,
                                   DirectSurfaceLayer coat, bool evaluateCoat,
                                   half3 baseN, half3 coatN,
                                   half3 vh, half3 lh, half3 radiance,
                                   thread half3& color, thread half3& coatColor) {
    half noL = saturate(dot(baseN, lh));
    half coatNoL = evaluateCoat ? saturate(dot(coatN, lh)) : 0.0h;
    bool lightBase = noL > 0.0h && base.noV > 0.0h;
    bool lightCoat = evaluateCoat && coatNoL > 0.0h && coat.noV > 0.0h;
    if (!lightBase && !lightCoat) return;

    half3 halfVector = lh + vh;
    half halfLengthSquared = dot(halfVector, halfVector);
    if (halfLengthSquared < 0.0001h) return;
    half3 hh = halfVector * rsqrt(halfLengthSquared);
    half voH = saturate(dot(vh, hh));

    if (lightBase) {
        half noH = saturate(dot(baseN, hh));
        half3 nxh = cross(baseN, hh);
        half specNoL = half(directSurfaceSpecNoL(noL, float(noH), float(dot(nxh, nxh)), base));
        half3 fresnel = surfaceFresnel(base.f0, voH);
        half3 diffuse = (1.0h - fresnel) * (1.0h - material.metallic) * material.baseColor * (noL * half(M_1_PI_F));
        color += (diffuse + fresnel * specNoL) * radiance;
    }
    if (lightCoat) {
        half noH = saturate(dot(coatN, hh));
        half3 nxh = cross(coatN, hh);
        half specNoL = half(directSurfaceSpecNoL(coatNoL, float(noH), float(dot(nxh, nxh)), coat));
        coatColor += surfaceFresnel(coat.f0, voH) * specNoL * radiance;
    }
}

inline void accumulateSharedLight(SurfaceMaterial material, DirectSurfaceLayer base,
                                  DirectSurfaceLayer coat, bool hasCoat, half3 baseN,
                                  half3 vh, half3 lh, half3 radiance,
                                  thread half3& color, thread half3& coatColor) {
    half noL = saturate(dot(baseN, lh));
    if (noL <= 0.0h || base.noV <= 0.0h) return;
    half3 hv = lh + vh;
    half hlSq = dot(hv, hv);
    if (hlSq < 0.0001h) return;
    half3 hh = hv * rsqrt(hlSq);
    half noH = saturate(dot(baseN, hh));
    half voH = saturate(dot(vh, hh));
    half3 nxh = cross(baseN, hh);
    float nxhSq = float(dot(nxh, nxh));
    half3 baseF = surfaceFresnel(base.f0, voH);
    half3 diff = (1.0h - baseF) * (1.0h - material.metallic) * material.baseColor * (noL * half(M_1_PI_F));
    half specNoL = half(directSurfaceSpecNoL(noL, float(noH), nxhSq, base));
    color += (diff + baseF * specNoL) * radiance;
    if (hasCoat) {
        half3 cF = surfaceFresnel(coat.f0, voH);
        half cSpecNoL = half(directSurfaceSpecNoL(noL, float(noH), nxhSq, coat));
        coatColor += cF * cSpecNoL * radiance;
    }
}

// Evaluates base material and dielectric clearcoat together, reusing shared light math,
// skipping diffuse IBL for the coat, and optionally reusing environment reflection on shared normals.
inline half3 shadeSurfaceWithCoat(SurfaceMaterial material, half coatF0, half coatRoughness,
                                  float3 world, float3 n, float3 coatN, float3 v,
                                  bool sharedNormal, half moonVisibility,
                                  texturecube<half> envCube,
                                  constant MoonParameters& moon,
                                  constant SceneLightingParameters& lighting) {
    half3 nh = half3(n);
    half3 coatNH = half3(coatN);
    half3 vh = half3(v);
    half3 f0 = surfaceF0(material);
    half noV = saturate(dot(nh, vh));
    half roughness = clamp(material.roughness, 0.06h, 1.0h);
    half3 grazingReflectance = max(half3(1.0h - roughness), f0);
    half oneMinusNoV = 1.0h - noV;
    half sqNoV = oneMinusNoV * oneMinusNoV;
    half3 viewFresnel = f0 + (grazingReflectance - f0) * (sqNoV * sqNoV * oneMinusNoV);

    float maxMip = envCube.get_width() > 0 ? float(envCube.get_num_mip_levels() - 1) : 0.0;
    half3 reflected = reflect(-vh, nh);
    half3 reflectedLight = sampleSceneEnvironmentCube(envCube, float3(reflected), float(roughness) * maxMip);
    half3 diffuseEnvironment = sampleSceneEnvironmentCube(envCube, n, maxMip * 0.85);
    half3 indirect = mix(half3(lighting.hemisphereBottomColor.rgb), half3(lighting.hemisphereTopColor.rgb), nh.y * 0.5h + 0.5h);
    half3 diffuseWeight = (1.0h - viewFresnel) * (1.0h - material.metallic);
    half3 color = diffuseWeight * material.baseColor * (indirect + diffuseEnvironment) + reflectedLight * viewFresnel;

    half3 coatColor = half3(0.0h);
    bool hasCoat = coatF0 > 0.0h;
    half coatNoV = sharedNormal ? noV : saturate(dot(coatNH, vh));
    half coatRough = clamp(coatRoughness, 0.06h, 1.0h);
    half3 coatF0Vec = half3(coatF0);

    half3 moonDir = half3(moon.direction.xyz);
    half3 moonRad = half3(lighting.moonLightColorIntensity.rgb * lighting.moonLightColorIntensity.w) * moonVisibility;
    half3 fillDir = half3(lighting.fillLightDirection.xyz);
    half3 fillRad = half3(lighting.fillLightColor.rgb);
    float lampY = lighting.lanternPositionAndAttenuation.x;
    float lampZ = lighting.lanternPositionAndAttenuation.y;
    half attenuation = half(lighting.lanternPositionAndAttenuation.z);
    half3 lanternBase = half3(lighting.lanternColor.rgb * M_PI_F);
    constexpr float maxLanternDistSq = 9.0f;

    if (sharedNormal) {
        // Shared normal: evaluate half-vector and dot products once per light for both base and coat.
        DirectSurfaceLayer base = makeDirectSurfaceLayer(noV, float(roughness), f0);
        DirectSurfaceLayer coat = hasCoat
            ? makeDirectSurfaceLayer(noV, float(coatRough), coatF0Vec)
            : DirectSurfaceLayer{0.0, 0.0h, 0.0h, 0.0h, coatF0Vec};
        accumulateSharedLight(material, base, coat, hasCoat, nh, vh, moonDir, moonRad, color, coatColor);
        accumulateSharedLight(material, base, coat, false, nh, vh, fillDir, fillRad, color, coatColor);
        for (int lamp = 0; lamp < 4; ++lamp) {
            float3 delta = float3(lighting.lanternPositionsX[lamp], lampY, lampZ) - world;
            float distSq = dot(delta, delta);
            if (distSq > maxLanternDistSq) continue;
            distSq = max(distSq, 1e-6f);
            float invDist = rsqrt(distSq);
            half dist = half(distSq * invDist);
            half3 radiance = lanternBase * (exp2(-dist * attenuation * 1.442695h) * half(lighting.lanternIntensities[lamp]));
            accumulateSharedLight(material, base, coat, hasCoat, nh, vh, half3(delta * invDist), radiance, color, coatColor);
        }
    } else {
        DirectSurfaceLayer base = makeDirectSurfaceLayer(noV, float(roughness), f0);
        DirectSurfaceLayer coat = hasCoat
            ? makeDirectSurfaceLayer(coatNoV, float(coatRough), coatF0Vec)
            : DirectSurfaceLayer{0.0, 0.0h, 0.0h, 0.0h, coatF0Vec};
        accumulateLayeredLight(material, base, coat, hasCoat, nh, coatNH, vh, moonDir, moonRad, color, coatColor);
        accumulateLayeredLight(material, base, coat, false, nh, coatNH, vh, fillDir, fillRad, color, coatColor);
        for (int lamp = 0; lamp < 4; ++lamp) {
            float3 delta = float3(lighting.lanternPositionsX[lamp], lampY, lampZ) - world;
            float distSq = dot(delta, delta);
            if (distSq > maxLanternDistSq) continue;
            distSq = max(distSq, 1e-6f);
            float invDist = rsqrt(distSq);
            half dist = half(distSq * invDist);
            half3 radiance = lanternBase * (exp2(-dist * attenuation * 1.442695h) * half(lighting.lanternIntensities[lamp]));
            accumulateLayeredLight(material, base, coat, hasCoat, nh, coatNH, vh, half3(delta * invDist), radiance, color, coatColor);
        }
    }

    if (hasCoat) {
        half3 coatGrazing = max(half3(1.0h - coatRough), coatF0Vec);
        half om = 1.0h - coatNoV;
        half omsq = om * om;
        half3 coatViewFresnel = coatF0Vec + (coatGrazing - coatF0Vec) * (omsq * omsq * om);
        half3 coatReflectedLight = sharedNormal
            ? reflectedLight
            : sampleSceneEnvironmentCube(envCube, float3(reflect(-vh, coatNH)), float(coatRough) * maxMip);
        half3 coatFresnel = surfaceFresnel(coatF0Vec, coatNoV);
        color = color * (1.0h - coatFresnel) + coatReflectedLight * coatViewFresnel + coatColor;
    }
    return max(color, half3(0.0h));
}
#endif
