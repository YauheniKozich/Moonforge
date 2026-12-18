@preconcurrency import MetalKit

/// Mutable CPU state is accessed only under FrameRenderer.bloomLock. Frame textures are
/// encoded on the renderer's single command queue; Metal tracks the pass hazards.
final class BloomPostProcessor: @unchecked Sendable {
    static let scenePixelFormat = MetalConfiguration.Bloom.scenePixelFormat
    static let pyramidLevels = MetalConfiguration.Bloom.pyramidLevels

    struct Frame: @unchecked Sendable {
        let scene: MTLTexture
        let multisample: MTLTexture?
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
    private var cachedSampleCount = 0

    init(device: MTLDevice, library: MTLLibrary, format: MTLPixelFormat) throws {
        self.device = device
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

    func frame(for pass: MTLRenderPassDescriptor) -> Frame? {
        guard let target = pass.colorAttachments[0].texture else { return nil }
        if let cachedFrame, cachedFrame.scene.width == target.width,
           cachedFrame.scene.height == target.height, cachedSampleCount == target.sampleCount {
            return cachedFrame
        }
        func texture(width: Int, height: Int, format: MTLPixelFormat, usage: MTLTextureUsage) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = usage
            return device.makeTexture(descriptor: descriptor)
        }
        guard let scene = texture(
            width: target.width,
            height: target.height,
            format: Self.scenePixelFormat,
            usage: [.renderTarget, .shaderRead]
        ) else {
            return nil
        }

        var downsampleChain: [MTLTexture] = []
        var upsampleChain: [MTLTexture] = []
        downsampleChain.reserveCapacity(Self.pyramidLevels)
        upsampleChain.reserveCapacity(Self.pyramidLevels - 1)

        var levelWidth = max(1, (target.width + 3) / 4)
        var levelHeight = max(1, (target.height + 3) / 4)
        for level in 0..<Self.pyramidLevels {
            guard let downTex = texture(width: levelWidth, height: levelHeight, format: .rgba16Float, usage: [.shaderRead, .shaderWrite]) else {
                return nil
            }
            downsampleChain.append(downTex)
            if level < Self.pyramidLevels - 1 {
                guard let upTex = texture(width: levelWidth, height: levelHeight, format: .rgba16Float, usage: [.shaderRead, .shaderWrite]) else {
                    return nil
                }
                upsampleChain.append(upTex)
            }
            levelWidth = max(1, (levelWidth + 1) / 2)
            levelHeight = max(1, (levelHeight + 1) / 2)
        }

        var multisample: MTLTexture?
        if target.sampleCount > 1 {
            let descriptor = MTLTextureDescriptor()
            descriptor.textureType = .type2DMultisample
            descriptor.pixelFormat = Self.scenePixelFormat
            descriptor.width = target.width
            descriptor.height = target.height
            descriptor.sampleCount = target.sampleCount
            descriptor.storageMode = .private
            descriptor.usage = .renderTarget
            guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
            multisample = texture
        }
        let frame = Frame(scene: scene, multisample: multisample, downsampleChain: downsampleChain, upsampleChain: upsampleChain)
        cachedFrame = frame
        cachedSampleCount = target.sampleCount
        return frame
    }

    func scenePass(frame: Frame, original: MTLRenderPassDescriptor) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = frame.multisample ?? frame.scene
        pass.colorAttachments[0].resolveTexture = frame.multisample == nil ? nil : frame.scene
        pass.colorAttachments[0].loadAction = original.colorAttachments[0].loadAction
        pass.colorAttachments[0].clearColor = original.colorAttachments[0].clearColor
        pass.colorAttachments[0].storeAction = frame.multisample == nil ? .store : .multisampleResolve
        pass.depthAttachment.texture = original.depthAttachment.texture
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

    func encode(frame: Frame, original: MTLRenderPassDescriptor, commandBuffer: MTLCommandBuffer) {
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

        guard encodeExtract(source: frame.scene, destination: frame.downsampleChain[0]) else { return }

        for level in 1..<frame.downsampleChain.count {
            guard encodeDownsample(
                source: frame.downsampleChain[level - 1],
                destination: frame.downsampleChain[level],
                level: level
            ) else { return }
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
            ) else { return }
        }

        encodeComposite(frame: frame, original: original, commandBuffer: commandBuffer)
    }

    private func encodeComposite(frame: Frame, original: MTLRenderPassDescriptor, commandBuffer: MTLCommandBuffer) {
        var bloomParams = MetalConfiguration.Bloom.shaderParameters
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = original.colorAttachments[0].resolveTexture ?? original.colorAttachments[0].texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Bloom composite"
        encoder.setRenderPipelineState(composite)
        encoder.setFragmentTexture(frame.scene, index: 0)
        encoder.setFragmentTexture(frame.finalBloomTexture, index: 1)
        encoder.setFragmentBytes(&bloomParams, length: MemoryLayout<BloomParameters>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}
