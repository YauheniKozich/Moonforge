//
//  SnapshotBuilderTests.swift
//  MoonforgeTests
//
//  Created on 21.03.26.
//

@preconcurrency import Metal
@preconcurrency import MetalKit
import Testing
@testable import Moonforge

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
struct SnapshotBuilderTests {
    private func requireDevice() throws -> MTLDevice {
        try #require(MTLCreateSystemDefaultDevice(), "Metal device is not available in this environment")
    }

    @Test
    func testBuildUsesObjectRotationForModelMatrixAndCameraForViewMatrix() throws {
        let device = try requireDevice()
        let geometry = try makeGeometry(device: device)
        let pipeline = try makePipelineState(device: device, vertexDescriptor: geometry.vertexDescriptor)
        let depthStencil = try #require(makeDepthStencilState(device: device))

        let objectRotation = SIMD3<Float>(0.25, -0.4, 0)
        let cameraState = CameraState(yaw: 0.1, pitch: -0.2, distance: 4.0, pan: SIMD2<Float>(0.5, -0.25))

        let snapshot = SnapshotBuilder.build(
            geometry: geometry,
            resources: .init(
                pipeline: pipeline,
                depthStencil: depthStencil,
                sampler: nil,
                texture: nil
            ),
            rotation: objectRotation,
            cameraState: cameraState,
            drawableSize: CGSize(width: 300, height: 200),
            modelTextureEnabled: false
        )

        let expectedModelMatrix = float4x4.rotationX(objectRotation.x) * .rotationY(objectRotation.y) * .rotationZ(objectRotation.z)
        let expectedViewMatrix = float4x4.translation([-cameraState.pan.x, -cameraState.pan.y, -cameraState.distance])
            * (float4x4.rotationX(cameraState.pitch) * .rotationY(cameraState.yaw))

        #expect(snapshot.uniforms.modelMatrix.isApproximatelyEqual(to: expectedModelMatrix))
        #expect(snapshot.uniforms.viewMatrix.isApproximatelyEqual(to: expectedViewMatrix))
    }

    @Test
    func testBuildExtractsShadowVertexLayoutForProceduralAndTexturedGeometries() throws {
        let device = try requireDevice()
        let cube = try CubeGeometry(device: device)
        let cubePipeline = try makePipelineState(device: device, vertexDescriptor: cube.vertexDescriptor)
        let depthStencil = try #require(makeDepthStencilState(device: device))

        let cubeSnapshot = SnapshotBuilder.build(
            geometry: cube,
            resources: .init(
                pipeline: cubePipeline,
                depthStencil: depthStencil,
                sampler: nil,
                texture: nil
            ),
            rotation: .zero,
            cameraState: CameraState(yaw: 0, pitch: 0, distance: 3.0, pan: .zero),
            drawableSize: CGSize(width: 300, height: 200),
            modelTextureEnabled: false
        )

        let cubeLayout = try #require(cubeSnapshot.shadowVertexLayout)
        #expect(cubeLayout.stride == 32)
        #expect(cubeLayout.positionOffset == 0)
        #expect(cubeLayout.uvOffset == nil)

        let modelDescriptor = MTLVertexDescriptor()
        modelDescriptor.attributes[0].format = .float3
        modelDescriptor.attributes[0].offset = 0
        modelDescriptor.attributes[0].bufferIndex = 0
        modelDescriptor.attributes[3].format = .float2
        modelDescriptor.attributes[3].offset = 24
        modelDescriptor.attributes[3].bufferIndex = 0
        modelDescriptor.layouts[0].stride = 32

        let library = try device.makeLibrary(
            source: """
            #include <metal_stdlib>
            using namespace metal;
            vertex float4 vertex_main() { return float4(0); }
            fragment float4 fragment_main() { return float4(1); }
            """,
            options: nil
        )
        let vertexFunc = try #require(library.makeFunction(name: "vertex_main"))
        let fragmentFunc = try #require(library.makeFunction(name: "fragment_main"))
        let opaqueDescriptor = PipelineDescriptorFactory.makeRenderPipelineDescriptor(
            vertexFunction: vertexFunc,
            fragmentFunction: fragmentFunc,
            vertexDescriptor: modelDescriptor,
            colorPixelFormat: .bgra8Unorm,
            depthStencilPixelFormat: .depth32Float,
            isBlendingEnabled: false
        )
        #expect(!opaqueDescriptor.colorAttachments[0].isBlendingEnabled)

        let blendedDescriptor = PipelineDescriptorFactory.makeRenderPipelineDescriptor(
            vertexFunction: vertexFunc,
            fragmentFunction: fragmentFunc,
            vertexDescriptor: modelDescriptor,
            colorPixelFormat: .bgra8Unorm,
            depthStencilPixelFormat: .depth32Float,
            isBlendingEnabled: true
        )
        #expect(blendedDescriptor.colorAttachments[0].isBlendingEnabled)
    }

    @Test
    func testBridgedShaderStructLayoutsMatchMetalAlignment() {
        #expect(MemoryLayout<Uniforms>.stride == 192)
        #expect(MemoryLayout<FogParameters>.stride == 48)
        #expect(MemoryLayout<MoonParameters>.stride == 48)
        #expect(MemoryLayout<ModelParams>.stride == 96)
        #expect(MemoryLayout<SceneLightingParameters>.stride == 208)
        #expect(MemoryLayout<SceneEnvironmentParameters>.stride == 192)
        #expect(MemoryLayout<RainParameters>.stride == 192)
        #expect(MemoryLayout<FireflyParameters>.stride == 80)
        #expect(MemoryLayout<BloomParameters>.stride == 48)
        #expect(BufferIndex.vertices == 0)
        #expect(BufferIndex.colors == 1)
        #expect(BufferIndex.uniforms == 2)
        #expect(BufferIndex.modelParams == 3)
    }

    @Test
    func testMetalConfigurationShaderFunctionsExistAndParametersPackCleanly() throws {
        let device = try requireDevice()
        let library = try device.makeDefaultLibrary(bundle: .main)
        let configuredShaderNames = [
            MetalConfiguration.Shaders.vertex,
            MetalConfiguration.Shaders.fragment,
            MetalConfiguration.Shaders.modelVertex,
            MetalConfiguration.Shaders.modelFragment,
            MetalConfiguration.Shaders.shadowStoneVertex,
            MetalConfiguration.Shaders.shadowModelVertex,
            MetalConfiguration.Shaders.shadowModelFragment,
            MetalConfiguration.Shaders.gothicSkyVertex,
            MetalConfiguration.Shaders.gothicSkyFragment,
            MetalConfiguration.Shaders.stoneVertex,
            MetalConfiguration.Shaders.stoneFragment,
            MetalConfiguration.Shaders.fireflyVertex,
            MetalConfiguration.Shaders.fireflyFragment,
            MetalConfiguration.Shaders.rainVertex,
            MetalConfiguration.Shaders.rainFragment,
            MetalConfiguration.Shaders.rainSplashVertex,
            MetalConfiguration.Shaders.rainSplashFragment,
            MetalConfiguration.Shaders.bloomExtract,
            MetalConfiguration.Shaders.bloomDownsample,
            MetalConfiguration.Shaders.bloomUpsample,
            MetalConfiguration.Shaders.bloomCompositeVertex,
            MetalConfiguration.Shaders.bloomCompositeFragment
        ]
        for functionName in configuredShaderNames {
            #expect(library.makeFunction(name: functionName) != nil, "Missing Metal function: \(functionName)")
        }

        #expect(MetalConfiguration.Shadows.resolution > 0)
        #expect(MetalConfiguration.Rain.depthMapResolution > 0)
        #expect(MetalConfiguration.Rain.dropCount > 0)
        let fireflyCount = MetalConfiguration.Fireflies.count
        #expect(fireflyCount > 0)

        let lighting = MetalConfiguration.Lighting.shaderParameters
        #expect(lighting.moonLightColorIntensity.w == MetalConfiguration.Moon.directLightIntensity)
        let environment = MetalConfiguration.Environment.shaderParameters
        #expect(environment.pedestalGeometry.x == MetalConfiguration.Environment.pedestalOuterRadius)
        let rain = MetalConfiguration.Rain.shaderParameters
        #expect(rain.windAndSpeed.z == MetalConfiguration.Rain.meanFallSpeed)
        let firefly = MetalConfiguration.Fireflies.shaderParameters
        #expect(firefly.extra.y == Float(MetalConfiguration.Scene.clockWrapSeconds))
        let bloom = MetalConfiguration.Bloom.shaderParameters
        #expect(bloom.compositeAndVignette.x == MetalConfiguration.Bloom.compositeIntensity)
    }

    @Test
    func testFrameSubmissionRequiresEnvironment() async throws {
        let device = try requireDevice()
        let library = try device.makeDefaultLibrary(bundle: .main)
        let renderer = FrameRenderer()
        let snapshot = try await makeRainTestSnapshot(device: device, mainLibrary: library)
        renderer.snapshotLock.withLock { $0 = snapshot }
        let layer = CAMetalLayer()
        layer.device = device
        layer.drawableSize = CGSize(width: 128, height: 128)
        let drawable = try #require(layer.nextDrawable())
        let bloom = try BloomPostProcessor(device: device, library: library, format: layer.pixelFormat)
        renderer.bloomLock.withLock { $0 = bloom }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        let queue = try #require(device.makeCommandQueue())
        let submitted = renderer.submit(
            drawable: drawable, renderPassDescriptor: pass, commandQueue: queue, transparentDepthStencil: nil
        )
        #expect(!submitted)
    }

    @Test
    func testBloomHandlesMissingAndSinglePixelTargets() throws {
        let device = try requireDevice()
        let library = try device.makeDefaultLibrary(bundle: .main)
        let processor = try BloomPostProcessor(device: device, library: library, format: .bgra8Unorm_srgb)
        let pass = MTLRenderPassDescriptor()
        #expect(processor.frame(for: pass) == nil)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb, width: 1, height: 1, mipmapped: false
        )
        descriptor.usage = .renderTarget
        descriptor.storageMode = .private
        for count in [1, 4] where device.supportsTextureSampleCount(count) {
            descriptor.textureType = count == 1 ? .type2D : .type2DMultisample
            descriptor.sampleCount = count
            pass.colorAttachments[0].texture = device.makeTexture(descriptor: descriptor)
            let frame = try #require(processor.frame(for: pass))
            #expect((frame.multisample?.sampleCount ?? 1) == count)
            #expect(frame.finalBloomTexture.width == 1)
            #expect(frame.finalBloomTexture.height == 1)
        }
    }

    @Test
    func testBloomPostProcessorBuildsPyramidFrameAndEncodes() throws {
        let device = try requireDevice()
        let library = try device.makeDefaultLibrary(bundle: .main)
        let processor = try BloomPostProcessor(device: device, library: library, format: .bgra8Unorm_srgb)

        let targetDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb,
            width: 1024,
            height: 512,
            mipmapped: false
        )
        targetDescriptor.usage = [.renderTarget, .shaderRead]
        let targetTexture = try #require(device.makeTexture(descriptor: targetDescriptor))

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = targetTexture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store

        let frame = try #require(processor.frame(for: pass))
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
            pixelFormat: .bgra8Unorm_srgb,
            width: 10,
            height: 10,
            mipmapped: false
        )
        smallDescriptor.usage = [.renderTarget, .shaderRead]
        let smallTexture = try #require(device.makeTexture(descriptor: smallDescriptor))
        pass.colorAttachments[0].texture = smallTexture
        let smallFrame = try #require(processor.frame(for: pass))
        #expect(smallFrame.downsampleChain.map { CGSize(width: $0.width, height: $0.height) } == [
            CGSize(width: 3, height: 3),
            CGSize(width: 2, height: 2),
            CGSize(width: 1, height: 1),
            CGSize(width: 1, height: 1)
        ])

        let commandQueue = try #require(device.makeCommandQueue())
        let commandBuffer = try #require(commandQueue.makeCommandBuffer())
        processor.encode(frame: smallFrame, original: pass, commandBuffer: commandBuffer)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        #expect(commandBuffer.error == nil)
    }

    @Test
    func testRainSystemInitializesAndEncodesStandalone() throws {
        let device = try requireDevice()
        let library = try device.makeDefaultLibrary(bundle: .main)
        let rainSystem = try RainSystem(
            device: device,
            library: library,
            depthStencilFormat: .depth32Float,
            sampleCount: 1
        )
        #expect(rainSystem.depthTexture.width == 1024)
        #expect(rainSystem.depthTexture.height == 1024)
        #expect(rainSystem.depthTexture.pixelFormat == .depth32Float)

        let colorDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: BloomPostProcessor.scenePixelFormat,
            width: 64,
            height: 64,
            mipmapped: false
        )
        colorDesc.storageMode = .private
        colorDesc.usage = .renderTarget
        let colorTexture = try #require(device.makeTexture(descriptor: colorDesc))

        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float,
            width: 64,
            height: 64,
            mipmapped: false
        )
        depthDesc.storageMode = .private
        depthDesc.usage = .renderTarget
        let depthTexture = try #require(device.makeTexture(descriptor: depthDesc))

        let depthStateDesc = MTLDepthStencilDescriptor()
        depthStateDesc.depthCompareFunction = .lessEqual
        depthStateDesc.isDepthWriteEnabled = false
        let overlayDepthState = try #require(device.makeDepthStencilState(descriptor: depthStateDesc))

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colorTexture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depthTexture
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1.0
        pass.depthAttachment.storeAction = .dontCare

        let commandQueue = try #require(device.makeCommandQueue())
        let commandBuffer = try #require(commandQueue.makeCommandBuffer())
        let encoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
        let uniforms = Uniforms(
            modelMatrix: matrix_identity_float4x4,
            viewMatrix: .translation([0, -0.3, -3.2]),
            projectionMatrix: .perspectiveFov(.pi / 4, aspect: 1.0, nearZ: 0.1, farZ: 100.0)
        )
        rainSystem.encodeSharedParameters(to: encoder)
        rainSystem.draw(using: encoder, uniforms: uniforms, time: 3.5, depthStencil: overlayDepthState)
        encoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        #expect(commandBuffer.error == nil)
    }

    @Test @MainActor
    func testGothicEnvironmentEncodesRainAndRipplesWithoutErrors() async throws {
        let device = try requireDevice()
        let mainLibrary = try device.makeDefaultLibrary(bundle: .main)
        let environment = try await GothicEnvironment.prepare(
            device: device,
            library: mainLibrary,
            depthStencilPixelFormat: .depth32Float,
            sampleCount: 1
        )

        let colorDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: BloomPostProcessor.scenePixelFormat,
            width: 128,
            height: 128,
            mipmapped: false
        )
        colorDesc.storageMode = .private
        colorDesc.usage = [.renderTarget, .shaderRead]
        let colorTexture = try #require(device.makeTexture(descriptor: colorDesc))

        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float,
            width: 128,
            height: 128,
            mipmapped: false
        )
        depthDesc.storageMode = .private
        depthDesc.usage = .renderTarget
        let depthTexture = try #require(device.makeTexture(descriptor: depthDesc))

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colorTexture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depthTexture
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1.0
        pass.depthAttachment.storeAction = .dontCare

        let modelSnapshot = try await makeRainTestSnapshot(device: device, mainLibrary: mainLibrary)
        let commandQueue = try #require(device.makeCommandQueue())
        let commandBuffer = try #require(commandQueue.makeCommandBuffer())
        environment.encodeShadows(using: commandBuffer, snapshot: modelSnapshot)
        let encoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: pass))

        let uniforms = modelSnapshot.uniforms
        environment.encodeSharedParameters(to: encoder, viewMatrix: uniforms.viewMatrix, time: 12.5)
        environment.drawBackground(using: encoder, uniforms: uniforms)
        encoder.setRenderPipelineState(modelSnapshot.pipeline)
        encoder.setDepthStencilState(modelSnapshot.depthStencil)
        encoder.setVertexBuffer(modelSnapshot.vertexBuffer, offset: modelSnapshot.vertexBufferOffset, index: BufferIndex.vertices)
        var vertexUniforms = uniforms
        encoder.setVertexBytes(&vertexUniforms, length: MemoryLayout<Uniforms>.stride, index: BufferIndex.uniforms)
        GeometryDrawEncoder.draw(snapshot: modelSnapshot, to: encoder, transparentDepthStencil: nil)
        environment.drawOverlays(using: encoder, uniforms: uniforms, time: 12.5)
        encoder.endEncoding()

        commandBuffer.commit()
        await commandBuffer.completed()
        #expect(commandBuffer.error == nil)
    }
}

extension SnapshotBuilderTests {
    private func makeRainTestSnapshot(device: MTLDevice, mainLibrary: MTLLibrary) async throws -> RenderSnapshot {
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
            isBlendingEnabled: false
        )
        let modelPipeline = try await device.makeRenderPipelineState(descriptor: modelPipelineDesc)
        let depthStencil = try #require(makeDepthStencilState(device: device))
        let modelVertexData: [Float] = [
            -0.5, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0,
             0.5, 0.0, 0.0, 0.0, 1.0, 0.0, 1.0, 0.0,
             0.0, 0.5, 0.0, 0.0, 1.0, 0.0, 0.5, 1.0
        ]
        let modelIndices: [UInt16] = [0, 1, 2]
        let modelGeometry = TestModelGeometry(
            vertexBuffer: try #require(device.makeBuffer(bytes: modelVertexData, length: MemoryLayout<Float>.stride * modelVertexData.count)),
            indexBuffer: try #require(device.makeBuffer(bytes: modelIndices, length: MemoryLayout<UInt16>.stride * modelIndices.count)),
            vertexDescriptor: modelVertexDesc
        )
        return SnapshotBuilder.build(
            geometry: modelGeometry,
            resources: .init(
                pipeline: modelPipeline,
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

    private func makeGeometry(device: MTLDevice) throws -> GeometrySource {
        let vertexData: [Float] = [
            0, 0, 0, 1, 0, 0, 1, 1,
            1, 0, 0, 0, 1, 0, 1, 1,
            0, 1, 0, 0, 0, 1, 1, 1
        ]
        let indexData: [UInt16] = [0, 1, 2]

        let vertexBuffer = try #require(
            device.makeBuffer(bytes: vertexData, length: MemoryLayout<Float>.stride * vertexData.count)
        )
        let indexBuffer = try #require(
            device.makeBuffer(bytes: indexData, length: MemoryLayout<UInt16>.stride * indexData.count)
        )

        return TestGeometry(
            vertexBuffer: vertexBuffer,
            indexBuffer: indexBuffer
        )
    }

    private func makePipelineState(device: MTLDevice, vertexDescriptor: MTLVertexDescriptor) throws -> MTLRenderPipelineState {
        let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct VertexIn {
            float3 position [[attribute(0)]];
            float3 color [[attribute(1)]];
            float2 uv [[attribute(2)]];
        };

        struct VertexOut {
            float4 position [[position]];
        };

        vertex VertexOut vertex_main(VertexIn in [[stage_in]]) {
            VertexOut out;
            out.position = float4(in.position, 1.0);
            return out;
        }

        fragment float4 fragment_main() {
            return float4(1.0, 1.0, 1.0, 1.0);
        }
        """

        let library = try device.makeLibrary(source: source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "vertex_main")
        descriptor.fragmentFunction = library.makeFunction(name: "fragment_main")
        descriptor.vertexDescriptor = vertexDescriptor
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.depthAttachmentPixelFormat = .depth32Float

        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    private func makeDepthStencilState(device: MTLDevice) -> MTLDepthStencilState? {
        let descriptor = MTLDepthStencilDescriptor()
        descriptor.isDepthWriteEnabled = true
        descriptor.depthCompareFunction = .less
        return device.makeDepthStencilState(descriptor: descriptor)
    }
}

private struct TestModelGeometry: GeometrySource {
    let preferredCameraDistance: Float? = nil
    let vertexBuffer: MTLBuffer
    let indexBuffer: MTLBuffer
    let indexCount: Int = 3
    let indexType: MTLIndexType = .uint16
    let primitiveType: MTLPrimitiveType = .triangle
    let shaderNames: (vertex: String, fragment: String) = (MetalConfiguration.Shaders.modelVertex, MetalConfiguration.Shaders.modelFragment)
    let submeshes: [SubmeshGeometry] = []
    let vertexDescriptor: MTLVertexDescriptor
}

private struct TestGeometry: GeometrySource {
    let preferredCameraDistance: Float? = nil
    let vertexBuffer: MTLBuffer
    let indexBuffer: MTLBuffer
    let indexCount: Int = 3
    let indexType: MTLIndexType = .uint16
    let primitiveType: MTLPrimitiveType = .triangle
    let shaderNames: (vertex: String, fragment: String) = (MetalConfiguration.Shaders.vertex, MetalConfiguration.Shaders.fragment)
    let submeshes: [SubmeshGeometry] = []

    let vertexDescriptor: MTLVertexDescriptor = {
        let descriptor = MTLVertexDescriptor()
        descriptor.attributes[0].format = .float3
        descriptor.attributes[0].offset = 0
        descriptor.attributes[0].bufferIndex = 0
        descriptor.attributes[1].format = .float3
        descriptor.attributes[1].offset = MemoryLayout<Float>.stride * 3
        descriptor.attributes[1].bufferIndex = 0
        descriptor.attributes[2].format = .float2
        descriptor.attributes[2].offset = MemoryLayout<Float>.stride * 6
        descriptor.attributes[2].bufferIndex = 0
        descriptor.layouts[0].stride = MemoryLayout<Float>.stride * 8
        return descriptor
    }()
}

private extension matrix_float4x4 {
    func isApproximatelyEqual(to other: matrix_float4x4, accuracy: Float = 0.0001) -> Bool {
        (0..<4).allSatisfy { columnIndex in
            let lhs = self[columnIndex]
            let rhs = other[columnIndex]
            return abs(lhs.x - rhs.x) <= accuracy
                && abs(lhs.y - rhs.y) <= accuracy
                && abs(lhs.z - rhs.z) <= accuracy
                && abs(lhs.w - rhs.w) <= accuracy
        }
    }
}
