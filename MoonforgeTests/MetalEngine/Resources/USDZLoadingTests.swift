//
//  USDZLoadingTests.swift
//  MoonforgeTests
//
//  Created on 19.12.26.
//

@preconcurrency import Metal
import Testing
@testable import Moonforge

@Suite
struct USDZLoadingTests {
    @Test
    func testParseEmbeddedReference() {
        let parsed = USDZArchiveReader.parseEmbeddedReference("/path/to/Sorceress.usdz[0/Material.002_baseColor.png]")
        #expect(parsed?.archivePath == "/path/to/Sorceress.usdz")
        #expect(parsed?.entryPath == "0/Material.002_baseColor.png")
        #expect(USDZArchiveReader.parseEmbeddedReference("plain/texture.png") == nil)
        #expect(USDZArchiveReader.parseEmbeddedReference("/path/to/model.usdz[]") == nil)
    }

    @Test
    func testUSDZArchiveReaderExtractsSorceressTextures() throws {
        let url = try #require(
            Bundle.main.url(forResource: "Sorceress", withExtension: "usdz")
                ?? Bundle.main.url(forResource: "Sorceress", withExtension: "usdz", subdirectory: "Models")
        )
        let reader = try USDZArchiveReader(url: url)
        #expect(reader.entryNames.contains("0/Material.002_baseColor.png"))
        #expect(reader.entryNames.contains("0/Material.002_emissive_scale0.jpg"))
        #expect(reader.entryNames.contains("0/Material_baseColor.png"))
        #expect(reader.entryNames.contains("0/Material_emissive.jpg"))

        let pngData = try reader.extractData(for: "0/Material_baseColor.png")
        #expect(pngData.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
        let jpgData = try reader.extractData(for: "0/Material_emissive.jpg")
        #expect(jpgData.prefix(2) == Data([0xFF, 0xD8]))
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testSorceressLoadsTexturesDirectlyAndDeduplicatesSharedMaps() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let geometry = try ModelIOGeometry(device: device, resourceName: "Sorceress", ext: "usdz")

        #expect(geometry.submeshes.count == 4)
        #expect(geometry.estimatedByteSize > 0)

        var uniqueRootTextures = Set<ObjectIdentifier>()
        for submesh in geometry.submeshes {
            let base = try #require(submesh.baseColorTexture)
            let emissive = try #require(submesh.emissiveTexture)
            #expect(base.pixelFormat == .rgba8Unorm_srgb || base.pixelFormat == .bgra8Unorm_srgb)
            #expect(emissive.pixelFormat == .rgba8Unorm_srgb || emissive.pixelFormat == .bgra8Unorm_srgb)
            uniqueRootTextures.insert(ObjectIdentifier(MetalResourceMemory.rootObject(for: base)))
            uniqueRootTextures.insert(ObjectIdentifier(MetalResourceMemory.rootObject(for: emissive)))
        }
        // Two materials each have baseColor + emissive shared across 4 submeshes.
        #expect(uniqueRootTextures.count == 4)
    }

    @MainActor
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testGeometryCacheTracksBytesAndEvictsByByteBudget() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let sphere = try ModelIOGeometry(device: device, resourceName: "icosphere", ext: "obj")
        #expect(sphere.estimatedByteSize > 0)

        let tightBudget = sphere.estimatedByteSize
        let cache = ModelIOGeometryCache(device: device, capacity: 16, maxTotalCostBytes: tightBudget)
        let first = try cache.getGeometry(resourceName: "icosphere", extension: "obj")
        #expect(cache.count == 1)
        #expect(cache.totalCostBytes == first.estimatedByteSize)

        let second = try cache.getGeometry(
            resourceName: "icosphere",
            extension: "obj",
            preferredCameraDistance: 4.2
        )
        #expect(cache.count == 1)
        #expect(cache.totalCostBytes <= tightBudget)
        #expect(second.estimatedByteSize == first.estimatedByteSize)

        cache.clear()
        #expect(cache.isEmpty)
        #expect(cache.totalCostBytes == 0)
    }
}
