#include <metal_stdlib>
#include "../Common/ShaderTypes.h"
#include "../Common/SceneFog.h"
#include "../Common/SceneRain.h"
using namespace metal;

struct RainOutput {
    float4 position [[position]];
    float2 uv;
    float3 worldPosition;
    float alpha;
    float specular;
};

struct RainSplashOutput {
    float4 position [[position]];
    float2 uv;
    float3 worldPosition;
    float progress;
    float seed;
};

inline float rainSeed(uint id, uint salt) {
    uint bits = (id + salt) * 747796405u + 2891336453u;
    bits = ((bits >> ((bits >> 28u) + 4u)) ^ bits) * 277803737u;
    bits = (bits >> 22u) ^ bits;
    return float(bits & 0x00ffffffu) / 16777215.0;
}

// All six vertices keep the same position seed until the next drop starts.
// Wrap the cycle index with the scene clock so active drops survive the clock reset.
inline uint rainCycleSeed(uint id, float phase, float cycles) {
    uint cycle = uint(floor(phase));
    return id + (cycle >= uint(cycles) ? 0u : cycle) * 0x9e3779b9u;
}

inline float rainSurfaceHeight(float2 xz, constant RainParameters& rain) {
    float r2 = dot(xz, xz);
    if (r2 < rain.pedestalHeights.y * rain.pedestalHeights.y) return rain.pedestalHeights.w;
    if (r2 < rain.pedestalHeights.x * rain.pedestalHeights.x) return rain.pedestalHeights.z;
    return rain.splashAmbientColor.w;
}

inline float3 rainLanternContribution(
    float3 world,
    constant SceneLightingParameters& lighting,
    constant RainParameters& rain
) {
    float3 light = 0.0;
    const float xs[4] = {
        lighting.lanternPositionsX.x,
        lighting.lanternPositionsX.y,
        lighting.lanternPositionsX.z,
        lighting.lanternPositionsX.w
    };
    float lampY = lighting.lanternPositionAndAttenuation.x;
    float lampZ = lighting.lanternPositionAndAttenuation.y;
    for (int lamp = 0; lamp < 4; ++lamp) {
        float3 delta = float3(xs[lamp], lampY, lampZ) - world;
        float distance = length(delta);
        light += rain.lanternScatterAndFalloff.rgb
            * exp(-distance * rain.lanternScatterAndFalloff.w)
            * lighting.lanternIntensities[lamp];
    }
    return light;
}

inline float rainMoonDirectVisibility(
    float3 world,
    constant float4x4& lightMatrix,
    depth2d<float> map,
    sampler comparison
) {
    if (map.get_width() == 0) return 1.0;
    float4 projected = lightMatrix * float4(world, 1.0);
    float3 ndc = projected.xyz / projected.w;
    float2 uv = ndc.xy * float2(0.5, -0.5) + 0.5;
    if (any(uv < 0.0) || any(uv > 1.0) || ndc.z < 0.0 || ndc.z > 1.0) return 1.0;
    return map.sample_compare(comparison, uv, ndc.z - 0.002);
}

vertex RainOutput vertex_rain(
    uint vertexID [[vertex_id]],
    uint id [[instance_id]],
    constant Uniforms& camera [[buffer(2)]],
    constant float& time [[buffer(5)]],
    constant float4x4& rainMatrix [[buffer(8)]],
    constant RainParameters& rain [[buffer(11)]],
    depth2d<float> rainDepth [[texture(8)]]
) {
    // x in [-1, 1] across streak width; y in [0, 1] from top tail (0) to bottom droplet head (1).
    const float2 corners[6] = {
        float2(-1.0, 0.0), float2(1.0, 0.0), float2(1.0, 1.0),
        float2(-1.0, 0.0), float2(1.0, 1.0), float2(-1.0, 1.0)
    };

    float layerSeed = rainSeed(id, 211);
    bool focusLayer = layerSeed < 0.42;
    bool farLayer = layerSeed > 0.76;

    // Concentrate finer drops around the model/pedestal while keeping wider atmospheric rain.
    float spreadX = focusLayer ? 1.85 : (farLayer ? 5.2 : 3.6);
    float minZ = focusLayer ? -1.85 : (farLayer ? -5.0 : -3.5);
    float maxZ = focusLayer ? 1.85 : 3.2;

    // Schedule respawns independently of the surface hit by the newly chosen column.
    float wrap = max(rain.windAndSpeed.w, 1.0);
    float topY = mix(3.4, 5.2, rainSeed(id, 233));
    float fallSpeed = mix(rain.fallSpeedAndGust.x, rain.fallSpeedAndGust.y, pow(rainSeed(id, 239), 0.85));
    float nominalDuration = max(topY - rain.splashAmbientColor.w, 0.35) / fallSpeed;
    float cycles = max(1.0, round(wrap / nominalDuration));
    float phase = time * (cycles / wrap) + rainSeed(id, 257);
    uint drop = rainCycleSeed(id, phase, cycles);
    float2 baseXZ = float2(
        mix(-spreadX, spreadX, rainSeed(drop, 223)),
        mix(minZ, maxZ, rainSeed(drop, 227))
    );
    float fallbackGroundY = rainSurfaceHeight(baseXZ, rain);

    // Common wind-slanted rain column used by the top-down depth map for model collision.
    float3 meanRainDir = normalize(float3(rain.windAndSpeed.x, -rain.windAndSpeed.z, rain.windAndSpeed.y));
    float3 topWorld = float3(baseXZ.x, topY, baseXZ.y);
    float spanToGround = (topY - fallbackGroundY) / max(-meanRainDir.y, 0.1);
    float3 bottomWorld = topWorld + meanRainDir * spanToGround;

    float4 topClip = rainMatrix * float4(topWorld, 1.0);
    float4 bottomClip = rainMatrix * float4(bottomWorld, 1.0);
    float2 rainUV = topClip.xy * float2(0.5, -0.5) + 0.5;

    float3 hitWorld = float3(bottomWorld.x, rainSurfaceHeight(bottomWorld.xz, rain), bottomWorld.z);
    if (all(rainUV >= 0.0) && all(rainUV <= 1.0)) {
        float hitZ = rainDepthMin2x2(rainDepth, rainUV);
        if (hitZ < 0.999) {
            float hitT = saturate((hitZ - topClip.z) / max(bottomClip.z - topClip.z, 1e-5));
            hitWorld = mix(topWorld, bottomWorld, hitT);
        }
    }

    // Chaotic speed classes & localized wind gusts with integer cycles over the clock wrap period.
    float gustPhase = time * (2.0 * M_PI_F / wrap);
    float gustX = sin(gustPhase * 19.0 + baseXZ.y * 0.85 + baseXZ.x * 0.35) * rain.fallSpeedAndGust.z;
    float gustZ = cos(gustPhase * 23.0 + baseXZ.x * 0.75 - baseXZ.y * 0.45) * rain.fallSpeedAndGust.w;
    float3 velocity = float3(
        rain.windAndSpeed.x + gustX + (rainSeed(id, 241) - 0.5) * rain.turbulenceAndStreak.x,
        -fallSpeed,
        rain.windAndSpeed.y + gustZ + (rainSeed(id, 251) - 0.5) * rain.turbulenceAndStreak.y
    );
    float3 fallDir = normalize(velocity);

    float effectiveDuration = wrap / cycles;
    float life = fract(phase);
    float remainingTime = (1.0 - life) * effectiveDuration;

    float3 headPos = hitWorld - velocity * remainingTime;
    float streakLength = mix(rain.turbulenceAndStreak.z, rain.turbulenceAndStreak.w, rainSeed(id, 263))
        * clamp(fallSpeed / max(rain.windAndSpeed.z, 0.1), 0.7, 1.35);
    float impactFade = 1.0 - smoothstep(0.93, 1.0, life);
    float entryFade = smoothstep(0.0, 0.05, life);
    streakLength *= mix(0.22, 1.0, impactFade);
    float3 tailPos = headPos - fallDir * streakLength;

    float3x3 viewRotation(camera.viewMatrix[0].xyz, camera.viewMatrix[1].xyz, camera.viewMatrix[2].xyz);
    float3 camPos = -(transpose(viewRotation) * camera.viewMatrix[3].xyz);
    float3 camRight = float3(camera.viewMatrix[0].x, camera.viewMatrix[1].x, camera.viewMatrix[2].x);

    float3 midPos = 0.5 * (headPos + tailPos);
    float3 toCam = camPos - midPos;
    float distToCam = max(length(toCam), 0.001);
    float3 viewDir = toCam / distToCam;

    float3 rawSide = cross(viewDir, fallDir);
    float sideLenSq = dot(rawSide, rawSide);
    float3 side = sideLenSq > 1e-4 ? rawSide * rsqrt(sideLenSq) : normalize(camRight);

    // Fine hairline droplets with energy-conserving sub-pixel anti-aliasing.
    float baseHalfWidth = mix(rain.widthAndAlpha.x, rain.widthAndAlpha.y, rainSeed(id, 269));
    float minHalfWidth = distToCam * rain.widthAndAlpha.z;
    float halfWidth = max(baseHalfWidth, minHalfWidth);
    float aaCompensation = baseHalfWidth / halfWidth;

    float nearCamFade = smoothstep(0.20, 0.55, distToCam);
    float farFade = farLayer ? 0.62 : 1.0;
    float squallMod = mix(0.55, 1.0, 0.5 + 0.5 * sin(gustPhase * 11.0 + baseXZ.x * 0.6 + rainSeed(id, 281) * 6.283));

    float2 corner = corners[vertexID];
    float3 worldPos = mix(tailPos, headPos, corner.y) + side * (corner.x * halfWidth);

    RainOutput out;
    out.position = camera.projectionMatrix * camera.viewMatrix * float4(worldPos, 1.0);
    out.uv = corner;
    out.worldPosition = worldPos;
    out.alpha = aaCompensation * entryFade * impactFade * nearCamFade * farFade * squallMod * mix(rain.dropRanges.x, rain.dropRanges.y, rainSeed(id, 271));
    out.specular = mix(rain.dropRanges.z, rain.dropRanges.w, rainSeed(id, 277));
    return out;
}

inline float cloakDripPhase(uint id, float time, float wrap, thread float& cycles) {
    float duration = mix(0.55, 0.95, rainSeed(id, 419));
    cycles = max(1.0, round(wrap / duration));
    return time * (cycles / wrap) + rainSeed(id, 421);
}

inline bool findCloakDripSpawn(
    uint id,
    constant RainParameters& rain,
    constant float4x4& rainMatrix,
    depth2d<float> rainDepth,
    thread float3& spawnPos
) {
    float3 meanRainDir = normalize(float3(rain.windAndSpeed.x, -rain.windAndSpeed.z, rain.windAndSpeed.y));
    float pedestalTop = rain.pedestalHeights.w;
    for (uint attempt = 0; attempt < 10; ++attempt) {
        uint salt = id * 13u + attempt * 37u;
        float angle = rainSeed(salt, 401) * 2.0 * M_PI_F;
        float radius = mix(0.18, 0.78, sqrt(rainSeed(salt, 409)));
        float2 xz = float2(cos(angle) * radius, sin(angle) * radius);
        float3 topWorld = float3(xz.x, 3.4, xz.y);
        float span = (3.4 - pedestalTop) / max(-meanRainDir.y, 0.1);
        float3 bottomWorld = topWorld + meanRainDir * span;

        float4 topClip = rainMatrix * float4(topWorld, 1.0);
        float4 bottomClip = rainMatrix * float4(bottomWorld, 1.0);
        float2 rainUV = topClip.xy * float2(0.5, -0.5) + 0.5;
        if (all(rainUV >= 0.0) && all(rainUV <= 1.0)) {
            float hitZ = rainDepthMin2x2(rainDepth, rainUV);
            if (hitZ < 0.999) {
                float hitT = saturate((hitZ - topClip.z) / max(bottomClip.z - topClip.z, 1e-5));
                float3 candidate = mix(topWorld, bottomWorld, hitT);
                if (candidate.y > pedestalTop + 0.04 && candidate.y < pedestalTop + 0.85) {
                    spawnPos = candidate;
                    return true;
                }
            }
        }
    }
    return false;
}

vertex RainOutput vertex_cloak_drip(
    uint vertexID [[vertex_id]],
    uint id [[instance_id]],
    constant Uniforms& camera [[buffer(2)]],
    constant float& time [[buffer(5)]],
    constant float4x4& rainMatrix [[buffer(8)]],
    constant RainParameters& rain [[buffer(11)]],
    depth2d<float> rainDepth [[texture(8)]]
) {
    const float2 corners[6] = {
        float2(-1.0, 0.0), float2(1.0, 0.0), float2(1.0, 1.0),
        float2(-1.0, 0.0), float2(1.0, 1.0), float2(-1.0, 1.0)
    };

    float cycles;
    float phase = cloakDripPhase(id, time, max(rain.windAndSpeed.w, 1.0), cycles);
    uint drop = rainCycleSeed(id, phase, cycles);
    float3 spawnPos = float3(0.0);
    bool found = findCloakDripSpawn(drop, rain, rainMatrix, rainDepth, spawnPos);

    RainOutput out;
    if (!found) {
        out.position = float4(0.0, 0.0, -2.0, 1.0);
        out.uv = float2(0.0);
        out.worldPosition = float3(0.0);
        out.alpha = 0.0;
        out.specular = 0.0;
        return out;
    }

    float groundY = rainSurfaceHeight(spawnPos.xz, rain);
    float fallHeight = max(spawnPos.y - groundY, 0.05);
    float life = fract(phase);

    // Brief swell on the cloak hem before detaching with gravity acceleration.
    float detachPoint = 0.16;
    float fallT = saturate((life - detachPoint) / (1.0 - detachPoint));
    float fallCurve = fallT * fallT;
    float3 headPos = float3(spawnPos.x, spawnPos.y - fallHeight * fallCurve, spawnPos.z);

    float3 fallDir = float3(0.0, -1.0, 0.0);
    float dropletSize = mix(0.014, 0.048, fallT);
    float3 tailPos = headPos - fallDir * dropletSize;

    float3x3 viewRotation(camera.viewMatrix[0].xyz, camera.viewMatrix[1].xyz, camera.viewMatrix[2].xyz);
    float3 camPos = -(transpose(viewRotation) * camera.viewMatrix[3].xyz);
    float3 camRight = float3(camera.viewMatrix[0].x, camera.viewMatrix[1].x, camera.viewMatrix[2].x);

    float3 midPos = 0.5 * (headPos + tailPos);
    float3 toCam = camPos - midPos;
    float distToCam = max(length(toCam), 0.001);
    float3 viewDir = toCam / distToCam;
    float3 rawSide = cross(viewDir, fallDir);
    float sideLenSq = dot(rawSide, rawSide);
    float3 side = sideLenSq > 1e-4 ? rawSide * rsqrt(sideLenSq) : normalize(camRight);

    float baseHalfWidth = mix(0.0026, 0.0042, rainSeed(id, 431));
    float minHalfWidth = distToCam * rain.widthAndAlpha.z;
    float halfWidth = max(baseHalfWidth, minHalfWidth);
    float aaCompensation = baseHalfWidth / halfWidth;

    float entryFade = smoothstep(0.0, 0.08, life);
    float impactFade = 1.0 - smoothstep(0.92, 1.0, life);
    float2 corner = corners[vertexID];
    float3 worldPos = mix(tailPos, headPos, corner.y) + side * (corner.x * halfWidth);

    out.position = camera.projectionMatrix * camera.viewMatrix * float4(worldPos, 1.0);
    out.uv = corner;
    out.worldPosition = worldPos;
    out.alpha = aaCompensation * entryFade * impactFade * 1.15;
    out.specular = mix(0.95, 1.65, rainSeed(id, 433));
    return out;
}

fragment float4 fragment_rain(
    RainOutput in [[stage_in]],
    constant float4x4& moonMatrix [[buffer(4)]],
    constant FogParameters& fog [[buffer(6)]],
    constant MoonParameters& moon [[buffer(7)]],
    constant SceneLightingParameters& lighting [[buffer(9)]],
    constant RainParameters& rain [[buffer(11)]],
    depth2d<float> moonDepth [[texture(5)]],
    sampler moonComparison [[sampler(1)]]
) {
    // Crisp hairline filament with subtle bright tip.
    float edgeDist = abs(in.uv.x);
    float crossProfile = exp(-edgeDist * edgeDist * 11.5) * (1.0 - smoothstep(0.70, 1.0, edgeDist));

    float tailProfile = pow(saturate(in.uv.y), 1.6);
    float headHighlight = exp(-pow(in.uv.y - 0.92, 2.0) * 60.0) * 0.70;
    float streakShape = saturate(tailProfile + headHighlight) * crossProfile;

    float alpha = saturate(in.alpha * streakShape * rain.widthAndAlpha.w);
    if (alpha < 0.004) discard_fragment();

    float3 toCam = normalize(fog.cameraPosition.xyz - in.worldPosition);
    float moonForward = pow(saturate(dot(-toCam, moon.direction.xyz)), 2.5);
    float moonVis = rainMoonDirectVisibility(in.worldPosition, moonMatrix, moonDepth, moonComparison);

    float3 ambientSky = rain.ambientSkyColor.rgb;
    float3 moonGlint = rain.moonGlintColor.rgb * (0.28 + 1.20 * moonForward) * moonVis * in.specular;
    float3 lanternGlow = rainLanternContribution(in.worldPosition, lighting, rain);
    float3 litColor = ambientSky + moonGlint + lanternGlow;

    float transmittance = fogTransmittance(fog.cameraPosition.xyz, in.worldPosition, fog);
    float3 premultiplied = litColor * (alpha * transmittance);
    return float4(premultiplied, alpha * transmittance);
}

vertex RainSplashOutput vertex_rain_splash(
    uint vertexID [[vertex_id]],
    uint id [[instance_id]],
    constant Uniforms& camera [[buffer(2)]],
    constant float& time [[buffer(5)]],
    constant float4x4& rainMatrix [[buffer(8)]],
    constant RainParameters& rain [[buffer(11)]],
    depth2d<float> rainDepth [[texture(8)]]
) {
    const float2 corners[6] = {
        float2(-1.0, 0.0), float2(1.0, 0.0), float2(1.0, 1.0),
        float2(-1.0, 0.0), float2(1.0, 1.0), float2(-1.0, 1.0)
    };

    // Synchronize the first 48 splashes with the cloak drip impacts on the pedestal.
    float wrap = max(rain.windAndSpeed.w, 1.0);
    float3 hitWorld;
    float progress;
    if (id < 48u) {
        float3 spawnPos = float3(0.0);
        // The splash belongs to the drip that just landed, one cycle behind the new drip.
        float cycles;
        float phase = cloakDripPhase(id, time, wrap, cycles);
        float previous = phase < 1.0 ? cycles - 1.0 : floor(phase) - 1.0;
        uint landed = rainCycleSeed(id, previous, cycles);
        if (!findCloakDripSpawn(landed, rain, rainMatrix, rainDepth, spawnPos)) {
            RainSplashOutput emptyOut;
            emptyOut.position = float4(0.0, 0.0, -2.0, 1.0);
            emptyOut.uv = float2(0.0);
            emptyOut.worldPosition = float3(0.0);
            emptyOut.progress = 1.0;
            emptyOut.seed = 0.0;
            return emptyOut;
        }
        hitWorld = float3(spawnPos.x, rainSurfaceHeight(spawnPos.xz, rain), spawnPos.z);
        progress = fract(phase);
    } else {
        // Place configured focus splashes tightly around the central model & pedestal so drops bounce off the mesh.
        bool centerFocus = id < uint(max(rain.splashParams.w, 0.0));
        float cycles = floor(mix(2200.0, 4400.0, rainSeed(id, 313)));
        float phase = time * (cycles / wrap) + rainSeed(id, 317);
        progress = fract(phase);
        uint splash = rainCycleSeed(id, phase, cycles);
        float radialSeed = rainSeed(splash, 307);
        float angle = rainSeed(splash, 311) * 2.0 * M_PI_F;
        float radius = centerFocus
            ? mix(0.02, 1.20, sqrt(radialSeed))
            : mix(0.85, 3.85, pow(radialSeed, 0.85));
        float2 xz = centerFocus
            ? float2(cos(angle) * radius, sin(angle) * radius)
            : float2(cos(angle) * radius, sin(angle) * radius - 0.65);

        // Keep background floor splashes outside the solid masonry bases of the 4 pillars.
        if (!centerFocus && abs(xz.y + 2.4) < 0.32 && (abs(abs(xz.x) - 0.8) < 0.24 || abs(abs(xz.x) - 2.2) < 0.24)) {
            xz.y += 0.65;
        }

        float3 meanRainDir = normalize(float3(rain.windAndSpeed.x, -rain.windAndSpeed.z, rain.windAndSpeed.y));
        float3 topWorld = float3(xz.x, 3.5, xz.y);
        float fallbackY = rainSurfaceHeight(xz, rain);
        float3 bottomWorld = topWorld + meanRainDir * ((3.5 - fallbackY) / max(-meanRainDir.y, 0.1));

        float4 topClip = rainMatrix * float4(topWorld, 1.0);
        float4 bottomClip = rainMatrix * float4(bottomWorld, 1.0);
        float2 rainUV = topClip.xy * float2(0.5, -0.5) + 0.5;

        hitWorld = float3(bottomWorld.x, rainSurfaceHeight(bottomWorld.xz, rain), bottomWorld.z);
        if (all(rainUV >= 0.0) && all(rainUV <= 1.0)) {
            float hitZ = rainDepthMin2x2(rainDepth, rainUV);
            if (hitZ < 0.999) {
                float hitT = saturate((hitZ - topClip.z) / max(bottomClip.z - topClip.z, 1e-5));
                hitWorld = mix(topWorld, bottomWorld, hitT);
            }
        }
    }

    float3x3 viewRotation(camera.viewMatrix[0].xyz, camera.viewMatrix[1].xyz, camera.viewMatrix[2].xyz);
    float3 camPos = -(transpose(viewRotation) * camera.viewMatrix[3].xyz);
    float3 camRight = normalize(float3(camera.viewMatrix[0].x, camera.viewMatrix[1].x, camera.viewMatrix[2].x));
    float3 up = float3(0.0, 1.0, 0.0);

    float3 toCam = normalize(camPos - hitWorld);
    // Offset slightly toward sky and camera so splashes on model contours do not z-fight.
    float3 baseCenter = hitWorld + float3(0.0, 0.005, 0.0) + toCam * 0.012;
    float distToCam = length(camPos - baseCenter);
    float splashScale = mix(rain.moonGlintColor.w, rain.splashParams.x, rainSeed(id, 331)) * max(1.0, distToCam * 0.22);

    float2 corner = corners[vertexID];
    float3 worldPos = baseCenter + camRight * (corner.x * splashScale) + up * (corner.y * splashScale * 0.85);

    RainSplashOutput out;
    out.position = camera.projectionMatrix * camera.viewMatrix * float4(worldPos, 1.0);
    out.uv = corner;
    out.worldPosition = worldPos;
    out.progress = progress;
    out.seed = rainSeed(id, 337);
    return out;
}

fragment float4 fragment_rain_splash(
    RainSplashOutput in [[stage_in]],
    constant float4x4& moonMatrix [[buffer(4)]],
    constant FogParameters& fog [[buffer(6)]],
    constant MoonParameters& moon [[buffer(7)]],
    constant SceneLightingParameters& lighting [[buffer(9)]],
    constant RainParameters& rain [[buffer(11)]],
    depth2d<float> moonDepth [[texture(5)]],
    sampler moonComparison [[sampler(1)]]
) {
    float t = in.progress;
    float duration = mix(rain.splashParams.y, rain.splashParams.z, fract(in.seed * 7.13));
    if (t > duration) discard_fragment();
    float p = t / duration;

    // 4 tiny asymmetric ballistic droplets fanning off the hit point.
    float intensity = 0.0;
    const float dirs[4] = {-0.82, -0.26, 0.28, 0.85};
    for (int i = 0; i < 4; ++i) {
        float jitter = (fract(in.seed * float(i + 3) * 17.3) - 0.5) * 0.42;
        float vx = dirs[i] + jitter;
        float vy = mix(0.95, 1.85, fract(in.seed * float(i + 5) * 11.7));
        float2 dropPos = float2(vx * p * 0.90, max(0.0, vy * p - 1.55 * p * p));
        float2 d = in.uv - dropPos;
        intensity += exp(-dot(d, d) * 210.0);
    }

    float2 baseD = (in.uv - float2(0.0, 0.05)) * float2(0.9, 2.4);
    intensity += exp(-dot(baseD, baseD) * 24.0) * (1.0 - smoothstep(0.0, 0.35, p)) * 0.40;

    float fade = (1.0 - smoothstep(0.40, 1.0, p)) * smoothstep(0.0, 0.06, p);
    float alpha = saturate(intensity * fade * rain.ambientSkyColor.w);
    if (alpha < 0.004) discard_fragment();

    float moonVis = rainMoonDirectVisibility(in.worldPosition, moonMatrix, moonDepth, moonComparison);
    float3 splashColor = rain.splashAmbientColor.rgb
        + rain.splashMoonColor.rgb * moonVis
        + rainLanternContribution(in.worldPosition, lighting, rain);
    float transmittance = fogTransmittance(fog.cameraPosition.xyz, in.worldPosition, fog);
    float3 premultiplied = splashColor * (alpha * transmittance);
    return float4(premultiplied, alpha * transmittance);
}
