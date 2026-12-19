//
//  MetalRenderable.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 17.03.26.
//

import Metal
import MetalKit

// MARK: - Renderer Delegate Protocol

@MainActor
protocol MetalRendererDelegate: AnyObject {
    func renderer(_ renderer: MetalRenderable, didFailWithError error: Error)
    func renderer(_ renderer: MetalRenderable, didFailGeometryWithError error: Error)
    func renderer(_ renderer: MetalRenderable, didUpdateFPS fps: Double)
    func renderer(_ renderer: MetalRenderable, didChangeLoadingState isLoading: Bool)
}

extension MetalRendererDelegate {
    func renderer(_ renderer: MetalRenderable, didFailGeometryWithError error: Error) {
        self.renderer(renderer, didFailWithError: error)
    }
}

// MARK: - Renderer Protocol

@MainActor
protocol MetalRenderable: AnyObject {
    var delegate: MetalRendererDelegate? { get set }
    nonisolated var device: MTLDevice { get }

    func setup(metalView: MTKView) throws
    func updateRenderSnapshot(for view: MTKView)
    func resetTiming()

    nonisolated func draw(drawable: MTLDrawable, renderPassDescriptor: MTLRenderPassDescriptor)
    nonisolated func cleanup()
}
