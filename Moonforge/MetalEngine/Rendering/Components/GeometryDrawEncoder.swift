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

    static func classify(alpha: Float, hasActiveBaseColorTexture: Bool) -> Self {
        guard !hasActiveBaseColorTexture, alpha.isFinite else { return .both }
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

enum GeometryDrawEncoder {
    static func draw(
        snapshot: RenderSnapshot,
        to encoder: MTLRenderCommandEncoder,
        transparentDepthStencil: MTLDepthStencilState?
    ) {
        if !snapshot.submeshes.isEmpty {
            drawSubmeshes(
                to: encoder,
                submeshes: snapshot.submeshes,
                uniforms: snapshot.uniforms,
                transparentDepthStencil: transparentDepthStencil
            )
        } else {
            drawProceduralGeometry(to: encoder, snapshot: snapshot)
        }
    }

    private static func drawSubmeshes(
        to encoder: MTLRenderCommandEncoder,
        submeshes: [SubmeshSnapshot],
        uniforms: Uniforms,
        transparentDepthStencil: MTLDepthStencilState?
    ) {
        func drawSubmesh(_ submesh: SubmeshSnapshot, alphaPass: UInt32) {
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
            encoder.setFragmentTexture(submesh.baseColorTexture, index: 0)
            encoder.setFragmentTexture(submesh.normalTexture, index: 1)
            encoder.setFragmentTexture(submesh.roughnessTexture, index: 2)
            encoder.setFragmentTexture(submesh.metallicTexture, index: 3)
            encoder.setFragmentTexture(submesh.emissiveTexture, index: 4)
            encoder.drawIndexedPrimitives(
                type: submesh.primitiveType,
                indexCount: submesh.indexCount,
                indexType: submesh.indexType,
                indexBuffer: submesh.indexBuffer,
                indexBufferOffset: submesh.indexBufferOffset
            )
        }

        for submesh in submeshes {
            let hasActiveBaseColorTexture = submesh.useBaseColorTexture
                && (submesh.baseColorTexture?.width ?? 0) > 0
            let colorPass = SubmeshColorPass.classify(
                alpha: submesh.baseColor.w,
                hasActiveBaseColorTexture: hasActiveBaseColorTexture
            )
            if colorPass.drawsOpaque {
                drawSubmesh(submesh, alphaPass: 1)
            }
        }

        encoder.setDepthStencilState(transparentDepthStencil)
        let modelView = uniforms.viewMatrix * uniforms.modelMatrix
        let transparentSubmeshes = TransparentSubmeshSorter.sortedKeys(
            for: submeshes,
            shouldInclude: { submesh in
                let hasActiveBaseColorTexture = submesh.useBaseColorTexture
                    && (submesh.baseColorTexture?.width ?? 0) > 0
                return SubmeshColorPass.classify(
                    alpha: submesh.baseColor.w,
                    hasActiveBaseColorTexture: hasActiveBaseColorTexture
                ).drawsTransparent
            },
            depth: { submesh in
                (modelView * SIMD4<Float>(submesh.sortCenter, 1)).z
            }
        )
        for entry in transparentSubmeshes {
            drawSubmesh(submeshes[entry.index], alphaPass: 2)
        }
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
