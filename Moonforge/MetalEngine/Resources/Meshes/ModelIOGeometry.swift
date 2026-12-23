//
//  ModelIOGeometry.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 17.03.26.
//

import Metal
import MetalKit
import ModelIO
import simd
import QuartzCore

// MARK: - ModelIO Geometry

final class ModelIOGeometry: GeometrySource {
    let vertexBuffer: MTLBuffer
    let indexBuffer: MTLBuffer
    let vertexBufferOffset: Int
    let indexBufferOffset: Int
    let indexCount: Int
    let indexType: MTLIndexType
    let vertexDescriptor: MTLVertexDescriptor
    let primitiveType: MTLPrimitiveType
    let preparationSummary: String
    let loadStatus: ModelLoadStatus
    let shaderNames: (vertex: String, fragment: String) = (
        MetalConfiguration.Shaders.modelVertex,
        MetalConfiguration.Shaders.modelFragment
    )
    let opaqueFragmentName: String? = MetalConfiguration.Shaders.modelOpaqueFragment
    let submeshes: [SubmeshGeometry]
    let estimatedByteSize: Int
    let preferredCameraDistance: Float?
    let boundsSize: SIMD3<Float>?
    let isBlendingEnabled: Bool = true
    private let logger: MetalLogger?

    init(
        device: MTLDevice,
        resourceName: String,
        ext: String = "obj",
        bundle: Bundle = .main,
        preferredCameraDistance: Float? = nil,
        logger: MetalLogger? = nil
    ) throws {
        self.preferredCameraDistance = preferredCameraDistance
        self.logger = logger
        let preparationStart = CACurrentMediaTime()
        let url = bundle.url(forResource: resourceName, withExtension: ext)
            ?? bundle.url(forResource: resourceName, withExtension: ext, subdirectory: "Models")
        guard let url else {
            throw MetalError.modelLoadingFailed("Resource not found: \(resourceName).\(ext)")
        }

        let allocator = MTKMeshBufferAllocator(device: device)
        let mdlDescriptor = ModelIOGeometry.makeMDLVertexDescriptor()
        let asset = MDLAsset(url: url, vertexDescriptor: mdlDescriptor, bufferAllocator: allocator)

        try Task.checkCancellation()
        // Intentionally skip asset.loadTextures() to avoid ModelIO's internal CMPhoto
        // JPEG decode path (CVPixelBufferCreate err -6680) and control texture formats directly.
        let assetReady = CACurrentMediaTime()

        let (mdlMeshes, status) = try Self.prepareMeshes(in: asset, descriptor: mdlDescriptor)
        loadStatus = status
        boundsSize = try Self.bakeTransforms(in: mdlMeshes, normalizeSize: ext.lowercased() == "usdz")

        let metalMeshes = try Self.makeMetalMeshes(from: mdlMeshes, device: device)
        guard let firstMesh = metalMeshes.first,
              let firstVertexBufferInfo = firstMesh.mtk.vertexBuffers.first,
              !firstMesh.mtk.submeshes.isEmpty else {
            throw MetalError.modelLoadingFailed("No submesh found in asset")
        }

        guard let mtlDescriptor = MTKMetalVertexDescriptorFromModelIO(mdlDescriptor) else {
            throw MetalError.modelLoadingFailed("Failed to convert ModelIO vertex descriptor")
        }

        let firstSubmesh = firstMesh.mtk.submeshes[0]
        vertexBuffer = firstVertexBufferInfo.buffer
        indexBuffer = firstSubmesh.indexBuffer.buffer
        vertexBufferOffset = firstVertexBufferInfo.offset
        indexBufferOffset = firstSubmesh.indexBuffer.offset
        indexCount = firstSubmesh.indexCount
        indexType = firstSubmesh.indexType
        primitiveType = firstSubmesh.primitiveType
        vertexDescriptor = mtlDescriptor
        let meshesReady = CACurrentMediaTime()
        
        submeshes = try Self.makeSubmeshes(
            from: metalMeshes,
            device: device,
            assetURL: url,
            logger: logger
        )
        estimatedByteSize = Self.calculateAllocatedByteSize(
            primaryVertexBuffer: vertexBuffer,
            primaryIndexBuffer: indexBuffer,
            submeshes: submeshes
        )
        let now = CACurrentMediaTime()
        let assetMs = (assetReady - preparationStart) * 1000
        let meshesMs = (meshesReady - assetReady) * 1000
        let materialsMs = (now - meshesReady) * 1000
        let totalMs = (now - preparationStart) * 1000
        preparationSummary = "Model preparation '\(resourceName)': "
            + "asset_ms=\(assetMs), "
            + "meshes_ms=\(meshesMs), "
            + "materials_ms=\(materialsMs), "
            + "total_ms=\(totalMs), "
            + "mainThread=\(Thread.isMainThread)"
        logger?.log(preparationSummary, level: .debug)
        logger?.log("ModelIOGeometry: Created \(submeshes.count) submeshes across \(metalMeshes.count) meshes", level: .debug)
    }

    private static func makeMetalMeshes(
        from mdlMeshes: [MDLMesh],
        device: MTLDevice
    ) throws -> [(mdl: MDLMesh, mtk: MTKMesh)] {
        try mdlMeshes.map { mdlMesh in
            try Task.checkCancellation()
            do {
                return (mdlMesh, try MTKMesh(mesh: mdlMesh, device: device))
            } catch {
                throw MetalError.modelLoadingFailed("MTKMesh creation failed: \(error.localizedDescription)")
            }
        }
    }

    private static func prepareMeshes(
        in asset: MDLAsset,
        descriptor mdlDescriptor: MDLVertexDescriptor
    ) throws -> ([MDLMesh], ModelLoadStatus) {
        let mdlMeshes = asset.childObjects(of: MDLMesh.self).compactMap { $0 as? MDLMesh }
        guard !mdlMeshes.isEmpty else {
            throw MetalError.modelLoadingFailed("No mesh found in asset")
        }
        var generatedNormals = false
        var generatedUVs = false

        for mdlMesh in mdlMeshes {
            try Task.checkCancellation()
            if mdlMesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal, as: .float3) == nil {
                mdlMesh.addNormals(withAttributeNamed: MDLVertexAttributeNormal, creaseThreshold: 0.0)
                generatedNormals = true
            }

            if mdlMesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeTextureCoordinate, as: .float2) == nil {
                mdlMesh.addUnwrappedTextureCoordinates(forAttributeNamed: MDLVertexAttributeTextureCoordinate)
                generatedUVs = true
            }

            mdlMesh.vertexDescriptor = mdlDescriptor
        }

        return (mdlMeshes, (generatedNormals || generatedUVs) ? .missingAttributes : .ok)
    }

    private static func makeSubmeshes(
        from metalMeshes: [(mdl: MDLMesh, mtk: MTKMesh)],
        device: MTLDevice,
        assetURL: URL,
        logger: MetalLogger?
    ) throws -> [SubmeshGeometry] {
        var createdSubmeshes: [SubmeshGeometry] = []
        let textureLoader = MTKTextureLoader(device: device)
        let context = TextureLoadContext(assetURL: assetURL, textureLoader: textureLoader, logger: logger)

        for (mdlMesh, mtkMesh) in metalMeshes {
            try Task.checkCancellation()
            guard let vertexBufferInfo = mtkMesh.vertexBuffers.first else { continue }

            for (index, mtkSubmesh) in mtkMesh.submeshes.enumerated() {
                try Task.checkCancellation()
                guard mtkSubmesh.indexType == .uint16 || mtkSubmesh.indexType == .uint32 else {
                    continue
                }

                let indexBufferInfo = mtkSubmesh.indexBuffer

                let mdlSubmesh = index < mdlMesh.submeshes?.count ?? 0
                    ? mdlMesh.submeshes?[index] as? MDLSubmesh
                    : nil

                let material = mdlSubmesh?.material
                let materialData = try Self.resolveMaterialData(
                    from: material,
                    context: context
                )

                let bounds = try submeshBounds(mesh: mdlMesh, submesh: mtkSubmesh)
                let submesh = SubmeshGeometry(
                    vertexBuffer: vertexBufferInfo.buffer,
                    indexBuffer: indexBufferInfo.buffer,
                    indexCount: mtkSubmesh.indexCount,
                    indexType: mtkSubmesh.indexType,
                    primitiveType: mtkSubmesh.primitiveType,
                    baseColorTexture: materialData.baseColorTexture,
                    normalTexture: materialData.normalTexture,
                    roughnessTexture: materialData.roughnessTexture,
                    metallicTexture: materialData.metallicTexture,
                    emissiveTexture: materialData.emissiveTexture,
                    baseColor: materialData.baseColor,
                    emissiveColor: materialData.emissiveColor,
                    roughness: materialData.roughness,
                    metallic: materialData.metallic,
                    vertexBufferOffset: vertexBufferInfo.offset,
                    indexBufferOffset: indexBufferInfo.offset,
                    sortCenter: bounds?.center ?? .zero,
                    bounds: bounds,
                    isBaseColorTextureOpaque: materialData.isBaseColorTextureOpaque
                )
                createdSubmeshes.append(submesh)
            }
        }

        guard !createdSubmeshes.isEmpty else {
            throw MetalError.modelLoadingFailed("No supported submeshes found in asset")
        }

        return createdSubmeshes
    }

    private static func submeshBounds(mesh: MDLMesh, submesh: MTKSubmesh) throws -> SubmeshBounds? {
        guard let positions = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3),
              submesh.indexCount > 0 else { return nil }
        let indexBufferInfo = submesh.indexBuffer
        let indices = indexBufferInfo.buffer.contents().advanced(by: indexBufferInfo.offset)
        var minimum = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maximum = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for element in 0..<submesh.indexCount {
            if element.isMultiple(of: 4096) { try Task.checkCancellation() }
            let vertexIndex: Int
            if submesh.indexType == .uint16 {
                vertexIndex = Int(indices.load(fromByteOffset: element * 2, as: UInt16.self))
            } else {
                vertexIndex = Int(indices.load(fromByteOffset: element * 4, as: UInt32.self))
            }
            let position = Self.readFloat3(from: positions.dataStart.advanced(by: vertexIndex * positions.stride))
            minimum = simd_min(minimum, position)
            maximum = simd_max(maximum, position)
        }
        let center = (minimum + maximum) * 0.5
        let halfExtents = (maximum - minimum) * 0.5
        return SubmeshBounds(center: center, halfExtents: halfExtents)
    }

    static func makeStandardVertexDescriptor() -> MTLVertexDescriptor? {
        MTKMetalVertexDescriptorFromModelIO(makeMDLVertexDescriptor())
    }

    private static func makeMDLVertexDescriptor() -> MDLVertexDescriptor {
        let descriptor = MDLVertexDescriptor()
        descriptor.attributes[0] = MDLVertexAttribute(
            name: MDLVertexAttributePosition,
            format: .float3,
            offset: 0,
            bufferIndex: 0
        )
        descriptor.attributes[2] = MDLVertexAttribute(
            name: MDLVertexAttributeNormal,
            format: .float3,
            offset: 12,
            bufferIndex: 0
        )
        descriptor.attributes[3] = MDLVertexAttribute(
            name: MDLVertexAttributeTextureCoordinate,
            format: .float2,
            offset: 24,
            bufferIndex: 0
        )
        descriptor.layouts[0] = MDLVertexBufferLayout(stride: 32)
        return descriptor
    }

    /// Preserve the authored hierarchy, then center USDZ assets at a consistent inspection scale.
    private static func bakeTransforms(in meshes: [MDLMesh], normalizeSize: Bool) throws -> SIMD3<Float> {
        var minimum = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maximum = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for mesh in meshes {
            guard let positions = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3) else {
                throw MetalError.modelLoadingFailed("Mesh has no position attribute: \(mesh.name)")
            }
            let transform = MDLTransform.globalTransform(with: mesh, atTime: 0)
            let linear = float3x3(SIMD3<Float>(transform.columns.0.x, transform.columns.0.y, transform.columns.0.z),
                                   SIMD3<Float>(transform.columns.1.x, transform.columns.1.y, transform.columns.1.z),
                                   SIMD3<Float>(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z))
            guard abs(simd_determinant(linear)) > Float.leastNormalMagnitude else {
                throw MetalError.modelLoadingFailed("Mesh has a singular transform: \(mesh.name)")
            }
            let normalTransform = simd_transpose(simd_inverse(linear))
            let normals = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal, as: .float3)
            for index in 0..<mesh.vertexCount {
                let pointer = positions.dataStart.advanced(by: index * positions.stride)
                let local = readFloat3(from: pointer)
                let transformed = transform * SIMD4<Float>(local, 1)
                let world = SIMD3<Float>(transformed.x, transformed.y, transformed.z)
                guard world.x.isFinite, world.y.isFinite, world.z.isFinite else {
                    throw MetalError.modelLoadingFailed("Mesh has non-finite positions: \(mesh.name)")
                }
                writeFloat3(world, to: pointer)
                minimum = simd_min(minimum, world)
                maximum = simd_max(maximum, world)
                if let normals {
                    let pointer = normals.dataStart.advanced(by: index * normals.stride)
                    let normal = normalTransform * readFloat3(from: pointer)
                    if simd_length_squared(normal) > 0 {
                        writeFloat3(simd_normalize(normal), to: pointer)
                    }
                }
            }
        }
        let center = (minimum + maximum) * 0.5
        let extent = maximum - minimum
        let longestSide = max(extent.x, max(extent.y, extent.z))
        guard longestSide.isFinite, longestSide > 0 else {
            throw MetalError.modelLoadingFailed("Asset has empty bounds")
        }
        guard normalizeSize else { return extent }
        let scale: Float = 2.0 / longestSide
        for mesh in meshes {
            guard let positions = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3) else { continue }
            for index in 0..<mesh.vertexCount {
                let pointer = positions.dataStart.advanced(by: index * positions.stride)
                writeFloat3((readFloat3(from: pointer) - center) * scale, to: pointer)
            }
        }
        return extent * scale
    }

    private static func calculateAllocatedByteSize(
        primaryVertexBuffer: MTLBuffer,
        primaryIndexBuffer: MTLBuffer,
        submeshes: [SubmeshGeometry]
    ) -> Int {
        var seen = Set<ObjectIdentifier>()
        var total = 0

        func add(_ resource: (any MTLResource)?) {
            guard let resource else { return }
            let root = MetalResourceMemory.rootObject(for: resource)
            let id = ObjectIdentifier(root)
            if seen.insert(id).inserted {
                total += MetalResourceMemory.byteSize(for: root)
            }
        }

        add(primaryVertexBuffer)
        add(primaryIndexBuffer)
        for submesh in submeshes {
            add(submesh.vertexBuffer)
            add(submesh.indexBuffer)
            add(submesh.baseColorTexture)
            add(submesh.normalTexture)
            add(submesh.roughnessTexture)
            add(submesh.metallicTexture)
            add(submesh.emissiveTexture)
        }
        return total
    }

    private static func readFloat3(from pointer: UnsafeMutableRawPointer) -> SIMD3<Float> {
        SIMD3<Float>(pointer.loadUnaligned(as: Float.self),
                     pointer.loadUnaligned(fromByteOffset: 4, as: Float.self),
                     pointer.loadUnaligned(fromByteOffset: 8, as: Float.self))
    }

    private static func writeFloat3(_ value: SIMD3<Float>, to pointer: UnsafeMutableRawPointer) {
        pointer.storeBytes(of: value.x, as: Float.self)
        pointer.storeBytes(of: value.y, toByteOffset: 4, as: Float.self)
        pointer.storeBytes(of: value.z, toByteOffset: 8, as: Float.self)
    }
}
