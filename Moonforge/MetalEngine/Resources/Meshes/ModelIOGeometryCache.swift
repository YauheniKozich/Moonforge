//
//  ModelIOGeometryCache.swift
//  Moonforge
//
//  Created on 21.03.26.
//

import Metal
import MetalKit
import ModelIO
#if canImport(UIKit)
import UIKit
#endif

// MARK: - ModelIO Geometry Cache

/// Кэш для загруженных ModelIOGeometry
///
/// Предотвращает повторную загрузку одних и тех же моделей из файлов,
/// уменьшая время переключения геометрии и нагрузку на файловую систему.
///
/// Использование:
/// ```swift
/// let cache = ModelIOGeometryCache(device: device)
/// let geometry = try cache.getGeometry(
///     resourceName: "icosphere"
/// )
/// ```
@MainActor
final class ModelIOGeometryCache {
    private struct CacheKey: Hashable {
        let resourceName: String
        let resourceExtension: String
        let bundleURL: URL
        let preferredCameraDistance: Float?
    }

    // Keep the non-Sendable model on MainActor even when several callers await one task.
    @MainActor
    private final class Prepared {
        let geometry: ModelIOGeometry

        init(_ geometry: ModelIOGeometry) {
            self.geometry = geometry
        }
    }

    private struct Pending {
        let task: Task<Prepared, Error>
        var waiters: Set<UUID> = []
    }

    private var pending: [CacheKey: Pending] = [:]
    private let cache: LRUCache<CacheKey, ModelIOGeometry>
    private let device: MTLDevice
    private let logger: MetalLogger?
    nonisolated(unsafe) private var memoryWarningObserver: (any NSObjectProtocol)?

    init(
        device: MTLDevice,
        capacity: Int = MetalConfiguration.Performance.geometryCacheLimit,
        maxTotalCostBytes: Int = MetalConfiguration.Performance.geometryCacheByteLimit,
        logger: MetalLogger? = nil
    ) {
        self.device = device
        self.cache = LRUCache(capacity: capacity, maxTotalCost: maxTotalCostBytes)
        self.logger = logger
        #if canImport(UIKit)
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cache.removeAll()
                self?.logger?.log("Cleared geometry cache on memory warning", level: .info)
            }
        }
        #endif
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    var count: Int {
        cache.count
    }

    var isEmpty: Bool {
        cache.isEmpty
    }

    var totalCostBytes: Int {
        cache.totalCost
    }

    var maxTotalCostBytes: Int? {
        cache.maxTotalCost
    }
    
    /// Получить геометрию из кэша или загрузить из файла
    /// - Parameters:
    ///   - resourceName: Имя ресурса (без расширения)
    ///   - extension: Расширение файла (по умолчанию "obj")
    ///   - bundle: Bundle для поиска ресурса
    /// - Returns: Загруженная или закэшированная геометрия
    /// - Throws: ModelLoadError при ошибке загрузки
    func getGeometry(
        resourceName: String,
        extension ext: String = "obj",
        bundle: Bundle = .main,
        preferredCameraDistance: Float? = nil
    ) throws -> ModelIOGeometry {
        let cacheKey = CacheKey(
            resourceName: resourceName,
            resourceExtension: ext,
            bundleURL: bundle.bundleURL.standardizedFileURL.resolvingSymlinksInPath(),
            preferredCameraDistance: preferredCameraDistance
        )
        
        // Проверяем кэш сначала
        if let cached = cache.value(forKey: cacheKey) {
            logger?.log("ModelIOGeometryCache: Hit for \(cacheKey)", level: .debug)
            return cached
        }
        
        // Загружаем из файла
        logger?.log("ModelIOGeometryCache: Miss for \(cacheKey) — loading from file", level: .debug)
        let geometry = try ModelIOGeometry(
            device: device,
            resourceName: resourceName,
            ext: ext,
            bundle: bundle,
            preferredCameraDistance: preferredCameraDistance,
            logger: logger
        )
        
        // Кэшируем результат с учётом фактического размера GPU-ресурсов
        cache.setValue(geometry, forKey: cacheKey, cost: geometry.estimatedByteSize)
        
        return geometry
    }
    
    func getGeometryAsync(
        resourceName: String, extension ext: String = "obj", bundle: Bundle = .main,
        preferredCameraDistance: Float? = nil
    ) async throws -> ModelIOGeometry {
        try Task.checkCancellation()
        let key = CacheKey(resourceName: resourceName, resourceExtension: ext,
                           bundleURL: bundle.bundleURL.standardizedFileURL.resolvingSymlinksInPath(),
                           preferredCameraDistance: preferredCameraDistance)
        if let geometry = cache.value(forKey: key) { return geometry }
        let task: Task<Prepared, Error>
        if let existing = pending[key] {
            task = existing.task
        } else {
            task = Task { [device] in
                let model = try await Self.prepare(
                    device: device, resourceName: resourceName, ext: ext, bundle: bundle,
                    preferredCameraDistance: preferredCameraDistance
                )
                return Prepared(model)
            }
            pending[key] = Pending(task: task)
        }
        let waiter = UUID()
        pending[key]?.waiters.insert(waiter)
        defer { release(waiter, for: key) }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: { [weak self] in
            Task { @MainActor in self?.release(waiter, for: key) }
        }
        // Task identity is the generation for this key.
        try Task.checkCancellation()
        guard pending[key]?.task == task else { throw CancellationError() }
        let prepared = try result.get()
        if let cached = cache.value(forKey: key) { return cached }
        cache.setValue(prepared.geometry, forKey: key, cost: prepared.geometry.estimatedByteSize)
        logger?.log(prepared.geometry.preparationSummary, level: .debug)
        return prepared.geometry
    }

    // A cancelled caller must not cancel another caller's preparation.
    private func release(_ waiter: UUID, for key: CacheKey) {
        guard pending[key]?.waiters.remove(waiter) != nil,
              pending[key]?.waiters.isEmpty == true else { return }
        pending.removeValue(forKey: key)?.task.cancel()
    }

    // One background preparation transfers ownership to the shared MainActor task.
    @concurrent
    private static func prepare(device: MTLDevice, resourceName: String, ext: String,
                                bundle: Bundle, preferredCameraDistance: Float?) async throws -> sending ModelIOGeometry {
        try Task.checkCancellation()
        let geometry = try ModelIOGeometry(device: device, resourceName: resourceName,
                                           ext: ext, bundle: bundle,
                                           preferredCameraDistance: preferredCameraDistance)
        try Task.checkCancellation()
        return geometry
    }

    /// Очистить кэш
    func clear() {
        for request in pending.values { request.task.cancel() }
        pending.removeAll()
        cache.removeAll()
        logger?.log("ModelIOGeometryCache: Cleared", level: .debug)
    }
    
    /// Удалить конкретную геометрию из кэша
    func remove(_ resourceName: String, extension ext: String = "obj") {
        for key in pending.keys where key.resourceName == resourceName && key.resourceExtension == ext {
            pending.removeValue(forKey: key)?.task.cancel()
        }
        cache.removeValues { $0.resourceName == resourceName && $0.resourceExtension == ext }
        logger?.log("ModelIOGeometryCache: Removed all camera-distance variants of \(resourceName).\(ext)", level: .debug)
    }
}
