@preconcurrency import Metal
import MetalKit
import os

/// Publishes frame resources independently and retains them throughout command encoding.
final class FrameRenderer: Sendable {
    let snapshotLock = OSAllocatedUnfairLock<RenderSnapshot?>(initialState: nil)
    let bloomLock = OSAllocatedUnfairLock<BloomPostProcessor?>(initialState: nil)
    let environmentLock = OSAllocatedUnfairLock<(any SceneEnvironmentRendering)?>(initialState: nil)

    func submit(
        drawable: MTLDrawable,
        renderPassDescriptor: MTLRenderPassDescriptor,
        commandQueue: MTLCommandQueue,
        transparentDepthStencil: MTLDepthStencilState?
    ) -> Bool {
        // Scene shaders require the environment textures and comparison sampler.
        guard let environment = environmentLock.withLock({ $0 }),
              let snapshot = snapshotLock.withLock({ $0 }) else { return false }

        // Retain this frame's processor even if screen teardown clears the cache.
        let bloomContext = bloomLock.withLock { processor -> (BloomPostProcessor, BloomPostProcessor.Frame)? in
            guard let processor, let frame = processor.frame(for: renderPassDescriptor) else { return nil }
            return (processor, frame)
        }
        guard let bloomContext else { return false }

        guard let cmdBuffer = commandQueue.makeCommandBuffer() else { return false }
        environment.encodeShadows(using: cmdBuffer, snapshot: snapshot)
        let scenePass = bloomContext.0.scenePass(frame: bloomContext.1, original: renderPassDescriptor)
        guard let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: scenePass) else {
            cmdBuffer.commit()
            return false
        }

        let sceneTime = Float(CACurrentMediaTime().truncatingRemainder(dividingBy: 1024))
        encoder.label = "RenderEncoder"
        encoder.pushDebugGroup("Draw")
        environment.encodeSharedParameters(to: encoder, viewMatrix: snapshot.uniforms.viewMatrix, time: sceneTime)
        environment.drawBackground(using: encoder, uniforms: snapshot.uniforms)
        encoder.setRenderPipelineState(snapshot.pipeline)
        encoder.setDepthStencilState(snapshot.depthStencil)
        encoder.setVertexBuffer(snapshot.vertexBuffer, offset: snapshot.vertexBufferOffset, index: BufferIndex.vertices)

        if let sampler = snapshot.sampler {
            encoder.setFragmentSamplerState(sampler, index: 0)
        }

        var uniforms = snapshot.uniforms
        encoder.setVertexBytes(
            &uniforms,
            length: MemoryLayout<Uniforms>.stride,
            index: BufferIndex.uniforms
        )

        GeometryDrawEncoder.draw(
            snapshot: snapshot,
            to: encoder,
            transparentDepthStencil: transparentDepthStencil
        )

        environment.drawOverlays(using: encoder, uniforms: snapshot.uniforms, time: sceneTime)
        encoder.popDebugGroup()
        encoder.endEncoding()
        bloomContext.0.encode(frame: bloomContext.1, original: renderPassDescriptor, commandBuffer: cmdBuffer)
        cmdBuffer.present(drawable)
        cmdBuffer.commit()
        return true
    }
}
