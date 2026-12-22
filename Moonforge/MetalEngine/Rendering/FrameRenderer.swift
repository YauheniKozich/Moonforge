@preconcurrency import Metal
import MetalKit
import os

/// Publishes frame resources independently and retains them throughout command encoding.
final class FrameRenderer: Sendable {
    let snapshotLock = OSAllocatedUnfairLock<RenderSnapshot?>(initialState: nil)
    let bloomLock = OSAllocatedUnfairLock<BloomPostProcessor?>(initialState: nil)
    let environmentLock = OSAllocatedUnfairLock<(any SceneEnvironmentRendering)?>(initialState: nil)

    typealias PresentationTarget = (drawable: MTLDrawable, texture: MTLTexture)

    func submit(
        size: CGSize,
        clearColor: MTLClearColor,
        commandQueue: MTLCommandQueue,
        transparentDepthStencil: MTLDepthStencilState?,
        edrHeadroom: Float = 1.0,
        acquireTarget: () -> PresentationTarget?
    ) -> Bool {
        // Scene shaders require the environment textures and comparison sampler.
        guard size.width > 0, size.height > 0,
              let environment = environmentLock.withLock({ $0 }),
              let snapshot = snapshotLock.withLock({ $0 }) else { return false }

        let scale = MetalConfiguration.Scene.renderScale
        let scaledSize = CGSize(
            width: max(1, (size.width * scale).rounded()),
            height: max(1, (size.height * scale).rounded())
        )
        // Retain this frame's processor even if screen teardown clears the cache.
        let bloomContext = bloomLock.withLock { processor -> (BloomPostProcessor, BloomPostProcessor.Frame)? in
            guard let processor, let frame = processor.frame(for: scaledSize, outputSize: size) else { return nil }
            return (processor, frame)
        }
        guard let (processor, frame) = bloomContext else { return false }

        guard let cmdBuffer = commandQueue.makeCommandBuffer() else { return false }
        let encodedShadows = environment.encodeShadows(using: cmdBuffer, snapshot: snapshot)
        let scenePass = processor.scenePass(frame: frame, clearColor: clearColor)
        guard let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: scenePass) else {
            if encodedShadows { cmdBuffer.commit() }
            return false
        }
        encodeScenePass(
            to: encoder,
            snapshot: snapshot,
            environment: environment,
            transparentDepthStencil: transparentDepthStencil
        )

        // The drawable is needed only for the final full-screen pass.
        guard processor.encodePyramid(frame: frame, commandBuffer: cmdBuffer),
              let target = acquireTarget(),
              processor.encodeComposite(
                  frame: frame, target: target.texture, commandBuffer: cmdBuffer, edrHeadroom: edrHeadroom
              )
        else {
            if encodedShadows { cmdBuffer.commit() }
            return false
        }
        cmdBuffer.present(target.drawable)
        cmdBuffer.commit()
        return true
    }

    private func encodeScenePass(
        to encoder: MTLRenderCommandEncoder,
        snapshot: RenderSnapshot,
        environment: any SceneEnvironmentRendering,
        transparentDepthStencil: MTLDepthStencilState?
    ) {
        let sceneTime = Float(CACurrentMediaTime().truncatingRemainder(dividingBy: 1024))
        encoder.label = "RenderEncoder"
        encoder.pushDebugGroup("Draw")
        GeometryDrawEncoder.drawDepth(snapshot: snapshot, to: encoder)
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

        GeometryDrawEncoder.drawOpaque(
            snapshot: snapshot,
            to: encoder,
            materialFallback: environment.materialFallback
        )
        environment.drawSky(using: encoder, uniforms: snapshot.uniforms)
        encoder.setVertexBytes(
            &uniforms,
            length: MemoryLayout<Uniforms>.stride,
            index: BufferIndex.uniforms
        )
        GeometryDrawEncoder.drawTransparent(
            snapshot: snapshot,
            to: encoder,
            materialFallback: environment.materialFallback,
            transparentDepthStencil: transparentDepthStencil
        )

        environment.drawOverlays(using: encoder, uniforms: snapshot.uniforms, time: sceneTime)
        encoder.popDebugGroup()
        encoder.endEncoding()
    }
}
