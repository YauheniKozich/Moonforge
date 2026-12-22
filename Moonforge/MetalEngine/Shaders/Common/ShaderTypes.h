//
//  ShaderTypes.h
//  Moonforge
//
//  Created by Yauheni Kozich on 17.03.26.
//

#ifndef ShaderTypes_h
#define ShaderTypes_h

#include <simd/simd.h>

// MARK: - Vertex

typedef struct {
    vector_float3 position;
    vector_float3 color;
} Vertex;

typedef struct {
    vector_float3 position;
    vector_float3 normal;
    vector_float2 uv;
} VertexModel;

// MARK: - Uniforms

typedef struct {
    matrix_float4x4 modelMatrix;
    matrix_float4x4 viewMatrix;
    matrix_float4x4 projectionMatrix;
} Uniforms;

// Linear HDR color/density, base height/falloff/sky distance, world camera position.
typedef struct {
    vector_float4 colorDensity;
    vector_float4 height;
    vector_float4 cameraPosition;
} FogParameters;

typedef struct {
    vector_float4 panoramaMapping; // xy: offset, z: cylindrical vertical scale, w: moon intensity
    vector_float4 direction;       // xyz: unit direction to moon, w: angular radius
    vector_float4 textureRegion;   // xy: original disk center, zw: texture radii
    vector_float4 rightAndTanRadius; // xyz: disk right, w: tangent of angular radius
    vector_float4 up;                // xyz: disk up, w: unused
} MoonParameters;

// MARK: - Scene Tuning Parameters

typedef struct {
    vector_float4 moonLightColorIntensity;      // xyz: direct moon color, w: intensity
    vector_float4 fillLightDirection;           // xyz: normalized fill light direction, w: unused
    vector_float4 fillLightColor;               // xyz: fill light color, w: unused
    vector_float4 hemisphereBottomColor;        // xyz: bottom indirect ambient, w: unused
    vector_float4 hemisphereTopColor;           // xyz: top indirect ambient, w: unused
    vector_float4 lanternPositionsX;            // xyzw: world X positions for 4 skull lanterns
    vector_float4 lanternPositionAndAttenuation;// x: Y, y: Z, z: attenuation factor, w: flicker base
    vector_float4 lanternColor;                 // xyz: warm lantern color, w: unused
    vector_float4 lanternFlicker;               // x: speed1, y: amp1, z: speed2, w: amp2
    vector_float4 lanternIntensities;           // per-frame flicker in lanternPositionsX order
    vector_float4 fogHaloColorAndWideIntensity; // xyz: fog moon-halo color, w: wide halo intensity
    vector_float4 fogHaloParams;                // x: wide power, y: tight power, z: tight intensity, w: unused
    vector_float4 shadowFilterAndBias;          // x: filter texels, y: normalBiasBase, z: normalBiasSlope, w: compareBiasMin
    vector_float4 shadowExtra;                  // x: compareBiasMax, yzw: unused
} SceneLightingParameters;

typedef struct {
    vector_float4 pedestalGeometry;             // x: outerRadius, y: innerRadius, z: outerTopY, w: innerTopY
    vector_float4 stoneScaleAndBlend;           // x: textureScale, y: macroScale, z: macroNoiseScale, w: macroBlend
    vector_float4 stoneBumpAndDarken;           // x: horizBumpDry, y: horizBumpWet, z: vertBump, w: vertWetDarken
    vector_float4 stoneSurfaceParams;           // x: horizDarkenDry, y: horizDarkenWet, z: roughnessDry, w: roughnessWet
    vector_float4 stoneExtraParams;             // x: vertRoughness, y: nonStoneRoughness, z: albedoMultiplier, w: rippleStrength
    vector_float4 puddleNoiseAndFloor;          // x: pedScale, y: pedNoiseMin, z: pedNoiseMax, w: floorScale
    vector_float4 wetnessRanges;                // x: pedWetMin, y: pedWetMax, z: floorWetMin, w: floorWetMax
    vector_float4 floorPuddleAndCoatF0;         // x: floorNoiseMin, y: floorNoiseMax, z: coatF0Min, w: coatF0Max
    vector_float4 coatRoughAndRippleFade;       // x: coatRoughMin, y: coatRoughMax, z: rippleFadeNear, w: rippleFadeFar
    vector_float4 modelRainParams1;             // x: wetAlbedoDarken, y: wetRoughTarget, z: wetRoughMix, w: dripNormalStrength
    vector_float4 modelRainParams2;             // x: coatF0Min, y: coatF0Max, z: coatRoughMin, w: coatRoughMax
    vector_float4 modelRainScales;              // x: topRippleScale1, y: topRippleScale2, z: rippleWaveWidth, w: rippleSlopeScale
} SceneEnvironmentParameters;

typedef struct {
    vector_float4 windAndSpeed;                 // x: windX, y: windZ, z: meanFallSpeed, w: clockWrapSeconds
    vector_float4 fallSpeedAndGust;             // x: speedMin, y: speedMax, z: gustAmpX, w: gustAmpZ
    vector_float4 turbulenceAndStreak;          // x: turbX, y: turbZ, z: streakLenMin, w: streakLenMax
    vector_float4 widthAndAlpha;                // x: halfWidthMin, y: halfWidthMax, z: minScreenWidthFactor, w: masterAlpha
    vector_float4 dropRanges;                   // x: alphaMin, y: alphaMax, z: specularMin, w: specularMax
    vector_float4 ambientSkyColor;              // xyz: rain sky ambient, w: splashMasterAlpha
    vector_float4 moonGlintColor;               // xyz: rain moon glint, w: splashScaleMin
    vector_float4 lanternScatterAndFalloff;     // xyz: rain lantern scatter, w: attenuation falloff
    vector_float4 splashParams;                 // x: scaleMax, y: durationMin, z: durationMax, w: centerFocusCount
    vector_float4 splashAmbientColor;           // xyz: splash sky ambient, w: floorY
    vector_float4 splashMoonColor;              // xyz: splash moon glint, w: unused
    vector_float4 pedestalHeights;              // x: outerRadius, y: innerRadius, z: outerTopY, w: innerTopY
} RainParameters;

typedef struct {
    vector_float4 spawnMin;                     // xyz: min bounds, w: radiusMin
    vector_float4 spawnMax;                     // xyz: max bounds, w: radiusMax
    vector_float4 driftAndSoftness;             // xyz: driftAmplitude, w: softnessExponent
    vector_float4 colorAndBrightnessMin;        // xyz: emission color, w: brightnessMin
    vector_float4 extra;                        // x: brightnessMax, y: clockWrapSeconds, zw: unused
} FireflyParameters;

typedef struct {
    vector_float4 extractAndMix;                // x: thresholdMin, y: thresholdMax, z: detailWeight, w: lowerWeight
    vector_float4 compositeAndVignette;         // x: bloomIntensity, y: vignetteIntensity, z: vignetteInner, w: vignetteOuter
    vector_float4 ditherParams;                 // x: ditherStrength, yzw: unused
} BloomParameters;

// MARK: - Model Params

typedef struct {
    uint32_t useBaseColorTexture;
    uint32_t useNormalTexture;
    uint32_t useRoughnessTexture;
    uint32_t useMetallicTexture;
    uint32_t useEmissiveTexture;
    uint32_t alphaPass;
    uint32_t padding1;
    uint32_t padding2;
    vector_float4 baseColorFactor;
    vector_float3 emissiveFactor;
    float roughnessFactor;
    float metallicFactor;
    vector_float3 padding3;
} ModelParams;

// MARK: - Buffer Indices

typedef enum BufferIndex {
    BufferIndexVertices     = 0,
    BufferIndexColors       = 1,
    BufferIndexUniforms     = 2,
    BufferIndexModelParams  = 3
} BufferIndex;

// MARK: - Attribute Indices

typedef enum AttributeIndex {
    AttributeIndexPosition  = 0,
    AttributeIndexColor     = 1,
    AttributeIndexNormal    = 2,
    AttributeIndexUV        = 3
} AttributeIndex;

#endif /* ShaderTypes_h */
