//
//  TextureLoader.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 21.03.26.
//

@preconcurrency import Metal
@preconcurrency import MetalKit
import Foundation

// MARK: - MetalKit Texture Loader Implementation

/// Concrete implementation of TextureLoading using MetalKit's MTKTextureLoader
final class TextureLoader: TextureLoading {
    private let device: MTLDevice

    init(device: MTLDevice) {
        self.device = device
    }

    // MARK: - TextureLoading Protocol

    func load(from url: URL) async throws -> MTLTexture {
        try Task.checkCancellation()
        let loader = MTKTextureLoader(device: device)
        let texture = try await loader.newTexture(URL: url, options: options)
        try Task.checkCancellation()
        return texture
    }

    func load(named name: String, bundle: Bundle) async throws -> MTLTexture {
        try Task.checkCancellation()
        let loader = MTKTextureLoader(device: device)
        let texture = try await loader.newTexture(name: name, scaleFactor: 1, bundle: bundle, options: options)
        try Task.checkCancellation()
        return texture
    }

    private var options: [MTKTextureLoader.Option: Any] {
        [.generateMipmaps: true, .textureUsage: MTLTextureUsage.shaderRead.rawValue,
         .textureStorageMode: MTLStorageMode.private.rawValue]
    }

    /// Загрузить текстуру из данных
    func load(from data: Data) async throws -> MTLTexture {
        try Task.checkCancellation()
        let loader = MTKTextureLoader(device: device)
        let texture = try await loader.newTexture(data: data, options: options)
        try Task.checkCancellation()
        return texture
    }
}
