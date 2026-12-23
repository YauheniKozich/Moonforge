import Metal
import MetalKit
@testable import Moonforge
import QuartzCore
import simd
import Testing

@Suite("Bloom and Environment")
struct BloomAndEnvironmentTests {
    private func requireDevice() throws -> MTLDevice {
        try #require(MTLCreateSystemDefaultDevice())
    }

    @Test @MainActor
    func testBloomHandlesMissingAndSinglePixelTargets() throws {
        let device = try requireDevice()
        let library = try device.makeDefaultLibrary(bundle: .main)
        for count in [1, 4] where device.supportsTextureSampleCount(count) {
            let processor = try BloomPostProcessor(
                device: device, library: library, format: .bgra8Unorm_srgb, sceneSampleCount: count
            )
            #expect(processor.frame(for: .zero) == nil)
            let frame = try #require(processor.frame(for: CGSize(width: 1, height: 1)))
            let scene = processor.scenePass(frame: frame, clearColor: MTLClearColor())
            #expect(scene.colorAttachments[0].texture?.sampleCount == count)
            #expect(scene.colorAttachments[0].storeAction == (count == 1 ? .store : .multisampleResolve))
            #expect(scene.depthAttachment.texture?.sampleCount == count)
            #expect(scene.depthAttachment.storeAction == .dontCare)
            #expect(frame.depth.pixelFormat == .depth32Float)
            #expect(frame.depth.storageMode == (device.supportsFamily(.apple1) ? .memoryless : .private))
            #expect(frame.scene.sampleCount == 1)
            #expect(frame.scene.storageMode == .private)
            if count > 1 {
                #expect(scene.colorAttachments[0].resolveTexture === frame.scene)
                #expect(frame.multisample?.storageMode == frame.depth.storageMode)
            }
            #expect(frame.finalBloomTexture.width == 1)
            #expect(frame.finalBloomTexture.height == 1)
        }
    }

    @Test @MainActor
    func testBloomPostProcessorBuildsPyramidFrameAndEncodes() throws {
        let device = try requireDevice()
        let library = try device.makeDefaultLibrary(bundle: .main)
        let processor = try BloomPostProcessor(
            device: device, library: library, format: .bgra8Unorm_srgb, sceneSampleCount: 1
        )

        let frame = try #require(processor.frame(for: CGSize(width: 1024, height: 512)))
        #expect(frame.downsampleChain.map { CGSize(width: $0.width, height: $0.height) } == [
            CGSize(width: 256, height: 128),
            CGSize(width: 128, height: 64),
            CGSize(width: 64, height: 32),
            CGSize(width: 32, height: 16)
        ])
        #expect(frame.upsampleChain.map { CGSize(width: $0.width, height: $0.height) } == [
            CGSize(width: 256, height: 128),
            CGSize(width: 128, height: 64),
            CGSize(width: 64, height: 32)
        ])
        #expect(frame.finalBloomTexture === frame.upsampleChain[0])

        let smallDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb, width: 10, height: 10, mipmapped: false
        )
        smallDescriptor.usage = [.renderTarget, .shaderRead]
        let smallTexture = try #require(device.makeTexture(descriptor: smallDescriptor))
        let smallFrame = try #require(processor.frame(for: CGSize(width: 10, height: 10)))
        #expect(smallFrame.downsampleChain.map { CGSize(width: $0.width, height: $0.height) } == [
            CGSize(width: 3, height: 3),
            CGSize(width: 2, height: 2),
            CGSize(width: 1, height: 1),
            CGSize(width: 1, height: 1)
        ])

        let commandQueue = try #require(device.makeCommandQueue())
        let commandBuffer = try #require(commandQueue.makeCommandBuffer())
        #expect(processor.encodePyramid(frame: smallFrame, commandBuffer: commandBuffer))
        #expect(processor.encodeComposite(frame: smallFrame, target: smallTexture, commandBuffer: commandBuffer))
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        #expect(commandBuffer.error == nil)
    }

    @Test
    func testRainSystemInitializesAndEncodesStandalone() throws {
        let device = try requireDevice()
        let library = try device.makeDefaultLibrary(bundle: .main)
        let rainSystem = try RainSystem(
            device: device, library: library, depthStencilFormat: .depth32Float, sampleCount: 1
        )
        #expect(rainSystem.depthTexture.width == 1024)
        #expect(rainSystem.depthTexture.height == 1024)
        #expect(rainSystem.depthTexture.pixelFormat == .depth32Float)

        let colorTexture = try makePrivateRenderTarget(device: device, format: BloomPostProcessor.scenePixelFormat, size: 64)
        let depthTexture = try makePrivateRenderTarget(device: device, format: .depth32Float, size: 64)
        let overlayDepthState = try makeOverlayDepthState(device: device)
        let shadowSampler = try makeComparisonSampler(device: device)

        let commandQueue = try #require(device.makeCommandQueue())
        let commandBuffer = try #require(commandQueue.makeCommandBuffer())
        try encodeStandaloneRainPass(
            commandBuffer: commandBuffer,
            rainSystem: rainSystem,
            colorTexture: colorTexture,
            depthTexture: depthTexture,
            overlayDepthState: overlayDepthState,
            shadowSampler: shadowSampler
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        #expect(commandBuffer.error == nil)
    }

    @Test @MainActor
    func testLateDrawableAcquisitionRecoversAfterMissingDrawable() async throws {
        let device = try requireDevice()
        let library = try device.makeDefaultLibrary(bundle: .main)
        let queue = try #require(device.makeCommandQueue())
        let renderer = FrameRenderer()
        let snapshot = try await makeRainTestSnapshot(device: device, mainLibrary: library)
        let environment = try await GothicEnvironment.prepare(
            commandQueue: queue, library: library, depthStencilPixelFormat: .depth32Float, sampleCount: 1
        )
        let layer = CAMetalLayer()
        layer.device = device
        layer.drawableSize = CGSize(width: 128, height: 128)
        let bloom = try BloomPostProcessor(device: device, library: library, format: layer.pixelFormat, sceneSampleCount: 1)
        renderer.environmentLock.withLock { $0 = environment }
        renderer.snapshotLock.withLock { $0 = snapshot }
        renderer.bloom = bloom

        var requests = 0
        func submit(_ size: CGSize) -> Bool {
            renderer.submit(size: size, clearColor: MTLClearColor(), commandQueue: queue, transparentDepthStencil: nil) {
                requests += 1
                guard requests > 1, let drawable = layer.nextDrawable() else { return nil }
                return (drawable, drawable.texture)
            }
        }
        #expect(!submit(.zero))
        #expect(requests == 0)
        #expect(!submit(layer.drawableSize))
        #expect(requests == 1)
        #expect(submit(layer.drawableSize))
        #expect(requests == 2)
    }

    @Test @MainActor
    func testGothicEnvironmentEncodesRainAndRipplesWithoutErrors() async throws {
        let device = try requireDevice()
        let mainLibrary = try device.makeDefaultLibrary(bundle: .main)
        let commandQueue = try #require(device.makeCommandQueue())
        let samples = MetalConfiguration.Scene.sampleCount(for: device)
        #expect(samples == (device.supportsTextureSampleCount(4) ? 4 : 1))
        let environment = try await GothicEnvironment.prepare(
            commandQueue: commandQueue, library: mainLibrary, depthStencilPixelFormat: .depth32Float, sampleCount: samples
        )
        let processor = try BloomPostProcessor(
            device: device, library: mainLibrary, format: .bgra8Unorm_srgb, sceneSampleCount: samples
        )
        let target = try makeSharedTarget(device: device, size: 128)
        let frame = try #require(processor.frame(for: CGSize(width: 128, height: 128)))
        let modelSnapshot = try await makeRainTestSnapshot(device: device, mainLibrary: mainLibrary, sampleCount: samples)

        let reference = processor.scenePass(frame: frame, clearColor: MTLClearColor())
        reference.depthAttachment.texture = try makePrivateDepthTarget(device: device, size: 128, samples: samples)

        let renderContext = SceneRenderContext(
            commandQueue: commandQueue, environment: environment,
            processor: processor, frame: frame, snapshot: modelSnapshot, target: target
        )
        let baseline = try await renderScene(pass: reference, context: renderContext)
        #expect(Set(stride(from: 0, to: baseline.count, by: 4).map { baseline[$0] }).count > 1)
        let actual = try await renderScene(
            pass: processor.scenePass(frame: frame, clearColor: MTLClearColor()),
            context: renderContext
        )
        #expect(actual.elementsEqual(baseline))
    }
}

// MARK: - Helpers

extension BloomAndEnvironmentTests {
    private func makePrivateRenderTarget(device: MTLDevice, format: MTLPixelFormat, size: Int) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size, height: size, mipmapped: false)
        desc.storageMode = .private
        desc.usage = .renderTarget
        return try #require(device.makeTexture(descriptor: desc))
    }

    private func makeSharedTarget(device: MTLDevice, size: Int) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb, width: size, height: size, mipmapped: false
        )
        desc.storageMode = .shared
        desc.usage = .renderTarget
        return try #require(device.makeTexture(descriptor: desc))
    }

    private func makePrivateDepthTarget(device: MTLDevice, size: Int, samples: Int) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: size, height: size, mipmapped: false
        )
        desc.textureType = samples > 1 ? .type2DMultisample : .type2D
        desc.sampleCount = samples
        desc.storageMode = .private
        desc.usage = .renderTarget
        return try #require(device.makeTexture(descriptor: desc))
    }

    private func makeOverlayDepthState(device: MTLDevice) throws -> MTLDepthStencilState {
        let desc = MTLDepthStencilDescriptor()
        desc.depthCompareFunction = .lessEqual
        desc.isDepthWriteEnabled = false
        return try #require(device.makeDepthStencilState(descriptor: desc))
    }

    private func makeComparisonSampler(device: MTLDevice) throws -> MTLSamplerState {
        let comparison = MTLSamplerDescriptor()
        comparison.compareFunction = .lessEqual
        return try #require(device.makeSamplerState(descriptor: comparison))
    }

    private func encodeStandaloneRainPass(
        commandBuffer: MTLCommandBuffer,
        rainSystem: RainSystem,
        colorTexture: MTLTexture,
        depthTexture: MTLTexture,
        overlayDepthState: MTLDepthStencilState,
        shadowSampler: MTLSamplerState
    ) throws {
        let emptyDepth = MTLRenderPassDescriptor()
        emptyDepth.depthAttachment.texture = rainSystem.depthTexture
        emptyDepth.depthAttachment.loadAction = .clear
        emptyDepth.depthAttachment.clearDepth = 1
        emptyDepth.depthAttachment.storeAction = .store
        try #require(commandBuffer.makeRenderCommandEncoder(descriptor: emptyDepth)).endEncoding()

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colorTexture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depthTexture
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1.0
        pass.depthAttachment.storeAction = .dontCare

        let encoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
        let uniforms = Uniforms(
            modelMatrix: matrix_identity_float4x4,
            viewMatrix: .translation([0, -0.3, -3.2]),
            projectionMatrix: .perspectiveFov(.pi / 4, aspect: 1.0, nearZ: 0.1, farZ: 100.0)
        )
        var lightMatrix = matrix_identity_float4x4
        var time: Float = 3.5
        var fog = MetalConfiguration.Fog.shaderParameters(cameraPosition: simd_inverse(uniforms.viewMatrix).columns.3)
        var moon = MetalConfiguration.Moon.shaderParameters
        var lighting = MetalConfiguration.Lighting.shaderParameters(time: time)
        encoder.setFragmentBytes(&lightMatrix, length: MemoryLayout<simd_float4x4>.stride, index: 4)
        encoder.setFragmentBytes(&time, length: MemoryLayout<Float>.stride, index: 5)
        encoder.setFragmentBytes(&fog, length: MemoryLayout<FogParameters>.stride, index: 6)
        encoder.setFragmentBytes(&moon, length: MemoryLayout<MoonParameters>.stride, index: 7)
        encoder.setFragmentBytes(&lighting, length: MemoryLayout<SceneLightingParameters>.stride, index: 9)
        encoder.setFragmentTexture(rainSystem.depthTexture, index: 5)
        encoder.setFragmentSamplerState(shadowSampler, index: 1)
        rainSystem.encodeSharedParameters(to: encoder)
        rainSystem.draw(using: encoder, uniforms: uniforms, time: 3.5, depthStencil: overlayDepthState)
        encoder.endEncoding()
    }

    private struct SceneRenderContext {
        let commandQueue: MTLCommandQueue
        let environment: GothicEnvironment
        let processor: BloomPostProcessor
        let frame: BloomPostProcessor.Frame
        let snapshot: RenderSnapshot
        let target: MTLTexture
    }

    @MainActor
    private func renderScene(
        pass: MTLRenderPassDescriptor,
        context: SceneRenderContext
    ) async throws -> [UInt8] {
        let commandBuffer = try #require(context.commandQueue.makeCommandBuffer())
        context.environment.encodeShadows(using: commandBuffer, snapshot: context.snapshot)
        let encoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
        let uniforms = context.snapshot.uniforms
        context.environment.encodeSharedParameters(to: encoder, viewMatrix: uniforms.viewMatrix, time: 12.5)
        context.environment.drawBackground(using: encoder, uniforms: uniforms)
        context.environment.drawSky(using: encoder, uniforms: uniforms)
        encoder.setRenderPipelineState(context.snapshot.pipeline)
        encoder.setDepthStencilState(context.snapshot.depthStencil)
        encoder.setVertexBuffer(
            context.snapshot.vertexBuffer,
            offset: context.snapshot.vertexBufferOffset,
            index: BufferIndex.vertices
        )
        var vertexUniforms = uniforms
        encoder.setVertexBytes(&vertexUniforms, length: MemoryLayout<Uniforms>.stride, index: BufferIndex.uniforms)
        GeometryDrawEncoder.draw(
            snapshot: context.snapshot, to: encoder,
            materialFallback: context.environment.materialFallback, transparentDepthStencil: nil
        )
        context.environment.drawOverlays(using: encoder, uniforms: uniforms, time: 12.5)
        encoder.endEncoding()
        try #require(context.processor.encodePyramid(frame: context.frame, commandBuffer: commandBuffer))
        try #require(context.processor.encodeComposite(
            frame: context.frame, target: context.target, commandBuffer: commandBuffer
        ))

        await withCheckedContinuation { continuation in
            commandBuffer.addCompletedHandler { _ in continuation.resume() }
            commandBuffer.commit()
        }
        if let error = commandBuffer.error { throw error }
        let stride = context.target.width * 4
        var pixels = [UInt8](repeating: 0, count: stride * context.target.height)
        let region = MTLRegionMake2D(0, 0, context.target.width, context.target.height)
        context.target.getBytes(&pixels, bytesPerRow: stride, from: region, mipmapLevel: 0)
        return pixels
    }

    private func makeRainTestSnapshot(device: MTLDevice, mainLibrary: MTLLibrary, sampleCount: Int = 1) async throws -> RenderSnapshot {
        let modelVertexDesc = MTLVertexDescriptor()
        modelVertexDesc.attributes[0].format = .float3
        modelVertexDesc.attributes[0].offset = 0
        modelVertexDesc.attributes[0].bufferIndex = 0
        modelVertexDesc.attributes[2].format = .float3
        modelVertexDesc.attributes[2].offset = MemoryLayout<Float>.stride * 3
        modelVertexDesc.attributes[2].bufferIndex = 0
        modelVertexDesc.attributes[3].format = .float2
        modelVertexDesc.attributes[3].offset = MemoryLayout<Float>.stride * 6
        modelVertexDesc.attributes[3].bufferIndex = 0
        modelVertexDesc.layouts[0].stride = MemoryLayout<Float>.stride * 8

        let modelVertexFunc = try #require(mainLibrary.makeFunction(name: MetalConfiguration.Shaders.modelVertex))
        let modelFragmentFunc = try #require(mainLibrary.makeFunction(name: MetalConfiguration.Shaders.modelFragment))
        let modelPipelineDesc = PipelineDescriptorFactory.makeRenderPipelineDescriptor(
            vertexFunction: modelVertexFunc,
            fragmentFunction: modelFragmentFunc,
            vertexDescriptor: modelVertexDesc,
            colorPixelFormat: BloomPostProcessor.scenePixelFormat,
            depthStencilPixelFormat: .depth32Float,
            sampleCount: sampleCount,
            isBlendingEnabled: false
        )
        let modelPipeline = try await device.makeRenderPipelineState(descriptor: modelPipelineDesc)
        let depthDesc = MTLDepthStencilDescriptor()
        depthDesc.isDepthWriteEnabled = true
        depthDesc.depthCompareFunction = .less
        let depthStencil = try #require(device.makeDepthStencilState(descriptor: depthDesc))
        let modelVertexData: [Float] = [
            -0.5, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0,
             0.5, 0.0, 0.0, 0.0, 1.0, 0.0, 1.0, 0.0,
             0.0, 0.5, 0.0, 0.0, 1.0, 0.0, 0.5, 1.0
        ]
        let modelIndices: [UInt16] = [0, 1, 2]
        let modelGeometry = EnvTestModelGeometry(
            vertexBuffer: try #require(device.makeBuffer(bytes: modelVertexData, length: MemoryLayout<Float>.stride * modelVertexData.count)),
            indexBuffer: try #require(device.makeBuffer(bytes: modelIndices, length: MemoryLayout<UInt16>.stride * modelIndices.count)),
            vertexDescriptor: modelVertexDesc
        )
        return SnapshotBuilder.build(
            geometry: modelGeometry,
            resources: .init(
                pipeline: modelPipeline,
                opaquePipeline: nil,
                depthStencil: depthStencil,
                sampler: nil,
                texture: nil
            ),
            rotation: .zero,
            cameraState: CameraState(yaw: 0, pitch: 0.2, distance: 3.2, pan: .zero),
            drawableSize: CGSize(width: 128, height: 128),
            modelTextureEnabled: false
        )
    }
}

private struct EnvTestModelGeometry: GeometrySource {
    let preferredCameraDistance: Float? = nil
    let vertexBuffer: MTLBuffer
    let indexBuffer: MTLBuffer
    let indexCount: Int = 3
    let indexType: MTLIndexType = .uint16
    let primitiveType: MTLPrimitiveType = .triangle
    let shaderNames: (vertex: String, fragment: String) = (
        MetalConfiguration.Shaders.modelVertex,
        MetalConfiguration.Shaders.modelFragment
    )
    var submeshes: [SubmeshGeometry] {
        [SubmeshGeometry(vertexBuffer: vertexBuffer, indexBuffer: indexBuffer, indexCount: indexCount, indexType: indexType)]
    }
    let vertexDescriptor: MTLVertexDescriptor
}
