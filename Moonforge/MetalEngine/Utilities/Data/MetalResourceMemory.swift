//
//  MetalResourceMemory.swift
//  Moonforge
//
//  Created on 19.12.26.
//

import Metal

/// Computes GPU memory usage in bytes for Metal buffers and textures.
/// Prefers `MTLAllocation.allocatedSize` on real GPUs and falls back to exact
/// geometry/format calculation when the driver reports `0` (such as iOS Simulator).
enum MetalResourceMemory {
    static func rootObject(for resource: any MTLResource) -> any MTLResource {
        if let texture = resource as? any MTLTexture {
            var current: any MTLTexture = texture
            while let parent = current.parent {
                current = parent
            }
            if let buffer = current.buffer {
                return buffer
            }
            return current
        }
        return resource
    }

    static func byteSize(for resource: any MTLResource) -> Int {
        let root = rootObject(for: resource)
        if root.allocatedSize > 0 {
            return root.allocatedSize
        }
        if let buffer = root as? any MTLBuffer {
            return buffer.length
        }
        if let texture = root as? any MTLTexture {
            return estimatedTextureBytes(for: texture)
        }
        return 0
    }

    static func estimatedTextureBytes(for texture: any MTLTexture) -> Int {
        let bytesPerPixel = Self.bytesPerPixel(for: texture.pixelFormat)
        let slices = max(1, texture.arrayLength) * (texture.textureType == .typeCube || texture.textureType == .typeCubeArray ? 6 : 1)
        let samples = max(1, texture.sampleCount)
        let levels = max(1, texture.mipmapLevelCount)

        var total = 0
        for level in 0..<levels {
            let width = max(1, texture.width >> level)
            let height = max(1, texture.height >> level)
            let depth = max(1, texture.depth >> level)
            total += width * height * depth * bytesPerPixel
        }
        return total * slices * samples
    }

    private static func bytesPerPixel(for format: MTLPixelFormat) -> Int {
        switch format {
        case .r8Unorm, .r8Snorm, .r8Uint, .r8Sint, .a8Unorm:
            return 1

        case .r16Unorm, .r16Snorm, .r16Uint, .r16Sint, .r16Float,
             .rg8Unorm, .rg8Snorm, .rg8Uint, .rg8Sint, .b5g6r5Unorm, .a1bgr5Unorm, .abgr4Unorm, .bgr5A1Unorm:
            return 2

        case .r32Uint, .r32Sint, .r32Float, .rg16Unorm, .rg16Snorm, .rg16Uint, .rg16Sint, .rg16Float,
             .rgba8Unorm, .rgba8Unorm_srgb, .rgba8Snorm, .rgba8Uint, .rgba8Sint,
             .bgra8Unorm, .bgra8Unorm_srgb, .rgb10a2Unorm, .rgb10a2Uint, .rg11b10Float, .rgb9e5Float,
             .depth32Float, .stencil8:
            return 4

        case .rg32Uint, .rg32Sint, .rg32Float, .rgba16Unorm, .rgba16Snorm, .rgba16Uint, .rgba16Sint, .rgba16Float,
             .depth32Float_stencil8:
            return 8

        case .rgba32Uint, .rgba32Sint, .rgba32Float:
            return 16

        default:
            return 4
        }
    }
}
