//
//  ModelIOGeometryMaterials.swift
//  Moonforge
//
//  Created on 19.12.26.
//

import ImageIO
import Metal
import MetalKit
import ModelIO
import simd

// MARK: - Material resolution

extension ModelIOGeometry {
    private struct TextureCacheKey: Hashable {
        let source: String
        let isSRGB: Bool
    }

    final class TextureLoadContext {
        let assetURL: URL
        let assetDirectory: URL
        let textureLoader: MTKTextureLoader
        let logger: MetalLogger?
        private var archiveReaders: [String: USDZArchiveReader] = [:]
        private var loadedTextures: [TextureCacheKey: LoadedTexture] = [:]

        init(assetURL: URL, textureLoader: MTKTextureLoader, logger: MetalLogger?) {
            self.assetURL = assetURL
            self.assetDirectory = assetURL.deletingLastPathComponent()
            self.textureLoader = textureLoader
            self.logger = logger
        }

        fileprivate func cachedTexture(source: String, isSRGB: Bool) -> LoadedTexture? {
            loadedTextures[TextureCacheKey(source: source, isSRGB: isSRGB)]
        }

        fileprivate func cacheTexture(_ texture: LoadedTexture, source: String, isSRGB: Bool) {
            loadedTextures[TextureCacheKey(source: source, isSRGB: isSRGB)] = texture
        }

        fileprivate func archiveReader(for path: String) throws -> USDZArchiveReader {
            let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
            if let existing = archiveReaders[standardized] {
                return existing
            }
            let reader = try USDZArchiveReader(url: URL(fileURLWithPath: standardized))
            archiveReaders[standardized] = reader
            return reader
        }
    }

    fileprivate struct LoadedTexture {
        let texture: MTLTexture
        let isOpaque: Bool
    }

    struct MaterialData {
        var baseColor = SIMD4<Float>(1, 1, 1, 1)
        var baseColorTexture: MTLTexture?
        var isBaseColorTextureOpaque = false
        var normalTexture: MTLTexture?
        var roughnessTexture: MTLTexture?
        var metallicTexture: MTLTexture?
        var emissiveTexture: MTLTexture?
        var emissiveColor: SIMD3<Float> = .zero
        var roughness: Float = 1.0
        var metallic: Float = 0.0
    }

    private struct TextureSource {
        let cacheKey: String
        let load: (MTKTextureLoader, [MTKTextureLoader.Option: Any]) throws -> LoadedTexture
    }

    private static func resolveBaseColor(from material: MDLMaterial?) -> SIMD4<Float> {
        guard let property = material?.property(with: .baseColor) else {
            return SIMD4<Float>(1, 1, 1, 1)
        }

        switch property.type {
        case .float4:
            let color = property.float4Value
            return SIMD4<Float>(color.x, color.y, color.z, color.w)

        case .float3:
            let color = property.float3Value
            return SIMD4<Float>(color.x, color.y, color.z, 1)

        case .float:
            let value = property.floatValue
            return SIMD4<Float>(value, value, value, 1)

        case .color:
            let color = property.float4Value
            return SIMD4<Float>(color.x, color.y, color.z, color.w)

        default:
            return SIMD4<Float>(1, 1, 1, 1)
        }
    }

    private static func resolveFloat(from material: MDLMaterial?, semantic: MDLMaterialSemantic, fallback: Float) -> Float {
        guard let property = material?.property(with: semantic) else {
            return fallback
        }

        switch property.type {
        case .float:
            return property.floatValue

        case .float2:
            return property.float2Value.x

        case .float3:
            return property.float3Value.x

        case .float4:
            return property.float4Value.x

        default:
            return fallback
        }
    }

    private static func resolveColor3(from material: MDLMaterial?, semantic: MDLMaterialSemantic) -> SIMD3<Float> {
        guard let property = material?.property(with: semantic) else {
            return .zero
        }

        switch property.type {
        case .float3:
            let value = property.float3Value
            return SIMD3<Float>(value.x, value.y, value.z)

        case .float4:
            let value = property.float4Value
            return SIMD3<Float>(value.x, value.y, value.z)

        case .color:
            let value = property.float4Value
            return SIMD3<Float>(value.x, value.y, value.z)

        default:
            return .zero
        }
    }

    private static func resolveTexture(
        from material: MDLMaterial?, semantic: MDLMaterialSemantic,
        context: TextureLoadContext, options: [MTKTextureLoader.Option: Any],
        checkOpacity: Bool = false
    ) throws -> LoadedTexture? {
        try Task.checkCancellation()
        var requested = false
        var lastFailure: String?
        let mapName = String(describing: semantic)
        let isSRGB = options[.SRGB] as? Bool == true

        for property in material?.properties(with: semantic) ?? [] {
            let prepared = try textureSource(for: property, context: context, checkOpacity: checkOpacity)
            guard let prepared else {
                if property.type == .texture || property.type == .URL { requested = true }
                continue
            }
            requested = true
            if let cached = context.cachedTexture(source: prepared.cacheKey, isSRGB: isSRGB) {
                return cached
            }
            do {
                let rawLoaded = try prepared.load(context.textureLoader, options)
                guard let texture = colorTextureView(rawLoaded.texture, options: options) else {
                    throw MetalError.textureCreationFailed
                }
                let loaded = LoadedTexture(texture: texture, isOpaque: rawLoaded.isOpaque)
                context.cacheTexture(loaded, source: prepared.cacheKey, isSRGB: isSRGB)
                context.logger?.log("Material '\(material?.name ?? "unnamed")' map=\(mapName): "
                    + "\(texture.width)x\(texture.height), format=\(texture.pixelFormat.rawValue), "
                    + "opaque=\(loaded.isOpaque)", level: .debug)
                return loaded
            } catch {
                lastFailure = String(describing: error)
                context.logger?.log(
                    "Material '\(material?.name ?? "unnamed")' map=\(mapName), property='\(property.name)': \(error)",
                    level: .warning
                )
            }
        }
        if requested {
            throw MetalError.modelLoadingFailed("Material '\(material?.name ?? "unnamed")' texture map \(mapName) could not be loaded: "
                + "\(lastFailure ?? "missing texture data or URL")")
        }
        return nil
    }

    private static func textureSource(
        for property: MDLMaterialProperty,
        context: TextureLoadContext,
        checkOpacity: Bool
    ) throws -> TextureSource? {
        if let texture = property.textureSamplerValue?.texture {
            let key = "mdl:\(ObjectIdentifier(texture))"
            return TextureSource(cacheKey: key) { loader, options in
                LoadedTexture(texture: try loader.newTexture(texture: texture, options: options), isOpaque: false)
            }
        }
        if property.type == .string, let path = property.stringValue, !path.isEmpty {
            if let embedded = USDZArchiveReader.parseEmbeddedReference(path) {
                let key = "usdz:\(URL(fileURLWithPath: embedded.archivePath).standardizedFileURL.path)[\(embedded.entryPath)]"
                return TextureSource(cacheKey: key) { loader, options in
                    let reader = try context.archiveReader(for: embedded.archivePath)
                    let data = try reader.extractData(for: embedded.entryPath)
                    return try loadTexture(from: data, loader: loader, options: options, checkOpacity: checkOpacity)
                }
            }
            let fileURL = path.hasPrefix("/")
                ? URL(fileURLWithPath: path)
                : context.assetDirectory.appendingPathComponent(path)
            return TextureSource(cacheKey: "url:\(fileURL.standardizedFileURL.path)") { loader, options in
                let data = try Data(contentsOf: fileURL)
                return try loadTexture(from: data, loader: loader, options: options, checkOpacity: checkOpacity)
            }
        }
        if property.type == .URL, let url = property.urlValue {
            guard url.standardizedFileURL != context.assetURL.standardizedFileURL else {
                return nil
            }
            return TextureSource(cacheKey: "url:\(url.standardizedFileURL.path)") { loader, options in
                let data = try Data(contentsOf: url)
                return try loadTexture(from: data, loader: loader, options: options, checkOpacity: checkOpacity)
            }
        }
        return nil
    }

    private static func isImageOpaque(_ cgImage: CGImage) -> Bool {
        let alphaOffset: Int
        switch cgImage.alphaInfo {
        case .none, .noneSkipLast, .noneSkipFirst:
            return true

        case .last, .premultipliedLast, .alphaOnly:
            guard cgImage.bitsPerComponent == 8, cgImage.bitsPerPixel.isMultiple(of: 8) else { return false }
            alphaOffset = cgImage.bitsPerPixel / 8 - 1

        case .first, .premultipliedFirst:
            guard cgImage.bitsPerComponent == 8, cgImage.bitsPerPixel.isMultiple(of: 8) else { return false }
            alphaOffset = 0

        @unknown default:
            return false
        }

        guard let cfData = cgImage.dataProvider?.data,
              let bytes = CFDataGetBytePtr(cfData) else { return false }
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = cgImage.bytesPerRow
        let bytesPerPixel = cgImage.bitsPerPixel / 8
        let length = CFDataGetLength(cfData)
        guard height > 0, width > 0, (height - 1) * bytesPerRow + (width - 1) * bytesPerPixel + alphaOffset < length else {
            return false
        }
        var rowPtr = bytes.advanced(by: alphaOffset)
        for _ in 0..<height {
            var pixelPtr = rowPtr
            for _ in 0..<width {
                if pixelPtr.pointee < 255 {
                    return false
                }
                pixelPtr = pixelPtr.advanced(by: bytesPerPixel)
            }
            rowPtr = rowPtr.advanced(by: bytesPerRow)
        }
        return true
    }

    private static func loadTexture(
        from data: Data,
        loader: MTKTextureLoader,
        options: [MTKTextureLoader.Option: Any],
        checkOpacity: Bool
    ) throws -> LoadedTexture {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return LoadedTexture(texture: try loader.newTexture(data: data, options: options), isOpaque: false)
        }
        let imageOptions: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, imageOptions as CFDictionary) else {
            return LoadedTexture(texture: try loader.newTexture(data: data, options: options), isOpaque: false)
        }
        let isOpaque = checkOpacity ? isImageOpaque(cgImage) : false
        return LoadedTexture(texture: try loader.newTexture(cgImage: cgImage, options: options), isOpaque: isOpaque)
    }

    private static func colorTextureView(
        _ texture: MTLTexture,
        options: [MTKTextureLoader.Option: Any]
    ) -> MTLTexture? {
        guard options[.SRGB] as? Bool == true else { return texture }
        // ModelIO-backed textures can ignore the loader's SRGB option. Reinterpret
        // their authored color bytes so Metal decodes them before lighting.
        switch texture.pixelFormat {
        case .rgba8Unorm:
            return texture.makeTextureView(pixelFormat: .rgba8Unorm_srgb)

        case .bgra8Unorm:
            return texture.makeTextureView(pixelFormat: .bgra8Unorm_srgb)

        default:
            return texture
        }
    }

    static func resolveMaterialData(
        from material: MDLMaterial?,
        context: TextureLoadContext
    ) throws -> MaterialData {
        let colorOptions: [MTKTextureLoader.Option: Any] = [
            .generateMipmaps: true,
            .textureUsage: MTLTextureUsage.shaderRead.union(.pixelFormatView).rawValue,
            .textureStorageMode: MTLStorageMode.private.rawValue,
            .origin: MTKTextureLoader.Origin.bottomLeft,
            .SRGB: true
        ]

        var dataOptions = colorOptions
        dataOptions[.SRGB] = false
        let baseColorLoaded = try resolveTexture(
            from: material, semantic: .baseColor, context: context, options: colorOptions, checkOpacity: true
        )
        let emissiveTexture = try resolveTexture(
            from: material, semantic: .emission, context: context, options: colorOptions
        )?.texture
        let metallicTexture = try resolveTexture(
            from: material, semantic: .metallic, context: context, options: dataOptions
        )?.texture
        let roughnessTexture = try resolveTexture(
            from: material, semantic: .roughness, context: context, options: dataOptions
        )?.texture
        let normalTexture = try resolveTexture(
            from: material, semantic: .tangentSpaceNormal, context: context, options: dataOptions
        )?.texture
        let baseColorTexture = baseColorLoaded?.texture
        return MaterialData(
            baseColor: baseColorTexture == nil ? resolveBaseColor(from: material) : SIMD4<Float>(repeating: 1),
            baseColorTexture: baseColorTexture,
            isBaseColorTextureOpaque: baseColorLoaded?.isOpaque ?? false,
            normalTexture: normalTexture,
            roughnessTexture: roughnessTexture,
            metallicTexture: metallicTexture,
            emissiveTexture: emissiveTexture,
            emissiveColor: emissiveTexture == nil ? resolveColor3(from: material, semantic: .emission) : SIMD3<Float>(repeating: 1),
            roughness: roughnessTexture == nil
                ? resolveFloat(from: material, semantic: .roughness, fallback: 1.0)
                : 1.0,
            metallic: metallicTexture == nil
                ? resolveFloat(from: material, semantic: .metallic, fallback: 0.0)
                : 1.0
        )
    }
}
