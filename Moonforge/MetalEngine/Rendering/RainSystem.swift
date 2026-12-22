@preconcurrency import MetalKit
import simd

/// Sendable invariant: `depthTexture` is private and written before being read
/// within each frame on the renderer's single command queue; `matrix` and pipeline
/// states are immutable after initialization.
final class RainSystem: @unchecked Sendable {
    let depthTexture: MTLTexture
    let matrix: simd_float4x4

    private let rainPipeline: MTLRenderPipelineState
    private let dripPipeline: MTLRenderPipelineState
    private let splashPipeline: MTLRenderPipelineState

    init(device: MTLDevice, library: MTLLibrary, depthStencilFormat: MTLPixelFormat, sampleCount: Int) throws {
        let resolution = MetalConfiguration.Rain.depthMapResolution
        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float,
            width: resolution,
            height: resolution,
            mipmapped: false
        )
        depthDesc.storageMode = .private
        depthDesc.usage = [.renderTarget, .shaderRead]
        guard let depthMap = device.makeTexture(descriptor: depthDesc) else {
            throw MetalError.bufferCreationFailed
        }
        depthMap.label = "Rain depth map"
        depthTexture = depthMap

        matrix = Self.makeRainMatrix()

        func makePremultipliedPipeline(vertex: String, fragment: String) throws -> MTLRenderPipelineState {
            guard let vertexFunction = library.makeFunction(name: vertex),
                  let fragmentFunction = library.makeFunction(name: fragment) else {
                throw MetalError.shaderFunctionNotFound("\(vertex)/\(fragment)")
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragmentFunction
            descriptor.colorAttachments[0].pixelFormat = BloomPostProcessor.scenePixelFormat
            descriptor.depthAttachmentPixelFormat = depthStencilFormat
            descriptor.rasterSampleCount = sampleCount
            descriptor.colorAttachments[0].isBlendingEnabled = true
            descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
            descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
            descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }

        rainPipeline = try makePremultipliedPipeline(
            vertex: MetalConfiguration.Shaders.rainVertex,
            fragment: MetalConfiguration.Shaders.rainFragment
        )
        dripPipeline = try makePremultipliedPipeline(
            vertex: MetalConfiguration.Shaders.cloakDripVertex,
            fragment: MetalConfiguration.Shaders.rainFragment
        )
        splashPipeline = try makePremultipliedPipeline(
            vertex: MetalConfiguration.Shaders.rainSplashVertex,
            fragment: MetalConfiguration.Shaders.rainSplashFragment
        )
    }

    private static func makeRainMatrix() -> simd_float4x4 {
        let wind = MetalConfiguration.Rain.windVelocityXZ
        let rainTravelDir = simd_normalize(SIMD3<Float>(wind.x, -MetalConfiguration.Rain.meanFallSpeed, wind.y))
        let rainBack = -rainTravelDir
        let rainRefUp = SIMD3<Float>(0, 0, -1)
        let rainRight = simd_normalize(simd_cross(rainRefUp, rainBack))
        let rainUp = simd_cross(rainBack, rainRight)
        let rainEye = rainBack * MetalConfiguration.Rain.depthEyeDistance
        let rainView = simd_float4x4(columns: (
            SIMD4<Float>(rainRight.x, rainUp.x, rainBack.x, 0),
            SIMD4<Float>(rainRight.y, rainUp.y, rainBack.y, 0),
            SIMD4<Float>(rainRight.z, rainUp.z, rainBack.z, 0),
            SIMD4<Float>(-simd_dot(rainRight, rainEye), -simd_dot(rainUp, rainEye), -simd_dot(rainBack, rainEye), 1)
        ))
        let rainScale: Float = 1.0 / MetalConfiguration.Rain.depthOrthoHalfExtent
        let rainNear = MetalConfiguration.Rain.depthNearZ
        let rainFar = MetalConfiguration.Rain.depthFarZ
        let rainProjection = simd_float4x4(columns: (
            SIMD4<Float>(rainScale, 0, 0, 0),
            SIMD4<Float>(0, rainScale, 0, 0),
            SIMD4<Float>(0, 0, -1.0 / (rainFar - rainNear), 0),
            SIMD4<Float>(0, 0, -rainNear / (rainFar - rainNear), 1)
        ))
        return rainProjection * rainView
    }

    func encodeSharedParameters(to encoder: MTLRenderCommandEncoder) {
        var rainTransform = matrix
        encoder.setFragmentBytes(&rainTransform, length: MemoryLayout<simd_float4x4>.stride, index: 8)
        encoder.setFragmentTexture(depthTexture, index: 8)
    }

    func draw(using encoder: MTLRenderCommandEncoder, uniforms: Uniforms, time: Float, depthStencil: MTLDepthStencilState) {
        encoder.setDepthStencilState(depthStencil)
        var camera = uniforms
        var animationTime = time
        var rainTransform = matrix
        var rainParams = MetalConfiguration.Rain.shaderParameters
        encoder.setVertexBytes(&camera, length: MemoryLayout<Uniforms>.stride, index: 2)
        encoder.setVertexBytes(&animationTime, length: MemoryLayout<Float>.stride, index: 5)
        encoder.setVertexBytes(&rainTransform, length: MemoryLayout<simd_float4x4>.stride, index: 8)
        encoder.setVertexBytes(&rainParams, length: MemoryLayout<RainParameters>.stride, index: 11)
        encoder.setVertexTexture(depthTexture, index: 8)
        encoder.setFragmentBytes(&rainParams, length: MemoryLayout<RainParameters>.stride, index: 11)

        encoder.setRenderPipelineState(rainPipeline)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: MetalConfiguration.Rain.dropCount)

        encoder.setRenderPipelineState(dripPipeline)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: MetalConfiguration.Rain.cloakDripCount)

        encoder.setRenderPipelineState(splashPipeline)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: MetalConfiguration.Rain.splashCount)
    }
}
