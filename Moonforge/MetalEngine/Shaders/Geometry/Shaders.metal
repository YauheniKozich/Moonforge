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

fragment float4 fragment_main(
    VertexOut in [[stage_in]],
    constant FogParameters& fog [[buffer(6)]]
) {
    return float4(applySceneFog(in.color, in.worldPosition, fog), 1.0);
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

fragment float4 fragment_model(
    ModelVertexOut in [[stage_in]],
    texture2d<float> baseColorTexture [[texture(0)]],
    texture2d<float> normalTexture [[texture(1)]],
    texture2d<float> roughnessTexture [[texture(2)]],
    texture2d<float> metallicTexture [[texture(3)]],
    texture2d<float> emissiveTexture [[texture(4)]],
    texture2d<float> sky [[texture(6)]],
    texture2d<float> moonAtlas [[texture(7)]],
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
    float3 positionDX = dfdx(in.worldPosition);
    float3 positionDY = dfdy(in.worldPosition);
    float2 uvDX = dfdx(in.uv);
    float2 uvDY = dfdy(in.uv);
    float3 baseNormal = (length(in.normal) > 0.0001) ? in.normal : cross(positionDX, positionDY);
    float3 geometricNormal = length(baseNormal) > 0.0001 ? normalize(baseNormal) : float3(0.0, 0.0, 1.0);
    float3 n = geometricNormal;
    if (params.useNormalTexture != 0 && normalTexture.get_width() > 0) {
        float3 sampledNormal = normalTexture.sample(textureSampler, in.uv).xyz * 2.0 - 1.0;
        float determinant = uvDX.x * uvDY.y - uvDX.y * uvDY.x;
        if (abs(determinant) > 0.000001) {
            float3 tangent = (positionDX * uvDY.y - positionDY * uvDX.y) / determinant;
            float3 bitangent = (positionDY * uvDX.x - positionDX * uvDY.x) / determinant;
            tangent -= n * dot(n, tangent);
            if (length(tangent) > 0.0001) {
                tangent = normalize(tangent);
                float handedness = dot(cross(n, tangent), bitangent) < 0.0 ? -1.0 : 1.0;
                bitangent = cross(n, tangent) * handedness;
                float3 mappedNormal = float3x3(tangent, bitangent, n) * sampledNormal;
                if (length(mappedNormal) > 0.0001) {
                    n = normalize(mappedNormal);
                }
            }
        }
    }

    float4 baseColor = params.baseColorFactor;
    if (params.useBaseColorTexture != 0 && baseColorTexture.get_width() > 0) {
        baseColor *= baseColorTexture.sample(textureSampler, in.uv);
    }
    if (baseColor.a < 0.01) {
        discard_fragment();
    }
    // 0: legacy, 1: opaque fragments, 2: blended fragments.
    if ((params.alphaPass == 1 && baseColor.a < 1.0) ||
        (params.alphaPass == 2 && baseColor.a >= 1.0)) {
        discard_fragment();
    }

    float roughness = clamp(params.roughnessFactor, 0.04, 1.0);
    if (params.useRoughnessTexture != 0 && roughnessTexture.get_width() > 0) {
        // ModelIO provides separate scalar maps, not a packed glTF ORM texture.
        roughness *= roughnessTexture.sample(textureSampler, in.uv).r;
    }
    roughness = clamp(roughness, 0.04, 1.0);

    float metallic = clamp(params.metallicFactor, 0.0, 1.0);
    if (params.useMetallicTexture != 0 && metallicTexture.get_width() > 0) {
        metallic *= metallicTexture.sample(textureSampler, in.uv).r;
    }
    metallic = clamp(metallic, 0.0, 1.0);

    float3 emissive = params.emissiveFactor;
    if (params.useEmissiveTexture != 0 && emissiveTexture.get_width() > 0) {
        emissive *= emissiveTexture.sample(textureSampler, in.uv).rgb;
    }

    float skyExposure = rainSkyVisibility(in.worldPosition, geometricNormal, rainMatrix, rainDepth, moonComparison);
    float upFacing = smoothstep(-0.10, 0.68, geometricNormal.y);
    float sideFacing = smoothstep(0.92, 0.25, abs(geometricNormal.y));

    float2 topRipples = rainRippleLayer(in.worldPosition.xz * env.modelRainScales.x, sceneTime, 2048.0, 3.0, 0.025, 0.0032, false)
                      + rainRippleLayer(in.worldPosition.xz * env.modelRainScales.y + float2(5.1, 2.7), sceneTime, 2560.0, 11.0, 0.025, 0.0032, false) * 0.8;
    float topRippleMask = skyExposure * upFacing * env.stoneExtraParams.w;

    // Gravity-aligned world-space droplets running down exposed sides of the model.
    float3 dripXY = rainDripProjection(in.worldPosition.xy, sceneTime, 17.0);
    float3 dripZY = rainDripProjection(in.worldPosition.zy, sceneTime, 31.0);
    float2 sideWeights = abs(geometricNormal.zx) + 0.001;
    sideWeights /= (sideWeights.x + sideWeights.y);
    float dripTrail = (dripXY.z * sideWeights.x + dripZY.z * sideWeights.y) * sideFacing * mix(0.25, 1.0, skyExposure);
    float2 dripSlope = float2(dripXY.x * sideWeights.x, dripZY.x * sideWeights.y);
    float dripSlopeY = dripXY.y * sideWeights.x + dripZY.y * sideWeights.y;

    float wetness = saturate(skyExposure * mix(0.22, 0.65, upFacing) + dripTrail * 0.68 + 0.14);
    float wetPorosity = (1.0 - metallic) * wetness;
    baseColor.rgb *= mix(1.0, env.modelRainParams1.x, wetPorosity * 0.65);

    float3 rainNormal = n;
    rainNormal.x += topRipples.x * topRippleMask + dripSlope.x * sideFacing * env.modelRainParams1.w;
    rainNormal.y += dripSlopeY * sideFacing * (env.modelRainParams1.w * 0.78);
    rainNormal.z += topRipples.y * topRippleMask + dripSlope.y * sideFacing * env.modelRainParams1.w;
    rainNormal = length(rainNormal) > 0.0001 ? normalize(rainNormal) : n;

    float effectiveRoughness = mix(roughness, env.modelRainParams1.y, wetness * env.modelRainParams1.z);
    float visibility = moonShadow(in.worldPosition, geometricNormal, moon.direction.xyz, in.position.xy, moonMatrix, moonDepth, moonComparison, lighting);
    float3 viewDir = normalize(in.viewDirection);
    SurfaceMaterial material = {clamp(baseColor.rgb, 0.0, 1.0), effectiveRoughness, metallic, 0.04};
    float3 color = shadeSurface(material, in.worldPosition, rainNormal, viewDir, visibility, sceneTime, sky, moonAtlas, fog, moon, lighting);

    // Subtle rain water film & glistening droplets over the model surface.
    float coatF0 = mix(env.modelRainParams2.x, env.modelRainParams2.y, wetness) * (1.0 - metallic * 0.75);
    float coatRoughness = mix(env.modelRainParams2.z, env.modelRainParams2.w, saturate(wetness * 0.65 + dripTrail * 0.65));
    SurfaceMaterial waterCoat = {float3(0.0), coatRoughness, 0.0, coatF0};
    float3 coatFresnel = surfaceFresnel(float3(coatF0), max(dot(rainNormal, viewDir), 0.0));
    color *= 1.0 - coatFresnel;
    color += shadeSurface(waterCoat, in.worldPosition, rainNormal, viewDir, visibility, sceneTime, sky, moonAtlas, fog, moon, lighting);

    color += emissive;
    // Preserve linear HDR lighting and emission for bloom and the final tone mapping pass.
    return float4(applySceneFog(color, in.worldPosition, fog, moon.direction.xyz, lighting), baseColor.a);
}
