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

fragment float4 fragment_gothic_sky(SkyOutput in [[stage_in]], texture2d<float> panorama [[texture(0)]], texture2d<float> moonAtlas [[texture(7)]], sampler sampling [[sampler(0)]], constant FogParameters& fog [[buffer(6)]], constant MoonParameters& moon [[buffer(7)]], constant SceneLightingParameters& lighting [[buffer(9)]]) {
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
    float3 color = sampleCylindricalPanorama(panorama, direction, uv, mip, 2.0);
    color = composeSceneMoon(color, moonAtlas, direction, 0.0, moon);
    return float4(fogSkyColor(color, fog.cameraPosition.xyz, direction, fog, moon.direction.xyz, lighting), 1);
}

inline float stoneHash21(float2 p) {
    return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453123);
}

inline float stoneValueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = stoneHash21(i);
    float b = stoneHash21(i + float2(1.0, 0.0));
    float c = stoneHash21(i + float2(0.0, 1.0));
    float d = stoneHash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

inline float stoneFbm(float2 p) {
    float value = stoneValueNoise(p) * 0.65;
    value += stoneValueNoise(p * 2.13 + float2(17.3, 9.1)) * 0.35;
    return value;
}

inline float3 perturbStoneNormal(float3 n, float3 worldPos, float2 stoneUV, float3 baseSample,
                                 texture2d<float> stone, sampler sampling, float strength) {
    float3 posDX = dfdx(worldPos);
    float3 posDY = dfdy(worldPos);
    float2 uvDX = dfdx(stoneUV);
    float2 uvDY = dfdy(stoneUV);
    float det = uvDX.x * uvDY.y - uvDX.y * uvDY.x;
    if (abs(det) <= 0.000001) return n;

    float3 luma = float3(0.299, 0.587, 0.114);
    float h0 = dot(baseSample, luma);
    float hx = dot(stone.sample(sampling, stoneUV + float2(0.004, 0.0)).rgb, luma);
    float hy = dot(stone.sample(sampling, stoneUV + float2(0.0, 0.004)).rgb, luma);
    float2 grad = float2(h0 - hx, h0 - hy) * (strength / 0.004);

    float3 tangent = (posDX * uvDY.y - posDY * uvDX.y) / det;
    float3 bitangent = (posDY * uvDX.x - posDX * uvDY.x) / det;
    tangent -= n * dot(n, tangent);
    if (length(tangent) <= 0.0001) return n;
    tangent = normalize(tangent);
    float handedness = dot(cross(n, tangent), bitangent) < 0.0 ? -1.0 : 1.0;
    bitangent = cross(n, tangent) * handedness;
    float3 bumped = n + (tangent * grad.x + bitangent * grad.y);
    return length(bumped) > 0.0001 ? normalize(bumped) : n;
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

fragment float4 fragment_stone(StoneOutput in [[stage_in]], texture2d<float> stone [[texture(0)]], sampler sampling [[sampler(0)]],
    texture2d<float> sky [[texture(6)]],
    texture2d<float> moonAtlas [[texture(7)]],
    depth2d<float> moonDepth [[texture(5)]], depth2d<float> rainDepth [[texture(8)]], sampler moonComparison [[sampler(1)]],
    constant float4x4& moonMatrix [[buffer(4)]], constant float& sceneTime [[buffer(5)]],
    constant FogParameters& fog [[buffer(6)]], constant MoonParameters& moon [[buffer(7)]],
    constant float4x4& rainMatrix [[buffer(8)]], constant SceneLightingParameters& lighting [[buffer(9)]],
    constant SceneEnvironmentParameters& env [[buffer(10)]]) {
    float3 n = normalize(in.normal);
    float3 view = normalize(in.viewDirection);
    float2 uv = abs(n.y) > 0.5 ? in.world.xz : float2(in.world.x + in.world.z, in.world.y);
    float2 stoneUV = uv * env.stoneScaleAndBlend.x;
    float3 stoneSample = stone.sample(sampling, stoneUV).rgb;
    bool isStoneMaterial = in.tint.r >= 0.0 && in.tint.r <= 1.0;
    bool isHorizontalStone = isStoneMaterial && n.y > 0.5;
    float pedMinY = env.pedestalGeometry.z - 0.015;
    float pedMaxY = env.pedestalGeometry.w + 0.03;
    float pedLimitRadius = env.pedestalGeometry.x + 0.02;
    bool pedestal = in.world.y > pedMinY && in.world.y < pedMaxY
        && length(in.world.xz) < pedLimitRadius && n.y > 0.5 && in.tint.b > 0.3;

    if (abs(n.y) > 0.5 && !pedestal && isStoneMaterial) {
        float2 macroUV = float2(uv.x * 0.8 - uv.y * 0.6, uv.x * 0.6 + uv.y * 0.8) * env.stoneScaleAndBlend.y;
        float3 macroSample = stone.sample(sampling, macroUV).rgb;
        float blend = stoneValueNoise(in.world.xz * env.stoneScaleAndBlend.z);
        stoneSample = mix(stoneSample, macroSample, blend * env.stoneScaleAndBlend.w);
    }

    float3 albedo = stoneSample * in.tint * env.stoneExtraParams.z;
    if (in.tint.r < 0) albedo = float3(-in.tint.r, in.tint.g, in.tint.b);

    float puddleNoise = pedestal
        ? smoothstep(env.puddleNoiseAndFloor.y, env.puddleNoiseAndFloor.z, stoneFbm(in.world.xz * env.puddleNoiseAndFloor.x))
        : smoothstep(env.floorPuddleAndCoatF0.x, env.floorPuddleAndCoatF0.y, stoneFbm(in.world.xz * env.puddleNoiseAndFloor.w + float2(3.1, 7.4)));
    float wetness = isHorizontalStone
        ? (pedestal ? mix(env.wetnessRanges.x, env.wetnessRanges.y, puddleNoise) : mix(env.wetnessRanges.z, env.wetnessRanges.w, puddleNoise))
        : 0.0;
    if (isHorizontalStone) {
        albedo *= mix(env.stoneSurfaceParams.x, env.stoneSurfaceParams.y, wetness);
    } else if (isStoneMaterial) {
        // Damp vertical stone darkened slightly by night rain.
        albedo *= env.stoneBumpAndDarken.w;
    }

    float3 flatNormal = n;
    if (isStoneMaterial) {
        float bumpStrength = isHorizontalStone ? mix(env.stoneBumpAndDarken.x, env.stoneBumpAndDarken.y, wetness) : env.stoneBumpAndDarken.z;
        n = perturbStoneNormal(n, in.world, stoneUV, stoneSample, stone, sampling, bumpStrength);
    }

    float stoneRoughness = isHorizontalStone
        ? mix(env.stoneSurfaceParams.z, env.stoneSurfaceParams.w, wetness)
        : (isStoneMaterial ? env.stoneExtraParams.x : env.stoneExtraParams.y);
    SurfaceMaterial stoneMaterial = {clamp(albedo, 0.0, 1.0), stoneRoughness, 0.0, 0.04};
    float visibility = moonShadow(in.world, flatNormal, moon.direction.xyz, in.position.xy, moonMatrix, moonDepth, moonComparison, lighting);
    float3 color = shadeSurface(stoneMaterial, in.world, n, view, visibility, sceneTime, sky, moonAtlas, fog, moon, lighting);
    if (isHorizontalStone) {
        float viewDistance = length(in.viewDirection);
        float skyExposure = rainSkyVisibility(in.world, flatNormal, rainMatrix, rainDepth, moonComparison);
        float rippleFade = (1.0 - smoothstep(env.coatRoughAndRippleFade.z, env.coatRoughAndRippleFade.w, viewDistance))
            * mix(0.45, 1.0, wetness) * skyExposure * env.stoneExtraParams.w;
        float3 waterNormal = rainRipplesNormal(
            mix(n, flatNormal, smoothstep(0.3, 0.8, wetness)),
            in.world.xz,
            sceneTime,
            rippleFade,
            env.modelRainScales.z,
            env.modelRainScales.w
        );
        // Rain-wet puddles reflect moon and warm lantern highlights with live drop ripples.
        float coatF0 = mix(env.floorPuddleAndCoatF0.z, env.floorPuddleAndCoatF0.w, wetness);
        float coatRoughness = mix(env.coatRoughAndRippleFade.x, env.coatRoughAndRippleFade.y, wetness);
        SurfaceMaterial waterCoat = {float3(0), coatRoughness, 0.0, coatF0};
        float3 coatFresnel = surfaceFresnel(float3(coatF0), max(dot(waterNormal, view), 0.0));
        color *= 1.0 - coatFresnel;
        color += shadeSurface(waterCoat, in.world, waterNormal, view, visibility, sceneTime, sky, moonAtlas, fog, moon, lighting);
    }
    if (in.tint.r > 1) color = in.tint * lanternFlicker(sceneTime, in.world.x, lighting);
    color = applySceneFog(color, in.world, fog, moon.direction.xyz, lighting);
    return float4(color,1);
}
