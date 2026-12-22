#include <metal_stdlib>
#include "../Common/ShaderTypes.h"
#include "../Common/SceneFog.h"
#include "../Common/SceneLighting.h"
#include "../Common/SceneMaterials.h"
#include "../Common/SceneRain.h"

using namespace metal;

// MARK: - Vertex Output

struct VertexOut {
    float4 position [[position]];
    float3 color;
    float3 worldPosition;
};

struct ModelVertexIn {
    float3 position [[attribute(AttributeIndexPosition)]];
    float3 normal [[attribute(AttributeIndexNormal)]];
    float2 uv [[attribute(AttributeIndexUV)]];
};

struct ModelVertexOut {
    float4 position [[position]];
    float3 worldPosition;
    float3 normal;
    float2 uv;
    float3 viewDirection;
};

// MARK: - Vertex Shader

vertex VertexOut vertex_main(
    const device Vertex* vertices [[buffer(BufferIndexVertices)]],
    constant Uniforms& uniforms [[buffer(BufferIndexUniforms)]],
    uint id [[vertex_id]]
) {
    VertexOut out;
    float4 position = float4(vertices[id].position, 1.0);
    out.position = uniforms.projectionMatrix * uniforms.viewMatrix * uniforms.modelMatrix * position;
    out.color = vertices[id].color;
    out.worldPosition = (uniforms.modelMatrix * position).xyz;
    return out;
}

// MARK: - Fragment Shader

fragment half4 fragment_main(
    VertexOut in [[stage_in]],
    constant FogParameters& fog [[buffer(6)]]
) {
    return half4(applySceneFog(half3(in.color), in.worldPosition, fog), 1.0h);
}

// MARK: - Model Shaders

vertex ModelVertexOut vertex_model(
    ModelVertexIn in [[stage_in]],
    constant Uniforms& uniforms [[buffer(BufferIndexUniforms)]]
) {
    ModelVertexOut out;
    float4 position = float4(in.position, 1.0);
    float4 worldPosition = uniforms.modelMatrix * position;
    out.position = uniforms.projectionMatrix * uniforms.viewMatrix * worldPosition;
    out.worldPosition = worldPosition.xyz;
    float3x3 viewRotation(uniforms.viewMatrix[0].xyz,
                           uniforms.viewMatrix[1].xyz,
                           uniforms.viewMatrix[2].xyz);
    float3 eye = -(transpose(viewRotation) * uniforms.viewMatrix[3].xyz);
    out.viewDirection = eye - worldPosition.xyz;
    // SnapshotBuilder creates a rotation-only model matrix, so its linear part preserves normals.
    float3x3 modelRotation(uniforms.modelMatrix[0].xyz,
                          uniforms.modelMatrix[1].xyz,
                          uniforms.modelMatrix[2].xyz);
    out.normal = modelRotation * in.normal;
    out.uv = in.uv;
    return out;
}

inline half4 modelBaseColor(float2 uv, texture2d<half> texture, sampler sampling, constant ModelParams& params) {
    half4 color = half4(params.baseColorFactor);
    if (params.useBaseColorTexture != 0 && texture.get_width() > 0) {
        color *= texture.sample(sampling, uv);
    }
    return color;
}

// Use exactly the same filtered alpha and cut-off as the opaque color pass.
fragment void fragment_model_depth(
    ModelVertexOut in [[stage_in]],
    texture2d<half> baseColorTexture [[texture(0)]],
    sampler textureSampler [[sampler(0)]],
    constant ModelParams& params [[buffer(BufferIndexModelParams)]]
) {
    if (modelBaseColor(in.uv, baseColorTexture, textureSampler, params).a < 1.0h) {
        discard_fragment();
    }
}

template <bool AllowDiscard>
inline half4 shadeModelFragment(
    ModelVertexOut in,
    texture2d<half> baseColorTexture,
    texture2d<float> normalTexture,
    texture2d<half> roughnessTexture,
    texture2d<half> metallicTexture,
    texture2d<half> emissiveTexture,
    texturecube<half> envCube,
    sampler textureSampler,
    depth2d<float> moonDepth,
    depth2d<float> rainDepth,
    sampler moonComparison,
    constant float4x4& moonMatrix,
    constant float& sceneTime,
    constant ModelParams& params,
    constant FogParameters& fog,
    constant MoonParameters& moon,
    constant float4x4& rainMatrix,
    constant SceneLightingParameters& lighting,
    constant SceneEnvironmentParameters& env
) {
    float3 positionDX = dfdx(in.worldPosition);
    float3 positionDY = dfdy(in.worldPosition);
    float2 uvDX = dfdx(in.uv);
    float2 uvDY = dfdy(in.uv);

    half4 baseColor = modelBaseColor(in.uv, baseColorTexture, textureSampler, params);
    if (AllowDiscard) {
        if (baseColor.a < 0.01h) {
            discard_fragment();
        }
        // 0: legacy, 1: opaque fragments, 2: blended fragments.
        if ((params.alphaPass == 1 && baseColor.a < 1.0h) ||
            (params.alphaPass == 2 && baseColor.a >= 1.0h)) {
            discard_fragment();
        }
    }

    float3 baseNormal = (length(in.normal) > 0.0001) ? in.normal : cross(positionDX, positionDY);
    float3 geometricNormal = length(baseNormal) > 0.0001 ? normalize(baseNormal) : float3(0.0, 0.0, 1.0);
    half3 nh = half3(geometricNormal);
    if (params.useNormalTexture != 0 && normalTexture.get_width() > 0) {
        half3 sampledNormal = half3(normalTexture.sample(textureSampler, in.uv).xyz) * 2.0h - 1.0h;
        float determinant = uvDX.x * uvDY.y - uvDX.y * uvDY.x;
        if (abs(determinant) > 0.000001) {
            float3 tangent = (positionDX * uvDY.y - positionDY * uvDX.y) / determinant;
            float3 bitangent = (positionDY * uvDX.x - positionDX * uvDY.x) / determinant;
            half3 th = half3(tangent) - nh * dot(nh, half3(tangent));
            if (length(th) > 0.0001h) {
                th = normalize(th);
                half handedness = dot(cross(nh, th), half3(bitangent)) < 0.0h ? -1.0h : 1.0h;
                half3 bh = cross(nh, th) * handedness;
                half3 mappedNormal = th * sampledNormal.x + bh * sampledNormal.y + nh * sampledNormal.z;
                if (length(mappedNormal) > 0.0001h) {
                    nh = normalize(mappedNormal);
                }
            }
        }
    }
    float3 n = float3(nh);

    half roughness = clamp(half(params.roughnessFactor), 0.04h, 1.0h);
    if (params.useRoughnessTexture != 0 && roughnessTexture.get_width() > 0) {
        // ModelIO provides separate scalar maps, not a packed glTF ORM texture.
        roughness *= roughnessTexture.sample(textureSampler, in.uv).r;
    }
    roughness = clamp(roughness, 0.04h, 1.0h);

    half metallic = clamp(half(params.metallicFactor), 0.0h, 1.0h);
    if (params.useMetallicTexture != 0 && metallicTexture.get_width() > 0) {
        metallic *= metallicTexture.sample(textureSampler, in.uv).r;
    }
    metallic = clamp(metallic, 0.0h, 1.0h);

    half3 emissive = half3(params.emissiveFactor);
    if (params.useEmissiveTexture != 0 && emissiveTexture.get_width() > 0) {
        emissive *= emissiveTexture.sample(textureSampler, in.uv).rgb;
    }

    float viewDist = length(in.viewDirection);
    float3 viewDir = in.viewDirection / max(viewDist, 0.0001);
    float skyExposure = rainSkyVisibility(in.worldPosition, geometricNormal, rainMatrix, rainDepth, moonComparison);
    float upFacing = smoothstep(-0.10, 0.68, geometricNormal.y);
    float sideFacing = smoothstep(0.92, 0.25, abs(geometricNormal.y));

    float2 topRipples = float2(0.0);
    float topRippleMask = skyExposure * upFacing * env.stoneExtraParams.w;
    if (topRippleMask > 0.005 && viewDist < 12.0) {
        topRipples = rainRippleLayer(in.worldPosition.xz * env.modelRainScales.x, sceneTime, 2048.0, 3.0, 0.025, 0.0032, 0.0)
                   + rainRippleLayer(in.worldPosition.xz * env.modelRainScales.y + float2(5.1, 2.7), sceneTime, 2560.0, 11.0, 0.025, 0.0032, 0.0) * 0.8;
    }

    // Gravity-aligned world-space droplets running down exposed sides of the model.
    float dripTrail = 0.0;
    float2 dripSlope = float2(0.0);
    float dripSlopeY = 0.0;
    if (sideFacing > 0.005 && viewDist < 12.0) {
        float3 dripXY = rainDripProjection(in.worldPosition.xy, sceneTime, 17.0);
        float3 dripZY = rainDripProjection(in.worldPosition.zy, sceneTime, 31.0);
        float2 sideWeights = abs(geometricNormal.zx) + 0.001;
        sideWeights /= (sideWeights.x + sideWeights.y);
        dripTrail = (dripXY.z * sideWeights.x + dripZY.z * sideWeights.y) * sideFacing * mix(0.25, 1.0, skyExposure);
        dripSlope = float2(dripXY.x * sideWeights.x, dripZY.x * sideWeights.y);
        dripSlopeY = dripXY.y * sideWeights.x + dripZY.y * sideWeights.y;
    }

    half wetness = saturate(half(skyExposure * mix(0.22, 0.65, upFacing) + dripTrail * 0.68 + 0.14));
    half wetPorosity = (1.0h - metallic) * wetness;
    baseColor.rgb *= mix(1.0h, half(env.modelRainParams1.x), wetPorosity * 0.65h);

    half3 rainNormalH = nh;
    rainNormalH.x += half(topRipples.x * topRippleMask + dripSlope.x * sideFacing * env.modelRainParams1.w);
    rainNormalH.y += half(dripSlopeY * sideFacing * (env.modelRainParams1.w * 0.78));
    rainNormalH.z += half(topRipples.y * topRippleMask + dripSlope.y * sideFacing * env.modelRainParams1.w);
    float3 rainNormal = length(rainNormalH) > 0.0001h ? float3(normalize(rainNormalH)) : n;

    half effectiveRoughness = mix(roughness, half(env.modelRainParams1.y), wetness * half(env.modelRainParams1.z));
    half visibility = moonShadow(in.worldPosition, geometricNormal, moon.direction.xyz, in.position.xy, moonMatrix, moonDepth, moonComparison, lighting);
    SurfaceMaterial material = {clamp(baseColor.rgb, 0.0h, 1.0h), effectiveRoughness, metallic, 0.04h};

    // Subtle rain water film & glistening droplets over the model surface (shared normal).
    half coatF0 = mix(half(env.modelRainParams2.x), half(env.modelRainParams2.y), wetness) * (1.0h - metallic * 0.75h);
    half coatRoughness = mix(half(env.modelRainParams2.z), half(env.modelRainParams2.w), saturate(wetness * 0.65h + half(dripTrail * 0.65)));
    half3 color = shadeSurfaceWithCoat(material, coatF0, coatRoughness,
                                       in.worldPosition, rainNormal, rainNormal, viewDir, true,
                                       visibility, envCube, moon, lighting);

    color += emissive;
    // Preserve linear HDR lighting and emission for bloom and the final tone mapping pass.
    return half4(applySceneFogWithView(color, in.worldPosition.y, viewDir, viewDist, fog, moon.direction.xyz, lighting), AllowDiscard ? baseColor.a : 1.0h);
}

// No discard_fragment(): keeps Apple Silicon TBDR Hidden Surface Removal active for opaque submeshes.
fragment half4 fragment_model_opaque(
    ModelVertexOut in [[stage_in]],
    texture2d<half> baseColorTexture [[texture(0)]],
    texture2d<float> normalTexture [[texture(1)]],
    texture2d<half> roughnessTexture [[texture(2)]],
    texture2d<half> metallicTexture [[texture(3)]],
    texture2d<half> emissiveTexture [[texture(4)]],
    texturecube<half> envCube [[texture(6)]],
    sampler textureSampler [[sampler(0)]],
    depth2d<float> moonDepth [[texture(5)]],
    depth2d<float> rainDepth [[texture(8)]],
    sampler moonComparison [[sampler(1)]],
    constant float4x4& moonMatrix [[buffer(4)]],
    constant float& sceneTime [[buffer(5)]],
    constant ModelParams& params [[buffer(BufferIndexModelParams)]],
    constant FogParameters& fog [[buffer(6)]],
    constant MoonParameters& moon [[buffer(7)]],
    constant float4x4& rainMatrix [[buffer(8)]],
    constant SceneLightingParameters& lighting [[buffer(9)]],
    constant SceneEnvironmentParameters& env [[buffer(10)]]
) {
    return shadeModelFragment<false>(
        in, baseColorTexture, normalTexture, roughnessTexture, metallicTexture, emissiveTexture,
        envCube, textureSampler, moonDepth, rainDepth, moonComparison,
        moonMatrix, sceneTime, params, fog, moon, rainMatrix, lighting, env
    );
}

fragment half4 fragment_model(
    ModelVertexOut in [[stage_in]],
    texture2d<half> baseColorTexture [[texture(0)]],
    texture2d<float> normalTexture [[texture(1)]],
    texture2d<half> roughnessTexture [[texture(2)]],
    texture2d<half> metallicTexture [[texture(3)]],
    texture2d<half> emissiveTexture [[texture(4)]],
    texturecube<half> envCube [[texture(6)]],
    sampler textureSampler [[sampler(0)]],
    depth2d<float> moonDepth [[texture(5)]],
    depth2d<float> rainDepth [[texture(8)]],
    sampler moonComparison [[sampler(1)]],
    constant float4x4& moonMatrix [[buffer(4)]],
    constant float& sceneTime [[buffer(5)]],
    constant ModelParams& params [[buffer(BufferIndexModelParams)]],
    constant FogParameters& fog [[buffer(6)]],
    constant MoonParameters& moon [[buffer(7)]],
    constant float4x4& rainMatrix [[buffer(8)]],
    constant SceneLightingParameters& lighting [[buffer(9)]],
    constant SceneEnvironmentParameters& env [[buffer(10)]]
) {
    return shadeModelFragment<true>(
        in, baseColorTexture, normalTexture, roughnessTexture, metallicTexture, emissiveTexture,
        envCube, textureSampler, moonDepth, rainDepth, moonComparison,
        moonMatrix, sceneTime, params, fog, moon, rainMatrix, lighting, env
    );
}
