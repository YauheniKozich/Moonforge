#include <metal_stdlib>
#include "../Common/ShaderTypes.h"
#include "../Common/SceneFog.h"
using namespace metal;

struct FireflyOutput {
    float4 position [[position]];
    float2 uv;
    float brightness;
    float3 worldPosition;
};

float particleSeed(uint id, uint salt) {
    uint bits = (id + salt) * 747796405u + 2891336453u;
    bits = ((bits >> ((bits >> 28u) + 4u)) ^ bits) * 277803737u;
    bits = (bits >> 22u) ^ bits;
    return float(bits & 0x00ffffffu) / 16777215.0;
}

vertex FireflyOutput vertex_firefly(uint vertexID [[vertex_id]], uint id [[instance_id]],
    constant Uniforms& camera [[buffer(2)]], constant float& time [[buffer(5)]],
    constant FireflyParameters& firefly [[buffer(12)]]) {
    const float2 corners[6] = {float2(-1,-1),float2(1,-1),float2(1,1),float2(-1,-1),float2(1,1),float2(-1,1)};
    float phase = particleSeed(id,11) * 2 * M_PI_F;
    // Integer frequencies keep motion continuous when the renderer's clock wraps.
    float wrap = max(firefly.extra.y, 1.0);
    float t = time * (2 * M_PI_F / wrap);
    float3 center = float3(mix(firefly.spawnMin.x, firefly.spawnMax.x, particleSeed(id,31)),
                          mix(firefly.spawnMin.y, firefly.spawnMax.y, particleSeed(id,57)),
                          mix(firefly.spawnMin.z, firefly.spawnMax.z, particleSeed(id,93)));
    center += float3(sin(t*36+phase)*firefly.driftAndSoftness.x,
                     sin(t*54+phase)*firefly.driftAndSoftness.y,
                     cos(t*29+phase)*firefly.driftAndSoftness.z);
    float radius = mix(firefly.spawnMin.w, firefly.spawnMax.w, particleSeed(id,125));
    float4 view = camera.viewMatrix * float4(center,1);
    // Camera-facing quads have a world-space size, so distant lights appear smaller.
    view.xy += corners[vertexID] * radius;
    FireflyOutput out;
    out.position = camera.projectionMatrix * view;
    out.uv = corners[vertexID];
    float3x3 viewRotation(camera.viewMatrix[0].xyz, camera.viewMatrix[1].xyz, camera.viewMatrix[2].xyz);
    out.worldPosition = center + transpose(viewRotation) * float3(corners[vertexID] * radius, 0);
    out.brightness = mix(firefly.colorAndBrightnessMin.w, firefly.extra.x, pow(sin(t*251+phase)*0.5+0.5,2.0));
    return out;
}

fragment float4 fragment_firefly(FireflyOutput in [[stage_in]],
    constant FogParameters& fog [[buffer(6)]],
    constant FireflyParameters& firefly [[buffer(12)]]) {
    float radius = dot(in.uv,in.uv);
    if (radius > 1) discard_fragment();
    float soft = exp(-radius * firefly.driftAndSoftness.w) * (1-smoothstep(0.65,1.0,radius));
    float transmission = fogTransmittance(fog.cameraPosition.xyz, in.worldPosition, fog);
    // Additive particles contribute emission only; adding fog color here would create halos.
    return float4(firefly.colorAndBrightnessMin.rgb * transmission, soft * in.brightness);
}


