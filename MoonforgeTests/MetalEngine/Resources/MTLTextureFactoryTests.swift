//
//  MTLTextureFactoryTests.swift
//  MoonforgeTests
//
//  Created by Yauheni Kozich on 21.03.26.
//

@preconcurrency import Metal
import Testing
@testable import Moonforge

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
struct MTLTextureFactoryTests {
    private func makeFactory() throws -> (device: MTLDevice, factory: MTLTextureFactory) {
        let device = try #require(MTLCreateSystemDefaultDevice(), "Metal device not available")
        return (device, MTLTextureFactory(device: device))
    }

    // MARK: - Fallback Texture Tests

    @Test
    func testCreateFallbackTexture() throws {
        let (_, factory) = try makeFactory()
        let texture = factory.createFallback(size: 256)

        #expect(texture != nil)
        #expect(texture?.width == 256)
        #expect(texture?.height == 256)
        #expect(texture?.pixelFormat == .rgba8Unorm)
    }

    @Test
    func testCreateFallbackWithCustomSize() throws {
        let (_, factory) = try makeFactory()
        let texture = factory.createFallback(size: 512)

        #expect(texture != nil)
        #expect(texture?.width == 512)
        #expect(texture?.height == 512)
    }

    @Test
    func testCreateFallbackWithInvalidSize() throws {
        let (_, factory) = try makeFactory()
        let texture = factory.createFallback(size: 0)
        #expect(texture == nil)

        let negativeTexture = factory.createFallback(size: -10)
        #expect(negativeTexture == nil)
    }

    // MARK: - Checkerboard Texture Tests

    @Test
    func testCreateCheckerboard() throws {
        let (_, factory) = try makeFactory()
        let texture = factory.createCheckerboard(size: 128, tileSize: 16)

        #expect(texture != nil)
        #expect(texture?.width == 128)
        #expect(texture?.height == 128)
        #expect(texture?.pixelFormat == .rgba8Unorm)
    }

    @Test
    func testCreateCheckerboardWithStandardTileSize() throws {
        let (_, factory) = try makeFactory()
        let texture = factory.createCheckerboard(size: 256, tileSize: 16)

        #expect(texture != nil)
        #expect(texture?.width == 256)
        #expect(texture?.height == 256)
    }

    @Test
    func testCreateCheckerboardWithInvalidSize() throws {
        let (_, factory) = try makeFactory()
        let texture = factory.createCheckerboard(size: 0, tileSize: 16)
        #expect(texture == nil)

        let invalidTileSize = factory.createCheckerboard(size: 64, tileSize: 0)
        #expect(invalidTileSize == nil)
    }

    // MARK: - Solid Color Texture Tests

    @Test
    func testCreateSolidColor() throws {
        let (_, factory) = try makeFactory()
        let texture = factory.createSolidColor(
            size: 64,
            red: 1.0,
            green: 0.5,
            blue: 0.25,
            alpha: 0.8
        )

        #expect(texture != nil)
        #expect(texture?.width == 64)
        #expect(texture?.height == 64)
        #expect(texture?.pixelFormat == .rgba8Unorm)
    }

    @Test
    func testCreateSolidColorWithZeroValues() throws {
        let (_, factory) = try makeFactory()
        let texture = factory.createSolidColor(
            size: 32,
            red: 0.0,
            green: 0.0,
            blue: 0.0,
            alpha: 0.0
        )

        #expect(texture != nil)
        #expect(texture?.width == 32)
        #expect(texture?.height == 32)
    }

    @Test
    func testCreateSolidColorWithOneValues() throws {
        let (_, factory) = try makeFactory()
        let texture = factory.createSolidColor(
            size: 32,
            red: 1.0,
            green: 1.0,
            blue: 1.0,
            alpha: 1.0
        )

        #expect(texture != nil)
        #expect(texture?.width == 32)
        #expect(texture?.height == 32)
    }

    @Test
    func testSolidColorRejectsNonFiniteComponents() throws {
        let (_, factory) = try makeFactory()
        #expect(factory.createSolidColor(size: 1, red: .nan, green: 0, blue: 0, alpha: 1) == nil)
        #expect(factory.createSolidColor(size: 1, red: 0, green: 0, blue: 0, alpha: .nan) == nil)
    }

    @Test
    func testCreateSolidColorWithInvalidSize() throws {
        let (_, factory) = try makeFactory()
        let texture = factory.createSolidColor(
            size: 0,
            red: 1.0,
            green: 0.0,
            blue: 0.0,
            alpha: 1.0
        )
        #expect(texture == nil)
    }

    @Test
    func testCreateSolidColorWithClampedValues() throws {
        let (_, factory) = try makeFactory()
        // Values outside 0-1 range should be clamped
        let texture = factory.createSolidColor(
            size: 32,
            red: 1.5,    // Should clamp to 1.0
            green: -0.5, // Should clamp to 0.0
            blue: 2.0,   // Should clamp to 1.0
            alpha: -1.0  // Should clamp to 0.0
        )

        #expect(texture != nil)
    }

    // MARK: - Texture Usage Tests

    @Test
    func testFallbackTextureHasCorrectUsage() throws {
        let (_, factory) = try makeFactory()
        let texture = factory.createFallback(size: 256)

        #expect(texture != nil)
        #expect(texture?.usage.contains(.shaderRead) ?? false)
    }

    @Test
    func testCheckerboardTextureHasCorrectUsage() throws {
        let (_, factory) = try makeFactory()
        let texture = factory.createCheckerboard(size: 64, tileSize: 8)

        #expect(texture != nil)
        #expect(texture?.usage.contains(.shaderRead) ?? false)
    }

    // MARK: - Mipmap Tests

    @Test
    func testFallbackTextureHasMipmaps() throws {
        let (_, factory) = try makeFactory()
        let texture = factory.createFallback(size: 256)

        #expect(texture != nil)
        #expect(texture?.mipmapLevelCount == 9) // log2(256) + 1
    }

    // MARK: - Description Tests

    @Test
    func testDescription() throws {
        let (device, factory) = try makeFactory()
        let description = factory.description
        #expect(description.contains("MTLTextureFactory"))
        #expect(description.contains(device.name))
    }
}
