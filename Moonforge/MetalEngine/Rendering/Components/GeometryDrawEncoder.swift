//
//  GeometryDrawEncoder.swift
//  Moonforge
//

import Metal
import simd

enum SubmeshColorPass: Equatable {
    case opaqueOnly
    case transparentOnly
    case both
    case neither

    static func classify(
        alpha: Float,
        hasActiveBaseColorTexture: Bool,
        isBaseColorTextureOpaque: Bool = false
    ) -> Self {
        guard alpha.isFinite else { return .both }
        if hasActiveBaseColorTexture && !isBaseColorTextureOpaque { return .both }
        if alpha >= 1 { return .opaqueOnly }
        if alpha >= 0.01 { return .transparentOnly }
        return .neither
    }

    var drawsOpaque: Bool {
        self == .opaqueOnly || self == .both
    }

    var drawsTransparent: Bool {
        self == .transparentOnly || self == .both
    }
}

struct TransparentSubmeshSortKey: Equatable {
    let index: Int
    let depth: Float
}

enum TransparentSubmeshSorter {
    static func sortedKeys<Item>(
        for items: [Item],
        shouldInclude: (Item) -> Bool,
        depth: (Item) -> Float
    ) -> [TransparentSubmeshSortKey] {
        var keys: [TransparentSubmeshSortKey] = []
        for (index, item) in items.enumerated() where shouldInclude(item) {
            keys.append(TransparentSubmeshSortKey(index: index, depth: depth(item)))
        }
        sort(&keys)
        return keys
    }

    static func sort(_ keys: inout [TransparentSubmeshSortKey]) {
        keys.sort { lhs, rhs in
            lhs.depth == rhs.depth ? lhs.index < rhs.index : lhs.depth < rhs.depth
        }
    }
}

private struct FrustumCuller {
    private let planes: [SIMD4<Float>]

    init(modelViewProjection mvp: simd_float4x4) {
        let row0 = SIMD4<Float>(mvp[0].x, mvp[1].x, mvp[2].x, mvp[3].x)
        let row1 = SIMD4<Float>(mvp[0].y, mvp[1].y, mvp[2].y, mvp[3].y)
        let row2 = SIMD4<Float>(mvp[0].z, mvp[1].z, mvp[2].z, mvp[3].z)
        let row3 = SIMD4<Float>(mvp[0].w, mvp[1].w, mvp[2].w, mvp[3].w)
        planes = [
            row3 + row0, // Left
            row3 - row0, // Right
            row3 + row1, // Bottom
            row3 - row1, // Top
            row2,        // Near (Metal [0, 1])
            row3 - row2  // Far
        ]
    }

    func intersects(_ bounds: SubmeshBounds?) -> Bool {
        guard let bounds else { return true }
        for plane in planes {
            let normal = SIMD3<Float>(plane.x, plane.y, plane.z)
            let projectedCenter = simd_dot(bounds.center, normal)
            let projectedRadius = simd_dot(bounds.halfExtents, simd_abs(normal))
            if projectedCenter + projectedRadius + plane.w < 0 {
                return false
            }
        }
        return true
    }
}

enum GeometryDrawEncoder {
    static func drawDepth(snapshot: RenderSnapshot, to encoder: MTLRenderCommandEncoder) {
        guard let pipeline = snapshot.alphaTestPipelines?.depth, let sampler = snapshot.sampler else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(snapshot.depthStencil)
        encoder.setFragmentSamplerState(sampler, index: 0)
        var uniforms = snapshot.uniforms
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: BufferIndex.uniforms)
        let frustum = FrustumCuller(
            modelViewProjection: uniforms.projectionMatrix * uniforms.viewMatrix * uniforms.modelMatrix
        )

        // Bias only the preliminary depth away from the camera. The original .less
        // test then resolves coplanar surfaces in draw order and writes unbiased depth.
        encoder.setDepthBias(2, slopeScale: 0, clamp: 0)
        for submesh in snapshot.submeshes where submesh.primitiveType == .triangle
            && submesh.useBaseColorTexture && !submesh.isBaseColorTextureOpaque
            && submesh.baseColorTexture != nil && frustum.intersects(submesh.bounds) {
            drawSubmesh(submesh, alphaPass: 1, materialFallback: nil, to: encoder)
        }
        encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
    }

    static func draw(
        snapshot: RenderSnapshot,
        to encoder: MTLRenderCommandEncoder,
        materialFallback: MTLTexture,
        transparentDepthStencil: MTLDepthStencilState?
    ) {
        drawOpaque(snapshot: snapshot, to: encoder, materialFallback: materialFallback)
        drawTransparent(
            snapshot: snapshot,
            to: encoder,
            materialFallback: materialFallback,
            transparentDepthStencil: transparentDepthStencil
        )
    }

    static func drawOpaque(
        snapshot: RenderSnapshot,
        to encoder: MTLRenderCommandEncoder,
        materialFallback: MTLTexture
    ) {
        if !snapshot.submeshes.isEmpty {
            drawOpaqueSubmeshes(snapshot, to: encoder, materialFallback: materialFallback)
        } else {
            drawProceduralGeometry(to: encoder, snapshot: snapshot)
        }
    }

    static func drawTransparent(
        snapshot: RenderSnapshot,
        to encoder: MTLRenderCommandEncoder,
        materialFallback: MTLTexture,
        transparentDepthStencil: MTLDepthStencilState?
    ) {
        guard !snapshot.submeshes.isEmpty else { return }
        drawTransparentSubmeshes(
            snapshot,
            to: encoder,
            materialFallback: materialFallback,
            transparentDepthStencil: transparentDepthStencil
        )
    }

    private static func drawOpaqueSubmeshes(
        _ snapshot: RenderSnapshot,
        to encoder: MTLRenderCommandEncoder,
        materialFallback: MTLTexture
    ) {
        let frustum = FrustumCuller(
            modelViewProjection: snapshot.uniforms.projectionMatrix
                * snapshot.uniforms.viewMatrix
                * snapshot.uniforms.modelMatrix
        )
        // The alpha test admits only fully opaque texels. Keep blending for the sorted pass.
        let maskedPipeline = snapshot.alphaTestPipelines?.color ?? snapshot.pipeline
        encoder.setRenderPipelineState(maskedPipeline)
        var usingOpaquePipeline = false
        for submesh in snapshot.submeshes where frustum.intersects(submesh.bounds) {
            let hasActiveBaseColorTexture = submesh.useBaseColorTexture
                && (submesh.baseColorTexture?.width ?? 0) > 0
            let colorPass = SubmeshColorPass.classify(
                alpha: submesh.baseColor.w,
                hasActiveBaseColorTexture: hasActiveBaseColorTexture,
                isBaseColorTextureOpaque: submesh.isBaseColorTextureOpaque
            )
            if colorPass.drawsOpaque {
                if colorPass == .opaqueOnly, let opaquePipeline = snapshot.opaquePipeline {
                    if !usingOpaquePipeline {
                        encoder.setRenderPipelineState(opaquePipeline)
                        encoder.setCullMode(.back)
                        usingOpaquePipeline = true
                    }
                } else if usingOpaquePipeline {
                    encoder.setRenderPipelineState(maskedPipeline)
                    encoder.setCullMode(.none)
                    usingOpaquePipeline = false
                }
                drawSubmesh(submesh, alphaPass: 1, materialFallback: materialFallback, to: encoder)
            }
        }
        if usingOpaquePipeline {
            encoder.setCullMode(.none)
        }
    }

    private static func drawTransparentSubmeshes(
        _ snapshot: RenderSnapshot,
        to encoder: MTLRenderCommandEncoder,
        materialFallback: MTLTexture,
        transparentDepthStencil: MTLDepthStencilState?
    ) {
        let submeshes = snapshot.submeshes
        let frustum = FrustumCuller(
            modelViewProjection: snapshot.uniforms.projectionMatrix
                * snapshot.uniforms.viewMatrix
                * snapshot.uniforms.modelMatrix
        )
        let modelView = snapshot.uniforms.viewMatrix * snapshot.uniforms.modelMatrix
        let transparentSubmeshes = TransparentSubmeshSorter.sortedKeys(
            for: submeshes,
            shouldInclude: { submesh in
                guard frustum.intersects(submesh.bounds) else { return false }
                let hasActiveBaseColorTexture = submesh.useBaseColorTexture
                    && (submesh.baseColorTexture?.width ?? 0) > 0
                return SubmeshColorPass.classify(
                    alpha: submesh.baseColor.w,
                    hasActiveBaseColorTexture: hasActiveBaseColorTexture,
                    isBaseColorTextureOpaque: submesh.isBaseColorTextureOpaque
                ).drawsTransparent
            },
            depth: { submesh in
                (modelView * SIMD4<Float>(submesh.sortCenter, 1)).z
            }
        )
        guard !transparentSubmeshes.isEmpty else { return }
        encoder.setRenderPipelineState(snapshot.pipeline)
        encoder.setCullMode(.none)
        encoder.setDepthStencilState(transparentDepthStencil)
        for entry in transparentSubmeshes {
            drawSubmesh(submeshes[entry.index], alphaPass: 2, materialFallback: materialFallback, to: encoder)
        }
    }

    private static func drawSubmesh(
        _ submesh: SubmeshSnapshot,
        alphaPass: UInt32,
        materialFallback: MTLTexture?,
        to encoder: MTLRenderCommandEncoder
    ) {
        encoder.setVertexBuffer(
            submesh.vertexBuffer,
            offset: submesh.vertexBufferOffset,
            index: BufferIndex.vertices
        )

        var modelParams = ModelParams(
            useBaseColorTexture: submesh.useBaseColorTexture ? 1 : 0,
            useNormalTexture: submesh.normalTexture != nil ? 1 : 0,
            useRoughnessTexture: submesh.roughnessTexture != nil ? 1 : 0,
            useMetallicTexture: submesh.metallicTexture != nil ? 1 : 0,
            useEmissiveTexture: submesh.emissiveTexture != nil ? 1 : 0,
            alphaPass: alphaPass,
            padding1: 0,
            padding2: 0,
            baseColorFactor: submesh.baseColor,
            emissiveFactor: submesh.emissiveColor,
            roughnessFactor: submesh.roughness,
            metallicFactor: submesh.metallic,
            padding3: .zero
        )
        encoder.setFragmentBytes(
            &modelParams,
            length: MemoryLayout<ModelParams>.stride,
            index: BufferIndex.modelParams
        )
        // Depth only declares base color. Color shaders declare all maps even when their flags are off.
        encoder.setFragmentTexture(submesh.baseColorTexture ?? materialFallback, index: 0)
        if let materialFallback {
            encoder.setFragmentTexture(submesh.normalTexture ?? materialFallback, index: 1)
            encoder.setFragmentTexture(submesh.roughnessTexture ?? materialFallback, index: 2)
            encoder.setFragmentTexture(submesh.metallicTexture ?? materialFallback, index: 3)
            encoder.setFragmentTexture(submesh.emissiveTexture ?? materialFallback, index: 4)
        }
        encoder.drawIndexedPrimitives(
            type: submesh.primitiveType,
            indexCount: submesh.indexCount,
            indexType: submesh.indexType,
            indexBuffer: submesh.indexBuffer,
            indexBufferOffset: submesh.indexBufferOffset
        )
    }

    private static func drawProceduralGeometry(
        to encoder: MTLRenderCommandEncoder,
        snapshot: RenderSnapshot
    ) {
        if let texture = snapshot.texture {
            encoder.setFragmentTexture(texture, index: 0)
        }

        var modelParams = ModelParams(
            useBaseColorTexture: snapshot.useTexture ? 1 : 0,
            useNormalTexture: 0,
            useRoughnessTexture: 0,
            useMetallicTexture: 0,
            useEmissiveTexture: 0,
            alphaPass: 0,
            padding1: 0,
            padding2: 0,
            baseColorFactor: SIMD4<Float>(1, 1, 1, 1),
            emissiveFactor: .zero,
            roughnessFactor: 1.0,
            metallicFactor: 0.0,
            padding3: .zero
        )
        encoder.setFragmentBytes(
            &modelParams,
            length: MemoryLayout<ModelParams>.stride,
            index: BufferIndex.modelParams
        )
        encoder.drawIndexedPrimitives(
            type: snapshot.primitiveType,
            indexCount: snapshot.indexCount,
            indexType: snapshot.indexType,
            indexBuffer: snapshot.indexBuffer,
            indexBufferOffset: snapshot.indexBufferOffset
        )
    }
}
