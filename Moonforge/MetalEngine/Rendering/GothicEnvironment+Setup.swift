@preconcurrency import MetalKit
import simd

extension GothicEnvironment {
    static func makeDefaultMoonState() -> MoonState {
        let defaultAzimuth = MetalConfiguration.Moon.azimuth
        let defaultElevation = MetalConfiguration.Moon.elevation
        return MoonState(
            azimuth: defaultAzimuth,
            elevation: defaultElevation,
            lightMatrix: makeLightMatrix(azimuth: defaultAzimuth, elevation: defaultElevation),
            parameters: MetalConfiguration.Moon.shaderParameters(
                azimuth: defaultAzimuth, elevation: defaultElevation
            )
        )
    }

    struct StoneGeometryBuffers {
        let buffer: MTLBuffer
        let wallVertexCount: Int
        let floorVertexCount: Int
        let totalVertexCount: Int
    }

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
        guard let panoramaURL = Bundle.main.url(
            forResource: envConfig.panoramaTextureName,
            withExtension: envConfig.textureExtension
        ) else {
            throw MetalError.modelLoadingFailed("\(envConfig.panoramaTextureName).\(envConfig.textureExtension) is missing")
        }
        guard let moonURL = Bundle.main.url(
            forResource: envConfig.moonAtlasTextureName,
            withExtension: envConfig.textureExtension
        ) else {
            throw MetalError.modelLoadingFailed("\(envConfig.moonAtlasTextureName).\(envConfig.textureExtension) is missing")
        }
        guard let stoneURL = Bundle.main.url(
            forResource: envConfig.stoneTextureName,
            withExtension: envConfig.textureExtension
        ) else {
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
        environment.prepareModelShadowPipeline()
        try Task.checkCancellation()
        return environment
    }

    static func loadEnvironmentTexture(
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

    static func buildStoneGeometry(device: MTLDevice) throws -> StoneGeometryBuffers {
        try Task.checkCancellation()
        var builder = StoneMeshBuilder()
        let mesh = builder.build()
        var wallVertices: [StoneVertex] = []
        var floorVertices: [StoneVertex] = []
        wallVertices.reserveCapacity(mesh.count)
        floorVertices.reserveCapacity(mesh.count)
        for index in stride(from: 0, to: mesh.count, by: 3) {
            let vertA = mesh[index]
            let vertB = mesh[index + 1]
            let vertC = mesh[index + 2]
            let isHorizontalStone = vertA.tint.x >= 0 && vertA.tint.x <= 1 && vertA.normal.y > 0.5
                && vertB.tint.x >= 0 && vertB.tint.x <= 1 && vertB.normal.y > 0.5
                && vertC.tint.x >= 0 && vertC.tint.x <= 1 && vertC.normal.y > 0.5
            if isHorizontalStone {
                floorVertices.append(contentsOf: [vertA, vertB, vertC])
            } else {
                wallVertices.append(contentsOf: [vertA, vertB, vertC])
            }
        }
        let orderedMesh = wallVertices + floorVertices
        guard let buffer = device.makeBuffer(
            bytes: orderedMesh,
            length: orderedMesh.count * MemoryLayout<StoneVertex>.stride,
            options: .storageModeShared
        ) else {
            throw MetalError.bufferCreationFailed
        }
        return StoneGeometryBuffers(
            buffer: buffer,
            wallVertexCount: wallVertices.count,
            floorVertexCount: floorVertices.count,
            totalVertexCount: orderedMesh.count
        )
    }

    static func makeMaterialFallback(device: MTLDevice) throws -> MTLTexture {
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

    static func makeStoneNoise(commandQueue: MTLCommandQueue, library: MTLLibrary) async throws -> MTLTexture {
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

    static func makeEnvironmentCubemap(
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
}
