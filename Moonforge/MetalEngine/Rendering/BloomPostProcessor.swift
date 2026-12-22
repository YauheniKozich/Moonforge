#if canImport(MetalFX)
@preconcurrency import MetalFX
#endif
@preconcurrency import MetalKit

/// Mutable CPU state is accessed only under FrameRenderer.bloomLock. Frame textures are
/// encoded sequentially from @MainActor on the renderer's single command queue; Metal tracks hazards.
final class BloomPostProcessor: @unchecked Sendable {
    static let scenePixelFormat = MetalConfiguration.Bloom.scenePixelFormat
    static let pyramidLevels = MetalConfiguration.Bloom.pyramidLevels

    struct Frame: @unchecked Sendable {
        let scene: MTLTexture
        let upscaledScene: MTLTexture?
        #if canImport(MetalFX)
        let spatialScaler: (any MTLFXSpatialScaler)?
        #endif
        let multisample: MTLTexture?
        let depth: MTLTexture
        let downsampleChain: [MTLTexture]
        let upsampleChain: [MTLTexture]

        var finalBloomTexture: MTLTexture {
            upsampleChain[0]
        }
    }

    private let device: MTLDevice
    private let extract: MTLComputePipelineState
    private let downsample: MTLComputePipelineState
    private let upsample: MTLComputePipelineState
    private let composite: MTLRenderPipelineState
    private var cachedFrame: Frame?
    private let sceneSampleCount: Int

    init(device: MTLDevice, library: MTLLibrary, format: MTLPixelFormat, sceneSampleCount: Int) throws {
        self.device = device
        self.sceneSampleCount = sceneSampleCount
        func function(_ name: String) throws -> MTLFunction {
            guard let function = library.makeFunction(name: name) else { throw MetalError.shaderFunctionNotFound(name) }
            return function
        }
        extract = try device.makeComputePipelineState(function: function(MetalConfiguration.Shaders.bloomExtract))
        downsample = try device.makeComputePipelineState(function: function(MetalConfiguration.Shaders.bloomDownsample))
        upsample = try device.makeComputePipelineState(function: function(MetalConfiguration.Shaders.bloomUpsample))
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = try function(MetalConfiguration.Shaders.bloomCompositeVertex)
        descriptor.fragmentFunction = try function(MetalConfiguration.Shaders.bloomCompositeFragment)
        descriptor.colorAttachments[0].pixelFormat = format
        composite = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    func frame(for size: CGSize, outputSize: CGSize? = nil) -> Frame? {
        guard let width = Int(exactly: size.width.rounded()), width > 0,
              let height = Int(exactly: size.height.rounded()), height > 0 else { return nil }
        let targetWidth = max(width, Int((outputSize?.width ?? size.width).rounded()))
        let targetHeight = max(height, Int((outputSize?.height ?? size.height).rounded()))
        if let cachedFrame, cachedFrame.scene.width == width,
           cachedFrame.scene.height == height,
           (cachedFrame.upscaledScene?.width ?? width) == targetWidth,
           (cachedFrame.upscaledScene?.height ?? height) == targetHeight {
            return cachedFrame
        }

        let scalerContext = makeSpatialScaler(
            width: width, height: height, targetWidth: targetWidth, targetHeight: targetHeight
        )
        guard let scene = makeTexture(
            width: width, height: height, format: Self.scenePixelFormat, usage: scalerContext.sceneUsage
        ),
        let chains = makeBloomChains(width: width, height: height),
        let (depth, multisample) = makeSceneAttachments(width: width, height: height) else {
            return nil
        }

        #if canImport(MetalFX)
        let frame = Frame(
            scene: scene, upscaledScene: scalerContext.upscaledScene, spatialScaler: scalerContext.spatialScaler,
            multisample: multisample, depth: depth,
            downsampleChain: chains.downsample, upsampleChain: chains.upsample
        )
        #else
        let frame = Frame(
            scene: scene, upscaledScene: scalerContext.upscaledScene,
            multisample: multisample, depth: depth,
            downsampleChain: chains.downsample, upsampleChain: chains.upsample
        )
        #endif
        cachedFrame = frame
        return frame
    }

    private func makeTexture(width: Int, height: Int, format: MTLPixelFormat, usage: MTLTextureUsage) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false
        )
        descriptor.storageMode = .private
        descriptor.usage = usage
        return device.makeTexture(descriptor: descriptor)
    }

    #if canImport(MetalFX)
    private typealias SpatialScalerContext = (
        upscaledScene: MTLTexture?,
        sceneUsage: MTLTextureUsage,
        spatialScaler: (any MTLFXSpatialScaler)?
    )
    #else
    private typealias SpatialScalerContext = (
        upscaledScene: MTLTexture?,
        sceneUsage: MTLTextureUsage,
        spatialScaler: Never?
    )
    #endif

    private func makeSpatialScaler(
        width: Int,
        height: Int,
        targetWidth: Int,
        targetHeight: Int
    ) -> SpatialScalerContext {
        let upscaledScene: MTLTexture? = nil
        let sceneUsage: MTLTextureUsage = [.renderTarget, .shaderRead]
        #if canImport(MetalFX)
        var scalerResult: (any MTLFXSpatialScaler)?
        var outputTexture: MTLTexture?
        var usage = sceneUsage
        if targetWidth != width || targetHeight != height,
           MTLFXSpatialScalerDescriptor.supportsDevice(device) {
            let scalerDesc = MTLFXSpatialScalerDescriptor()
            scalerDesc.inputWidth = width
            scalerDesc.inputHeight = height
            scalerDesc.outputWidth = targetWidth
            scalerDesc.outputHeight = targetHeight
            scalerDesc.colorTextureFormat = Self.scenePixelFormat
            scalerDesc.outputTextureFormat = Self.scenePixelFormat
            scalerDesc.colorProcessingMode = .hdr
            if let scaler = scalerDesc.makeSpatialScaler(device: device),
               let output = makeTexture(
                   width: targetWidth,
                   height: targetHeight,
                   format: Self.scenePixelFormat,
                   usage: scaler.outputTextureUsage.union(.shaderRead)
               ) {
                output.label = "Scene HDR MetalFX Upscaled"
                usage.formUnion(scaler.colorTextureUsage)
                scalerResult = scaler
                outputTexture = output
            }
        }
        return (outputTexture, usage, scalerResult)
        #else
        return (upscaledScene, sceneUsage, nil)
        #endif
    }

    private func makeBloomChains(width: Int, height: Int) -> (downsample: [MTLTexture], upsample: [MTLTexture])? {
        var downsampleChain: [MTLTexture] = []
        var upsampleChain: [MTLTexture] = []
        downsampleChain.reserveCapacity(Self.pyramidLevels)
        upsampleChain.reserveCapacity(Self.pyramidLevels - 1)

        var levelWidth = max(1, (width + 3) / 4)
        var levelHeight = max(1, (height + 3) / 4)
        for level in 0..<Self.pyramidLevels {
            guard let downTex = makeTexture(
                width: levelWidth, height: levelHeight, format: .rgba16Float, usage: [.shaderRead, .shaderWrite]
            ) else { return nil }
            downsampleChain.append(downTex)
            if level < Self.pyramidLevels - 1 {
                guard let upTex = makeTexture(
                    width: levelWidth, height: levelHeight, format: .rgba16Float, usage: [.shaderRead, .shaderWrite]
                ) else { return nil }
                upsampleChain.append(upTex)
            }
            levelWidth = max(1, (levelWidth + 1) / 2)
            levelHeight = max(1, (levelHeight + 1) / 2)
        }
        return (downsampleChain, upsampleChain)
    }

    private func makeSceneAttachments(width: Int, height: Int) -> (depth: MTLTexture, multisample: MTLTexture?)? {
        let attachment = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: MetalConfiguration.Scene.depthPixelFormat,
            width: width, height: height, mipmapped: false
        )
        attachment.textureType = sceneSampleCount > 1 ? .type2DMultisample : .type2D
        attachment.sampleCount = sceneSampleCount
        attachment.storageMode = device.supportsFamily(.apple1) ? .memoryless : .private
        attachment.usage = .renderTarget
        guard let depth = device.makeTexture(descriptor: attachment) else { return nil }
        depth.label = "Scene depth"

        var multisample: MTLTexture?
        if sceneSampleCount > 1 {
            attachment.pixelFormat = Self.scenePixelFormat
            guard let color = device.makeTexture(descriptor: attachment) else { return nil }
            color.label = "Scene HDR MSAA"
            multisample = color
        }
        return (depth, multisample)
    }

    func scenePass(frame: Frame, clearColor: MTLClearColor) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = frame.multisample ?? frame.scene
        pass.colorAttachments[0].resolveTexture = frame.multisample == nil ? nil : frame.scene
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = clearColor
        pass.colorAttachments[0].storeAction = frame.multisample == nil ? .store : .multisampleResolve
        pass.depthAttachment.texture = frame.depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        return pass
    }

    // Dispatch full groups for GPUs without non-uniform threadgroup support.
    // Kernels guard pixels outside the texture bounds in the final groups.
    private func groups(for destination: MTLTexture, threads: MTLSize) -> MTLSize {
        MTLSize(
            width: (destination.width + threads.width - 1) / threads.width,
            height: (destination.height + threads.height - 1) / threads.height,
            depth: 1
        )
    }

    func encodePyramid(frame: Frame, commandBuffer: MTLCommandBuffer) -> Bool {
        let threads = MTLSize(width: 8, height: 8, depth: 1)
        var bloomParams = MetalConfiguration.Bloom.shaderParameters

        func encodeExtract(source: MTLTexture, destination: MTLTexture) -> Bool {
            guard let compute = commandBuffer.makeComputeCommandEncoder() else { return false }
            compute.label = "Bloom extraction"
            compute.setComputePipelineState(extract)
            compute.setTexture(source, index: 0)
            compute.setTexture(destination, index: 1)
            compute.setBytes(&bloomParams, length: MemoryLayout<BloomParameters>.stride, index: 0)
            compute.dispatchThreadgroups(groups(for: destination, threads: threads), threadsPerThreadgroup: threads)
            compute.endEncoding()
            return true
        }

        func encodeDownsample(source: MTLTexture, destination: MTLTexture, level: Int) -> Bool {
            guard let compute = commandBuffer.makeComputeCommandEncoder() else { return false }
            compute.label = "Bloom downsample \(level)"
            compute.setComputePipelineState(downsample)
            compute.setTexture(source, index: 0)
            compute.setTexture(destination, index: 1)
            compute.dispatchThreadgroups(groups(for: destination, threads: threads), threadsPerThreadgroup: threads)
            compute.endEncoding()
            return true
        }

        func encodeUpsample(lower: MTLTexture, detail: MTLTexture, destination: MTLTexture, level: Int) -> Bool {
            guard let compute = commandBuffer.makeComputeCommandEncoder() else { return false }
            compute.label = "Bloom upsample \(level)"
            compute.setComputePipelineState(upsample)
            compute.setTexture(lower, index: 0)
            compute.setTexture(detail, index: 1)
            compute.setTexture(destination, index: 2)
            compute.setBytes(&bloomParams, length: MemoryLayout<BloomParameters>.stride, index: 0)
            compute.dispatchThreadgroups(groups(for: destination, threads: threads), threadsPerThreadgroup: threads)
            compute.endEncoding()
            return true
        }

        guard encodeExtract(source: frame.scene, destination: frame.downsampleChain[0]) else { return false }

        for level in 1..<frame.downsampleChain.count {
            guard encodeDownsample(
                source: frame.downsampleChain[level - 1],
                destination: frame.downsampleChain[level],
                level: level
            ) else { return false }
        }

        for level in stride(from: frame.upsampleChain.count - 1, through: 0, by: -1) {
            let lowerTexture = level == frame.upsampleChain.count - 1
                ? frame.downsampleChain[level + 1]
                : frame.upsampleChain[level + 1]
            guard encodeUpsample(
                lower: lowerTexture,
                detail: frame.downsampleChain[level],
                destination: frame.upsampleChain[level],
                level: level
            ) else { return false }
        }

        return true
    }

    func encodeComposite(
        frame: Frame,
        target: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        edrHeadroom: Float = 1.0
    ) -> Bool {
        guard target.width > 0, target.height > 0 else { return false }
        var compositeScene = frame.scene
        #if canImport(MetalFX)
        if let scaler = frame.spatialScaler, let upscaled = frame.upscaledScene {
            scaler.colorTexture = frame.scene
            scaler.inputContentWidth = frame.scene.width
            scaler.inputContentHeight = frame.scene.height
            scaler.outputTexture = upscaled
            scaler.encode(commandBuffer: commandBuffer)
            compositeScene = upscaled
        }
        #endif
        var bloomParams = MetalConfiguration.Bloom.shaderParameters(edrHeadroom: edrHeadroom)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.label = "Bloom composite"
        encoder.setRenderPipelineState(composite)
        encoder.setFragmentTexture(compositeScene, index: 0)
        encoder.setFragmentTexture(frame.finalBloomTexture, index: 1)
        encoder.setFragmentBytes(&bloomParams, length: MemoryLayout<BloomParameters>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }
}
