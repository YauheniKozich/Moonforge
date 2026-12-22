#include <metal_stdlib>
#include "../Common/ShaderTypes.h"
#include "../Common/SceneFog.h"
#include "../Common/SceneLighting.h"
#include "../Common/SceneMaterials.h"
#include "../Common/SceneRain.h"
using namespace metal;

struct SkyOutput { float4 position [[position]]; float3 direction; };
vertex SkyOutput vertex_gothic_sky(uint id [[vertex_id]], constant float4x4& inverse [[buffer(2)]]) {
    float2 points[3] = {float2(-1,-1), float2(3,-1), float2(-1,3)};
    float2 p = points[id];
    float4 nearPoint = inverse * float4(p, 0, 1);
    float4 farPoint = inverse * float4(p, 1, 1);
    SkyOutput out;
    out.position = float4(p, 1, 1);
    out.direction = farPoint.xyz / farPoint.w - nearPoint.xyz / nearPoint.w;
    return out;
}

fragment half4 fragment_gothic_sky(SkyOutput in [[stage_in]], texture2d<half> panorama [[texture(0)]], texture2d<half> moonAtlas [[texture(7)]], sampler sampling [[sampler(0)]], constant FogParameters& fog [[buffer(6)]], constant MoonParameters& moon [[buffer(7)]], constant SceneLightingParameters& lighting [[buffer(9)]]) {
    float3 direction = normalize(in.direction);
    float2 uv = gothicPanoramaUV(direction, moon);
    // Unwrap longitude derivatives so the atan2 branch cut does not select a coarse mip.
    float2 uvDX = dfdx(uv);
    float2 uvDY = dfdy(uv);
    uvDX.x -= round(uvDX.x);
    uvDY.x -= round(uvDY.x);
    float2 size = float2(panorama.get_width(), panorama.get_height());
    float footprint = max(length(uvDX * size), length(uvDY * size));
    float mip = log2(max(footprint, 1.0));
    half3 color = sampleCylindricalPanorama(panorama, direction, uv, mip, 2.0);
    color = composeSceneMoon(color, moonAtlas, direction, 0.0, moon);
    return half4(fogSkyColor(color, fog.cameraPosition.xyz, direction, fog, moon.direction.xyz, lighting), 1.0h);
}

kernel void generate_stone_noise(texture2d<half, access::write> noise [[texture(0)]],
                                 uint2 id [[thread_position_in_grid]]) {
    float2 p = float2(id) - float(noise.get_width()) * 0.5;
    float value = fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453123);
    noise.write(half4(half(value)), id);
}

kernel void bake_environment_cubemap(texturecube<half, access::write> envCube [[texture(0)]],
                                     texture2d<half> panorama [[texture(1)]],
                                     texture2d<half> moonAtlas [[texture(2)]],
                                     constant FogParameters& fog [[buffer(6)]],
                                     constant MoonParameters& moon [[buffer(7)]],
                                     constant SceneLightingParameters& lighting [[buffer(9)]],
                                     uint3 id [[thread_position_in_grid]]) {
    uint size = envCube.get_width();
    if (id.x >= size || id.y >= size || id.z >= 6) return;
    float invSize = 1.0 / float(size);
    float u = (float(id.x) + 0.5) * invSize * 2.0 - 1.0;
    float v = (float(id.y) + 0.5) * invSize * 2.0 - 1.0;
    float3 dir;
    switch (id.z) {
        case 0: dir = float3( 1.0, -v, -u); break;
        case 1: dir = float3(-1.0, -v,  u); break;
        case 2: dir = float3( u,  1.0,  v); break;
        case 3: dir = float3( u, -1.0, -v); break;
        case 4: dir = float3( u, -v,  1.0); break;
        default: dir = float3(-u, -v, -1.0); break;
    }
    dir = normalize(dir);
    half3 color = sampleSceneEnvironment(panorama, moonAtlas, dir, 0.0, 8.0, float3(0.0), fog, moon, lighting);
    envCube.write(half4(color, 1.0h), id.xy, id.z);
}

inline float stoneValueNoise(texture2d<half> noise, float2 p) {
    constexpr sampler linear(coord::pixel, address::clamp_to_edge, filter::linear);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    // Keep the original cubic weights and let bilinear filtering mix the four lattice values.
    float2 pixel = floor(p) + u + (float(noise.get_width()) * 0.5 + 0.5);
    return float(noise.sample(linear, pixel, level(0)).r);
}

inline float stoneFbm(texture2d<half> noise, float2 p) {
    float value = stoneValueNoise(noise, p) * 0.65;
    value += stoneValueNoise(noise, p * 2.13 + float2(17.3, 9.1)) * 0.35;
    return value;
}

inline float3 perturbStoneFloorNormal(float2 stoneUV, half3 baseSample,
                                      texture2d<half> stone, sampler sampling, float strength) {
    half3 luma = half3(0.299h, 0.587h, 0.114h);
    half h0 = dot(baseSample, luma);
    half hx = dot(stone.sample(sampling, stoneUV + float2(0.004, 0.0)).rgb, luma);
    half hy = dot(stone.sample(sampling, stoneUV + float2(0.0, 0.004)).rgb, luma);
    half2 grad = half2(h0 - hx, h0 - hy) * half(strength / 0.004);
    return float3(normalize(half3(grad.x, 1.0h, grad.y)));
}

inline float3 perturbStoneNormal(float3 n, float3 worldPos, float2 stoneUV, half3 baseSample,
                                 texture2d<half> stone, sampler sampling, float strength) {
    float3 posDX = dfdx(worldPos);
    float3 posDY = dfdy(worldPos);
    float2 uvDX = dfdx(stoneUV);
    float2 uvDY = dfdy(stoneUV);
    float det = uvDX.x * uvDY.y - uvDX.y * uvDY.x;
    if (abs(det) <= 0.000001) return n;

    half3 luma = half3(0.299h, 0.587h, 0.114h);
    half h0 = dot(baseSample, luma);
    half hx = dot(stone.sample(sampling, stoneUV + float2(0.004, 0.0)).rgb, luma);
    half hy = dot(stone.sample(sampling, stoneUV + float2(0.0, 0.004)).rgb, luma);
    half2 grad = half2(h0 - hx, h0 - hy) * half(strength / 0.004);

    float3 tangent = (posDX * uvDY.y - posDY * uvDX.y) / det;
    float3 bitangent = (posDY * uvDX.x - posDX * uvDY.x) / det;
    half3 nh = half3(n);
    half3 th = half3(tangent) - nh * dot(nh, half3(tangent));
    if (length(th) <= 0.0001h) return n;
    th = normalize(th);
    half handedness = dot(cross(nh, th), half3(bitangent)) < 0.0h ? -1.0h : 1.0h;
    half3 bh = cross(nh, th) * handedness;
    half3 bumped = nh + (th * grad.x + bh * grad.y);
    return length(bumped) > 0.0001h ? float3(normalize(bumped)) : n;
}

struct StoneInput { float3 position [[attribute(0)]]; float3 normal [[attribute(1)]]; float3 tint [[attribute(2)]]; };
struct StoneOutput { float4 position [[position]]; float3 world; float3 normal; float3 tint; float3 viewDirection; };
vertex StoneOutput vertex_stone(StoneInput in [[stage_in]], constant Uniforms& uniforms [[buffer(2)]]) {
    StoneOutput out;
    float4 view = uniforms.viewMatrix * float4(in.position, 1);
    out.position = uniforms.projectionMatrix * view;
    out.world = in.position;
    out.normal = in.normal;
    out.tint = in.tint;
    float3x3 rotation(uniforms.viewMatrix[0].xyz,uniforms.viewMatrix[1].xyz,uniforms.viewMatrix[2].xyz);
    float3 eye = -(transpose(rotation) * uniforms.viewMatrix[3].xyz);
    out.viewDirection = eye - in.position;
    return out;
}

fragment half4 fragment_stone_wall(StoneOutput in [[stage_in]], texture2d<half> stone [[texture(0)]], sampler sampling [[sampler(0)]],
    texturecube<half> envCube [[texture(6)]],
    depth2d<float> moonDepth [[texture(5)]], sampler moonComparison [[sampler(1)]],
    constant float4x4& moonMatrix [[buffer(4)]], constant float& sceneTime [[buffer(5)]],
    constant FogParameters& fog [[buffer(6)]], constant MoonParameters& moon [[buffer(7)]],
    constant SceneLightingParameters& lighting [[buffer(9)]],
    constant SceneEnvironmentParameters& env [[buffer(10)]]) {
    if (in.tint.r > 1.0) {
        half3 lanternColor = half3(in.tint * lanternFlicker(sceneTime, in.world.x, lighting));
        return half4(applySceneFog(lanternColor, in.world, fog, moon.direction.xyz, lighting), 1.0h);
    }

    float3 n = normalize(in.normal);
    float viewDist = length(in.viewDirection);
    float3 view = in.viewDirection / max(viewDist, 0.0001);
    float2 stoneUV = float2(in.world.x + in.world.z, in.world.y) * env.stoneScaleAndBlend.x;
    half3 stoneSampleH = stone.sample(sampling, stoneUV).rgb;
    bool isStoneMaterial = in.tint.r >= 0.0;

    half3 albedo = stoneSampleH * half3(in.tint) * half(env.stoneExtraParams.z);
    if (in.tint.r < 0) albedo = half3(-in.tint.r, in.tint.g, in.tint.b);

    float3 flatNormal = n;
    if (isStoneMaterial) {
        // Damp vertical stone darkened slightly by night rain.
        albedo *= half(env.stoneBumpAndDarken.w);
        n = perturbStoneNormal(n, in.world, stoneUV, stoneSampleH, stone, sampling, env.stoneBumpAndDarken.z);
    }

    half stoneRoughness = half(isStoneMaterial ? env.stoneExtraParams.x : env.stoneExtraParams.y);
    SurfaceMaterial stoneMaterial = {clamp(albedo, 0.0h, 1.0h), stoneRoughness, 0.0h, 0.04h};
    half visibility = moonShadow(in.world, flatNormal, moon.direction.xyz, in.position.xy, moonMatrix, moonDepth, moonComparison, lighting);

    half3 color = shadeSurfaceWithCoat(stoneMaterial, 0.0h, 1.0h,
                                       in.world, n, n, view, true,
                                       visibility, envCube, moon, lighting);
    color = applySceneFogWithView(color, in.world.y, view, viewDist, fog, moon.direction.xyz, lighting);
    return half4(color, 1.0h);
}

fragment half4 fragment_stone_floor(StoneOutput in [[stage_in]], texture2d<half> stone [[texture(0)]], sampler sampling [[sampler(0)]],
    texture2d<half> noise [[texture(1)]],
    texturecube<half> envCube [[texture(6)]],
    depth2d<float> moonDepth [[texture(5)]], depth2d<float> rainDepth [[texture(8)]], sampler moonComparison [[sampler(1)]],
    constant float4x4& moonMatrix [[buffer(4)]], constant float& sceneTime [[buffer(5)]],
    constant FogParameters& fog [[buffer(6)]], constant MoonParameters& moon [[buffer(7)]],
    constant float4x4& rainMatrix [[buffer(8)]], constant SceneLightingParameters& lighting [[buffer(9)]],
    constant SceneEnvironmentParameters& env [[buffer(10)]]) {
    float3 n = normalize(in.normal);
    float viewDist = length(in.viewDirection);
    float3 view = in.viewDirection / max(viewDist, 0.0001);
    float2 uv = in.world.xz;
    float2 stoneUV = uv * env.stoneScaleAndBlend.x;
    half3 stoneSampleH = stone.sample(sampling, stoneUV).rgb;

    float pedMinY = env.pedestalGeometry.z - 0.015;
    float pedMaxY = env.pedestalGeometry.w + 0.03;
    float pedLimitRadius = env.pedestalGeometry.x + 0.02;
    bool pedestal = in.tint.b > 0.3 && in.world.y > pedMinY && in.world.y < pedMaxY
        && dot(in.world.xz, in.world.xz) < pedLimitRadius * pedLimitRadius;

    if (!pedestal) {
        float2 macroUV = float2(uv.x * 0.8 - uv.y * 0.6, uv.x * 0.6 + uv.y * 0.8) * env.stoneScaleAndBlend.y;
        half3 macroSample = stone.sample(sampling, macroUV).rgb;
        half blend = half(stoneValueNoise(noise, in.world.xz * env.stoneScaleAndBlend.z) * env.stoneScaleAndBlend.w);
        stoneSampleH = mix(stoneSampleH, macroSample, blend);
    }

    half3 albedo = stoneSampleH * half3(in.tint) * half(env.stoneExtraParams.z);

    float puddleNoise = pedestal
        ? smoothstep(env.puddleNoiseAndFloor.y, env.puddleNoiseAndFloor.z, stoneFbm(noise, in.world.xz * env.puddleNoiseAndFloor.x))
        : smoothstep(env.floorPuddleAndCoatF0.x, env.floorPuddleAndCoatF0.y, stoneFbm(noise, in.world.xz * env.puddleNoiseAndFloor.w + float2(3.1, 7.4)));
    float wetness = pedestal
        ? mix(env.wetnessRanges.x, env.wetnessRanges.y, puddleNoise)
        : mix(env.wetnessRanges.z, env.wetnessRanges.w, puddleNoise);
    albedo *= half(mix(env.stoneSurfaceParams.x, env.stoneSurfaceParams.y, wetness));

    // Soft contact AO under the model's feet on the pedestal.
    if (pedestal) {
        float footAO = mix(0.65, 1.0, smoothstep(0.06, 0.45, length(in.world.xz)));
        albedo *= half(footAO);
    }

    float3 flatNormal = n;
    float bumpStrength = mix(env.stoneBumpAndDarken.x, env.stoneBumpAndDarken.y, wetness);
    n = perturbStoneFloorNormal(stoneUV, stoneSampleH, stone, sampling, bumpStrength);

    half stoneRoughness = half(mix(env.stoneSurfaceParams.z, env.stoneSurfaceParams.w, wetness));
    SurfaceMaterial stoneMaterial = {clamp(albedo, 0.0h, 1.0h), stoneRoughness, 0.0h, 0.04h};
    half visibility = moonShadow(in.world, flatNormal, moon.direction.xyz, in.position.xy, moonMatrix, moonDepth, moonComparison, lighting);

    float3 waterNormal = n;
    float distFade = 1.0 - smoothstep(env.coatRoughAndRippleFade.z, env.coatRoughAndRippleFade.w, viewDist);
    float maxRippleFade = distFade * mix(0.45, 1.0, wetness) * env.stoneExtraParams.w;
    if (maxRippleFade > 0.005) {
        float skyExposure = rainSkyVisibility(in.world, flatNormal, rainMatrix, rainDepth, moonComparison);
        float rippleFade = maxRippleFade * skyExposure;
        if (rippleFade > 0.005) {
            waterNormal = rainRipplesNormal(
                mix(n, flatNormal, smoothstep(0.3, 0.8, wetness)),
                in.world.xz,
                sceneTime,
                distFade,
                rippleFade,
                env.modelRainScales.z,
                env.modelRainScales.w
            );
        }
    }
    // Rain-wet puddles reflect moon and warm lantern highlights with live drop ripples.
    half coatF0 = half(mix(env.floorPuddleAndCoatF0.z, env.floorPuddleAndCoatF0.w, wetness));
    half coatRoughness = half(mix(env.coatRoughAndRippleFade.x, env.coatRoughAndRippleFade.y, wetness));

    half3 color = shadeSurfaceWithCoat(stoneMaterial, coatF0, coatRoughness,
                                       in.world, n, waterNormal, view, false,
                                       visibility, envCube, moon, lighting);

    // Subtle reflected silhouette of the model in nearby pedestal puddles.
    if (pedestal && puddleNoise > 0.08) {
        float3 refl = reflect(-view, waterNormal);
        if (refl.y > 0.04) {
            float horizSq = max(dot(refl.xz, refl.xz), 1e-4);
            float tRay = -dot(in.world.xz, refl.xz) / horizSq;
            if (tRay > 0.0 && tRay < 2.2) {
                float3 hit = in.world + refl * tRay;
                float radial = length(hit.xz);
                float heightMask = smoothstep(-1.02, -0.82, hit.y) * (1.0 - smoothstep(0.35, 0.80, hit.y));
                float silhouette = (1.0 - smoothstep(0.18, 0.44, radial)) * heightMask;
                half reflMask = half(silhouette * puddleNoise * 0.55);
                color = mix(color, color * half3(0.45h, 0.35h, 0.38h) + half3(0.06h, 0.01h, 0.012h), reflMask);
            }
        }
    }

    color = applySceneFogWithView(color, in.world.y, view, viewDist, fog, moon.direction.xyz, lighting);
    return half4(color, 1.0h);
}
