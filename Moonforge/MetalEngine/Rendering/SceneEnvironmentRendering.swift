//
//  SceneEnvironmentRendering.swift
//  Moonforge
//

import Metal
import simd

protocol SceneEnvironmentRendering: Sendable {
    var materialFallback: MTLTexture { get }

    @discardableResult
    func encodeShadows(using commandBuffer: MTLCommandBuffer, snapshot: RenderSnapshot) -> Bool
    func encodeSharedParameters(to encoder: MTLRenderCommandEncoder, viewMatrix: simd_float4x4, time: Float)
    func drawBackground(using encoder: MTLRenderCommandEncoder, uniforms: Uniforms)
    func drawSky(using encoder: MTLRenderCommandEncoder, uniforms: Uniforms)
    func drawOverlays(using encoder: MTLRenderCommandEncoder, uniforms: Uniforms, time: Float)
    func updateMoon(azimuth: Float, elevation: Float)
}
