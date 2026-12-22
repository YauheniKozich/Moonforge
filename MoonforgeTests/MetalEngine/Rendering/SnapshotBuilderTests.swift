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

        let geometryID = UUID()
        func build(rotation: SIMD3<Float>, camera: CameraState, textured: Bool = false,
                   id: UUID) -> RenderSnapshot {
            SnapshotBuilder.build(
                geometry: geometry,
                geometryID: id,
                resources: .init(
                    pipeline: pipeline,
                    opaquePipeline: nil,
                    depthStencil: depthStencil,
                    sampler: nil,
                    texture: nil
                ),
                rotation: rotation,
                cameraState: camera,
                drawableSize: CGSize(width: 300, height: 200),
                modelTextureEnabled: textured
            )
        }

        let snapshot = build(rotation: objectRotation, camera: cameraState, id: geometryID)
        var movedCamera = cameraState
        movedCamera.distance += 1
        #expect(snapshot.shadowKey == build(rotation: objectRotation, camera: movedCamera, id: geometryID).shadowKey)
        #expect(snapshot.shadowKey != build(rotation: .zero, camera: cameraState, id: geometryID).shadowKey)
        #expect(snapshot.shadowKey != build(rotation: objectRotation, camera: cameraState, textured: true, id: geometryID).shadowKey)
        #expect(snapshot.shadowKey != build(rotation: objectRotation, camera: cameraState, id: UUID()).shadowKey)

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
                opaquePipeline: nil,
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
        #expect(blendedDescriptor.colorAttachments[0].writeMask == .all)
    }

    @Test
    func testAlphaTestRequiresNormalizedAlpha() throws {
        let device = try requireDevice()
        let geometry = try makeGeometry(device: device)
        func material(_ alpha: Float, _ format: MTLPixelFormat) throws -> SubmeshGeometry {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: 1, height: 1, mipmapped: false
            )
            let texture = try #require(device.makeTexture(descriptor: descriptor))
            return SubmeshGeometry(
                vertexBuffer: geometry.vertexBuffer, indexBuffer: geometry.indexBuffer,
                indexCount: geometry.indexCount, indexType: geometry.indexType,
                baseColorTexture: texture, baseColor: SIMD4<Float>(1, 1, 1, alpha)
            )
        }
        #expect(try material(1, .rgba8Unorm_srgb).hasNormalizedAlpha)
        #expect(try !material(1, .rgba16Float).hasNormalizedAlpha)
        #expect(try !material(2, .rgba8Unorm).hasNormalizedAlpha)
        #expect(try !material(.nan, .rgba8Unorm).hasNormalizedAlpha)
    }

    @Test
    func testModelDepthPassPreservesSceneColor() throws {
        let device = try requireDevice()
        let library = try device.makeDefaultLibrary(bundle: .main)
        let vertex = try #require(library.makeFunction(name: MetalConfiguration.Shaders.modelVertex))
        let fragment = try #require(library.makeFunction(name: MetalConfiguration.Shaders.modelDepthFragment))
        let layout = MTLVertexDescriptor()
        for (index, offset) in [(0, 0), (2, 12), (3, 24)] {
            layout.attributes[index].format = index == 3 ? .float2 : .float3
            layout.attributes[index].offset = offset
        }
        layout.layouts[0].stride = 32
        for count in [1, 4] where device.supportsTextureSampleCount(count) {
            let descriptor = PipelineDescriptorFactory.makeRenderPipelineDescriptor(
                vertexFunction: vertex, fragmentFunction: fragment, vertexDescriptor: layout,
                colorPixelFormat: BloomPostProcessor.scenePixelFormat, depthStencilPixelFormat: .depth32Float,
                sampleCount: count
            )
            #expect(descriptor.colorAttachments[0].writeMask.isEmpty)
            #expect(!descriptor.colorAttachments[0].isBlendingEnabled)
            _ = try device.makeRenderPipelineState(descriptor: descriptor)
        }
    }

    @Test
    func testPrecomputedSceneLighting() {
        let moon = MetalConfiguration.Moon.shaderParameters
        let direction = SIMD3<Float>(moon.direction.x, moon.direction.y, moon.direction.z)
        let right = SIMD3<Float>(moon.rightAndTanRadius.x, moon.rightAndTanRadius.y, moon.rightAndTanRadius.z)
        let up = SIMD3<Float>(moon.up.x, moon.up.y, moon.up.z)
        #expect(abs(simd_length(direction) - 1) < 0.00001)
        #expect(abs(simd_length(right) - 1) < 0.00001)
        #expect(abs(simd_dot(right, direction)) < 0.00001)
        #expect(simd_length(up - simd_cross(right, direction)) < 0.00001)
        #expect(up.y > 0)
        #expect(abs(moon.rightAndTanRadius.w - tan(moon.direction.w)) < 0.00001)

        for time: Float in [0, 3.5, 1023.75] {
            let lighting = MetalConfiguration.Lighting.shaderParameters(time: time)
            let flicker = lighting.lanternFlicker
            for index in 0..<4 {
                let x = lighting.lanternPositionsX[index]
                let expected = lighting.lanternPositionAndAttenuation.w
                    + sin(time * flicker.x + x) * flicker.y
                    + sin(time * flicker.z + x * 2) * flicker.w
                #expect(abs(lighting.lanternIntensities[index] - expected) < 0.00001)
            }
        }
    }

    @Test
    func testBridgedShaderStructLayoutsMatchMetalAlignment() {
        #expect(MemoryLayout<Uniforms>.stride == 192)
        #expect(MemoryLayout<FogParameters>.stride == 48)
        #expect(MemoryLayout<MoonParameters>.stride == 80)
        #expect(MemoryLayout<ModelParams>.stride == 96)
        #expect(MemoryLayout<SceneLightingParameters>.stride == 224)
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
            MetalConfiguration.Shaders.modelDepthFragment,
            MetalConfiguration.Shaders.shadowStoneVertex,
            MetalConfiguration.Shaders.shadowModelVertex,
            MetalConfiguration.Shaders.shadowModelFragment,
            MetalConfiguration.Shaders.gothicSkyVertex,
            MetalConfiguration.Shaders.gothicSkyFragment,
            MetalConfiguration.Shaders.stoneVertex,
            MetalConfiguration.Shaders.stoneWallFragment,
            MetalConfiguration.Shaders.stoneFloorFragment,
            MetalConfiguration.Shaders.stoneNoiseKernel,
            MetalConfiguration.Shaders.environmentBakeKernel,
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

        let lighting = MetalConfiguration.Lighting.shaderParameters(time: 0)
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
        let bloom = try BloomPostProcessor(device: device, library: library, format: .bgra8Unorm_srgb, sceneSampleCount: 1)
        renderer.bloomLock.withLock { $0 = bloom }
        let queue = try #require(device.makeCommandQueue())
        let submitted = renderer.submit(
            size: CGSize(width: 128, height: 128), clearColor: MTLClearColor(),
            commandQueue: queue, transparentDepthStencil: nil
        ) {
            Issue.record("Requested a drawable without a ready environment")
            return nil
        }
        #expect(!submitted)
    }

    @Test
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

    @Test
    func testBloomPostProcessorBuildsPyramidFrameAndEncodes() throws {
        let device = try requireDevice()
        let library = try device.makeDefaultLibrary(bundle: .main)
        let processor = try BloomPostProcessor(device: device, library: library, format: .bgra8Unorm_srgb, sceneSampleCount: 1)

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
            pixelFormat: .bgra8Unorm_srgb,
            width: 10,
            height: 10,
            mipmapped: false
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
        #expect(!processor.encodeComposite(frame: frame, target: smallTexture, commandBuffer: commandBuffer))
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

        // The standalone pass has no scene geometry. Use clear depth for both projections.
        let comparison = MTLSamplerDescriptor()
        comparison.compareFunction = .lessEqual
        let shadowSampler = try #require(device.makeSamplerState(descriptor: comparison))
        let emptyDepth = MTLRenderPassDescriptor()
        emptyDepth.depthAttachment.texture = rainSystem.depthTexture
        emptyDepth.depthAttachment.loadAction = .clear
        emptyDepth.depthAttachment.clearDepth = 1
        emptyDepth.depthAttachment.storeAction = .store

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
        let clearEncoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: emptyDepth))
        clearEncoder.endEncoding()
        let encoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
        let uniforms = Uniforms(
            modelMatrix: matrix_identity_float4x4,
            viewMatrix: .translation([0, -0.3, -3.2]),
            projectionMatrix: .perspectiveFov(.pi / 4, aspect: 1.0, nearZ: 0.1, farZ: 100.0)
        )
        // Supply the fragment inputs normally provided by GothicEnvironment.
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
        renderer.bloomLock.withLock { $0 = bloom }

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
            commandQueue: commandQueue,
            library: mainLibrary,
            depthStencilPixelFormat: .depth32Float,
            sampleCount: samples
        )
        let processor = try BloomPostProcessor(
            device: device, library: mainLibrary, format: .bgra8Unorm_srgb, sceneSampleCount: samples
        )
        let colorDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb, width: 128, height: 128, mipmapped: false
        )
        colorDesc.storageMode = .shared
        colorDesc.usage = .renderTarget
        let target = try #require(device.makeTexture(descriptor: colorDesc))
        let size = CGSize(width: target.width, height: target.height)
        let frame = try #require(processor.frame(for: size))
        let modelSnapshot = try await makeRainTestSnapshot(device: device, mainLibrary: mainLibrary, sampleCount: samples)

        func render(_ pass: MTLRenderPassDescriptor) async throws -> [UInt8] {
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
            GeometryDrawEncoder.draw(
                snapshot: modelSnapshot, to: encoder,
                materialFallback: environment.materialFallback, transparentDepthStencil: nil
            )
            environment.drawOverlays(using: encoder, uniforms: uniforms, time: 12.5)
            encoder.endEncoding()
            try #require(processor.encodePyramid(frame: frame, commandBuffer: commandBuffer))
            try #require(processor.encodeComposite(frame: frame, target: target, commandBuffer: commandBuffer))

            await withCheckedContinuation { continuation in
                commandBuffer.addCompletedHandler { _ in continuation.resume() }
                commandBuffer.commit()
            }
            if let error = commandBuffer.error { throw error }
            let stride = target.width * 4
            var pixels = [UInt8](repeating: 0, count: stride * target.height)
            let region = MTLRegionMake2D(0, 0, target.width, target.height)
            target.getBytes(&pixels, bytesPerRow: stride, from: region, mipmapLevel: 0)
            return pixels
        }

        // Recreate the previous MTKView depth attachment with the same samples and camera.
        let reference = processor.scenePass(frame: frame, clearColor: MTLClearColor())
        let depth = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: target.width, height: target.height, mipmapped: false
        )
        depth.textureType = samples > 1 ? .type2DMultisample : .type2D
        depth.sampleCount = samples
        depth.storageMode = .private
        depth.usage = .renderTarget
        let privateDepth = try #require(device.makeTexture(descriptor: depth))
        reference.depthAttachment.texture = privateDepth
        let baseline = try await render(reference)
        #expect(Set(stride(from: 0, to: baseline.count, by: 4).map { baseline[$0] }).count > 1)
        let actual = try await render(processor.scenePass(frame: frame, clearColor: MTLClearColor()))
        #expect(actual.elementsEqual(baseline))
    }
}

extension SnapshotBuilderTests {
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
    var submeshes: [SubmeshGeometry] {
        [SubmeshGeometry(vertexBuffer: vertexBuffer, indexBuffer: indexBuffer, indexCount: indexCount, indexType: indexType)]
    }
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
