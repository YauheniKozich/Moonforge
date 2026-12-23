@preconcurrency import MetalKit
import os.lock
import simd

/// Sendable invariant: buffers and textures are private, fully populated during init,
/// and never mutated by the CPU afterward. The shadow texture is written then read
/// on the renderer's single command queue, when the snapshot changes. Pipeline
/// and sampler states are immutable; publication/removal is protected by the renderer lock.
final class GothicEnvironment: SceneEnvironmentRendering, @unchecked Sendable {
    private struct ShadowPipelineKey: Hashable {
        let layout: ShadowVertexLayout
        let alphaTested: Bool
    }

    private let device: MTLDevice
    private let vertices: MTLBuffer
    private let vertexCount: Int
    private let wallVertexCount: Int
    private let floorVertexCount: Int
    private let stoneWallPipeline: MTLRenderPipelineState
    private let stoneFloorPipeline: MTLRenderPipelineState
    private let skyPipeline: MTLRenderPipelineState
    private let fireflyPipeline: MTLRenderPipelineState
    private let stoneDepth: MTLDepthStencilState
    private let skyDepth: MTLDepthStencilState
    private let panorama: MTLTexture
    private let moonAtlas: MTLTexture
    private let environmentCubemap: MTLTexture
    private let stoneTexture: MTLTexture
    let materialFallback: MTLTexture
    private let stoneNoise: MTLTexture
    private let sampler: MTLSamplerState
    private let shadowTexture: MTLTexture
    private let shadowSampler: MTLSamplerState
    private let shadowStonePipeline: MTLRenderPipelineState
    private let shadowOpaqueVertexFunction: MTLFunction
    private let shadowModelVertexFunction: MTLFunction
    private let shadowModelFragmentFunction: MTLFunction
    private let shadowPipelinesLock = OSAllocatedUnfairLock(initialState: [ShadowPipelineKey: MTLRenderPipelineState]())
    private let failedShadowPipelinesLock = OSAllocatedUnfairLock(initialState: Set<ShadowPipelineKey>())
    private static let shadowLogger = os.Logger(subsystem: "qwerty.MyMetal", category: "GothicEnvironment")
    struct MoonState: Sendable {
        var azimuth: Float
        var elevation: Float
        var lightMatrix: simd_float4x4
        var parameters: MoonParameters
    }

    private let shadowCache = OSAllocatedUnfairLock<RenderSnapshot.ShadowKey?>(initialState: nil)
    private let moonStateLock: OSAllocatedUnfairLock<MoonState>
    private let rainSystem: RainSystem

    init(
        device: MTLDevice,
        library: MTLLibrary,
        depthStencilPixelFormat: MTLPixelFormat,
        sampleCount: Int,
        panorama: MTLTexture,
        moonAtlas: MTLTexture,
        environmentCubemap: MTLTexture,
        stoneTexture: MTLTexture,
        stoneNoise: MTLTexture
    ) throws {
        self.device = device
        self.panorama = panorama
        self.moonAtlas = moonAtlas
        self.environmentCubemap = environmentCubemap
        self.stoneTexture = stoneTexture
        self.stoneNoise = stoneNoise
        materialFallback = try Self.makeMaterialFallback(device: device)
        let factory = PipelineFactory(
            device: device, library: library, depthStencilPixelFormat: depthStencilPixelFormat, sampleCount: sampleCount
        )
        let descriptor = MTLVertexDescriptor()
        for (index, offset) in [0, 16, 32].enumerated() {
            descriptor.attributes[index].format = .float3
            descriptor.attributes[index].offset = offset
            descriptor.attributes[index].bufferIndex = 0
        }
        descriptor.layouts[0].stride = MemoryLayout<StoneVertex>.stride
        stoneWallPipeline = try factory.pipeline(
            MetalConfiguration.Shaders.stoneVertex, MetalConfiguration.Shaders.stoneWallFragment, descriptor: descriptor
        )
        stoneFloorPipeline = try factory.pipeline(
            MetalConfiguration.Shaders.stoneVertex, MetalConfiguration.Shaders.stoneFloorFragment, descriptor: descriptor
        )
        shadowStonePipeline = try factory.shadowPipeline(
            vertex: MetalConfiguration.Shaders.shadowStoneVertex, fragment: nil, layout: descriptor
        )
        guard let shadowOpaqueVertex = library.makeFunction(name: MetalConfiguration.Shaders.shadowStoneVertex) else {
            throw MetalError.shaderFunctionNotFound(MetalConfiguration.Shaders.shadowStoneVertex)
        }
        guard let shadowModelVertex = library.makeFunction(name: MetalConfiguration.Shaders.shadowModelVertex) else {
            throw MetalError.shaderFunctionNotFound(MetalConfiguration.Shaders.shadowModelVertex)
        }
        guard let shadowModelFragment = library.makeFunction(name: MetalConfiguration.Shaders.shadowModelFragment) else {
            throw MetalError.shaderFunctionNotFound(MetalConfiguration.Shaders.shadowModelFragment)
        }
        shadowOpaqueVertexFunction = shadowOpaqueVertex
        shadowModelVertexFunction = shadowModelVertex
        shadowModelFragmentFunction = shadowModelFragment
        shadowTexture = try Self.makeShadowMap(device: device)
        shadowSampler = try Self.makeShadowSampler(device: device)
        moonStateLock = OSAllocatedUnfairLock(initialState: Self.makeDefaultMoonState())

        rainSystem = try RainSystem(
            device: device, library: library, depthStencilFormat: depthStencilPixelFormat, sampleCount: sampleCount
        )
        skyPipeline = try factory.pipeline(
            MetalConfiguration.Shaders.gothicSkyVertex, MetalConfiguration.Shaders.gothicSkyFragment
        )
        fireflyPipeline = try factory.pipeline(
            MetalConfiguration.Shaders.fireflyVertex, MetalConfiguration.Shaders.fireflyFragment, additive: true
        )
        (skyDepth, stoneDepth) = try Self.makeDepthStates(device: device)
        sampler = try Self.makeSampler(device: device)

        let stoneBuffers = try Self.buildStoneGeometry(device: device)
        wallVertexCount = stoneBuffers.wallVertexCount
        floorVertexCount = stoneBuffers.floorVertexCount
        vertexCount = stoneBuffers.totalVertexCount
        vertices = stoneBuffers.buffer
    }

    private static func makeShadowMap(device: MTLDevice) throws -> MTLTexture {
        let shadowSize = MetalConfiguration.Shadows.resolution
        let shadowDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float,
            width: shadowSize,
            height: shadowSize,
            mipmapped: false
        )
        shadowDesc.storageMode = .private
        shadowDesc.usage = [.renderTarget, .shaderRead]
        guard let map = device.makeTexture(descriptor: shadowDesc) else { throw MetalError.bufferCreationFailed }
        map.label = "Moon shadow map"
        return map
    }

    private static func makeShadowSampler(device: MTLDevice) throws -> MTLSamplerState {
        let comparison = MTLSamplerDescriptor()
        comparison.minFilter = .linear
        comparison.magFilter = .linear
        comparison.compareFunction = .lessEqual
        comparison.sAddressMode = .clampToEdge
        comparison.tAddressMode = .clampToEdge
        guard let compareState = device.makeSamplerState(descriptor: comparison) else { throw MetalError.bufferCreationFailed }
        return compareState
    }

    private static func makeDepthStates(device: MTLDevice) throws -> (MTLDepthStencilState, MTLDepthStencilState) {
        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .lessEqual
        depth.isDepthWriteEnabled = false
        guard let skyState = device.makeDepthStencilState(descriptor: depth) else { throw MetalError.bufferCreationFailed }
        depth.depthCompareFunction = .less
        depth.isDepthWriteEnabled = true
        guard let stoneState = device.makeDepthStencilState(descriptor: depth) else { throw MetalError.bufferCreationFailed }
        return (skyState, stoneState)
    }

    private static func makeSampler(device: MTLDevice) throws -> MTLSamplerState {
        let envConfig = MetalConfiguration.Environment.self
        let sampling = MTLSamplerDescriptor()
        sampling.minFilter = .linear
        sampling.magFilter = .linear
        sampling.mipFilter = .linear
        sampling.sAddressMode = .repeat
        sampling.tAddressMode = .repeat
        sampling.maxAnisotropy = envConfig.maxAnisotropy
        guard let samplingState = device.makeSamplerState(descriptor: sampling) else { throw MetalError.bufferCreationFailed }
        return samplingState
    }

    static func makeLightMatrix(azimuth: Float, elevation: Float) -> simd_float4x4 {
        let back = MetalConfiguration.Moon.direction(azimuth: azimuth, elevation: elevation)
        let eye = back * MetalConfiguration.Moon.shadowCameraDistance
        let referenceUp = abs(back.y) > 0.99 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
        let right = simd_normalize(simd_cross(referenceUp, back))
        let up = simd_cross(back, right)
        let lightView = simd_float4x4(columns: (
            SIMD4<Float>(right.x, up.x, back.x, 0), SIMD4<Float>(right.y, up.y, back.y, 0),
            SIMD4<Float>(right.z, up.z, back.z, 0), SIMD4<Float>(-simd_dot(right, eye), -simd_dot(up, eye), -simd_dot(back, eye), 1)))
        let shadowScale = MetalConfiguration.Shadows.orthoScale
        let shadowNear = MetalConfiguration.Shadows.nearZ
        let shadowFar = MetalConfiguration.Shadows.farZ
        let shadowDepthRange = shadowFar - shadowNear
        let projection = simd_float4x4(columns: (
            SIMD4<Float>(shadowScale, 0, 0, 0),
            SIMD4<Float>(0, shadowScale, 0, 0),
            SIMD4<Float>(0, 0, -1.0 / shadowDepthRange, 0),
            SIMD4<Float>(0, 0, -shadowNear / shadowDepthRange, 1)))
        return projection * lightView
    }

    func updateMoon(azimuth: Float, elevation: Float) {
        let changed = moonStateLock.withLock { state in
            guard state.azimuth != azimuth || state.elevation != elevation else { return false }
            state.azimuth = azimuth
            state.elevation = elevation
            state.lightMatrix = Self.makeLightMatrix(azimuth: azimuth, elevation: elevation)
            state.parameters = MetalConfiguration.Moon.shaderParameters(azimuth: azimuth, elevation: elevation)
            return true
        }
        if changed {
            shadowCache.withLock { $0 = nil }
        }
    }

    func encodeSharedParameters(to encoder: MTLRenderCommandEncoder, viewMatrix: simd_float4x4, time: Float) {
        let moonState = moonStateLock.withLock { $0 }
        var lightingMatrix = moonState.lightMatrix
        encoder.setFragmentBytes(&lightingMatrix, length: MemoryLayout<simd_float4x4>.stride, index: 4)
        var sceneTime = time
        encoder.setFragmentBytes(&sceneTime, length: MemoryLayout<Float>.stride, index: 5)
        var fog = MetalConfiguration.Fog.shaderParameters(cameraPosition: simd_inverse(viewMatrix).columns.3)
        encoder.setFragmentBytes(&fog, length: MemoryLayout<FogParameters>.stride, index: 6)
        var moon = moonState.parameters
        encoder.setFragmentBytes(&moon, length: MemoryLayout<MoonParameters>.stride, index: 7)
        var lighting = MetalConfiguration.Lighting.shaderParameters(time: time)
        encoder.setFragmentBytes(&lighting, length: MemoryLayout<SceneLightingParameters>.stride, index: 9)
        var environment = MetalConfiguration.Environment.shaderParameters
        encoder.setFragmentBytes(&environment, length: MemoryLayout<SceneEnvironmentParameters>.stride, index: 10)
        encoder.setFragmentTexture(shadowTexture, index: 5)
        encoder.setFragmentTexture(environmentCubemap, index: 6)
        encoder.setFragmentTexture(moonAtlas, index: 7)
        rainSystem.encodeSharedParameters(to: encoder)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.setFragmentSamplerState(shadowSampler, index: 1)
    }

    func drawBackground(using encoder: MTLRenderCommandEncoder, uniforms: Uniforms) {
        encoder.setDepthStencilState(stoneDepth)
        var sceneUniforms = uniforms
        sceneUniforms.modelMatrix = matrix_identity_float4x4
        encoder.setVertexBytes(&sceneUniforms, length: MemoryLayout<Uniforms>.stride, index: 2)
        encoder.setVertexBuffer(vertices, offset: 0, index: 0)
        encoder.setFragmentTexture(stoneTexture, index: 0)
        encoder.setCullMode(.none)
        if wallVertexCount > 0 {
            encoder.setRenderPipelineState(stoneWallPipeline)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: wallVertexCount)
        }
        if floorVertexCount > 0 {
            encoder.setRenderPipelineState(stoneFloorPipeline)
            encoder.setFragmentTexture(stoneNoise, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: wallVertexCount, vertexCount: floorVertexCount)
        }
    }

    func drawSky(using encoder: MTLRenderCommandEncoder, uniforms: Uniforms) {
        encoder.setRenderPipelineState(skyPipeline)
        encoder.setDepthStencilState(skyDepth)
        encoder.setCullMode(.none)
        var inverse = simd_inverse(uniforms.projectionMatrix * uniforms.viewMatrix)
        encoder.setVertexBytes(&inverse, length: MemoryLayout<simd_float4x4>.stride, index: 2)
        encoder.setFragmentTexture(panorama, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    @discardableResult
    func encodeShadows(using commandBuffer: MTLCommandBuffer, snapshot: RenderSnapshot) -> Bool {
        // The light and rain projections are fixed for this environment. Only
        // geometry and material inputs affect depth, never the animation clock.
        let key = snapshot.shadowKey
        guard shadowCache.withLock({ $0 != key }) else { return false }
        let currentLightMatrix = moonStateLock.withLock { $0.lightMatrix }
        let moonReady = encodeDepthPass(
            using: commandBuffer,
            label: "Moon shadow pass",
            texture: shadowTexture,
            viewProjection: currentLightMatrix,
            bias: (MetalConfiguration.Shadows.depthBias, MetalConfiguration.Shadows.slopeScale, MetalConfiguration.Shadows.biasClamp),
            snapshot: snapshot
        )
        let rainReady = encodeDepthPass(
            using: commandBuffer,
            label: "Rain depth pass",
            texture: rainSystem.depthTexture,
            viewProjection: rainSystem.matrix,
            bias: (MetalConfiguration.Rain.depthBias, MetalConfiguration.Rain.depthSlopeScale, MetalConfiguration.Rain.depthBiasClamp),
            snapshot: snapshot
        )
        shadowCache.withLock { $0 = moonReady && rainReady ? key : nil }
        // Subsequent frames use the same ordered queue. Retry a failed GPU write.
        commandBuffer.addCompletedHandler { [shadowCache] buffer in
            if buffer.status == .error {
                shadowCache.withLock { if $0 == key { $0 = nil } }
            }
        }
        return true
    }

    private func encodeDepthPass(
        using commandBuffer: MTLCommandBuffer,
        label: String,
        texture: MTLTexture,
        viewProjection: simd_float4x4,
        bias: (depth: Float, slope: Float, clamp: Float),
        snapshot: RenderSnapshot
    ) -> Bool {
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = texture
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .store
        pass.depthAttachment.clearDepth = 1
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var complete = true
        encoder.label = label
        encoder.setDepthStencilState(stoneDepth)
        encoder.setDepthBias(bias.depth, slopeScale: bias.slope, clamp: bias.clamp)
        encoder.setRenderPipelineState(shadowStonePipeline)
        var transform = viewProjection
        encoder.setVertexBytes(&transform, length: MemoryLayout<simd_float4x4>.stride, index: 2)
        encoder.setVertexBuffer(vertices, offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertexCount)

        if let shadowLayout = snapshot.shadowVertexLayout {
            transform = viewProjection * snapshot.uniforms.modelMatrix
            encoder.setVertexBytes(&transform, length: MemoryLayout<simd_float4x4>.stride, index: 2)
            complete = encodeSnapshotDepth(encoder: encoder, shadowLayout: shadowLayout, snapshot: snapshot)
        }
        encoder.endEncoding()
        return complete
    }

    private func encodeSnapshotDepth(
        encoder: MTLRenderCommandEncoder,
        shadowLayout: ShadowVertexLayout,
        snapshot: RenderSnapshot
    ) -> Bool {
        if !snapshot.submeshes.isEmpty {
            let usesAlphaTest = shadowLayout.uvOffset != nil
            guard let pipeline = shadowPipelineOrLog(for: shadowLayout, alphaTested: usesAlphaTest) else {
                return true
            }
            encoder.setRenderPipelineState(pipeline)
            if usesAlphaTest {
                encoder.setFragmentSamplerState(snapshot.sampler ?? sampler, index: 0)
            }
            for submesh in snapshot.submeshes {
                encoder.setVertexBuffer(submesh.vertexBuffer, offset: submesh.vertexBufferOffset, index: 0)
                if usesAlphaTest {
                    encoder.setFragmentTexture(submesh.baseColorTexture ?? materialFallback, index: 0)
                    var textured: UInt32 = submesh.useBaseColorTexture ? 1 : 0
                    encoder.setFragmentBytes(&textured, length: MemoryLayout<UInt32>.stride, index: 3)
                    var baseAlpha = submesh.baseColor.w
                    encoder.setFragmentBytes(&baseAlpha, length: MemoryLayout<Float>.stride, index: 4)
                }
                encoder.drawIndexedPrimitives(
                    type: submesh.primitiveType,
                    indexCount: submesh.indexCount,
                    indexType: submesh.indexType,
                    indexBuffer: submesh.indexBuffer,
                    indexBufferOffset: submesh.indexBufferOffset
                )
            }
            return true
        }
        guard let pipeline = shadowPipelineOrLog(for: shadowLayout, alphaTested: false) else {
            return true
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(snapshot.vertexBuffer, offset: snapshot.vertexBufferOffset, index: 0)
        encoder.drawIndexedPrimitives(
            type: snapshot.primitiveType,
            indexCount: snapshot.indexCount,
            indexType: snapshot.indexType,
            indexBuffer: snapshot.indexBuffer,
            indexBufferOffset: snapshot.indexBufferOffset
        )
        return true
    }

    func drawOverlays(using encoder: MTLRenderCommandEncoder, uniforms: Uniforms, time: Float) {
        encoder.setRenderPipelineState(fireflyPipeline)
        // Test scene depth but do not occlude other particles or write to the depth buffer.
        encoder.setDepthStencilState(skyDepth)
        var camera = uniforms
        var animationTime = time
        var fireflyParams = MetalConfiguration.Fireflies.shaderParameters
        encoder.setVertexBytes(&camera, length: MemoryLayout<Uniforms>.stride, index: 2)
        encoder.setVertexBytes(&animationTime, length: MemoryLayout<Float>.stride, index: 5)
        encoder.setVertexBytes(&fireflyParams, length: MemoryLayout<FireflyParameters>.stride, index: 12)
        encoder.setFragmentBytes(&fireflyParams, length: MemoryLayout<FireflyParameters>.stride, index: 12)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: MetalConfiguration.Fireflies.count)

        rainSystem.draw(using: encoder, uniforms: uniforms, time: time, depthStencil: skyDepth)
    }
}

// MARK: - Model shadow pipelines

extension GothicEnvironment {
    func prepareModelShadowPipeline() {
        guard let descriptor = ModelIOGeometry.makeStandardVertexDescriptor(),
              let layout = SnapshotBuilder.makeShadowVertexLayout(from: descriptor) else {
            Self.shadowLogger.error("Could not derive the standard model shadow layout")
            return
        }
        _ = shadowPipelineOrLog(for: layout, alphaTested: layout.uvOffset != nil)
    }

    func cachedShadowPipeline(for layout: ShadowVertexLayout, alphaTested: Bool) -> MTLRenderPipelineState? {
        let key = ShadowPipelineKey(layout: layout, alphaTested: alphaTested)
        return shadowPipelinesLock.withLock { $0[key] }
    }

    private func shadowPipelineOrLog(for layout: ShadowVertexLayout, alphaTested: Bool) -> MTLRenderPipelineState? {
        let key = ShadowPipelineKey(layout: layout, alphaTested: alphaTested)
        if failedShadowPipelinesLock.withLock({ $0.contains(key) }) {
            return nil
        }
        do {
            return try shadowPipeline(for: layout, alphaTested: alphaTested)
        } catch {
            let inserted = failedShadowPipelinesLock.withLock { $0.insert(key).inserted }
            if inserted {
                Self.shadowLogger.error("Failed to compile shadow pipeline (alphaTested=\(alphaTested)): \(error.localizedDescription)")
            }
            return nil
        }
    }

    private func shadowPipeline(for layout: ShadowVertexLayout, alphaTested: Bool) throws -> MTLRenderPipelineState {
        if let cached = cachedShadowPipeline(for: layout, alphaTested: alphaTested) {
            return cached
        }

        let vertexDescriptor = MTLVertexDescriptor()
        vertexDescriptor.attributes[0].format = layout.positionFormat
        vertexDescriptor.attributes[0].offset = layout.positionOffset
        vertexDescriptor.attributes[0].bufferIndex = 0
        if alphaTested, let uvOffset = layout.uvOffset {
            vertexDescriptor.attributes[3].format = layout.uvFormat
            vertexDescriptor.attributes[3].offset = uvOffset
            vertexDescriptor.attributes[3].bufferIndex = 0
        }
        vertexDescriptor.layouts[0].stride = layout.stride
        vertexDescriptor.layouts[0].stepRate = layout.stepRate
        vertexDescriptor.layouts[0].stepFunction = layout.stepFunction

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = alphaTested ? shadowModelVertexFunction : shadowOpaqueVertexFunction
        descriptor.fragmentFunction = alphaTested ? shadowModelFragmentFunction : nil
        descriptor.vertexDescriptor = vertexDescriptor
        descriptor.depthAttachmentPixelFormat = .depth32Float

        let state = try device.makeRenderPipelineState(descriptor: descriptor)
        let key = ShadowPipelineKey(layout: layout, alphaTested: alphaTested)
        return shadowPipelinesLock.withLock { cache in
            if let existing = cache[key] { return existing }
            cache[key] = state
            return state
        }
    }
}

extension GothicEnvironment {
    private struct PipelineFactory {
        let device: MTLDevice
        let library: MTLLibrary
        let depthStencilPixelFormat: MTLPixelFormat
        let sampleCount: Int

        func pipeline(
            _ vertex: String,
            _ fragment: String,
            descriptor: MTLVertexDescriptor? = nil,
            additive: Bool = false
        ) throws -> MTLRenderPipelineState {
            guard let v = library.makeFunction(name: vertex), let f = library.makeFunction(name: fragment) else {
                throw MetalError.shaderFunctionNotFound("\(vertex)/\(fragment)")
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = v
            desc.fragmentFunction = f
            desc.vertexDescriptor = descriptor
            desc.colorAttachments[0].pixelFormat = BloomPostProcessor.scenePixelFormat
            desc.depthAttachmentPixelFormat = depthStencilPixelFormat
            desc.rasterSampleCount = sampleCount
            if additive {
                desc.colorAttachments[0].isBlendingEnabled = true
                desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
                desc.colorAttachments[0].destinationRGBBlendFactor = .one
                desc.colorAttachments[0].sourceAlphaBlendFactor = .zero
                desc.colorAttachments[0].destinationAlphaBlendFactor = .one
            }
            return try device.makeRenderPipelineState(descriptor: desc)
        }

        func shadowPipeline(vertex: String, fragment: String?, layout: MTLVertexDescriptor) throws -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            guard let function = library.makeFunction(name: vertex) else { throw MetalError.shaderFunctionNotFound(vertex) }
            desc.vertexFunction = function
            if let fragment {
                guard let function = library.makeFunction(name: fragment) else { throw MetalError.shaderFunctionNotFound(fragment) }
                desc.fragmentFunction = function
            }
            desc.vertexDescriptor = layout
            desc.depthAttachmentPixelFormat = .depth32Float
            return try device.makeRenderPipelineState(descriptor: desc)
        }
    }
}
