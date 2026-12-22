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
    private let shadowCache = OSAllocatedUnfairLock<RenderSnapshot.ShadowKey?>(initialState: nil)
    private let lightMatrix: simd_float4x4
    private let rainSystem: RainSystem

    @concurrent
    static func prepare(
        commandQueue: MTLCommandQueue,
        library: MTLLibrary,
        depthStencilPixelFormat: MTLPixelFormat,
        sampleCount: Int
    ) async throws -> sending GothicEnvironment {
        try Task.checkCancellation()
        let device = commandQueue.device
        let envConfig = MetalConfiguration.Environment.self
        guard let panoramaURL = Bundle.main.url(forResource: envConfig.panoramaTextureName, withExtension: envConfig.textureExtension) else {
            throw MetalError.modelLoadingFailed("\(envConfig.panoramaTextureName).\(envConfig.textureExtension) is missing")
        }
        guard let moonURL = Bundle.main.url(forResource: envConfig.moonAtlasTextureName, withExtension: envConfig.textureExtension) else {
            throw MetalError.modelLoadingFailed("\(envConfig.moonAtlasTextureName).\(envConfig.textureExtension) is missing")
        }
        guard let stoneURL = Bundle.main.url(forResource: envConfig.stoneTextureName, withExtension: envConfig.textureExtension) else {
            throw MetalError.modelLoadingFailed("\(envConfig.stoneTextureName).\(envConfig.textureExtension) is missing")
        }

        async let panoramaTexture = loadEnvironmentTexture(device: device, url: panoramaURL)
        async let moonTexture = loadEnvironmentTexture(device: device, url: moonURL)
        async let stoneTexture = loadEnvironmentTexture(device: device, url: stoneURL)

        let stoneNoise = try await makeStoneNoise(commandQueue: commandQueue, library: library)
        let environmentCubemap = try await makeEnvironmentCubemap(
            commandQueue: commandQueue,
            library: library,
            panorama: panoramaTexture,
            moonAtlas: moonTexture
        )
        let environment = try await GothicEnvironment(
            device: device,
            library: library,
            depthStencilPixelFormat: depthStencilPixelFormat,
            sampleCount: sampleCount,
            panorama: panoramaTexture,
            moonAtlas: moonTexture,
            environmentCubemap: environmentCubemap,
            stoneTexture: stoneTexture,
            stoneNoise: stoneNoise
        )
        try Task.checkCancellation()
        return environment
    }

    private static func loadEnvironmentTexture(
        device: MTLDevice,
        url: URL
    ) async throws -> MTLTexture {
        try Task.checkCancellation()
        let loader = MTKTextureLoader(device: device)
        let texture = try await loader.newTexture(URL: url, options: [
            .SRGB: true,
            .generateMipmaps: true,
            .textureUsage: MTLTextureUsage.shaderRead.rawValue,
            .textureStorageMode: MTLStorageMode.private.rawValue
        ])
        try Task.checkCancellation()
        return texture
    }

    private init(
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
            device: device,
            library: library,
            depthStencilPixelFormat: depthStencilPixelFormat,
            sampleCount: sampleCount
        )
        let descriptor = MTLVertexDescriptor()
        for (index, offset) in [0, 16, 32].enumerated() {
            descriptor.attributes[index].format = .float3
            descriptor.attributes[index].offset = offset
            descriptor.attributes[index].bufferIndex = 0
        }
        descriptor.layouts[0].stride = MemoryLayout<StoneVertex>.stride
        stoneWallPipeline = try factory.pipeline(MetalConfiguration.Shaders.stoneVertex, MetalConfiguration.Shaders.stoneWallFragment, descriptor: descriptor)
        stoneFloorPipeline = try factory.pipeline(MetalConfiguration.Shaders.stoneVertex, MetalConfiguration.Shaders.stoneFloorFragment, descriptor: descriptor)
        shadowStonePipeline = try factory.shadowPipeline(vertex: MetalConfiguration.Shaders.shadowStoneVertex, fragment: nil, layout: descriptor)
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
        lightMatrix = Self.makeLightMatrix()

        rainSystem = try RainSystem(
            device: device,
            library: library,
            depthStencilFormat: depthStencilPixelFormat,
            sampleCount: sampleCount
        )
        skyPipeline = try factory.pipeline(MetalConfiguration.Shaders.gothicSkyVertex, MetalConfiguration.Shaders.gothicSkyFragment)
        fireflyPipeline = try factory.pipeline(MetalConfiguration.Shaders.fireflyVertex, MetalConfiguration.Shaders.fireflyFragment, additive: true)
        (skyDepth, stoneDepth) = try Self.makeDepthStates(device: device)
        sampler = try Self.makeSampler(device: device)

        try Task.checkCancellation()
        var builder = StoneMeshBuilder()
        let mesh = builder.build()
        var wallVertices: [StoneVertex] = []
        var floorVertices: [StoneVertex] = []
        wallVertices.reserveCapacity(mesh.count)
        floorVertices.reserveCapacity(mesh.count)
        for i in stride(from: 0, to: mesh.count, by: 3) {
            let a = mesh[i]
            let b = mesh[i + 1]
            let c = mesh[i + 2]
            let isHorizontalStone = a.tint.x >= 0 && a.tint.x <= 1 && a.normal.y > 0.5
                && b.tint.x >= 0 && b.tint.x <= 1 && b.normal.y > 0.5
                && c.tint.x >= 0 && c.tint.x <= 1 && c.normal.y > 0.5
            if isHorizontalStone {
                floorVertices.append(contentsOf: [a, b, c])
            } else {
                wallVertices.append(contentsOf: [a, b, c])
            }
        }
        wallVertexCount = wallVertices.count
        floorVertexCount = floorVertices.count
        let orderedMesh = wallVertices + floorVertices
        vertexCount = orderedMesh.count
        guard let buffer = device.makeBuffer(bytes: orderedMesh, length: orderedMesh.count * MemoryLayout<StoneVertex>.stride, options: .storageModeShared) else {
            throw MetalError.bufferCreationFailed
        }
        vertices = buffer
    }

    private static func makeMaterialFallback(device: MTLDevice) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw MetalError.textureCreationFailed }
        texture.label = "Unused material map"
        var white = UInt32.max
        texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &white, bytesPerRow: 4)
        return texture
    }

    private static func makeStoneNoise(commandQueue: MTLCommandQueue, library: MTLLibrary) async throws -> MTLTexture {
        try Task.checkCancellation()
        let device = commandQueue.device
        let name = MetalConfiguration.Shaders.stoneNoiseKernel
        guard let kernel = library.makeFunction(name: name) else { throw MetalError.shaderFunctionNotFound(name) }
        let pipeline = try await device.makeComputePipelineState(function: kernel)
        try Task.checkCancellation()
        // Center the lattice at zero. Both floor octaves and the pedestal fit in [-64, 63].
        let size = 128
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float, width: size, height: size, mipmapped: false
        )
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let noise = device.makeTexture(descriptor: descriptor) else { throw MetalError.textureCreationFailed }
        noise.label = "Stone noise lattice"
        guard let buffer = commandQueue.makeCommandBuffer(),
              let encoder = buffer.makeComputeCommandEncoder() else { throw MetalError.bufferCreationFailed }
        encoder.label = "Generate stone noise"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(noise, index: 0)
        encoder.dispatchThreadgroups(
            MTLSize(width: size / 8, height: size / 8, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)
        )
        encoder.endEncoding()
        await withCheckedContinuation { continuation in
            buffer.addCompletedHandler { _ in continuation.resume() }
            buffer.commit()
        }
        try Task.checkCancellation()
        if let error = buffer.error { throw error }
        return noise
    }

    private static func makeEnvironmentCubemap(
        commandQueue: MTLCommandQueue,
        library: MTLLibrary,
        panorama: MTLTexture,
        moonAtlas: MTLTexture
    ) async throws -> MTLTexture {
        try Task.checkCancellation()
        let device = commandQueue.device
        let name = MetalConfiguration.Shaders.environmentBakeKernel
        guard let kernel = library.makeFunction(name: name) else { throw MetalError.shaderFunctionNotFound(name) }
        let pipeline = try await device.makeComputePipelineState(function: kernel)
        try Task.checkCancellation()

        let size = 256
        let descriptor = MTLTextureDescriptor.textureCubeDescriptor(
            pixelFormat: .rgba16Float,
            size: size,
            mipmapped: true
        )
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let cubemap = device.makeTexture(descriptor: descriptor) else { throw MetalError.textureCreationFailed }
        cubemap.label = "Baked environment cubemap"

        guard let buffer = commandQueue.makeCommandBuffer(),
              let encoder = buffer.makeComputeCommandEncoder() else { throw MetalError.bufferCreationFailed }
        encoder.label = "Bake environment cubemap"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(cubemap, index: 0)
        encoder.setTexture(panorama, index: 1)
        encoder.setTexture(moonAtlas, index: 2)
        var fog = MetalConfiguration.Fog.shaderParameters()
        encoder.setBytes(&fog, length: MemoryLayout<FogParameters>.stride, index: 6)
        var moon = MetalConfiguration.Moon.shaderParameters
        encoder.setBytes(&moon, length: MemoryLayout<MoonParameters>.stride, index: 7)
        var lighting = MetalConfiguration.Lighting.shaderParameters(time: 0)
        encoder.setBytes(&lighting, length: MemoryLayout<SceneLightingParameters>.stride, index: 9)
        encoder.dispatchThreadgroups(
            MTLSize(width: size / 8, height: size / 8, depth: 6),
            threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)
        )
        encoder.endEncoding()

        guard let blit = buffer.makeBlitCommandEncoder() else { throw MetalError.bufferCreationFailed }
        blit.label = "Generate environment cubemap mipmaps"
        blit.generateMipmaps(for: cubemap)
        blit.endEncoding()

        await withCheckedContinuation { continuation in
            buffer.addCompletedHandler { _ in continuation.resume() }
            buffer.commit()
        }
        try Task.checkCancellation()
        if let error = buffer.error { throw error }
        return cubemap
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

    private static func makeLightMatrix() -> simd_float4x4 {
        let back = MetalConfiguration.Moon.direction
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

    func encodeSharedParameters(to encoder: MTLRenderCommandEncoder, viewMatrix: simd_float4x4, time: Float) {
        var lightingMatrix = lightMatrix
        encoder.setFragmentBytes(&lightingMatrix, length: MemoryLayout<simd_float4x4>.stride, index: 4)
        var sceneTime = time
        encoder.setFragmentBytes(&sceneTime, length: MemoryLayout<Float>.stride, index: 5)
        var fog = MetalConfiguration.Fog.shaderParameters(cameraPosition: simd_inverse(viewMatrix).columns.3)
        encoder.setFragmentBytes(&fog, length: MemoryLayout<FogParameters>.stride, index: 6)
        var moon = MetalConfiguration.Moon.shaderParameters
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
        encoder.setRenderPipelineState(skyPipeline)
        encoder.setDepthStencilState(skyDepth)
        var inverse = simd_inverse(uniforms.projectionMatrix * uniforms.viewMatrix)
        encoder.setVertexBytes(&inverse, length: MemoryLayout<simd_float4x4>.stride, index: 2)
        encoder.setFragmentTexture(panorama, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.setDepthStencilState(stoneDepth)
        var sceneUniforms = uniforms
        sceneUniforms.modelMatrix = matrix_identity_float4x4
        encoder.setVertexBytes(&sceneUniforms, length: MemoryLayout<Uniforms>.stride, index: 2)
        encoder.setVertexBuffer(vertices, offset: 0, index: 0)
        encoder.setFragmentTexture(stoneTexture, index: 0)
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

    func encodeShadows(using commandBuffer: MTLCommandBuffer, snapshot: RenderSnapshot) {
        // The light and rain projections are fixed for this environment. Only
        // geometry and material inputs affect depth, never the animation clock.
        let key = snapshot.shadowKey
        guard shadowCache.withLock({ $0 != key }) else { return }
        let moonReady = encodeDepthPass(
            using: commandBuffer,
            label: "Moon shadow pass",
            texture: shadowTexture,
            viewProjection: lightMatrix,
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

            if !snapshot.submeshes.isEmpty {
                let usesAlphaTest = shadowLayout.uvOffset != nil
                if let pipeline = try? shadowPipeline(for: shadowLayout, alphaTested: usesAlphaTest) {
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
                } else {
                    complete = false
                }
            } else if let pipeline = try? shadowPipeline(for: shadowLayout, alphaTested: false) {
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBuffer(snapshot.vertexBuffer, offset: snapshot.vertexBufferOffset, index: 0)
                encoder.drawIndexedPrimitives(
                    type: snapshot.primitiveType,
                    indexCount: snapshot.indexCount,
                    indexType: snapshot.indexType,
                    indexBuffer: snapshot.indexBuffer,
                    indexBufferOffset: snapshot.indexBufferOffset
                )
            } else {
                complete = false
            }
        }
        encoder.endEncoding()
        return complete
    }

    private func shadowPipeline(for layout: ShadowVertexLayout, alphaTested: Bool) throws -> MTLRenderPipelineState {
        let key = ShadowPipelineKey(layout: layout, alphaTested: alphaTested)
        if let cached = shadowPipelinesLock.withLock({ $0[key] }) {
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
        return shadowPipelinesLock.withLock { cache in
            if let existing = cache[key] { return existing }
            cache[key] = state
            return state
        }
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
