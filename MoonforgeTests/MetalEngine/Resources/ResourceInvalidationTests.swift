//
//  ResourceInvalidationTests.swift
//  MoonforgeTests
//

@preconcurrency import Metal
import Testing
@testable import Moonforge

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
@MainActor
struct ResourceInvalidationTests {
    @Test
    func concurrentModelRequestsShareOnePreparation() async throws {
        let cache = try ModelIOGeometryCache(device: requireTestMetalDevice())
        let second = Task { @MainActor in
            ObjectIdentifier(try await cache.getGeometryAsync(resourceName: "icosphere"))
        }
        let first = try await cache.getGeometryAsync(resourceName: "icosphere")
        #expect(try await second.value == ObjectIdentifier(first))
        let cached = try cache.getGeometry(resourceName: "icosphere")
        #expect(cached === first)
    }

    @Test
    func cancellingOneWaiterDoesNotCancelSharedPreparation() async throws {
        let cache = try ModelIOGeometryCache(device: requireTestMetalDevice())
        let first = Task { @MainActor in
            _ = try await cache.getGeometryAsync(resourceName: "icosphere")
        }
        let second = Task { @MainActor in
            first.cancel()
            return ObjectIdentifier(try await cache.getGeometryAsync(resourceName: "icosphere"))
        }
        let model = try await cache.getGeometryAsync(resourceName: "icosphere")
        #expect(try await second.value == ObjectIdentifier(model))
        await #expect(throws: CancellationError.self) { try await first.value }
    }

    @Test(arguments: [true, false])
    func invalidationCancelsPendingModel(clearAll: Bool) async throws {
        let cache = try ModelIOGeometryCache(device: requireTestMetalDevice())
        // The current MainActor turn registers the load before yielding to invalidation.
        let invalidate = Task { @MainActor in
            if clearAll {
                cache.clear()
            } else {
                cache.remove("icosphere")
            }
        }
        do {
            _ = try await cache.getGeometryAsync(resourceName: "icosphere")
            Issue.record("An invalidated model was returned")
        } catch is CancellationError {
            await invalidate.value
        }
        let replacement = try await cache.getGeometryAsync(resourceName: "icosphere")
        let cached = try cache.getGeometry(resourceName: "icosphere")
        #expect(replacement === cached)
    }

    @Test
    func cleanupRejectsPipelineCompiledForPreviousGeneration() async throws {
        let device = try requireTestMetalDevice()
        let geometry = try CubeGeometry(device: device)
        let library = try device.makeDefaultLibrary(bundle: .main)
        let vertex = try #require(library.makeFunction(name: geometry.shaderNames.vertex))
        let fragment = try #require(library.makeFunction(name: geometry.shaderNames.fragment))
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        let manager = PipelineManager(device: device) { descriptor in
            signal.yield()
            var iterator = resume.makeAsyncIterator()
            _ = await iterator.next()
            return try await device.makeRenderPipelineState(descriptor: descriptor)
        }
        let pending = Task {
            defer { signal.finish() }
            return try await manager.createPipelineAsync(
                vertexFunction: vertex, fragmentFunction: fragment,
                vertexDescriptor: geometry.vertexDescriptor,
                colorPixelFormat: .bgra8Unorm_srgb, depthStencilPixelFormat: .depth32Float
            )
        }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        manager.cleanup()
        release.finish()
        do {
            _ = try await pending.value
            Issue.record("A stale pipeline was returned")
        } catch is CancellationError {
            #expect(manager.pipelineCacheCount == 0)
        }
        _ = try await manager.createPipelineAsync(
            vertexFunction: vertex, fragmentFunction: fragment,
            vertexDescriptor: geometry.vertexDescriptor,
            colorPixelFormat: .bgra8Unorm_srgb, depthStencilPixelFormat: .depth32Float
        )
        #expect(manager.pipelineCacheCount == 1)
    }
}
