import Foundation
import Metal
import simd

// MARK: - Metal & Scene Configuration

/// Единый файл конфигурации движка и тонких настроек сцены (независимый от Domain).
/// Все визуальные, физические, геометрические и пост-процессинг параметры сцены задаются здесь.
struct MetalConfiguration {
    // MARK: - Shaders

    struct Shaders {
        static let vertex = "vertex_main"
        static let fragment = "fragment_main"
        static let modelVertex = "vertex_model"
        static let modelFragment = "fragment_model"
        static let modelDepthFragment = "fragment_model_depth"
        static let modelOpaqueFragment = "fragment_model_opaque"

        static let shadowStoneVertex = "vertex_shadow_stone"
        static let shadowModelVertex = "vertex_shadow_model"
        static let shadowModelFragment = "fragment_shadow_model"

        static let gothicSkyVertex = "vertex_gothic_sky"
        static let gothicSkyFragment = "fragment_gothic_sky"
        static let stoneVertex = "vertex_stone"
        static let stoneNoiseKernel = "generate_stone_noise"
        static let environmentBakeKernel = "bake_environment_cubemap"
        static let stoneWallFragment = "fragment_stone_wall"
        static let stoneFloorFragment = "fragment_stone_floor"

        static let fireflyVertex = "vertex_firefly"
        static let fireflyFragment = "fragment_firefly"
        static let rainVertex = "vertex_rain"
        static let rainFragment = "fragment_rain"
        static let cloakDripVertex = "vertex_cloak_drip"
        static let rainSplashVertex = "vertex_rain_splash"
        static let rainSplashFragment = "fragment_rain_splash"

        static let bloomExtract = "bloom_extract"
        static let bloomDownsample = "bloom_downsample"
        static let bloomUpsample = "bloom_upsample"
        static let bloomCompositeVertex = "vertex_bloom_composite"
        static let bloomCompositeFragment = "fragment_bloom_composite"
    }

    // MARK: - Scene

    struct Scene {
        static let initialGeometryName = "usdz"
        static let minimumCameraHeight: Float = -0.85
        static let pedestalFramePanY: Float = -0.15
        static let clockWrapSeconds = 1024.0
        static let clearColor = (red: 0.05, green: 0.05, blue: 0.15, alpha: 1.0)
        static let maxSampleCount = 4
        static let renderScale: CGFloat = 0.75
        static let depthPixelFormat: MTLPixelFormat = .depth32Float

        static func sampleCount(for device: MTLDevice) -> Int {
            device.supportsTextureSampleCount(maxSampleCount) ? maxSampleCount : 1
        }
    }

    // MARK: - Moon

    struct Moon {
        // Moonless cylindrical panorama: UV offset, vertical scale (3:1 image), lunar intensity.
        static let panoramaMapping = SIMD4<Float>(0.5, 0.60, 3.0 / (2 * .pi), 1.5)
        // Independently positioned world-space disk; angles are radians.
        // Positioned in front of the model (+Z) so moonlight illuminates the face
        // and shadows are cast behind her toward the arches (-Z).
        static let azimuth: Float = 2.60
        static let elevation: Float = 0.65
        static let angularRadius: Float = 0.055
        // Crater texture is sampled from the preserved original image, inside its painted disk.
        static let textureRegion = SIMD4<Float>(1370.0 / 1774.0, 196.0 / 887.0,
                                                27.0 / 1774.0, 27.0 / 887.0)
        static let shadowCameraDistance: Float = 8.0
        static let direction = direction(azimuth: azimuth, elevation: elevation)
        static let directLightColor = SIMD3<Float>(0.72, 0.83, 1.0)
        static let directLightIntensity: Float = 3.5

        static func direction(azimuth: Float, elevation: Float) -> SIMD3<Float> {
            simd_normalize(SIMD3<Float>(
                sin(azimuth) * cos(elevation), sin(elevation), -cos(azimuth) * cos(elevation)
            ))
        }

        static func shaderParameters(azimuth: Float, elevation: Float) -> MoonParameters {
            let dir = direction(azimuth: azimuth, elevation: elevation)
            let referenceUp = abs(dir.y) > 0.99 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
            let right = simd_normalize(simd_cross(dir, referenceUp))
            let up = simd_cross(right, dir)
            let radius = min(max(angularRadius, 0.001), 0.3)
            return MoonParameters(
                panoramaMapping: panoramaMapping,
                direction: SIMD4<Float>(dir, radius),
                textureRegion: textureRegion,
                rightAndTanRadius: SIMD4<Float>(right, tan(radius)),
                up: SIMD4<Float>(up, 0)
            )
        }

        static let shaderParameters: MoonParameters = shaderParameters(
            azimuth: azimuth, elevation: elevation
        )
    }

    // MARK: - Fog

    struct Fog {
        // Linear HDR color; density is inverse world units and falloff is inverse height units.
        static let color = SIMD3<Float>(0.07, 0.1, 0.15)
        static let density: Float = 0.13
        static let baseHeight: Float = -1.2
        static let heightFalloff: Float = 1.3
        static let skyDistance: Float = 30.0
        // Moon halo inscattering in fog.
        static let haloColor = SIMD3<Float>(0.45, 0.58, 0.85)
        static let haloWidePower: Float = 6.0
        static let haloWideIntensity: Float = 0.22
        static let haloTightPower: Float = 48.0
        static let haloTightIntensity: Float = 0.55

        static func shaderParameters(cameraPosition: SIMD4<Float> = .zero) -> FogParameters {
            FogParameters(
                colorDensity: SIMD4<Float>(color, density),
                height: SIMD4<Float>(baseHeight, heightFalloff, skyDistance, 0),
                cameraPosition: cameraPosition
            )
        }
    }

    // MARK: - Rotation

    struct Rotation {
        static let sensitivity: Float = 0.005
        static let dampingFactor: Float = 0.95
        static let minVelocity: Float = 0.0001
        static let autoRotateSpeed: Float = 1.0
    }

    // MARK: - Geometry

    struct Geometry {
        static let cubeSize: Float = 0.5
        static let cameraDistance: Float = 2.8
        static let nearZ: Float = 0.1
        static let farZ: Float = 100.0
        static let fieldOfView: Float = .pi / 4
        static let defaultModelName = "icosphere"
        static let defaultModelExtension = "obj"
        static let usdzModelName = "Sorceress"
        static let usdzModelExtension = "usdz"
        static let usdzCameraDistance: Float = 3.6
    }

    // MARK: - Camera

    struct Camera {
        static let minDistance: Float = 0.5
        static let maxDistance: Float = 5.0
        static let orbitSensitivity: Float = 0.005
        static let panSensitivity: Float = 0.003
        static let pinchSensitivity: Float = 0.75
        static let maxPitch: Float = .pi / 2 - 0.1
        static let viewportFitPadding: Float = 1.05
    }

    // MARK: - Performance

    struct Performance {
        static let targetFrameTime: Float = 1.0 / 120.0
        static let fpsUpdateInterval: CFTimeInterval = 0.25
        static let textureSize = 256
        static let pipelineCacheLimit = 128
        static let textureCacheByteLimit = 64 * 1024 * 1024
        static let geometryCacheLimit = 16
        static let geometryCacheByteLimit = 128 * 1024 * 1024
    }

    // MARK: - Resources

    struct Resources {
        static let textureName = "texture"
        static let textureExtension = "png"
    }
}

// MARK: - Scene Lighting, Environment, Rain, Fireflies & Bloom Tuning

extension MetalConfiguration {
    // MARK: - Lighting

    struct Lighting {
        static let fillLightDirection = simd_normalize(SIMD3<Float>(-0.6, 0.35, 0.5))
        static let fillLightColor = SIMD3<Float>(0.48, 0.54, 0.66)
        static let hemisphereBottomColor = SIMD3<Float>(0.12, 0.14, 0.18)
        static let hemisphereTopColor = SIMD3<Float>(0.24, 0.28, 0.36)

        static let lanternPositionsX = SIMD4<Float>(-2.2, -0.8, 0.8, 2.2)
        static let lanternY: Float = -0.25
        static let lanternZ: Float = -2.03
        static let lanternColor = SIMD3<Float>(0.34, 0.09, 0.015)
        static let lanternAttenuation: Float = 4.0
        static let lanternFlickerBase: Float = 0.94
        static let lanternFlickerPrimarySpeed: Float = 3.1
        static let lanternFlickerPrimaryAmplitude: Float = 0.04
        static let lanternFlickerSecondarySpeed: Float = 7.7
        static let lanternFlickerSecondaryAmplitude: Float = 0.02

        static func shaderParameters(time: Float) -> SceneLightingParameters {
            let primaryPhase = time * lanternFlickerPrimarySpeed
            let secondaryPhase = time * lanternFlickerSecondarySpeed
            var intensities = SIMD4<Float>()
            for index in 0..<lanternPositionsX.scalarCount {
                let x = lanternPositionsX[index]
                intensities[index] = lanternFlickerBase
                    + sin(primaryPhase + x) * lanternFlickerPrimaryAmplitude
                    + sin(secondaryPhase + x * 2) * lanternFlickerSecondaryAmplitude
            }
            return SceneLightingParameters(
                moonLightColorIntensity: SIMD4<Float>(Moon.directLightColor, Moon.directLightIntensity),
                fillLightDirection: SIMD4<Float>(fillLightDirection, 0),
                fillLightColor: SIMD4<Float>(fillLightColor, 0),
                hemisphereBottomColor: SIMD4<Float>(hemisphereBottomColor, 0),
                hemisphereTopColor: SIMD4<Float>(hemisphereTopColor, 0),
                lanternPositionsX: lanternPositionsX,
                lanternPositionAndAttenuation: SIMD4<Float>(lanternY, lanternZ, lanternAttenuation, lanternFlickerBase),
                lanternColor: SIMD4<Float>(lanternColor, 0),
                lanternFlicker: SIMD4<Float>(
                    lanternFlickerPrimarySpeed,
                    lanternFlickerPrimaryAmplitude,
                    lanternFlickerSecondarySpeed,
                    lanternFlickerSecondaryAmplitude
                ),
                lanternIntensities: intensities,
                fogHaloColorAndWideIntensity: SIMD4<Float>(Fog.haloColor, Fog.haloWideIntensity),
                fogHaloParams: SIMD4<Float>(Fog.haloWidePower, Fog.haloTightPower, Fog.haloTightIntensity, 0),
                shadowFilterAndBias: SIMD4<Float>(
                    Shadows.poissonFilterTexels,
                    Shadows.normalBiasBase,
                    Shadows.normalBiasSlope,
                    Shadows.compareBiasMin
                ),
                shadowExtra: SIMD4<Float>(Shadows.compareBiasMax, 0, 0, 0)
            )
        }
    }

    // MARK: - Shadows

    struct Shadows {
        static let resolution = 2048
        static let orthoScale: Float = 0.25
        static let nearZ: Float = 0.1
        static let farZ: Float = 20.0
        static let depthBias: Float = 1.0
        static let slopeScale: Float = 1.5
        static let biasClamp: Float = 0.01
        static let poissonFilterTexels: Float = 2.2
        static let normalBiasBase: Float = 0.004
        static let normalBiasSlope: Float = 0.012
        static let compareBiasMin: Float = 0.00035
        static let compareBiasMax: Float = 0.0012
    }

    // MARK: - Environment

    struct Environment {
        // Textures & sampler
        static let panoramaTextureName = "GothicPanoramaMoonless"
        static let moonAtlasTextureName = "GothicPanorama"
        static let stoneTextureName = "GothicStone"
        static let textureExtension = "png"
        static let maxAnisotropy = 4

        // Architecture & pedestal geometry
        static let floorHalfExtent: Float = 14.0
        static let floorY: Float = -1.2
        static let pedestalOuterRadius: Float = 1.18
        static let pedestalOuterBottomY: Float = -1.2
        static let pedestalOuterTopY: Float = -1.1
        static let pedestalInnerRadius: Float = 1.05
        static let pedestalInnerBottomY: Float = -1.1
        static let pedestalInnerTopY: Float = -1.0
        static let pedestalSegments = 96
        static let archPairCentersX: [Float] = [-1.5, 1.5]
        static let archZ: Float = -2.4
        static let archPillarHalfOffset: Float = 0.7
        static let archLanternZOffset: Float = 0.37
        static let lanternScale: Float = 0.55

        // Stone material & puddles
        static let stoneTint = SIMD3<Float>(0.19, 0.23, 0.28)
        static let stoneAlbedoMultiplier: Float = 3.0
        static let stoneTextureScale: Float = 0.65
        static let stoneMacroScale: Float = 0.24
        static let stoneMacroNoiseScale: Float = 0.35
        static let stoneMacroBlend: Float = 0.45
        static let stoneHorizontalBumpDry: Float = 0.018
        static let stoneHorizontalBumpWet: Float = 0.002
        static let stoneVerticalBump: Float = 0.020
        static let stoneVerticalWetDarken: Float = 0.86
        static let stoneHorizontalDarkenDry: Float = 0.84
        static let stoneHorizontalDarkenWet: Float = 0.42
        static let stoneRoughnessDry: Float = 0.76
        static let stoneRoughnessWet: Float = 0.44
        static let stoneVerticalRoughness: Float = 0.68
        static let stoneNonStoneRoughness: Float = 0.86

        static let pedestalPuddleScale: Float = 1.8
        static let pedestalPuddleRange = SIMD2<Float>(0.20, 0.46)
        static let pedestalWetnessRange = SIMD2<Float>(0.38, 1.0)
        static let floorPuddleScale: Float = 0.95
        static let floorPuddleRange = SIMD2<Float>(0.42, 0.66)
        static let floorWetnessRange = SIMD2<Float>(0.14, 0.96)
        static let puddleCoatF0Range = SIMD2<Float>(0.006, 0.055)
        static let puddleCoatRoughnessRange = SIMD2<Float>(0.42, 0.035)
        static let rippleFadeDistanceRange = SIMD2<Float>(4.5, 11.0)
        static let rippleStrength: Float = 1.25

        // Model rain interaction
        static let modelWetAlbedoDarken: Float = 0.78
        static let modelWetRoughnessTarget: Float = 0.14
        static let modelWetRoughnessMix: Float = 0.70
        static let modelCoatF0Range = SIMD2<Float>(0.004, 0.032)
        static let modelCoatRoughnessRange = SIMD2<Float>(0.32, 0.05)
        static let modelTopRippleScale1: Float = 4.4
        static let modelTopRippleScale2: Float = 6.8
        static let modelDripNormalStrength: Float = 0.45

        static var shaderParameters: SceneEnvironmentParameters {
            SceneEnvironmentParameters(
                pedestalGeometry: SIMD4<Float>(pedestalOuterRadius, pedestalInnerRadius, pedestalOuterTopY, pedestalInnerTopY),
                stoneScaleAndBlend: SIMD4<Float>(stoneTextureScale, stoneMacroScale, stoneMacroNoiseScale, stoneMacroBlend),
                stoneBumpAndDarken: SIMD4<Float>(stoneHorizontalBumpDry, stoneHorizontalBumpWet, stoneVerticalBump, stoneVerticalWetDarken),
                stoneSurfaceParams: SIMD4<Float>(stoneHorizontalDarkenDry, stoneHorizontalDarkenWet, stoneRoughnessDry, stoneRoughnessWet),
                stoneExtraParams: SIMD4<Float>(stoneVerticalRoughness, stoneNonStoneRoughness, stoneAlbedoMultiplier, rippleStrength),
                puddleNoiseAndFloor: SIMD4<Float>(pedestalPuddleScale, pedestalPuddleRange.x, pedestalPuddleRange.y, floorPuddleScale),
                wetnessRanges: SIMD4<Float>(pedestalWetnessRange.x, pedestalWetnessRange.y, floorWetnessRange.x, floorWetnessRange.y),
                floorPuddleAndCoatF0: SIMD4<Float>(floorPuddleRange.x, floorPuddleRange.y, puddleCoatF0Range.x, puddleCoatF0Range.y),
                coatRoughAndRippleFade: SIMD4<Float>(
                    puddleCoatRoughnessRange.x,
                    puddleCoatRoughnessRange.y,
                    rippleFadeDistanceRange.x,
                    rippleFadeDistanceRange.y
                ),
                modelRainParams1: SIMD4<Float>(modelWetAlbedoDarken, modelWetRoughnessTarget, modelWetRoughnessMix, modelDripNormalStrength),
                modelRainParams2: SIMD4<Float>(modelCoatF0Range.x, modelCoatF0Range.y, modelCoatRoughnessRange.x, modelCoatRoughnessRange.y),
                modelRainScales: SIMD4<Float>(modelTopRippleScale1, modelTopRippleScale2, Rain.rippleWaveWidth, Rain.rippleSlopeScale)
            )
        }
    }

    // MARK: - Rain

    struct Rain {
        static let dropCount = 1600
        static let cloakDripCount = 48
        static let splashCount = 360
        static let centerFocusSplashCount = 160

        static let depthMapResolution = 1024
        static let depthBias: Float = 0.5
        static let depthSlopeScale: Float = 1.0
        static let depthBiasClamp: Float = 0.01
        static let depthOrthoHalfExtent: Float = 4.5
        static let depthEyeDistance: Float = 6.0
        static let depthNearZ: Float = 0.5
        static let depthFarZ: Float = 9.5

        static let windVelocityXZ = SIMD2<Float>(0.55, 0.24)
        static let meanFallSpeed: Float = 8.8
        static let fallSpeedRange = SIMD2<Float>(5.8, 12.6)
        static let gustAmplitudeXZ = SIMD2<Float>(0.58, 0.44)
        static let turbulenceXZ = SIMD2<Float>(1.15, 0.95)
        static let streakLengthRange = SIMD2<Float>(0.085, 0.24)
        static let dropHalfWidthRange = SIMD2<Float>(0.00048, 0.00125)
        static let minScreenHalfWidthFactor: Float = 0.00050
        static let dropAlphaScale: Float = 0.44
        static let dropAlphaRange = SIMD2<Float>(0.35, 0.85)
        static let dropSpecularRange = SIMD2<Float>(0.60, 1.45)

        static let ambientSkyColor = SIMD3<Float>(0.20, 0.27, 0.38)
        static let moonGlintColor = SIMD3<Float>(0.76, 0.88, 1.08)
        static let lanternScatterColor = SIMD3<Float>(1.15, 0.40, 0.08)
        static let lanternScatterFalloff: Float = 1.75

        static let splashAlphaScale: Float = 0.42
        static let splashScaleRange = SIMD2<Float>(0.022, 0.044)
        static let splashDurationRange = SIMD2<Float>(0.45, 0.72)
        static let splashAmbientColor = SIMD3<Float>(0.28, 0.36, 0.48)
        static let splashMoonColor = SIMD3<Float>(0.60, 0.74, 0.96)

        static let rippleWaveWidth: Float = 0.021
        static let rippleSlopeScale: Float = 0.0036

        static var shaderParameters: RainParameters {
            RainParameters(
                windAndSpeed: SIMD4<Float>(windVelocityXZ.x, windVelocityXZ.y, meanFallSpeed, Float(Scene.clockWrapSeconds)),
                fallSpeedAndGust: SIMD4<Float>(fallSpeedRange.x, fallSpeedRange.y, gustAmplitudeXZ.x, gustAmplitudeXZ.y),
                turbulenceAndStreak: SIMD4<Float>(turbulenceXZ.x, turbulenceXZ.y, streakLengthRange.x, streakLengthRange.y),
                widthAndAlpha: SIMD4<Float>(dropHalfWidthRange.x, dropHalfWidthRange.y, minScreenHalfWidthFactor, dropAlphaScale),
                dropRanges: SIMD4<Float>(dropAlphaRange.x, dropAlphaRange.y, dropSpecularRange.x, dropSpecularRange.y),
                ambientSkyColor: SIMD4<Float>(ambientSkyColor, splashAlphaScale),
                moonGlintColor: SIMD4<Float>(moonGlintColor, splashScaleRange.x),
                lanternScatterAndFalloff: SIMD4<Float>(lanternScatterColor, lanternScatterFalloff),
                splashParams: SIMD4<Float>(splashScaleRange.y, splashDurationRange.x, splashDurationRange.y, Float(centerFocusSplashCount)),
                splashAmbientColor: SIMD4<Float>(splashAmbientColor, Environment.floorY),
                splashMoonColor: SIMD4<Float>(splashMoonColor, 0),
                pedestalHeights: SIMD4<Float>(
                    Environment.pedestalOuterRadius,
                    Environment.pedestalInnerRadius,
                    Environment.pedestalOuterTopY,
                    Environment.pedestalInnerTopY
                )
            )
        }
    }

    // MARK: - Fireflies

    struct Fireflies {
        static let count = 50
        static let spawnMin = SIMD3<Float>(-2.8, -0.8, -4.2)
        static let spawnMax = SIMD3<Float>(2.8, 1.45, 0.65)
        static let driftAmplitude = SIMD3<Float>(0.18, 0.15, 0.12)
        static let radiusRange = SIMD2<Float>(0.006, 0.013)
        static let color = SIMD3<Float>(2.4, 1.65, 0.42)
        static let softnessExponent: Float = 5.5
        static let brightnessRange = SIMD2<Float>(0.45, 1.0)

        static var shaderParameters: FireflyParameters {
            FireflyParameters(
                spawnMin: SIMD4<Float>(spawnMin, radiusRange.x),
                spawnMax: SIMD4<Float>(spawnMax, radiusRange.y),
                driftAndSoftness: SIMD4<Float>(driftAmplitude, softnessExponent),
                colorAndBrightnessMin: SIMD4<Float>(color, brightnessRange.x),
                extra: SIMD4<Float>(brightnessRange.y, Float(Scene.clockWrapSeconds), 0, 0)
            )
        }
    }

    // MARK: - Bloom & Tone Mapping

    struct Bloom {
        static let scenePixelFormat: MTLPixelFormat = .rgba16Float
        static let pyramidLevels = 4
        static let extractThresholdRange = SIMD2<Float>(0.65, 0.90)
        static let upsampleDetailWeight: Float = 0.42
        static let upsampleLowerWeight: Float = 0.58
        static let compositeIntensity: Float = 0.65
        static let vignetteIntensity: Float = 0.16
        static let vignetteRange = SIMD2<Float>(0.35, 1.45)
        static let ditherStrength: Float = 1.0 / 255.0

        static func shaderParameters(edrHeadroom: Float = 1.0) -> BloomParameters {
            BloomParameters(
                extractAndMix: SIMD4<Float>(extractThresholdRange.x, extractThresholdRange.y, upsampleDetailWeight, upsampleLowerWeight),
                compositeAndVignette: SIMD4<Float>(compositeIntensity, vignetteIntensity, vignetteRange.x, vignetteRange.y),
                ditherParams: SIMD4<Float>(ditherStrength, max(edrHeadroom, 1.0), 0, 0)
            )
        }

        static var shaderParameters: BloomParameters {
            shaderParameters()
        }
    }
}

// MARK: - Default Configuration

extension MetalConfiguration {
    /// Конфигурация по умолчанию
    static let `default` = MetalConfiguration()
}
