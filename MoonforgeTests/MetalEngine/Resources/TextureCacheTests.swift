//
//  TextureCacheTests.swift
//  MoonforgeTests
//
//  Created by Yauheni Kozich on 21.03.26.
//

@preconcurrency import Metal
import Testing
@testable import Moonforge

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
struct TextureCacheTests {
    // MARK: - Basic Operations

    @Test
    func testSetAndGet() throws {
        let cache = TextureCache(capacity: 3)
        let mockTexture = try createMockTexture()
        cache.set("texture1", texture: mockTexture)
        let retrieved = cache.get("texture1")

        #expect(retrieved != nil)
        #expect(retrieved === mockTexture)
    }

    @Test
    func testGetNonExistentKey() {
        let cache = TextureCache(capacity: 3)
        let retrieved = cache.get("nonexistent")
        #expect(retrieved == nil)
    }

    @Test
    func testRemove() throws {
        let cache = TextureCache(capacity: 3)
        let mockTexture = try createMockTexture()
        cache.set("texture1", texture: mockTexture)
        cache.remove("texture1")
        let retrieved = cache.get("texture1")

        #expect(retrieved == nil)
    }

    @Test
    func testClear() throws {
        let cache = TextureCache(capacity: 3)
        let mockTexture = try createMockTexture()
        cache.set("texture1", texture: mockTexture)
        cache.set("texture2", texture: mockTexture)
        cache.clear()

        #expect(cache.isEmpty)
    }

    // MARK: - LRU Eviction

    @Test
    func testEvictsLeastRecentlyUsed() throws {
        let cache = TextureCache(capacity: 3)
        let texture1 = try createMockTexture()
        let texture2 = try createMockTexture()
        let texture3 = try createMockTexture()

        cache.set("texture1", texture: texture1)
        cache.set("texture2", texture: texture2)
        cache.set("texture3", texture: texture3)

        #expect(cache.count == 3)

        // Access texture1 to make it recently used
        _ = cache.get("texture1")

        // Add new texture - should evict texture2 (least recently used)
        let texture4 = try createMockTexture()
        cache.set("texture4", texture: texture4)

        #expect(cache.get("texture1") != nil)
        #expect(cache.get("texture2") == nil)
        #expect(cache.get("texture3") != nil)
        #expect(cache.get("texture4") != nil)
    }

    @Test
    func testReadUpdatesRecency() throws {
        let smallCache = TextureCache(capacity: 2)
        let texture1 = try createMockTexture()
        let texture2 = try createMockTexture()

        smallCache.set("texture1", texture: texture1)
        smallCache.set("texture2", texture: texture2)

        // Access texture1 to update its recency
        _ = smallCache.get("texture1")

        // Add new texture - should evict texture2 (least recently used)
        let texture3 = try createMockTexture()
        smallCache.set("texture3", texture: texture3)

        #expect(smallCache.get("texture1") != nil)
        #expect(smallCache.get("texture2") == nil)
        #expect(smallCache.get("texture3") != nil)
    }

    // MARK: - Statistics

    @Test
    func testTracksHitsAndMisses() throws {
        let cache = TextureCache(capacity: 3)
        let mockTexture = try createMockTexture()
        cache.set("texture1", texture: mockTexture)

        _ = cache.get("texture1") // hit
        _ = cache.get("texture1") // hit
        _ = cache.get("nonexistent") // miss

        #expect(cache.hits == 2)
        #expect(cache.misses == 1)
    }

    @Test
    func testHitRatio() throws {
        let cache = TextureCache(capacity: 3)
        let mockTexture = try createMockTexture()
        cache.set("texture1", texture: mockTexture)

        _ = cache.get("texture1") // hit
        _ = cache.get("texture1") // hit
        _ = cache.get("nonexistent") // miss
        _ = cache.get("nonexistent") // miss

        #expect(abs(cache.hitRatio - 0.5) <= 0.01)
    }

    @Test
    func testConcurrentHitRatioConsistency() async throws {
        let testCache = TextureCache(capacity: 10)
        let texture = try createMockTexture()
        testCache.set("item", texture: texture)

        let iterations = 2000
        let ratioExceededBounds = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for i in 0..<iterations {
                    if i % 2 == 0 {
                        _ = testCache.get("item")
                    } else {
                        _ = testCache.get("miss_\(i)")
                    }
                }
                return false
            }

            group.addTask {
                for _ in 0..<iterations {
                    let ratio = testCache.hitRatio
                    if ratio < 0.0 || ratio > 1.0 {
                        return true
                    }
                }
                return false
            }

            var exceeded = false
            for await result in group where result {
                exceeded = true
            }
            return exceeded
        }

        #expect(!ratioExceededBounds, "hitRatio must always remain within [0.0, 1.0]")
    }

    @Test
    func testResetStats() throws {
        let cache = TextureCache(capacity: 3)
        let mockTexture = try createMockTexture()
        cache.set("texture1", texture: mockTexture)
        _ = cache.get("texture1")
        _ = cache.get("nonexistent")

        cache.resetStats()

        #expect(cache.hits == 0)
        #expect(cache.misses == 0)
        #expect(cache.evictions == 0)
    }

    @Test
    func testTracksEvictions() throws {
        let cache = TextureCache(capacity: 3)
        let texture1 = try createMockTexture()
        let texture2 = try createMockTexture()
        let texture3 = try createMockTexture()

        cache.set("texture1", texture: texture1)
        cache.set("texture2", texture: texture2)
        cache.set("texture3", texture: texture3)

        // Adding 4th texture should cause eviction
        let texture4 = try createMockTexture()
        cache.set("texture4", texture: texture4)

        #expect(cache.evictions > 0)
    }

    // MARK: - Capacity

    @Test
    func testCapacity() {
        let cache = TextureCache(capacity: 3)
        #expect(cache.capacity == 3)
    }

    @Test
    func testCount() throws {
        let cache = TextureCache(capacity: 3)
        let mockTexture = try createMockTexture()
        #expect(cache.isEmpty)

        cache.set("texture1", texture: mockTexture)
        #expect(cache.count == 1)

        cache.set("texture2", texture: mockTexture)
        #expect(cache.count == 2)
    }

    @Test
    func testTracksAllocatedBytesAndEvictsByByteBudget() throws {
        let texture1 = try createMockTexture()
        let texture2 = try createMockTexture()
        let texture3 = try createMockTexture()
        let unitSize = MetalResourceMemory.byteSize(for: texture1)
        #expect(unitSize > 0)

        let cache = TextureCache(capacity: 10, maxTotalCostBytes: unitSize * 2)
        cache.set("t1", texture: texture1)
        cache.set("t2", texture: texture2)
        #expect(cache.totalCostBytes == unitSize * 2)

        cache.set("t3", texture: texture3)
        #expect(cache.count == 2)
        #expect(cache.totalCostBytes <= unitSize * 2)
        #expect(cache.get("t1") == nil)
        #expect(cache.get("t2") != nil)
        #expect(cache.get("t3") != nil)
        #expect(cache.evictions == 1)

        cache.clear()
        #expect(cache.totalCostBytes == 0)
    }

    // MARK: - Helper Methods

    private func createMockTexture() throws -> MTLTexture {
        let device = try #require(MTLCreateSystemDefaultDevice(), "Metal device not available")

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: 64,
            height: 64,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead]

        return try #require(device.makeTexture(descriptor: descriptor), "Failed to create mock texture")
    }
}
