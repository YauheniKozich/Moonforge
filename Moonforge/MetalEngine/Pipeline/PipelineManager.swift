//
//  PipelineManager.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 17.03.26.
//

@preconcurrency import Metal
import QuartzCore
import Foundation
import os.lock

// MARK: - Pipeline Manager

/// Manages render pipeline states
final class PipelineManager: @unchecked Sendable {
    private enum PipelineRequest {
        case cached(MTLRenderPipelineState)
        case uncached(cacheKey: String, descriptor: MTLRenderPipelineDescriptor, generation: UInt64)
    }

    private let device: MTLDevice

    private let pipelineCache = LRUCache<String, MTLRenderPipelineState>(
        capacity: MetalConfiguration.Performance.pipelineCacheLimit
    )
    private struct CacheState {
        var generation: UInt64 = 0
        var depthStates: [MTLPixelFormat: MTLDepthStencilState] = [:]
    }

    private let cacheLock = OSAllocatedUnfairLock(initialState: CacheState())
    private let compile: @Sendable (MTLRenderPipelineDescriptor) async throws -> MTLRenderPipelineState

    // MARK: - Initialization

    init(
        device: MTLDevice,
        compile: (@Sendable (MTLRenderPipelineDescriptor) async throws -> MTLRenderPipelineState)? = nil
    ) {
        self.device = device
        self.compile = compile ?? { try await device.makeRenderPipelineState(descriptor: $0) }
    }

    var pipelineCacheCount: Int {
        pipelineCache.count
    }

    // MARK: - Pipeline Creation

    /// Create pipeline state from shader functions
    func createPipeline(
        vertexFunction: MTLFunction,
        fragmentFunction: MTLFunction,
        vertexDescriptor: MTLVertexDescriptor,
        colorPixelFormat: MTLPixelFormat,
        depthStencilPixelFormat: MTLPixelFormat,
        sampleCount: Int = 1,
        isBlendingEnabled: Bool = false
    ) throws -> MTLRenderPipelineState {
        switch preparePipelineRequest(
            shaders: (vertexFunction, fragmentFunction),
            vertexDescriptor: vertexDescriptor,
            colorPixelFormat: colorPixelFormat,
            depthStencilPixelFormat: depthStencilPixelFormat,
            sampleCount: sampleCount,
            isBlendingEnabled: isBlendingEnabled
        ) {
        case .cached(let cached):
            return cached

        case .uncached(let cacheKey, let descriptor, let generation):
            let pipelineState = try device.makeRenderPipelineState(descriptor: descriptor)
            _ = depthStencilState(for: depthStencilPixelFormat, generation: generation)
            return try storePipeline(pipelineState, forKey: cacheKey, generation: generation)
        }
    }

    /// Create and cache pipeline state asynchronously without blocking the main actor.
    func createPipelineAsync(
        vertexFunction: MTLFunction,
        fragmentFunction: MTLFunction,
        vertexDescriptor: MTLVertexDescriptor,
        colorPixelFormat: MTLPixelFormat,
        depthStencilPixelFormat: MTLPixelFormat,
        sampleCount: Int = 1,
        isBlendingEnabled: Bool = false
    ) async throws -> MTLRenderPipelineState {
        try Task.checkCancellation()
        switch preparePipelineRequest(
            shaders: (vertexFunction, fragmentFunction),
            vertexDescriptor: vertexDescriptor,
            colorPixelFormat: colorPixelFormat,
            depthStencilPixelFormat: depthStencilPixelFormat,
            sampleCount: sampleCount,
            isBlendingEnabled: isBlendingEnabled
        ) {
        case .cached(let cached):
            return cached

        case .uncached(let cacheKey, let descriptor, let generation):
            let pipelineState = try await compile(descriptor)
            try Task.checkCancellation()
            _ = depthStencilState(for: depthStencilPixelFormat, generation: generation)
            return try storePipeline(pipelineState, forKey: cacheKey, generation: generation)
        }
    }

    private func preparePipelineRequest(
        shaders: (vertex: MTLFunction, fragment: MTLFunction),
        vertexDescriptor: MTLVertexDescriptor,
        colorPixelFormat: MTLPixelFormat,
        depthStencilPixelFormat: MTLPixelFormat,
        sampleCount: Int,
        isBlendingEnabled: Bool
    ) -> PipelineRequest {
        let generation = cacheLock.withLock { $0.generation }
        let cacheKey = makePipelineKey(
            shaders: shaders,
            vertexDescriptor: vertexDescriptor,
            colorPixelFormat: colorPixelFormat,
            depthStencilPixelFormat: depthStencilPixelFormat,
            sampleCount: sampleCount,
            isBlendingEnabled: isBlendingEnabled
        )

        if let cached = pipelineCache.value(forKey: cacheKey) {
            return .cached(cached)
        }

        let descriptor = PipelineDescriptorFactory.makeRenderPipelineDescriptor(
            vertexFunction: shaders.vertex,
            fragmentFunction: shaders.fragment,
            vertexDescriptor: vertexDescriptor,
            colorPixelFormat: colorPixelFormat,
            depthStencilPixelFormat: depthStencilPixelFormat,
            sampleCount: sampleCount,
            isBlendingEnabled: isBlendingEnabled
        )

        return .uncached(cacheKey: cacheKey, descriptor: descriptor, generation: generation)
    }

    private func storePipeline(
        _ pipelineState: MTLRenderPipelineState,
        forKey cacheKey: String,
        generation: UInt64
    ) throws -> MTLRenderPipelineState {
        try cacheLock.withLock { state in
            guard state.generation == generation else { throw CancellationError() }
            if let existing = pipelineCache.value(forKey: cacheKey) { return existing }
            pipelineCache.setValue(pipelineState, forKey: cacheKey)
            return pipelineState
        }
    }

    func depthStencilState(for pixelFormat: MTLPixelFormat) -> MTLDepthStencilState? {
        depthStencilState(for: pixelFormat, generation: cacheLock.withLock { $0.generation })
    }

    private func depthStencilState(for pixelFormat: MTLPixelFormat, generation: UInt64) -> MTLDepthStencilState? {
        let cached = cacheLock.withLock { $0.depthStates[pixelFormat] }
        if let cached { return cached }

        let descriptor = MTLDepthStencilDescriptor()
        descriptor.depthCompareFunction = .less
        descriptor.isDepthWriteEnabled = true
        guard let depth = device.makeDepthStencilState(descriptor: descriptor) else { return nil }
        return cacheLock.withLock { state in
            guard state.generation == generation else { return nil }
            if let existing = state.depthStates[pixelFormat] { return existing }
            state.depthStates[pixelFormat] = depth
            return depth
        }
    }

    private func makePipelineKey(
        shaders: (vertex: MTLFunction, fragment: MTLFunction),
        vertexDescriptor: MTLVertexDescriptor,
        colorPixelFormat: MTLPixelFormat,
        depthStencilPixelFormat: MTLPixelFormat,
        sampleCount: Int,
        isBlendingEnabled: Bool
    ) -> String {
        // Предварительно рассчитываем ёмкость для уменьшения аллокаций
        var result = ""
        result.reserveCapacity(256)
        
        result.append("v:")
        result.append(shaders.vertex.name)
        result.append("|f:")
        result.append(shaders.fragment.name)
        result.append("|c:")
        result.append(String(colorPixelFormat.rawValue))
        result.append("|d:")
        result.append(String(depthStencilPixelFormat.rawValue))
        result.append("|samples:\(sampleCount)|blend:\(isBlendingEnabled)")

        // Находим максимальный индекс атрибута для оптимизации
        var maxAttrIndex = 0
        for i in 0..<31 {
            if let attr = vertexDescriptor.attributes[i], attr.format != .invalid {
                maxAttrIndex = i
            }
        }
        
        // Добавляем только до максимального атрибута
        for i in 0...maxAttrIndex {
            guard let attr = vertexDescriptor.attributes[i],
                  attr.format != .invalid else { continue }
            result.append("|a")
            result.append(String(i))
            result.append(":f")
            result.append(String(attr.format.rawValue))
            result.append("o")
            result.append(String(attr.offset))
            result.append("b")
            result.append(String(attr.bufferIndex))
        }

        // Находим максимальный индекс layout для оптимизации
        var maxLayoutIndex = 0
        for i in 0..<31 {
            if let layout = vertexDescriptor.layouts[i], layout.stride != 0 {
                maxLayoutIndex = i
            }
        }
        
        // Добавляем только до максимального layout
        for i in 0...maxLayoutIndex {
            guard let layout = vertexDescriptor.layouts[i],
                  layout.stride != 0 else { continue }
            result.append("|l")
            result.append(String(i))
            result.append(":s")
            result.append(String(layout.stride))
            result.append("r")
            result.append(String(layout.stepRate))
            result.append("f")
            result.append(String(layout.stepFunction.rawValue))
        }

        return result
    }

    // MARK: - Cleanup

    func cleanup() {
        cacheLock.withLock { state in
            state.generation &+= 1
            pipelineCache.removeAll()
            state.depthStates.removeAll()
        }
    }
}
